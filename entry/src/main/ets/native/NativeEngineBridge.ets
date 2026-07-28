import { util } from '@kit.ArkTS';
import nativeEngine from 'libtailscale_harmony.so';

export type EngineEventType = 'log' | 'stateChanged';
export type PlatformRequestType =
  'protectSocket' |
  'vpnReconfigure' |
  'secureStoreSet' |
  'secureStoreGet' |
  'secureStoreDelete';

export enum EngineResultCode {
  Ok = 0,
  InvalidArgument = 1,
  InvalidState = 2,
  AlreadyRunning = 3,
  NotSupported = 4,
  SystemError = 5,
  OutOfMemory = 6,
  AbiMismatch = 7,
  LimitExceeded = 8,
  Timeout = 9,
  Cancelled = 10,
  PlatformNotReady = 11,
  SecureStoreError = 12
}

// Values are kept identical to ts_engine_role in the stable C ABI.
export enum NativeEngineRuntimeRole {
  Authentication = 1,
  Vpn = 2
}

export interface EngineEvent {
  generation: number;
  type: EngineEventType;
  logLevel: number;
  message: string;
  payload: Uint8Array;
}

export interface PlatformRequest {
  id: string;
  generation: number;
  type: PlatformRequestType;
  socketFd: number;
  key: string;
  value: Uint8Array;
  routerConfig: Uint8Array;
  dnsConfig: Uint8Array;
}

export interface LocalApiRequest {
  method: string;
  path: string;
  body: Uint8Array;
  timeoutMs: number;
}

export class LocalApiResponse {
  readonly statusCode: number;
  readonly contentType: string;
  readonly body: Uint8Array;

  constructor(
    statusCode: number,
    contentType: string,
    body: Uint8Array
  ) {
    this.statusCode = statusCode;
    this.contentType = contentType;
    this.body = body;
  }
}

export interface EnginePhysicalNetworkSnapshot {
  available: boolean;
  defaultRouteInterface: string;
  dnsServers: Array<string>;
}

interface PhysicalNetworkSnapshotWire {
  schema: number;
  available: boolean;
  defaultRouteInterface: string;
  dnsServers: Array<string>;
}

interface RawEngineEvent {
  generation: number;
  type: EngineEventType;
  level?: number;
  message?: string;
  payload?: Uint8Array;
}

interface RawPlatformRequest {
  id: string;
  generation: number;
  type: PlatformRequestType;
  socketFd?: number;
  key?: string;
  value?: Uint8Array;
  routerConfig?: Uint8Array;
  dnsConfig?: Uint8Array;
}

export type EngineEventHandler = (event: EngineEvent) => void;
export type PlatformRequestHandler = (request: PlatformRequest) => void;

/**
 * Typed production facade over the Tailscale C ABI.
 *
 * Every engine call is asynchronous and generation checked. Platform request
 * handlers run on the ArkTS event loop and must call completePlatformRequest
 * without first awaiting another engine operation; the native side enforces a
 * finite timeout and cancels outstanding requests during teardown. The
 * VPN startup order is register handlers, create, install the Harmony
 * protection context, setPlatformReady(true), then start. Authentication
 * registers only secure-store/event delivery and deliberately has no TUN,
 * route, DNS, reconfiguration, or socket-protection callback.
 */
export class NativeEngineBridge {
  /** Returns a detached copy suitable for either side of the native boundary. */
  static copyBytes(source?: Uint8Array): Uint8Array {
    if (source === undefined) {
      return new Uint8Array(0);
    }
    const copied = new Uint8Array(source.length);
    copied.set(source);
    return copied;
  }

  static create(
    stateDirectory: string,
    role: NativeEngineRuntimeRole = NativeEngineRuntimeRole.Vpn
  ): Promise<number> {
    return nativeEngine.engineCreate(stateDirectory, role);
  }

  static start(generation: number): Promise<void> {
    return nativeEngine.engineStart(generation);
  }

  static setPlatformReady(generation: number, ready: boolean): Promise<void> {
    return nativeEngine.engineSetPlatformReady(generation, ready);
  }

  static attachTun(
    generation: number,
    tunFd: number,
    mtu: number
  ): Promise<void> {
    return nativeEngine.engineAttachTun(generation, tunFd, mtu);
  }

  static detachTun(generation: number): Promise<void> {
    return nativeEngine.engineDetachTun(generation);
  }

  static async localApi(
    generation: number,
    request: LocalApiRequest
  ): Promise<LocalApiResponse> {
    const response = await nativeEngine.engineLocalApi(
      generation,
      request.method,
      request.path,
      NativeEngineBridge.copyBytes(request.body),
      request.timeoutMs
    );
    return new LocalApiResponse(
      response.statusCode,
      response.contentType,
      NativeEngineBridge.copyBytes(response.body));
  }

  static watchNotifications(
    generation: number,
    enabled: boolean
  ): Promise<void> {
    return nativeEngine.engineWatchNotifications(generation, enabled);
  }

  static encodePhysicalNetworkSnapshot(
    snapshot: EnginePhysicalNetworkSnapshot
  ): Uint8Array {
    const wire: PhysicalNetworkSnapshotWire = {
      schema: 1,
      available: snapshot.available,
      defaultRouteInterface: snapshot.defaultRouteInterface,
      dnsServers: snapshot.dnsServers.slice()
    };
    return new util.TextEncoder().encodeInto(JSON.stringify(wire));
  }

  static networkChanged(
    generation: number,
    snapshot: EnginePhysicalNetworkSnapshot
  ): Promise<void> {
    return nativeEngine.engineNetworkChanged(
      generation,
      NativeEngineBridge.encodePhysicalNetworkSnapshot(snapshot)
    );
  }

  static stop(generation: number): Promise<void> {
    return nativeEngine.engineStop(generation);
  }

  static destroy(generation: number): Promise<void> {
    return nativeEngine.engineDestroy(generation);
  }

  static registerEventHandler(handler: EngineEventHandler): void {
    nativeEngine.registerEngineEventHandler((event: RawEngineEvent): void => {
      handler({
        generation: event.generation,
        type: event.type,
        logLevel: event.level === undefined ? 0 : event.level,
        message: event.message === undefined ? '' : event.message,
        payload: NativeEngineBridge.copyBytes(event.payload)
      });
    });
  }

  static registerPlatformRequestHandler(
    handler: PlatformRequestHandler
  ): void {
    nativeEngine.registerPlatformRequestHandler(
      (request: RawPlatformRequest): void => {
        handler({
          id: request.id,
          generation: request.generation,
          type: request.type,
          socketFd: request.socketFd === undefined ? -1 : request.socketFd,
          key: request.key === undefined ? '' : request.key,
          value: NativeEngineBridge.copyBytes(request.value),
          routerConfig: NativeEngineBridge.copyBytes(request.routerConfig),
          dnsConfig: NativeEngineBridge.copyBytes(request.dnsConfig)
        });
      }
    );
  }

  static completePlatformRequest(
    id: string,
    resultCode: EngineResultCode,
    value?: Uint8Array
  ): boolean {
    if (value === undefined) {
      return nativeEngine.completePlatformRequest(id, resultCode);
    }
    return nativeEngine.completePlatformRequest(
      id,
      resultCode,
      NativeEngineBridge.copyBytes(value)
    );
  }
}

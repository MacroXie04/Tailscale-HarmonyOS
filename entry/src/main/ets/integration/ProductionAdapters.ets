import { vpnExtension } from '@kit.NetworkKit';
import {
  LocalApiNativeResult,
  LocalApiRequest,
  LocalApiResponse,
  LocalApiTransport
} from '../backend/LocalApiTransport';
import {
  HarmonyNetworkMonitor,
  NetworkChangeSink
} from '../network/HarmonyNetworkMonitor';
import {
  EnginePhysicalNetworkSnapshot,
  EngineEventHandler,
  LocalApiResponse as NativeLocalApiResponse,
  NativeEngineBridge,
  NativeEngineRuntimeRole,
  PlatformRequestHandler
} from '../native/NativeEngineBridge';
import {
  EngineTunAdapter,
  VpnConnectionAdapter,
  VpnConnectionProvider
} from '../vpn/VpnSessionCoordinator';

export interface EngineLocalApiResponse {
  statusCode: number;
  contentType: string;
  body: Uint8Array;
}

export interface ProductionEngineBridge extends EngineTunAdapter {
  create(stateDirectory: string): Promise<number>;
  start(generation: number): Promise<void>;
  setPlatformReady(generation: number, ready: boolean): Promise<void>;
  localApi(
    generation: number,
    method: string,
    path: string,
    body: Uint8Array,
    timeoutMs: number
  ): Promise<EngineLocalApiResponse>;
  watchNotifications(
    generation: number,
    enabled: boolean
  ): Promise<void>;
  networkChanged(
    generation: number,
    snapshot: EnginePhysicalNetworkSnapshot
  ): Promise<void>;
  stop(generation: number): Promise<void>;
  destroy(generation: number): Promise<void>;
  registerEventHandler(handler: EngineEventHandler): void;
  registerPlatformRequestHandler(handler: PlatformRequestHandler): void;
  completePlatformRequest(
    id: string,
    resultCode: number,
    value?: Uint8Array
  ): boolean;
}

/**
 * Keeps the two native thread-safe functions process-owned while allowing a
 * stopped VpnExtensionAbility instance to hand JS delivery to its successor.
 * Native registration happens once; later owners only replace the bounded
 * forwarding targets. An active or create-pending owner cannot be displaced.
 */
export class RebindableNativeHandlerRegistry {
  private eventHandler: EngineEventHandler | undefined = undefined;
  private platformHandler: PlatformRequestHandler | undefined = undefined;
  private eventRegistered: boolean = false;
  private platformRegistered: boolean = false;
  private bindingOwner: number = 0;
  private activeOwner: number = 0;
  private nextOwner: number = 1;

  allocateOwner(): number {
    const owner: number = this.nextOwner;
    this.nextOwner += 1;
    return owner;
  }

  bindEventHandler(
    owner: number,
    handler: EngineEventHandler,
    registerNative: (forwarder: EngineEventHandler) => void
  ): void {
    this.claimBinding(owner);
    this.eventHandler = handler;
    if (this.eventRegistered) {
      return;
    }
    registerNative((event): void => {
      const current: EngineEventHandler | undefined =
        this.eventHandler;
      if (current !== undefined) {
        current(event);
      }
    });
    this.eventRegistered = true;
  }

  bindPlatformHandler(
    owner: number,
    handler: PlatformRequestHandler,
    registerNative: (forwarder: PlatformRequestHandler) => void
  ): void {
    this.claimBinding(owner);
    this.platformHandler = handler;
    if (this.platformRegistered) {
      return;
    }
    registerNative((request): void => {
      const current: PlatformRequestHandler | undefined =
        this.platformHandler;
      if (current !== undefined) {
        current(request);
      }
    });
    this.platformRegistered = true;
  }

  beginCreate(owner: number): void {
    if (owner <= 0 || this.bindingOwner !== owner ||
      (this.activeOwner !== 0 && this.activeOwner !== owner)) {
      throw new Error(
        'Native handler ownership changed before engine creation');
    }
    this.activeOwner = owner;
  }

  releaseOwner(owner: number): void {
    if (this.activeOwner === owner) {
      this.activeOwner = 0;
    }
    if (this.bindingOwner === owner) {
      this.bindingOwner = 0;
      this.eventHandler = undefined;
      this.platformHandler = undefined;
    }
  }

  private claimBinding(owner: number): void {
    if (!Number.isSafeInteger(owner) || owner <= 0 ||
      (this.activeOwner !== 0 && this.activeOwner !== owner)) {
      throw new Error(
        'An active engine already owns native callback delivery');
    }
    this.bindingOwner = owner;
  }
}

const PROCESS_NATIVE_HANDLER_REGISTRY: RebindableNativeHandlerRegistry =
  new RebindableNativeHandlerRegistry();

export class NativeProductionEngineBridge
implements ProductionEngineBridge {
  private readonly handlerRegistry: RebindableNativeHandlerRegistry;
  private readonly handlerOwner: number;
  private readonly runtimeRole: NativeEngineRuntimeRole;

  constructor(
    runtimeRole: NativeEngineRuntimeRole = NativeEngineRuntimeRole.Vpn,
    handlerRegistry: RebindableNativeHandlerRegistry =
      PROCESS_NATIVE_HANDLER_REGISTRY
  ) {
    this.runtimeRole = runtimeRole;
    this.handlerRegistry = handlerRegistry;
    this.handlerOwner = handlerRegistry.allocateOwner();
  }

  async create(stateDirectory: string): Promise<number> {
    this.handlerRegistry.beginCreate(this.handlerOwner);
    try {
      return await NativeEngineBridge.create(
        stateDirectory,
        this.runtimeRole);
    } catch (error) {
      this.handlerRegistry.releaseOwner(this.handlerOwner);
      // Preserve the native resultCode (especially AlreadyRunning) so owner
      // handoff recovery can distinguish a transient lock from other failures.
      throw error as Error;
    }
  }

  start(generation: number): Promise<void> {
    return NativeEngineBridge.start(generation);
  }

  setPlatformReady(
    generation: number,
    ready: boolean
  ): Promise<void> {
    return NativeEngineBridge.setPlatformReady(generation, ready);
  }

  attachTun(
    generation: number,
    tunFd: number,
    mtu: number
  ): Promise<void> {
    return NativeEngineBridge.attachTun(generation, tunFd, mtu);
  }

  detachTun(generation: number): Promise<void> {
    return NativeEngineBridge.detachTun(generation);
  }

  async localApi(
    generation: number,
    method: string,
    path: string,
    body: Uint8Array,
    timeoutMs: number
  ): Promise<EngineLocalApiResponse> {
    const response: NativeLocalApiResponse =
      await NativeEngineBridge.localApi(generation, {
        method: method,
        path: path,
        body: NativeEngineBridge.copyBytes(body),
        timeoutMs: timeoutMs
      });
    return {
      statusCode: response.statusCode,
      contentType: response.contentType,
      body: NativeEngineBridge.copyBytes(response.body)
    };
  }

  watchNotifications(
    generation: number,
    enabled: boolean
  ): Promise<void> {
    return NativeEngineBridge.watchNotifications(generation, enabled);
  }

  networkChanged(
    generation: number,
    snapshot: EnginePhysicalNetworkSnapshot
  ): Promise<void> {
    return NativeEngineBridge.networkChanged(generation, snapshot);
  }

  stop(generation: number): Promise<void> {
    return NativeEngineBridge.stop(generation);
  }

  async destroy(generation: number): Promise<void> {
    await NativeEngineBridge.destroy(generation);
    this.handlerRegistry.releaseOwner(this.handlerOwner);
  }

  registerEventHandler(handler: EngineEventHandler): void {
    this.handlerRegistry.bindEventHandler(
      this.handlerOwner,
      handler,
      (forwarder: EngineEventHandler): void => {
        NativeEngineBridge.registerEventHandler(forwarder);
      });
  }

  registerPlatformRequestHandler(
    handler: PlatformRequestHandler
  ): void {
    this.handlerRegistry.bindPlatformHandler(
      this.handlerOwner,
      handler,
      (forwarder: PlatformRequestHandler): void => {
        NativeEngineBridge.registerPlatformRequestHandler(forwarder);
      });
  }

  completePlatformRequest(
    id: string,
    resultCode: number,
    value?: Uint8Array
  ): boolean {
    return NativeEngineBridge.completePlatformRequest(
      id,
      resultCode,
      value);
  }
}

export interface NativeOperationObserver {
  afterNativeOperation(generation: number): Promise<boolean>;
}

export interface EngineGenerationSource {
  currentGeneration(): number;
}

interface NativeEngineFailure {
  resultCode?: number;
}

/**
 * In-process LocalAPI transport. A native result is converted to the shared
 * ABI enum without copying an exception message into application state.
 *
 * afterNativeOperation performs the deferred TUN attach/detach that a
 * platform-request callback is forbidden to perform while the native
 * operation mutex is held.
 */
export class NativeEngineLocalApiTransport
implements LocalApiTransport {
  private readonly engine: ProductionEngineBridge;
  private readonly generationSource: EngineGenerationSource;
  private readonly observer: NativeOperationObserver;

  constructor(
    engine: ProductionEngineBridge,
    generationSource: EngineGenerationSource,
    observer: NativeOperationObserver
  ) {
    this.engine = engine;
    this.generationSource = generationSource;
    this.observer = observer;
  }

  async request(request: LocalApiRequest): Promise<LocalApiResponse> {
    const generation: number =
      this.generationSource.currentGeneration();
    if (!Number.isSafeInteger(generation) || generation <= 0) {
      return new LocalApiResponse(
        LocalApiNativeResult.InvalidState,
        0,
        new Uint8Array(0),
        '');
    }

    let nativeResult: LocalApiNativeResult = LocalApiNativeResult.Ok;
    let statusCode: number = 0;
    let contentType: string = '';
    let body: Uint8Array = new Uint8Array(0);
    try {
      const response: EngineLocalApiResponse =
        await this.engine.localApi(
          generation,
          request.method,
          request.path,
          request.body,
          request.timeoutMs);
      statusCode = response.statusCode;
      contentType = response.contentType;
      body = NativeEngineLocalApiTransport.copy(response.body);
    } catch (error) {
      nativeResult =
        NativeEngineLocalApiTransport.nativeResult(error as Error);
    }

    const flushed: boolean =
      await this.observer.afterNativeOperation(generation);
    if (!flushed) {
      return new LocalApiResponse(
        LocalApiNativeResult.SystemError,
        0,
        new Uint8Array(0),
        '');
    }
    return new LocalApiResponse(
      nativeResult,
      statusCode,
      body,
      contentType);
  }

  private static nativeResult(error: Error): LocalApiNativeResult {
    const failure: NativeEngineFailure =
      error as NativeEngineFailure;
    const result: number | undefined = failure.resultCode;
    if (result === undefined ||
      !Number.isInteger(result) ||
      result < LocalApiNativeResult.Ok ||
      result > LocalApiNativeResult.SecureStoreError) {
      return LocalApiNativeResult.SystemError;
    }
    return result as LocalApiNativeResult;
  }

  private static copy(value: Uint8Array): Uint8Array {
    const copied: Uint8Array = new Uint8Array(value.length);
    copied.set(value);
    return copied;
  }
}

export class HarmonyVpnConnectionAdapter
implements VpnConnectionAdapter {
  private readonly connection: vpnExtension.VpnConnection;

  constructor(connection: vpnExtension.VpnConnection) {
    this.connection = connection;
  }

  create(config: vpnExtension.VpnConfig): Promise<number> {
    return this.connection.create(config);
  }

  protect(socketFd: number): Promise<void> {
    return this.connection.protect(socketFd);
  }

  destroy(): Promise<void> {
    return this.connection.destroy();
  }
}

/**
 * API 21 provider. It intentionally implements no atomic replacement
 * capability because the installed SDK declares no in-place VpnConfig update.
 */
export class HarmonyVpnConnectionProvider
implements VpnConnectionProvider {
  private readonly context: vpnExtension.VpnExtensionContext;

  constructor(context: vpnExtension.VpnExtensionContext) {
    this.context = context;
  }

  createConnection(): VpnConnectionAdapter {
    return new HarmonyVpnConnectionAdapter(
      vpnExtension.createVpnConnection(this.context));
  }
}

export interface ProductionNetworkMonitor {
  start(): Promise<void>;
  stop(): Promise<void>;
  isRunning(): boolean;
}

export interface ProductionNetworkMonitorFactory {
  create(sink: NetworkChangeSink): ProductionNetworkMonitor;
}

export class HarmonyNetworkMonitorFactory
implements ProductionNetworkMonitorFactory {
  create(sink: NetworkChangeSink): ProductionNetworkMonitor {
    return new HarmonyNetworkMonitor(sink);
  }
}

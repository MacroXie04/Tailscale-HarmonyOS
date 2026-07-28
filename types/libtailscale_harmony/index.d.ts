/**
 * Statistics from the native P0 packet counter.
 *
 * Counter values are represented as ArkTS numbers and are exact through
 * Number.MAX_SAFE_INTEGER. Packet contents never cross the native boundary.
 */
export interface TunStats {
  running: boolean;
  packetsRead: number;
  bytesRead: number;
  ipv4Packets: number;
  ipv6Packets: number;
  malformedPackets: number;
  lastErrno: number;
  lastError: string;
}

export type NativeEngineMode = 'Stub' | 'GoProbe' | 'Tailscale';
export type NativeReaderMode = 'None' | 'CppReader' | 'GoProbeReader';

export interface GoRuntimeInfo {
  available: boolean;
  mode: NativeEngineMode;
  abiVersion: number;
  goVersion: string;
  targetOS: string;
  targetArchitecture: string;
  runtimeIndicator: string;
  buildCommit: string;
  patchManifestHash: string;
  sharedLibraryLoaded: boolean;
  readerMode: NativeReaderMode;
}

export interface GoProbeStats {
  running: boolean;
  calls: number;
  goroutinesStarted: number;
  goroutinesStopped: number;
  allocations: number;
  gcCycles: number;
  packetsRead: number;
  bytesRead: number;
  ipv4Packets: number;
  ipv6Packets: number;
  malformedPackets: number;
  lastErrorCode: number;
  lastError: string;
}

export type NativeEngineEventType = 'log' | 'stateChanged';

export interface NativeEngineEvent {
  generation: number;
  type: NativeEngineEventType;
  level?: number;
  message?: string;
  payload?: Uint8Array;
}

export type NativePlatformRequestType =
  'protectSocket' |
  'vpnReconfigure' |
  'secureStoreSet' |
  'secureStoreGet' |
  'secureStoreDelete';

export interface NativePlatformRequest {
  id: string;
  generation: number;
  type: NativePlatformRequestType;
  socketFd?: number;
  key?: string;
  value?: Uint8Array;
  routerConfig?: Uint8Array;
  dnsConfig?: Uint8Array;
}

export interface NativeLocalApiResponse {
  statusCode: number;
  contentType: string;
  body: Uint8Array;
}

/** Returns the native build, ABI version, and explicit engine mode. */
export const nativeVersion: () => string;

/** Exercises the C ABI stub lifecycle without claiming Tailscale connectivity. */
export const nativeSelfTest: () => boolean;

/**
 * Duplicates tunFd and starts the single native reader.
 *
 * The caller continues to own tunFd but must not read it concurrently or
 * change its file-status flags while the native reader is active. Throws when
 * the descriptor is invalid or a reader is already active.
 */
export const startTunReader: (tunFd: number) => void;

/** Cancels poll(), joins the reader, and closes the native descriptor copy. */
export const stopTunReader: () => void;

/** Returns a thread-safe point-in-time snapshot. */
export const getTunStats: () => TunStats;

/** Returns compile-time mode and metadata from the linked Go runtime, if any. */
export const getGoRuntimeInfo: () => GoRuntimeInfo;

/**
 * Creates and starts the Go runtime probe off the ArkTS event loop.
 * Stub builds reject the returned promise; there is no fallback.
 */
export const startGoProbe: () => Promise<void>;

/**
 * Duplicates tunFd with close-on-exec and transfers that duplicate to Go only
 * when the probe accepts it. The caller retains ownership of tunFd.
 */
export const attachTunToGoProbe: (tunFd: number) => void;

/** Runs a bounded Go allocation/goroutine/GC workload off the ArkTS event loop. */
export const runGoStressCycle: (iterations: number) => Promise<void>;

/** Returns a thread-safe point-in-time Go runtime and TUN snapshot. */
export const getGoProbeStats: () => GoProbeStats;

/**
 * Signals Go cancellation, joins its workers, closes its TUN duplicate, and
 * destroys the probe off the ArkTS event loop.
 */
export const stopGoProbe: () => Promise<void>;

/**
 * Creates the one process-owned production engine and returns its opaque
 * generation. Stub and GoProbe builds reject instead of falling back.
 */
export const engineCreate: (
  stateDirectory: string,
  runtimeRole: number
) => Promise<number>;

export const engineStart: (generation: number) => Promise<void>;
export const engineSetPlatformReady:
  (generation: number, ready: boolean) => Promise<void>;
export const engineAttachTun:
  (generation: number, tunFd: number, mtu: number) => Promise<void>;
export const engineDetachTun: (generation: number) => Promise<void>;
export const engineLocalApi:
  (generation: number, method: string, path: string, body: Uint8Array,
   timeoutMs: number) => Promise<NativeLocalApiResponse>;
export const engineWatchNotifications:
  (generation: number, enabled: boolean) => Promise<void>;
export const engineNetworkChanged:
  (generation: number, snapshot: Uint8Array) => Promise<void>;
export const engineStop: (generation: number) => Promise<void>;
export const engineDestroy: (generation: number) => Promise<void>;

/**
 * Registers the single generation-scoped event handler. Registration must
 * precede engine creation and is released with the ArkTS environment.
 */
export const registerEngineEventHandler:
  (handler: (event: NativeEngineEvent) => void) => void;

/**
 * Registers the handler for synchronous platform requests. The handler runs
 * on the ArkTS event loop and must acknowledge every request with
 * completePlatformRequest; it must not await another serialized engine call
 * first.
 */
export const registerPlatformRequestHandler:
  (handler: (request: NativePlatformRequest) => void) => void;

/**
 * Completes a pending platform request. Returns false if it was cancelled,
 * timed out, belongs to a stale generation, or was already completed.
 */
export const completePlatformRequest:
  (id: string, resultCode: number, value?: Uint8Array) => boolean;

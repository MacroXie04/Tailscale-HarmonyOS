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

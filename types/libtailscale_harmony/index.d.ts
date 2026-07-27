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

import nativeTunBridge from 'libtailscale_harmony.so';

export type NativeEngineMode = 'Stub' | 'GoProbe' | 'Tailscale';
export type NativeReaderMode = 'None' | 'CppReader' | 'GoProbeReader';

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

export class NativeTunBridge {
  static nativeVersion(): string {
    return nativeTunBridge.nativeVersion();
  }

  static nativeSelfTest(): boolean {
    return nativeTunBridge.nativeSelfTest();
  }

  static startTunReader(tunFd: number): void {
    nativeTunBridge.startTunReader(tunFd);
  }

  static stopTunReader(): void {
    nativeTunBridge.stopTunReader();
  }

  static getTunStats(): TunStats {
    return nativeTunBridge.getTunStats();
  }

  static getGoRuntimeInfo(): GoRuntimeInfo {
    return nativeTunBridge.getGoRuntimeInfo();
  }

  static startGoProbe(): Promise<void> {
    return nativeTunBridge.startGoProbe();
  }

  static attachTunToGoProbe(tunFd: number): void {
    nativeTunBridge.attachTunToGoProbe(tunFd);
  }

  static runGoStressCycle(iterations: number): Promise<void> {
    return nativeTunBridge.runGoStressCycle(iterations);
  }

  static getGoProbeStats(): GoProbeStats {
    return nativeTunBridge.getGoProbeStats();
  }

  static stopGoProbe(): Promise<void> {
    return nativeTunBridge.stopGoProbe();
  }

  static selectedReaderMode(): NativeReaderMode {
    const runtime: GoRuntimeInfo = NativeTunBridge.getGoRuntimeInfo();
    return runtime.mode === 'GoProbe' ? 'GoProbeReader' : 'CppReader';
  }

  static emptyStats(): TunStats {
    return {
      running: false,
      packetsRead: 0,
      bytesRead: 0,
      ipv4Packets: 0,
      ipv6Packets: 0,
      malformedPackets: 0,
      lastErrno: 0,
      lastError: ''
    };
  }

  static emptyGoStats(): GoProbeStats {
    return {
      running: false,
      calls: 0,
      goroutinesStarted: 0,
      goroutinesStopped: 0,
      allocations: 0,
      gcCycles: 0,
      packetsRead: 0,
      bytesRead: 0,
      ipv4Packets: 0,
      ipv6Packets: 0,
      malformedPackets: 0,
      lastErrorCode: 0,
      lastError: ''
    };
  }
}

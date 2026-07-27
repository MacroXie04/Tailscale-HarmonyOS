import nativeTunBridge from 'libtailscale_harmony.so';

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
}

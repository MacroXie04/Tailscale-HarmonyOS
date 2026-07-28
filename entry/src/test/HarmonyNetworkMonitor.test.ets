import { connection } from '@kit.NetworkKit';
import { describe, expect, it } from '@ohos/hypium';
import {
  HarmonyNetworkMonitor,
  NetworkChangeSink,
  NetworkSnapshot,
  PhysicalNetworkEventSource,
  PhysicalNetworkPlatform
} from '../main/ets/network/HarmonyNetworkMonitor';

class RecordingNetworkSink implements NetworkChangeSink {
  readonly snapshots: Array<NetworkSnapshot> = [];

  networkChanged(snapshot: NetworkSnapshot): void {
    this.snapshots.push(snapshot);
  }
}

class FakePhysicalNetworkEventSource
implements PhysicalNetworkEventSource {
  private available:
    ((handle: connection.NetHandle) => void) | undefined = undefined;
  private capabilities:
    ((info: connection.NetCapabilityInfo) => void) | undefined = undefined;
  private properties:
    ((info: connection.NetConnectionPropertyInfo) => void) | undefined =
      undefined;
  private lost:
    ((handle: connection.NetHandle) => void) | undefined = undefined;
  private unavailable: (() => void) | undefined = undefined;
  private registered: boolean = false;

  onAvailable(handler: (handle: connection.NetHandle) => void): void {
    this.available = handler;
  }

  onCapabilities(
    handler: (info: connection.NetCapabilityInfo) => void
  ): void {
    this.capabilities = handler;
  }

  onProperties(
    handler: (info: connection.NetConnectionPropertyInfo) => void
  ): void {
    this.properties = handler;
  }

  onLost(handler: (handle: connection.NetHandle) => void): void {
    this.lost = handler;
  }

  onUnavailable(handler: () => void): void {
    this.unavailable = handler;
  }

  async register(): Promise<void> {
    this.registered = true;
  }

  async unregister(): Promise<void> {
    this.registered = false;
  }

  emitAvailable(handle: connection.NetHandle): void {
    const handler:
      ((value: connection.NetHandle) => void) | undefined =
      this.available;
    if (this.registered && handler !== undefined) {
      handler(handle);
    }
  }

  emitUnavailable(): void {
    const handler: (() => void) | undefined = this.unavailable;
    if (this.registered && handler !== undefined) {
      handler();
    }
  }

  emitQueuedUnavailable(): void {
    const handler: (() => void) | undefined = this.unavailable;
    if (handler !== undefined) {
      handler();
    }
  }
}

class FakePhysicalNetworkPlatform
implements PhysicalNetworkPlatform {
  readonly cellular: connection.NetHandle = { netId: 10 };
  readonly wifi: connection.NetHandle = { netId: 20 };
  private defaultHandle: connection.NetHandle = this.cellular;
  private sourceValue:
    FakePhysicalNetworkEventSource | undefined = undefined;

  get source(): FakePhysicalNetworkEventSource {
    const source: FakePhysicalNetworkEventSource | undefined =
      this.sourceValue;
    if (source === undefined) {
      throw new Error('physical event source is not created');
    }
    return source;
  }

  createEventSource(): PhysicalNetworkEventSource {
    const source: FakePhysicalNetworkEventSource =
      new FakePhysicalNetworkEventSource();
    this.sourceValue = source;
    return source;
  }

  setDefault(handle: connection.NetHandle): void {
    this.defaultHandle = handle;
  }

  async getDefaultNet(): Promise<connection.NetHandle> {
    return this.defaultHandle;
  }

  async getAllNets(): Promise<Array<connection.NetHandle>> {
    // Cellular deliberately remains available after Wi-Fi becomes default.
    return [this.cellular, this.wifi];
  }

  async getNetCapabilities(
    handle: connection.NetHandle
  ): Promise<connection.NetCapabilities> {
    return {
      bearerTypes: [
        handle.netId === this.wifi.netId ?
          connection.NetBearType.BEARER_WIFI :
          connection.NetBearType.BEARER_CELLULAR
      ],
      networkCap: [
        connection.NetCap.NET_CAPABILITY_INTERNET,
        connection.NetCap.NET_CAPABILITY_NOT_VPN,
        connection.NetCap.NET_CAPABILITY_VALIDATED
      ]
    };
  }

  async getConnectionProperties(
    handle: connection.NetHandle
  ): Promise<connection.ConnectionProperties> {
    const wifi: boolean = handle.netId === this.wifi.netId;
    return {
      interfaceName: wifi ? 'wlan0' : 'rmnet0',
      linkAddresses: [{
        address: {
          address: wifi ? '192.0.2.10' : '198.51.100.10',
          family: 1
        },
        prefixLength: 24
      }],
      routes: [],
      dnses: [{
        address: wifi ? '192.0.2.53' : '198.51.100.53',
        family: 1
      }]
    };
  }
}

export default function harmonyNetworkMonitorTest(): void {
  describe('HarmonyNetworkMonitor', () => {
    it('rediscoversWifiDefaultWhileCellularRemainsAvailable',
      0, async () => {
        const sink: RecordingNetworkSink = new RecordingNetworkSink();
        const platform: FakePhysicalNetworkPlatform =
          new FakePhysicalNetworkPlatform();
        const monitor: HarmonyNetworkMonitor =
          new HarmonyNetworkMonitor(sink, platform);

        await monitor.start();
        expect(sink.snapshots.length).assertEqual(1);
        expect(sink.snapshots[0].netId).assertEqual(10);
        expect(sink.snapshots[0].interfaceName).assertEqual('rmnet0');

        platform.setDefault(platform.wifi);
        platform.source.emitAvailable(platform.wifi);
        await new Promise<void>((resolve: () => void): void => {
          setTimeout(resolve, 0);
        });

        const latest: NetworkSnapshot =
          sink.snapshots[sink.snapshots.length - 1];
        expect(latest.netId).assertEqual(20);
        expect(latest.interfaceName).assertEqual('wlan0');
        expect(latest.dnsServers[0]).assertEqual('192.0.2.53');
        await monitor.stop();
      });

    it('dropsUnavailableCallbackQueuedByPreviousEventSource',
      0, async () => {
        const sink: RecordingNetworkSink = new RecordingNetworkSink();
        const platform: FakePhysicalNetworkPlatform =
          new FakePhysicalNetworkPlatform();
        const monitor: HarmonyNetworkMonitor =
          new HarmonyNetworkMonitor(sink, platform);
        await monitor.start();
        const staleSource: FakePhysicalNetworkEventSource =
          platform.source;
        await monitor.stop();
        await monitor.start();
        const beforeStaleCallback: number = sink.snapshots.length;

        staleSource.emitQueuedUnavailable();
        await Promise.resolve();

        expect(sink.snapshots.length).assertEqual(beforeStaleCallback);
        expect(sink.snapshots[sink.snapshots.length - 1].available)
          .assertTrue();
        await monitor.stop();
      });
  });
}

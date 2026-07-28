import { describe, expect, it } from '@ohos/hypium';
import {
  EnginePhysicalNetworkSnapshot,
  EngineResultCode,
  NativeEngineBridge,
  NativeEngineRuntimeRole
} from '../main/ets/native/NativeEngineBridge';
import { util } from '@kit.ArkTS';

export default function nativeEngineBridgeTest(): void {
  describe('NativeEngineBridge', () => {
    it('keepsStableAbiResultCodes', 0, () => {
      expect(EngineResultCode.Ok).assertEqual(0);
      expect(EngineResultCode.InvalidState).assertEqual(2);
      expect(EngineResultCode.Timeout).assertEqual(9);
      expect(EngineResultCode.Cancelled).assertEqual(10);
      expect(EngineResultCode.PlatformNotReady).assertEqual(11);
      expect(EngineResultCode.SecureStoreError).assertEqual(12);
      expect(NativeEngineRuntimeRole.Authentication).assertEqual(1);
      expect(NativeEngineRuntimeRole.Vpn).assertEqual(2);
    });

    it('defensivelyCopiesBoundaryBytes', 0, () => {
      const original: Uint8Array = new Uint8Array([1, 2, 3]);
      const copied: Uint8Array = NativeEngineBridge.copyBytes(original);

      original[0] = 9;
      expect(copied[0]).assertEqual(1);
      copied[1] = 8;
      expect(original[1]).assertEqual(2);
      expect(NativeEngineBridge.copyBytes().length).assertEqual(0);
    });

    it('encodesBoundedPhysicalDnsSnapshotForAtomicNetworkChange', 0, () => {
      const snapshot: EnginePhysicalNetworkSnapshot = {
        available: true,
        defaultRouteInterface: 'wlan0',
        dnsServers: ['192.0.2.53', '2001:db8::53']
      };
      const encoded: Uint8Array =
        NativeEngineBridge.encodePhysicalNetworkSnapshot(snapshot);
      const text: string =
        util.TextDecoder.create('utf-8', {
          fatal: true,
          ignoreBOM: true
        }).decodeWithStream(encoded);
      expect(text).assertContain('"schema":1');
      expect(text).assertContain('"defaultRouteInterface":"wlan0"');
      expect(text).assertContain('"192.0.2.53"');
      snapshot.dnsServers[0] = '203.0.113.53';
      expect(text).assertFalse(
        text.indexOf('203.0.113.53') >= 0);
    });
  });
}

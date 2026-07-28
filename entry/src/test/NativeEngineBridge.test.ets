import { describe, expect, it } from '@ohos/hypium';
import {
  EngineResultCode,
  NativeEngineBridge
} from '../main/ets/native/NativeEngineBridge';

export default function nativeEngineBridgeTest(): void {
  describe('NativeEngineBridge', () => {
    it('keepsStableAbiResultCodes', 0, () => {
      expect(EngineResultCode.Ok).assertEqual(0);
      expect(EngineResultCode.InvalidState).assertEqual(2);
      expect(EngineResultCode.Timeout).assertEqual(9);
      expect(EngineResultCode.Cancelled).assertEqual(10);
      expect(EngineResultCode.PlatformNotReady).assertEqual(11);
      expect(EngineResultCode.SecureStoreError).assertEqual(12);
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
  });
}

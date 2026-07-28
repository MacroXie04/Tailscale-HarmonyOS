import { describe, expect, it } from '@ohos/hypium';
import {
  AuthOnlyVpnConnectionProvider
} from '../main/ets/integration/AuthOnlyVpnConnectionProvider';
import {
  HarmonyAuthenticationFactory
} from '../main/ets/integration/HarmonyAuthenticationFactory';
import {
  PlatformVpnBroker,
  PlatformVpnFailureCode,
  PlatformVpnPhase
} from '../main/ets/integration/PlatformVpnBroker';
import {
  EngineResultCode
} from '../main/ets/native/NativeEngineBridge';
import {
  EngineTunAdapter,
  VpnConnectionAdapter
} from '../main/ets/vpn/VpnSessionCoordinator';
import {
  VpnConfigFactory
} from '../main/ets/vpn/VpnConfigFactory';

class RecordingTunEngine implements EngineTunAdapter {
  attachCount: number = 0;
  detachCount: number = 0;

  async attachTun(
    generation: number,
    tunFd: number,
    mtu: number
  ): Promise<void> {
    this.attachCount += 1;
  }

  async detachTun(generation: number): Promise<void> {
    this.detachCount += 1;
  }
}

function text(value: string): Uint8Array {
  return new TextEncoder().encode(value);
}

function activeRouter(): Uint8Array {
  return text(JSON.stringify({
    schema: 1,
    active: true,
    localAddrs: ['100.64.1.2/32'],
    routes: ['100.64.0.0/10'],
    mtu: 1280
  }));
}

function activeDns(): Uint8Array {
  return text(JSON.stringify({
    schema: 1,
    active: true,
    nameservers: ['100.100.100.100']
  }));
}

export default function authOnlyVpnConnectionProviderTest(): void {
  describe('AuthOnlyVpnConnectionProvider', () => {
    it('exposesTheUiAuthenticationFactory', 0, () => {
      expect(HarmonyAuthenticationFactory !== undefined).assertTrue();
    });

    it('rejectsEveryUnexpectedSocketProtectionRequest',
      0, async () => {
        const connection: VpnConnectionAdapter =
          new AuthOnlyVpnConnectionProvider().createConnection();

        let validRejected: boolean = false;
        try {
          await connection.protect(42);
        } catch (error) {
          validRejected = true;
        }
        expect(validRejected).assertTrue();

        let negativeRejected: boolean = false;
        try {
          await connection.protect(-1);
        } catch (error) {
          negativeRejected = true;
        }
        expect(negativeRejected).assertTrue();

        let fractionalRejected: boolean = false;
        try {
          await connection.protect(1.5);
        } catch (error) {
          fractionalRejected = true;
        }
        expect(fractionalRejected).assertTrue();

        await connection.destroy();
      });

    it('neverCreatesATunFromTheAuthenticationAdapter',
      0, async () => {
        const connection: VpnConnectionAdapter =
          new AuthOnlyVpnConnectionProvider().createConnection();
        let rejected: boolean = false;
        try {
          await connection.create(
            VpnConfigFactory.createP0Config());
        } catch (error) {
          rejected = true;
        }
        expect(rejected).assertTrue();
      });

    it('primesThePlatformBoundaryWithoutCreatingAVpn',
      0, async () => {
        const engine: RecordingTunEngine =
          new RecordingTunEngine();
        const broker: PlatformVpnBroker =
          new PlatformVpnBroker(
            new AuthOnlyVpnConnectionProvider(),
            engine);

        expect((await broker.primeProtectionContext()).accepted)
          .assertTrue();
        expect(broker.snapshot().phase)
          .assertEqual(PlatformVpnPhase.ProtectionReady);
        expect(broker.bindGeneration(3).accepted).assertTrue();
        expect(broker.snapshot().tunFd).assertEqual(-1);
        expect(engine.attachCount).assertEqual(0);
      });

    it('failsClosedOnAnUnexpectedProtectionCallback',
      0, async () => {
        const engine: RecordingTunEngine =
          new RecordingTunEngine();
        const broker: PlatformVpnBroker =
          new PlatformVpnBroker(
            new AuthOnlyVpnConnectionProvider(),
            engine);
        await broker.primeProtectionContext();
        broker.bindGeneration(3);

        expect(await broker.protectSocket(3, 43))
          .assertEqual(EngineResultCode.SystemError);
        expect(broker.snapshot().phase)
          .assertEqual(PlatformVpnPhase.FailedClosed);
        expect(broker.snapshot().failureCode)
          .assertEqual(PlatformVpnFailureCode.ProtectionFailed);
        expect(broker.snapshot().tunFd).assertEqual(-1);
        expect(engine.attachCount).assertEqual(0);
        expect(engine.detachCount).assertEqual(0);
      });

    it('failsClosedWhenTheEngineRequestsActiveRoutes',
      0, async () => {
        const engine: RecordingTunEngine =
          new RecordingTunEngine();
        const broker: PlatformVpnBroker =
          new PlatformVpnBroker(
            new AuthOnlyVpnConnectionProvider(),
            engine);
        await broker.primeProtectionContext();
        broker.bindGeneration(4);

        expect(await broker.reconfigure(
          4,
          activeRouter(),
          activeDns()))
          .assertEqual(EngineResultCode.SystemError);
        expect(broker.snapshot().phase)
          .assertEqual(PlatformVpnPhase.FailedClosed);
        expect(broker.snapshot().failureCode)
          .assertEqual(PlatformVpnFailureCode.ProviderFailure);
        expect(broker.snapshot().tunFd).assertEqual(-1);
        expect(engine.attachCount).assertEqual(0);
        expect(engine.detachCount).assertEqual(0);
      });
  });
}

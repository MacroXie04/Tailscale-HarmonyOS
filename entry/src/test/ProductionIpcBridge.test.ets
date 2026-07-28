import { describe, expect, it } from '@ohos/hypium';
import {
  TailscaleLoginProfileView,
  TailscaleNetworkProfileView,
  TailscaleUserProfileView
} from '../main/ets/backend/LocalApiModels';
import {
  PlatformVpnFailureCode,
  PlatformVpnPhase,
  PlatformVpnSnapshot
} from '../main/ets/integration/PlatformVpnBroker';
import {
  ProductionApplicationSnapshot,
  ProductionCoordinatorResult,
  ProductionCoordinatorResultCode,
  ProductionLifecyclePhase
} from '../main/ets/integration/TailscaleApplicationCoordinator';
import {
  NetworkSnapshot
} from '../main/ets/network/HarmonyNetworkMonitor';
import {
  ApplicationStateSnapshot,
  ApplicationStateStore
} from '../main/ets/state/ApplicationState';
import {
  ProductionIpcStateAdmission,
  ProductionIpcStateSequenceGate
} from '../main/ets/app/ProductionIpcBridge';
import {
  ProductionIpcCodec,
  ProductionIpcStateKind,
  ProductionIpcStateMessage
} from '../main/ets/app/ProductionIpcCodec';

const HOST_A: string = 'host:1234567890123456';
const HOST_B: string = 'host:6543210987654321';
const REQUEST_ID: string = 'command:1234567890123456';

function stateMessage(
  kind: ProductionIpcStateKind,
  hostId: string,
  requestId: string,
  sequence: number
): ProductionIpcStateMessage {
  return new ProductionIpcStateMessage(
    kind,
    hostId,
    requestId,
    sequence,
    1000 + sequence,
    kind === ProductionIpcStateKind.CommandResult ?
      ProductionCoordinatorResult.applied('Applied') :
      undefined,
    undefined,
    [],
    false,
    false);
}

function profile(index: number): TailscaleLoginProfileView {
  const suffix: string = index.toString();
  return new TailscaleLoginProfileView(
    'profile-' + suffix,
    'Profile ' + suffix,
    new TailscaleNetworkProfileView(
      'tailnet-' + suffix + '.ts.net',
      'tailnet-' + suffix + '.ts.net',
      'Tailnet ' + suffix),
    new TailscaleUserProfileView(
      'user-' + suffix,
      'user-' + suffix + '@example.com',
      'User ' + suffix),
    'node-' + suffix,
    'https://controlplane.tailscale.com');
}

function productionSnapshot(): ProductionApplicationSnapshot {
  const application: ApplicationStateSnapshot =
    new ApplicationStateStore(100).snapshot();
  const vpn: PlatformVpnSnapshot = new PlatformVpnSnapshot(
    PlatformVpnPhase.Unprepared,
    0,
    41,
    false,
    false,
    false,
    false,
    false,
    PlatformVpnFailureCode.None,
    'VPN is unprepared');
  return new ProductionApplicationSnapshot(
    7,
    ProductionLifecyclePhase.Ready,
    0,
    true,
    true,
    false,
    false,
    0,
    1,
    0,
    NetworkSnapshot.offline(2),
    vpn,
    application,
    ProductionCoordinatorResultCode.NoChange,
    'Coordinator is ready');
}

export default function productionIpcBridgeTest(): void {
  describe('ProductionIpcBridge', () => {
    it('resolvesCorrelatedResultAfterNewerSnapshotWithoutRollback', 0, () => {
      const gate: ProductionIpcStateSequenceGate =
        new ProductionIpcStateSequenceGate();
      const ready: ProductionIpcStateAdmission = gate.accept(
        stateMessage(
          ProductionIpcStateKind.HostReady,
          HOST_A,
          '',
          1),
        false);
      expect(ready.accepted).assertTrue();
      expect(ready.hostChanged).assertTrue();
      expect(ready.notifyListener).assertTrue();

      const newerSnapshot: ProductionIpcStateAdmission = gate.accept(
        stateMessage(
          ProductionIpcStateKind.Snapshot,
          HOST_A,
          '',
          3),
        false);
      expect(newerSnapshot.accepted).assertTrue();
      expect(newerSnapshot.notifyListener).assertTrue();

      const correlatedResult: ProductionIpcStateAdmission = gate.accept(
        stateMessage(
          ProductionIpcStateKind.CommandResult,
          HOST_A,
          REQUEST_ID,
          2),
        true);
      expect(correlatedResult.accepted).assertTrue();
      expect(correlatedResult.notifyListener).assertFalse();

      const staleUncorrelated: ProductionIpcStateAdmission = gate.accept(
        stateMessage(
          ProductionIpcStateKind.Snapshot,
          HOST_A,
          '',
          2),
        false);
      expect(staleUncorrelated.accepted).assertFalse();

      const wrongHost: ProductionIpcStateAdmission = gate.accept(
        stateMessage(
          ProductionIpcStateKind.Snapshot,
          HOST_B,
          '',
          4),
        false);
      expect(wrongHost.accepted).assertFalse();

      const replacementHost: ProductionIpcStateAdmission = gate.accept(
        stateMessage(
          ProductionIpcStateKind.HostReady,
          HOST_B,
          '',
          1),
        false);
      expect(replacementHost.accepted).assertTrue();
      expect(replacementHost.hostChanged).assertTrue();
    });

    it('roundTripsSnapshotsAsConcreteRedactedModels', 0, () => {
      const decoded: ProductionApplicationSnapshot =
        ProductionIpcCodec.decodeSnapshot(
          ProductionIpcCodec.encodeSnapshot(productionSnapshot()));

      expect(decoded instanceof ProductionApplicationSnapshot).assertTrue();
      expect(decoded.latestPhysicalNetwork instanceof NetworkSnapshot)
        .assertTrue();
      expect(decoded.vpn instanceof PlatformVpnSnapshot).assertTrue();
      expect(decoded.application instanceof ApplicationStateSnapshot)
        .assertTrue();
      expect(decoded.revision).assertEqual(7);
      expect(decoded.lifecycle).assertEqual(ProductionLifecyclePhase.Ready);
      expect(decoded.vpn.tunFd).assertEqual(-1);
      expect(decoded.application.updatedAtMs).assertEqual(100);
    });

    it('surfacesBoundedProfileTruncationOnTheOuterResponse', 0, () => {
      const profiles: TailscaleLoginProfileView[] = [];
      for (let index: number = 0; index < 40; index += 1) {
        profiles.push(profile(index));
      }
      const message: ProductionIpcStateMessage =
        new ProductionIpcStateMessage(
          ProductionIpcStateKind.CommandResult,
          HOST_A,
          REQUEST_ID,
          1,
          1000,
          ProductionCoordinatorResult.applied('Profiles loaded'),
          undefined,
          profiles,
          true,
          false);
      const decoded: ProductionIpcStateMessage =
        ProductionIpcCodec.decodeStateMessage(
          ProductionIpcCodec.encodeStateMessage(message));

      expect(decoded.truncated).assertTrue();
      expect(decoded.profilesIncluded).assertTrue();
      expect(decoded.profiles.length).assertEqual(32);
      expect(decoded.profiles[0] instanceof TailscaleLoginProfileView)
        .assertTrue();
      expect(decoded.profiles[0].networkProfile
        instanceof TailscaleNetworkProfileView).assertTrue();
      expect(decoded.profiles[0].userProfile
        instanceof TailscaleUserProfileView).assertTrue();
    });
  });
}

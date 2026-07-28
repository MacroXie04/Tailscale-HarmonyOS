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
  AuthenticationState,
  AuthenticationStateSnapshot,
  ApplicationStateSnapshot,
  ApplicationStateStore,
  HealthState,
  HealthStateSnapshot,
  VpnConnectionState,
  VpnStateSnapshot
} from '../main/ets/state/ApplicationState';
import {
  ProductionClientStatePolicy
} from '../main/ets/app/ProductionClientStatePolicy';
import {
  ProductionExtensionLifecycleGate,
  ProductionExtensionEpochGate,
  ProductionHostLifecycleGate,
  ProductionHostObservationGate,
  ProductionHostStopObservation
} from '../main/ets/app/ProductionRuntimeGates';
import {
  ProductionIpcStateAdmission,
  ProductionIpcStateSequenceGate
} from '../main/ets/app/ProductionIpcBridge';
import {
  ProductionIpcCodec,
  ProductionIpcCommand,
  ProductionIpcCommandAction,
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

function productionSnapshot(
  application: ApplicationStateSnapshot =
    new ApplicationStateStore(100).snapshot()
): ProductionApplicationSnapshot {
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

    it('discoversReplacementAfterStoppingAndRejectsRetiredHostState',
      0, () => {
        const gate: ProductionIpcStateSequenceGate =
          new ProductionIpcStateSequenceGate();
        expect(gate.accept(
          stateMessage(
            ProductionIpcStateKind.HostReady,
            HOST_A,
            '',
            1),
          false).accepted).assertTrue();
        expect(gate.accept(
          stateMessage(
            ProductionIpcStateKind.HostStopping,
            HOST_A,
            '',
            2),
          false).accepted).assertTrue();

        expect(gate.accept(
          stateMessage(
            ProductionIpcStateKind.Snapshot,
            HOST_A,
            '',
            3),
          false).accepted).assertFalse();
        expect(gate.accept(
          stateMessage(
            ProductionIpcStateKind.HostReady,
            HOST_A,
            '',
            4),
          false).accepted).assertFalse();
        expect(gate.accept(
          stateMessage(
            ProductionIpcStateKind.CommandResult,
            HOST_B,
            REQUEST_ID,
            1),
          false).accepted).assertFalse();

        const discovered: ProductionIpcStateAdmission =
          gate.accept(
            stateMessage(
              ProductionIpcStateKind.CommandResult,
              HOST_B,
              REQUEST_ID,
              1),
            true);
        expect(discovered.accepted).assertTrue();
        expect(discovered.hostChanged).assertTrue();
        expect(discovered.notifyListener).assertTrue();
        expect(gate.accept(
          stateMessage(
            ProductionIpcStateKind.Snapshot,
            HOST_B,
            '',
            2),
          false).accepted).assertTrue();
        expect(gate.accept(
          stateMessage(
            ProductionIpcStateKind.HostReady,
            HOST_A,
            '',
            5),
          false).accepted).assertFalse();
      });

    it('invalidatesInFlightExtensionStartupOnDestroy', 0, () => {
      const gate: ProductionExtensionEpochGate =
        new ProductionExtensionEpochGate();
      const first: number = gate.begin();
      expect(gate.isCurrent(first)).assertTrue();

      gate.cancel();
      expect(gate.isCurrent(first)).assertFalse();

      const replacement: number = gate.begin();
      expect(gate.isCurrent(replacement)).assertTrue();
    });

    it('replaysForegroundForFirstAndReplacementHosts', 0, () => {
      const gate: ProductionHostObservationGate =
        new ProductionHostObservationGate();
      expect(gate.observe(stateMessage(
        ProductionIpcStateKind.HostReady,
        HOST_A,
        '',
        1))).assertTrue();
      expect(gate.observe(stateMessage(
        ProductionIpcStateKind.Snapshot,
        HOST_A,
        '',
        2))).assertFalse();
      expect(gate.observe(stateMessage(
        ProductionIpcStateKind.HostReady,
        HOST_B,
        '',
        1))).assertTrue();
      expect(gate.observe(stateMessage(
        ProductionIpcStateKind.HostStopping,
        HOST_B,
        '',
        2))).assertFalse();
      expect(gate.observe(stateMessage(
        ProductionIpcStateKind.HostReady,
        HOST_B,
        '',
        1))).assertTrue();
    });

    it('quarantinesRecoveryUntilTheSameHostEpochStopsCleanly',
      0, () => {
        const gate: ProductionHostLifecycleGate =
          new ProductionHostLifecycleGate();
        const epoch: number = gate.beginStart();

        expect(epoch > 0).assertTrue();
        expect(gate.quarantine(epoch)).assertTrue();
        expect(gate.recoveryQuarantined()).assertTrue();
        expect(gate.observeHostActive(HOST_A)).assertEqual(epoch);
        expect(gate.recoveryQuarantined()).assertTrue();

        const stopped: ProductionHostStopObservation =
          gate.observeHostStopping(
            HOST_A, true, false, false, true);
        expect(stopped.accepted).assertTrue();
        expect(stopped.epoch).assertEqual(epoch);
        expect(stopped.recoverNow).assertTrue();
        expect(gate.recoveryQuarantined()).assertFalse();
        expect(gate.blocksAuthenticationRecovery()).assertFalse();
      });

    it('doesNotConsumeHostARecoveryForAReplacementHostB',
      0, () => {
        const gate: ProductionHostLifecycleGate =
          new ProductionHostLifecycleGate();
        const epochA: number = gate.beginStart();
        expect(gate.observeHostActive(HOST_A)).assertEqual(epochA);
        const stoppedA: ProductionHostStopObservation =
          gate.observeHostStopping(
            HOST_A, true, true, false, true);
        expect(stoppedA.accepted).assertTrue();
        expect(stoppedA.recoverNow).assertFalse();

        const epochB: number = gate.observeHostActive(HOST_B);
        expect(epochB > epochA).assertTrue();
        const lateA: ProductionHostStopObservation =
          gate.observeHostStopping(
            HOST_A, true, true, false, true);
        expect(lateA.accepted).assertFalse();
        const stoppedB: ProductionHostStopObservation =
          gate.observeHostStopping(
            HOST_B, false, true, false, true);
        expect(stoppedB.accepted).assertTrue();
        expect(stoppedB.recoverNow).assertFalse();
        expect(gate.recoveryQuarantined()).assertTrue();
        const lateAAfterBStopped: ProductionHostStopObservation =
          gate.observeHostStopping(
            HOST_A, true, false, false, true);
        expect(lateAAfterBStopped.accepted).assertFalse();
        expect(gate.finishConnect(
          epochA, false, true, false)).assertFalse();
        expect(gate.confirmExplicitCleanup(epochA)).assertFalse();
        expect(gate.recoveryQuarantined()).assertTrue();
      });

    it('doesNotReleaseHostAQuarantineWhenHostBStopsCleanly',
      0, () => {
        const gate: ProductionHostLifecycleGate =
          new ProductionHostLifecycleGate();
        const epochA: number = gate.beginStart();
        expect(gate.observeHostActive(HOST_A)).assertEqual(epochA);
        const unresolvedA: ProductionHostStopObservation =
          gate.observeHostStopping(
            HOST_A, false, false, false, true);
        expect(unresolvedA.accepted).assertTrue();
        expect(gate.recoveryQuarantined()).assertTrue();

        const epochB: number = gate.observeHostActive(HOST_B);
        expect(epochB > epochA).assertTrue();
        const stoppedB: ProductionHostStopObservation =
          gate.observeHostStopping(
            HOST_B, true, false, false, true);
        expect(stoppedB.accepted).assertTrue();
        expect(stoppedB.recoverNow).assertFalse();
        expect(gate.recoveryQuarantined()).assertTrue();
        expect(gate.blocksAuthenticationRecovery()).assertTrue();
        expect(gate.confirmExplicitCleanup(epochB)).assertTrue();
        expect(gate.recoveryQuarantined()).assertTrue();
      });

    it('usesOnlyTheMatchingLateStartRejectionToReleaseQuarantine',
      0, () => {
        const gate: ProductionHostLifecycleGate =
          new ProductionHostLifecycleGate();
        const epochA: number = gate.beginStart();
        expect(gate.quarantine(epochA)).assertTrue();
        const rejectedA: ProductionHostStopObservation =
          gate.observeStartRejected(
            epochA, false, false, true);
        expect(rejectedA.accepted).assertTrue();
        expect(rejectedA.recoverNow).assertTrue();
        expect(gate.recoveryQuarantined()).assertFalse();

        const epochB: number = gate.beginStart();
        expect(epochB > epochA).assertTrue();
        expect(gate.quarantine(epochB)).assertTrue();
        const staleA: ProductionHostStopObservation =
          gate.observeStartRejected(
            epochA, false, false, true);
        expect(staleA.accepted).assertFalse();
        expect(gate.recoveryQuarantined()).assertTrue();
      });

    it('serializesExtensionCreateBehindPriorDestroyCleanup',
      0, async () => {
        const gate: ProductionExtensionLifecycleGate =
          new ProductionExtensionLifecycleGate();
        const events: string[] = [];
        let releaseDestroy: () => void = (): void => {
        };
        const destroyBarrier: Promise<void> =
          new Promise<void>((resolve: () => void): void => {
            releaseDestroy = resolve;
          });
        const destroy: Promise<boolean> =
          gate.run(async (): Promise<boolean> => {
            events.push('destroy:start');
            await destroyBarrier;
            events.push('destroy:end');
            return true;
          });
        const create: Promise<boolean> =
          gate.run(async (): Promise<boolean> => {
            events.push('create');
            return true;
          });

        await Promise.resolve();
        expect(events.join(',')).assertEqual('destroy:start');
        releaseDestroy();
        expect(await destroy).assertTrue();
        expect(await create).assertTrue();
        expect(events.join(','))
          .assertEqual('destroy:start,destroy:end,create');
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

    it('roundTripsSerializedTailnetReconnectCommands', 0, () => {
      const command: ProductionIpcCommand =
        new ProductionIpcCommand(
          REQUEST_ID,
          ProductionIpcCommandAction.ConnectTailnet,
          1000);
      const decoded: ProductionIpcCommand =
        ProductionIpcCodec.decodeCommand(
          ProductionIpcCodec.encodeCommand(command));

      expect(decoded.requestId).assertEqual(REQUEST_ID);
      expect(decoded.action).assertEqual(
        ProductionIpcCommandAction.ConnectTailnet);
    });

    it('preservesConnectFailureResultsAcrossTheBoundary', 0, () => {
      const message: ProductionIpcStateMessage =
        new ProductionIpcStateMessage(
          ProductionIpcStateKind.CommandResult,
          HOST_A,
          REQUEST_ID,
          1,
          1000,
          ProductionCoordinatorResult.rejected(
            ProductionCoordinatorResultCode.ConnectFailed,
            'Tailnet reconnect failed'),
          undefined,
          [],
          false,
          false);
      const decoded: ProductionIpcStateMessage =
        ProductionIpcCodec.decodeStateMessage(
          ProductionIpcCodec.encodeStateMessage(message));

      expect(decoded.result !== undefined).assertTrue();
      expect(decoded.result!.accepted).assertFalse();
      expect(decoded.result!.code).assertEqual(
        ProductionCoordinatorResultCode.ConnectFailed);
    });

    it('offersReconnectForSavedProfilesThatAreExplicitlyPaused', 0, () => {
      const authentication: AuthenticationStateSnapshot =
        new AuthenticationStateSnapshot(
          AuthenticationState.SignedIn,
          'profile-1',
          'Saved User',
          'example.ts.net',
          false,
          'The saved profile is stopped',
          undefined);
      const vpn: VpnStateSnapshot = new VpnStateSnapshot(
        VpnConnectionState.Stopped,
        1,
        false,
        false,
        false,
        false,
        'VPN is stopped',
        undefined);

      expect(ProductionClientStatePolicy.hasSavedIdentity(authentication))
        .assertTrue();
      expect(ProductionClientStatePolicy.isConnected(authentication, vpn))
        .assertFalse();

      const base: ApplicationStateSnapshot =
        new ApplicationStateStore(100).snapshot();
      const application: ApplicationStateSnapshot =
        new ApplicationStateSnapshot(
          base.revision,
          base.updatedAtMs,
          base.engineGeneration,
          base.vpnGeneration,
          base.engine,
          authentication,
          vpn,
          base.tailnet,
          base.network,
          base.exitNode,
          base.health,
          base.diagnostics,
          base.operations);
      const decoded: ProductionApplicationSnapshot =
        ProductionIpcCodec.decodeSnapshot(
          ProductionIpcCodec.encodeSnapshot(
            productionSnapshot(application)));
      expect(decoded.application.authentication.state)
        .assertEqual(AuthenticationState.SignedIn);
    });

    it('redactsHealthWarningUrlsAndKeysBeforeUiHandoff', 0, () => {
      const base: ApplicationStateSnapshot =
        new ApplicationStateStore(100).snapshot();
      const application: ApplicationStateSnapshot =
        new ApplicationStateSnapshot(
          base.revision,
          base.updatedAtMs,
          base.engineGeneration,
          base.vpnGeneration,
          base.engine,
          base.authentication,
          base.vpn,
          base.tailnet,
          base.network,
          base.exitNode,
          new HealthStateSnapshot(
            HealthState.Warning,
            [
              'See https://login.tailscale.com/a?token=secret ' +
              'with tskey-auth-secret'
            ],
            'A health warning is active',
            undefined),
          base.diagnostics,
          base.operations);
      const decoded: ProductionApplicationSnapshot =
        ProductionIpcCodec.decodeSnapshot(
          ProductionIpcCodec.encodeSnapshot(
            productionSnapshot(application)));
      const warning: string =
        decoded.application.health.warnings[0];

      expect(warning.includes('https://')).assertFalse();
      expect(warning.includes('tskey-auth-secret')).assertFalse();
      expect(warning.includes('[REDACTED_URL]')).assertTrue();
      expect(warning.includes('[REDACTED_KEY]')).assertTrue();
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

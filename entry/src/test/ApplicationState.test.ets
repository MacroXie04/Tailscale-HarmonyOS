import { beforeEach, describe, expect, it } from '@ohos/hypium';
import {
  ApplicationStatePatch,
  ApplicationStateSnapshot,
  ApplicationStateStore,
  AsyncOperationContext,
  AuthenticationState,
  AuthenticationStateSnapshot,
  DiagnosticsState,
  EngineState,
  EngineStateSnapshot,
  ExitNodeState,
  ExitNodeStateSnapshot,
  HealthState,
  NetworkState,
  StateUpdateResult,
  StateUpdateStatus,
  TailnetState,
  TailnetStateSnapshot,
  VpnConnectionState,
  VpnStateSnapshot
} from '../main/ets/state/ApplicationState';
import { ErrorOrigin } from '../main/ets/state/StructuredError';

export default function applicationStateTest(): void {
  describe('ApplicationStateStore', () => {
    let store: ApplicationStateStore = new ApplicationStateStore(0);

    beforeEach(() => {
      store = new ApplicationStateStore(0);
    });

    it('startsWithOneAuthoritativeCompleteSnapshot', 0, () => {
      const snapshot: ApplicationStateSnapshot = store.snapshot();
      expect(snapshot.engine.state).assertEqual(EngineState.Stopped);
      expect(snapshot.authentication.state).assertEqual(AuthenticationState.SignedOut);
      expect(snapshot.vpn.state).assertEqual(VpnConnectionState.Stopped);
      expect(snapshot.tailnet.state).assertEqual(TailnetState.Unavailable);
      expect(snapshot.network.state).assertEqual(NetworkState.Offline);
      expect(snapshot.exitNode.state).assertEqual(ExitNodeState.Disabled);
      expect(snapshot.health.state).assertEqual(HealthState.Healthy);
      expect(snapshot.diagnostics.state).assertEqual(DiagnosticsState.Idle);
      expect(snapshot.engineGeneration).assertEqual(0);
      expect(snapshot.vpnGeneration).assertEqual(0);
    });

    it('recordsGenerationRequestCancellationTimestampAndOrigin', 0, () => {
      const operation: AsyncOperationContext =
        store.beginEngineLifecycle('engine-start-1', 100, ErrorOrigin.ArkTS);
      expect(operation.engineGeneration).assertEqual(1);
      expect(operation.vpnGeneration).assertEqual(1);
      expect(operation.requestId).assertEqual('engine-start-1');
      expect(operation.cancelled).assertFalse();
      expect(operation.timestampMs).assertEqual(100);
      expect(operation.errorOrigin).assertEqual(ErrorOrigin.ArkTS);
      expect(store.snapshot().operations.length).assertEqual(1);

      const exposed: AsyncOperationContext[] = store.snapshot().operations;
      exposed.pop();
      expect(store.snapshot().operations.length).assertEqual(1);
    });

    it('replacesSnapshotsWithoutMutatingEarlierSnapshots', 0, () => {
      const before: ApplicationStateSnapshot = store.snapshot();
      const operation: AsyncOperationContext =
        store.beginEngineLifecycle('engine-start', 10, ErrorOrigin.ArkTS);
      const running: EngineStateSnapshot = new EngineStateSnapshot(
        EngineState.Running, operation.engineGeneration, true, 'Engine is running', undefined);
      const result: StateUpdateResult = store.completeOperation(
        operation, ApplicationStatePatch.engineOnly(running), 20);

      expect(result.accepted).assertTrue();
      expect(before.engine.state).assertEqual(EngineState.Stopped);
      expect(before.engineGeneration).assertEqual(0);
      expect(store.snapshot().engine.state).assertEqual(EngineState.Running);
      expect(store.snapshot().engineGeneration).assertEqual(1);
      expect(store.snapshot().revision > before.revision).assertTrue();
    });

    it('defensivelyCopiesSnapshotCollections', 0, () => {
      const operation: AsyncOperationContext =
        store.beginEngineLifecycle('engine-start', 10, ErrorOrigin.ArkTS);
      const tailnet: TailnetStateSnapshot = new TailnetStateSnapshot(
        TailnetState.Ready, 'example.ts.net', 'harmony-device',
        ['100.64.0.1'], true, [], 'Tailnet is ready', undefined);
      const event: AsyncOperationContext = new AsyncOperationContext(
        operation.engineGeneration, operation.vpnGeneration, 'netmap-1',
        false, 11, ErrorOrigin.GoRuntime);
      expect(store.applyEngineEvent(
        event, ApplicationStatePatch.tailnetOnly(tailnet)).accepted).assertTrue();

      const addresses: string[] = store.snapshot().tailnet.localAddresses;
      addresses.push('fd7a:115c:a1e0::1');
      expect(store.snapshot().tailnet.localAddresses.length).assertEqual(1);
    });

    it('rejectsCompletionFromAnOldEngineGeneration', 0, () => {
      const first: AsyncOperationContext =
        store.beginEngineLifecycle('engine-1', 10, ErrorOrigin.ArkTS);
      const second: AsyncOperationContext =
        store.beginEngineLifecycle('engine-2', 20, ErrorOrigin.ArkTS);
      const staleRunning: EngineStateSnapshot = new EngineStateSnapshot(
        EngineState.Running, first.engineGeneration, true, 'stale', undefined);
      const result: StateUpdateResult = store.completeOperation(
        first, ApplicationStatePatch.engineOnly(staleRunning), 30);

      expect(result.accepted).assertFalse();
      expect(result.status).assertEqual(
        StateUpdateStatus.RejectedStaleEngineGeneration);
      expect(store.snapshot().engine.generation).assertEqual(second.engineGeneration);
      expect(store.snapshot().engine.state).assertEqual(EngineState.Starting);
    });

    it('rejectsCompletionAfterCancellation', 0, () => {
      const engineOperation: AsyncOperationContext =
        store.beginEngineLifecycle('engine-start', 10, ErrorOrigin.ArkTS);
      const running: EngineStateSnapshot = new EngineStateSnapshot(
        EngineState.Running, engineOperation.engineGeneration, true,
        'Engine is running', undefined);
      expect(store.completeOperation(
        engineOperation, ApplicationStatePatch.engineOnly(running), 20).accepted).assertTrue();

      const login: AsyncOperationContext =
        store.beginOperation('login-1', 30, ErrorOrigin.ArkTS);
      expect(store.cancelOperation(
        login, 40, ErrorOrigin.User).accepted).assertTrue();
      const authentication: AuthenticationStateSnapshot =
        new AuthenticationStateSnapshot(
          AuthenticationState.Running, 'profile-1', 'Account', 'Tailnet',
          false, 'Authenticated', undefined);
      const result: StateUpdateResult = store.completeOperation(
        login, ApplicationStatePatch.authenticationOnly(authentication), 50);

      expect(result.accepted).assertFalse();
      expect(result.status).assertEqual(StateUpdateStatus.RejectedCancelled);
      expect(store.snapshot().authentication.state).assertEqual(
        AuthenticationState.SignedOut);
    });

    it('rejectsStaleEngineAndVpnEvents', 0, () => {
      const engineOperation: AsyncOperationContext =
        store.beginEngineLifecycle('engine-start', 10, ErrorOrigin.ArkTS);
      const oldEngineEvent: AsyncOperationContext = new AsyncOperationContext(
        engineOperation.engineGeneration - 1, engineOperation.vpnGeneration,
        'old-engine-event', false, 20, ErrorOrigin.GoRuntime);
      const authentication: AuthenticationStateSnapshot =
        new AuthenticationStateSnapshot(
          AuthenticationState.Connecting, '', '', '', false, 'Connecting', undefined);
      const engineResult: StateUpdateResult = store.applyEngineEvent(
        oldEngineEvent, ApplicationStatePatch.authenticationOnly(authentication));
      expect(engineResult.status).assertEqual(
        StateUpdateStatus.RejectedStaleEngineGeneration);

      const firstVpn: AsyncOperationContext =
        store.beginVpnLifecycle('vpn-1', 30, ErrorOrigin.ArkTS);
      const secondVpn: AsyncOperationContext =
        store.beginVpnLifecycle('vpn-2', 40, ErrorOrigin.ArkTS);
      const oldVpnEvent: AsyncOperationContext = new AsyncOperationContext(
        secondVpn.engineGeneration, firstVpn.vpnGeneration,
        'old-vpn-event', false, 50, ErrorOrigin.Native);
      const vpnResult: StateUpdateResult = store.applyVpnEvent(
        oldVpnEvent,
        ApplicationStatePatch.vpnOnly(new VpnStateSnapshot(
          VpnConnectionState.Running, firstVpn.vpnGeneration,
          true, true, true, false, 'stale running', undefined)));
      expect(vpnResult.status).assertEqual(
        StateUpdateStatus.RejectedStaleVpnGeneration);
    });

    it('rejectsOutOfOrderEventsWithinTheSameGeneration', 0, () => {
      const operation: AsyncOperationContext =
        store.beginEngineLifecycle('engine-start', 10, ErrorOrigin.ArkTS);
      const firstEvent: AsyncOperationContext = new AsyncOperationContext(
        operation.engineGeneration, operation.vpnGeneration,
        'health-2', false, 30, ErrorOrigin.GoRuntime);
      const olderEvent: AsyncOperationContext = new AsyncOperationContext(
        operation.engineGeneration, operation.vpnGeneration,
        'health-1', false, 20, ErrorOrigin.GoRuntime);
      const diagnostics: AuthenticationStateSnapshot =
        new AuthenticationStateSnapshot(
          AuthenticationState.WaitingForAuthorization, '', '', '',
          true, 'Waiting', undefined);
      expect(store.applyEngineEvent(
        firstEvent,
        ApplicationStatePatch.authenticationOnly(diagnostics)).accepted).assertTrue();
      const result: StateUpdateResult = store.applyEngineEvent(
        olderEvent,
        ApplicationStatePatch.authenticationOnly(diagnostics));
      expect(result.status).assertEqual(StateUpdateStatus.RejectedStaleTimestamp);
    });

    it('forcesVpnAndExitNodeIntoExplicitFailClosedStates', 0, () => {
      const engineOperation: AsyncOperationContext =
        store.beginEngineLifecycle('engine-start', 10, ErrorOrigin.ArkTS);
      const runningEngine: EngineStateSnapshot = new EngineStateSnapshot(
        EngineState.Running, engineOperation.engineGeneration, true,
        'Engine is running', undefined);
      expect(store.completeOperation(
        engineOperation,
        ApplicationStatePatch.engineOnly(runningEngine),
        20).accepted).assertTrue();

      const unsafeVpnOperation: AsyncOperationContext =
        store.beginVpnLifecycle('vpn-unsafe', 30, ErrorOrigin.ArkTS);
      const unsafeRunningVpn: VpnStateSnapshot = new VpnStateSnapshot(
        VpnConnectionState.Running, unsafeVpnOperation.vpnGeneration,
        true, true, false, false, 'Unsafe running state', undefined);
      expect(store.completeOperation(
        unsafeVpnOperation,
        ApplicationStatePatch.vpnOnly(unsafeRunningVpn),
        40).accepted).assertTrue();
      expect(store.snapshot().vpn.state).assertEqual(
        VpnConnectionState.ErrorFailClosed);
      expect(store.snapshot().vpn.failClosed).assertTrue();

      const safeVpnOperation: AsyncOperationContext =
        store.beginVpnLifecycle('vpn-safe', 50, ErrorOrigin.ArkTS);
      const safeRunningVpn: VpnStateSnapshot = new VpnStateSnapshot(
        VpnConnectionState.Running, safeVpnOperation.vpnGeneration,
        true, true, true, false, 'VPN is running', undefined);
      expect(store.completeOperation(
        safeVpnOperation,
        ApplicationStatePatch.vpnOnly(safeRunningVpn),
        60).accepted).assertTrue();
      const unsafeExitNode: ExitNodeStateSnapshot = new ExitNodeStateSnapshot(
        ExitNodeState.Active, 'node-stable-id', false, false, true, [],
        'Preference selected without route', undefined);
      const exitEvent: AsyncOperationContext = new AsyncOperationContext(
        store.snapshot().engineGeneration,
        store.snapshot().vpnGeneration,
        'exit-node-event',
        false,
        70,
        ErrorOrigin.GoRuntime);
      expect(store.applyVpnEvent(
        exitEvent,
        ApplicationStatePatch.exitNodeOnly(unsafeExitNode)).accepted).assertTrue();
      expect(store.snapshot().exitNode.state).assertEqual(
        ExitNodeState.DegradedFailClosed);
      expect(store.snapshot().exitNode.dataPlaneHealthy).assertFalse();
    });
  });
}

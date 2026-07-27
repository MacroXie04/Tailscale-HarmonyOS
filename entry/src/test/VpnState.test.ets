import { beforeEach, describe, expect, it } from '@ohos/hypium';
import { OperationResult } from '../main/ets/utils/Result';
import { VpnState, VpnStateMachine } from '../main/ets/vpn/VpnState';

export default function stateTest(): void {
  describe('VpnStateMachine', () => {
    let machine: VpnStateMachine = new VpnStateMachine();

    beforeEach(() => {
      machine = new VpnStateMachine();
    });

    it('acceptsTheP0Lifecycle', 0, () => {
      expect(machine.transition(VpnState.RequestingAuthorization, 'request').ok).assertTrue();
      expect(machine.transition(VpnState.StartingExtension, 'start').ok).assertTrue();
      expect(machine.transition(VpnState.CreatingTunnel, 'create').ok).assertTrue();
      expect(machine.transition(VpnState.Running, 'run').ok).assertTrue();
      expect(machine.transition(VpnState.Stopping, 'stop').ok).assertTrue();
      expect(machine.transition(VpnState.Idle, 'idle').ok).assertTrue();
      expect(machine.snapshot().state).assertEqual(VpnState.Idle);
    });

    it('rejectsIdleToRunning', 0, () => {
      const result: OperationResult = machine.transition(VpnState.Running, 'invalid');
      expect(result.ok).assertFalse();
      expect(result.message).assertContain('Idle -> Running');
      expect(machine.snapshot().state).assertEqual(VpnState.Idle);
    });

    it('recordsAndClearsActionableError', 0, () => {
      machine.transition(VpnState.RequestingAuthorization, 'request');
      machine.transition(VpnState.Error, 'authorization denied');
      expect(machine.snapshot().lastError).assertEqual('authorization denied');
      machine.transition(VpnState.RequestingAuthorization, 'retry');
      expect(machine.snapshot().lastError).assertEqual('');
    });

    it('normalizesRepeatedSameState', 0, () => {
      const firstRevision: number = machine.snapshot().revision;
      expect(machine.transition(VpnState.Idle, 'already stopped').ok).assertTrue();
      expect(machine.snapshot().revision > firstRevision).assertTrue();
      expect(machine.snapshot().detail).assertEqual('already stopped');
    });
  });
}

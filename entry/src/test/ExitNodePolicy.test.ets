import { describe, expect, it } from '@ohos/hypium';
import {
  ExitNodeActivation,
  ExitNodeActivationEvidence,
  ExitNodeActivationPolicy,
  ExitNodeActivationState,
  ExitNodeCandidateSet,
  ExitNodePreferencePatch,
  ExitNodeRecoveryAction,
  ExitNodeSource,
  PhysicalLanRoutePlan,
  PhysicalLanRoutePolicy
} from '../main/ets/exitnode/ExitNodePolicy';
import {
  NetworkSnapshot,
  PhysicalBearer
} from '../main/ets/network/HarmonyNetworkMonitor';

function source(
  stableNodeId: string,
  displayName: string,
  online: boolean = true,
  keyValid: boolean = true,
  exitNodeCapable: boolean = true
): ExitNodeSource {
  return {
    stableNodeId: stableNodeId,
    displayName: displayName,
    dnsName: displayName.toLowerCase() + '.example.ts.net',
    online: online,
    keyValid: keyValid,
    exitNodeCapable: exitNodeCapable,
    suggested: false,
    addresses: ['100.100.10.20'],
    location: 'Test region'
  };
}

export default function exitNodePolicyTest(): void {
  describe('ExitNodePolicy', () => {
    it('filtersByCapabilityButUsesStableIdsRatherThanNames', 0, () => {
      const candidates: ExitNodeCandidateSet =
        ExitNodeCandidateSet.fromSources([
          source('node-stable-a', 'Duplicate'),
          source('node-stable-b', 'Duplicate'),
          source('node-not-exit', 'Ordinary peer', true, true, false)
        ]);
      expect(candidates.candidates.length).assertEqual(2);
      expect(candidates.find('node-stable-a')?.displayName)
        .assertEqual('Duplicate');
      expect(candidates.find('Duplicate') === undefined).assertTrue();

      const patch: ExitNodePreferencePatch =
        candidates.selectionPatch('node-stable-b', true);
      expect(patch.ExitNodeID).assertEqual('node-stable-b');
      expect(patch.ExitNodeIDSet).assertTrue();
      expect(patch.ExitNodeAllowLANAccess).assertTrue();
      expect(patch.ExitNodeAllowLANAccessSet).assertTrue();
      const cleared: ExitNodePreferencePatch =
        ExitNodeCandidateSet.deselectionPatch();
      expect(cleared.ExitNodeID).assertEqual('');
      expect(cleared.ExitNodeIDSet).assertTrue();
      expect(cleared.ExitNodeAllowLANAccess).assertFalse();
      expect(cleared.ExitNodeAllowLANAccessSet).assertTrue();
    });

    it('masksEveryExitNodeAndLanPreferenceMutation', 0, () => {
      const candidates: ExitNodeCandidateSet =
        ExitNodeCandidateSet.fromSources([
          source('node-stable-a', 'Exit')
        ]);
      const enableWithoutLan: ExitNodePreferencePatch =
        candidates.selectionPatch('node-stable-a', false);
      expect(enableWithoutLan.ExitNodeID).assertEqual('node-stable-a');
      expect(enableWithoutLan.ExitNodeIDSet).assertTrue();
      expect(enableWithoutLan.ExitNodeAllowLANAccess).assertFalse();
      expect(enableWithoutLan.ExitNodeAllowLANAccessSet).assertTrue();

      const enableWithLan: ExitNodePreferencePatch =
        candidates.selectionPatch('node-stable-a', true);
      expect(enableWithLan.ExitNodeID).assertEqual('node-stable-a');
      expect(enableWithLan.ExitNodeIDSet).assertTrue();
      expect(enableWithLan.ExitNodeAllowLANAccess).assertTrue();
      expect(enableWithLan.ExitNodeAllowLANAccessSet).assertTrue();

      const disable: ExitNodePreferencePatch =
        ExitNodeCandidateSet.deselectionPatch();
      expect(disable.ExitNodeID).assertEqual('');
      expect(disable.ExitNodeIDSet).assertTrue();
      expect(disable.ExitNodeAllowLANAccess).assertFalse();
      expect(disable.ExitNodeAllowLANAccessSet).assertTrue();
    });

    it('rejectsDuplicateIdsAndUnavailableSelections', 0, () => {
      let duplicateRejected: boolean = false;
      try {
        ExitNodeCandidateSet.fromSources([
          source('node-stable-a', 'First'),
          source('node-stable-a', 'Second')
        ]);
      } catch (error) {
        duplicateRejected = true;
      }
      expect(duplicateRejected).assertTrue();

      const candidates: ExitNodeCandidateSet =
        ExitNodeCandidateSet.fromSources([
          source('node-offline', 'Offline', false),
          source('node-expired', 'Expired', true, false)
        ]);
      let offlineRejected: boolean = false;
      let expiredRejected: boolean = false;
      try {
        candidates.selectionPatch('node-offline', false);
      } catch (error) {
        offlineRejected = true;
      }
      try {
        candidates.selectionPatch('node-expired', false);
      } catch (error) {
        expiredRejected = true;
      }
      expect(offlineRejected).assertTrue();
      expect(expiredRejected).assertTrue();
    });

    it('requiresPreferenceRouteProtectionAndHealthyDataPlaneForActive', 0, () => {
      const candidates: ExitNodeCandidateSet =
        ExitNodeCandidateSet.fromSources([
          source('node-stable-a', 'Exit')
        ]);
      const preferenceOnly: ExitNodeActivation =
        ExitNodeActivationPolicy.evaluate(
          candidates,
          new ExitNodeActivationEvidence(
            'node-stable-a',
            'node-stable-a',
            true,
            false,
            true,
            true,
            true,
            true,
            false));
      expect(preferenceOnly.state)
        .assertEqual(ExitNodeActivationState.DegradedFailClosed);
      expect(preferenceOnly.recoveryAction)
        .assertEqual(ExitNodeRecoveryAction.DisableExitNode);

      const active: ExitNodeActivation =
        ExitNodeActivationPolicy.evaluate(
          candidates,
          new ExitNodeActivationEvidence(
            'node-stable-a',
            'node-stable-a',
            true,
            true,
            true,
            true,
            true,
            true,
            false));
      expect(active.state).assertEqual(ExitNodeActivationState.Active);
      expect(active.publicEgressVerified).assertFalse();
      expect(active.detail).assertContain('not yet verified');
    });

    it('keepsExitNodeDisablementPendingUntilRoutesAreRemoved', 0, () => {
      const pending: ExitNodeActivation =
        ExitNodeActivationPolicy.evaluate(
          ExitNodeCandidateSet.fromSources([]),
          new ExitNodeActivationEvidence(
            '',
            'node-stable-a',
            true,
            true,
            true,
            true,
            false,
            false,
            false));
      expect(pending.state)
        .assertEqual(ExitNodeActivationState.Selecting);
      expect(pending.recoveryAction)
        .assertEqual(ExitNodeRecoveryAction.None);

      const timedOut: ExitNodeActivation =
        ExitNodeActivationPolicy.evaluate(
          ExitNodeCandidateSet.fromSources([]),
          new ExitNodeActivationEvidence(
            '',
            'node-stable-a',
            true,
            true,
            true,
            true,
            false,
            true,
            false));
      expect(timedOut.state)
        .assertEqual(ExitNodeActivationState.ErrorFailClosed);
    });

    it('failsClosedWhenSelectedNodeDisappearsOrBecomesUnavailable', 0, () => {
      const missing: ExitNodeCandidateSet =
        ExitNodeCandidateSet.fromSources([]);
      const disappeared: ExitNodeActivation =
        ExitNodeActivationPolicy.evaluate(
          missing,
          new ExitNodeActivationEvidence(
            'removed-node',
            'removed-node',
            true,
            true,
            true,
            false,
            false,
            true,
            false));
      expect(disappeared.state)
        .assertEqual(ExitNodeActivationState.DegradedFailClosed);

      const offline: ExitNodeCandidateSet =
        ExitNodeCandidateSet.fromSources([
          source('node-stable-a', 'Exit', false)
        ]);
      const unavailable: ExitNodeActivation =
        ExitNodeActivationPolicy.evaluate(
          offline,
          new ExitNodeActivationEvidence(
            'node-stable-a',
            'node-stable-a',
            true,
            true,
            true,
            false,
            false,
            true,
            false));
      expect(unavailable.state)
        .assertEqual(ExitNodeActivationState.DegradedFailClosed);
    });

    it('derivesLanBypassOnlyFromValidatedDirectPhysicalRoutes', 0, () => {
      const wifi: NetworkSnapshot = new NetworkSnapshot(
        1,
        true,
        101,
        PhysicalBearer.WiFi,
        'wlan0',
        ['192.168.40.20/24', 'fd00::20/64'],
        [
          '192.168.40.99/24',
          '10.0.0.0/8',
          '100.64.0.0/10',
          'fd00::/64'
        ],
        ['192.168.40.1'],
        false,
        false,
        true,
        true,
        true);
      const plan: PhysicalLanRoutePlan =
        PhysicalLanRoutePolicy.fromNetwork(wifi);
      expect(plan.excludedRoutes.length).assertEqual(1);
      expect(plan.excludedRoutes[0]).assertEqual('192.168.40.0/24');
      expect(plan.ipv6Suppressed).assertTrue();

      const cellular: NetworkSnapshot = new NetworkSnapshot(
        2,
        true,
        102,
        PhysicalBearer.Cellular,
        'rmnet0',
        ['10.10.10.2/24'],
        ['10.10.10.0/24'],
        ['10.10.10.1'],
        true,
        false,
        true,
        true,
        false);
      expect(PhysicalLanRoutePolicy.fromNetwork(cellular)
        .excludedRoutes.length).assertEqual(0);
    });
  });
}

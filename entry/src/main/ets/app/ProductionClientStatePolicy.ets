import {
  AuthenticationState,
  AuthenticationStateSnapshot,
  VpnConnectionState,
  VpnStateSnapshot
} from '../state/ApplicationState';

/**
 * Pure production-UI policy kept independent from ArkUI lifecycle code.
 *
 * LocalBackend reports a saved profile with WantRunning=false as Connecting,
 * not SignedOut. Identity metadata therefore distinguishes an explicitly
 * paused profile from a first-login connection attempt.
 */
export class ProductionClientStatePolicy {
  static hasSavedIdentity(
    authentication: AuthenticationStateSnapshot
  ): boolean {
    if (authentication.state === AuthenticationState.Running) {
      return true;
    }
    const identityAvailable: boolean =
      authentication.selectedProfileId.length > 0 ||
      authentication.accountDisplayName.length > 0 ||
      authentication.tailnetName.length > 0;
    return authentication.state === AuthenticationState.Connecting &&
      identityAvailable;
  }

  static isConnected(
    authentication: AuthenticationStateSnapshot,
    vpn: VpnStateSnapshot
  ): boolean {
    return ProductionClientStatePolicy.hasSavedIdentity(authentication) &&
      vpn.state === VpnConnectionState.Running;
  }
}

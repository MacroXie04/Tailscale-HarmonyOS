import {
  AuthenticationState,
  AuthenticationStateSnapshot,
  VpnConnectionState,
  VpnStateSnapshot
} from '../state/ApplicationState';

/**
 * Pure production-UI policy kept independent from ArkUI lifecycle code.
 *
 * LoginController reports a saved profile with WantRunning=false as SignedIn,
 * keeping account authentication separate from VPN connectivity.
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
    return (authentication.state === AuthenticationState.SignedIn ||
      authentication.state === AuthenticationState.Connecting) &&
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

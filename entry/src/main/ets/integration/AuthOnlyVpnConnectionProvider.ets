import { vpnExtension } from '@kit.NetworkKit';
import {
  VpnConnectionAdapter,
  VpnConnectionProvider
} from '../vpn/VpnSessionCoordinator';

/**
 * Direct-network platform boundary for the UI-process authentication engine.
 *
 * The authentication engine is only valid while this application owns no
 * HarmonyOS VPN. The native authentication role must therefore perform its
 * control-plane I/O without emitting VPN platform callbacks. Both protect()
 * and create() reject: either callback means the role boundary regressed, and
 * acknowledging it could hide a second VPN owner or an unsafe handoff.
 */
export class AuthOnlyVpnConnectionAdapter
implements VpnConnectionAdapter {
  async create(config: vpnExtension.VpnConfig): Promise<number> {
    if (config === undefined) {
      throw new Error(
        'Authentication-only mode rejected an invalid VPN configuration');
    }
    throw new Error(
      'Authentication-only mode cannot create a VPN tunnel');
  }

  async protect(socketFd: number): Promise<void> {
    if (!Number.isSafeInteger(socketFd) || socketFd < 0) {
      throw new Error(
        'Authentication-only mode rejected an invalid socket descriptor');
    }
    throw new Error(
      'Authentication-only mode rejected an unexpected socket-protection request');
  }

  async destroy(): Promise<void> {
    // No OS VPN resource is allocated by this adapter.
  }
}

export class AuthOnlyVpnConnectionProvider
implements VpnConnectionProvider {
  createConnection(): VpnConnectionAdapter {
    return new AuthOnlyVpnConnectionAdapter();
  }
}

import { Want } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { vpnExtension } from '@kit.NetworkKit';
import { ErrorNormalizer } from '../utils/AppError';
import { Logger } from '../utils/Logger';
import { VpnRuntime, VpnState, VpnStateSnapshot } from './VpnState';

export const APP_BUNDLE_NAME: string = 'com.macroxie04.tailscaleharmonyos';
export const VPN_EXTENSION_NAME: string = 'TailVpnExtensionAbility';

export interface VpnExtensionClient {
  start(want: Want): Promise<void>;
  stop(want: Want): Promise<void>;
}

export class SystemVpnExtensionClient implements VpnExtensionClient {
  start(want: Want): Promise<void> {
    try {
      return vpnExtension.startVpnExtensionAbility(want);
    } catch (error) {
      const startError: Error = error as Error;
      return Promise.reject(new Error(startError.message));
    }
  }

  stop(want: Want): Promise<void> {
    try {
      return vpnExtension.stopVpnExtensionAbility(want);
    } catch (error) {
      const stopError: Error = error as Error;
      return Promise.reject(new Error(stopError.message));
    }
  }
}

export class VpnController {
  private readonly client: VpnExtensionClient;
  private operationInFlight: boolean = false;

  constructor(client?: VpnExtensionClient) {
    this.client = client === undefined ? new SystemVpnExtensionClient() : client;
  }

  snapshot(): VpnStateSnapshot {
    return VpnRuntime.snapshot();
  }

  canStart(): boolean {
    const state: VpnState = VpnRuntime.snapshot().state;
    return !this.operationInFlight && (state === VpnState.Idle || state === VpnState.Error);
  }

  canStop(): boolean {
    const state: VpnState = VpnRuntime.snapshot().state;
    return !this.operationInFlight && state !== VpnState.Idle && state !== VpnState.Stopping;
  }

  async start(): Promise<boolean> {
    if (!this.canStart()) {
      Logger.warn('Ignored test-tunnel start in state ' + VpnRuntime.snapshot().state);
      return false;
    }

    this.operationInFlight = true;
    VpnRuntime.transition(VpnState.RequestingAuthorization,
      'Waiting for HarmonyOS third-party VPN authorization');

    try {
      await this.client.start(this.extensionWant());
      if (VpnRuntime.snapshot().state === VpnState.RequestingAuthorization) {
        VpnRuntime.transition(VpnState.StartingExtension, 'Starting VPN extension');
      }
      return true;
    } catch (error) {
      const normalized = ErrorNormalizer.fromBusinessError(error as BusinessError,
        'Start VPN extension');
      VpnRuntime.transition(VpnState.Error, normalized.message);
      return false;
    } finally {
      this.operationInFlight = false;
    }
  }

  async stop(): Promise<boolean> {
    const state: VpnState = VpnRuntime.snapshot().state;
    if (state === VpnState.Idle) {
      return true;
    }
    if (!this.canStop()) {
      Logger.warn('Ignored test-tunnel stop in state ' + state);
      return false;
    }

    this.operationInFlight = true;
    if (state === VpnState.Error) {
      VpnRuntime.transition(VpnState.Stopping, 'Cleaning up after VPN error');
    } else {
      VpnRuntime.transition(VpnState.Stopping, 'Stopping native reader before VPN teardown');
    }

    let cleanupFailure: Error | undefined = undefined;
    let stopFailure: Error | undefined = undefined;
    try {
      await VpnRuntime.stopTunnelBeforeExtension();
    } catch (error) {
      cleanupFailure = error as Error;
    }

    try {
      await this.client.stop(this.extensionWant());
    } catch (error) {
      stopFailure = error as Error;
    }

    VpnRuntime.setTunFd(-1);
    this.operationInFlight = false;

    if (cleanupFailure !== undefined) {
      const normalized = ErrorNormalizer.fromError(cleanupFailure, 'Destroy VPN connection');
      VpnRuntime.transition(VpnState.Error, normalized.message);
      return false;
    }
    if (stopFailure !== undefined) {
      const normalized = ErrorNormalizer.fromBusinessError(stopFailure as BusinessError,
        'Stop VPN extension');
      VpnRuntime.transition(VpnState.Error, normalized.message);
      return false;
    }

    VpnRuntime.transition(VpnState.Idle, 'Test tunnel is stopped');
    return true;
  }

  private extensionWant(): Want {
    const want: Want = {
      bundleName: APP_BUNDLE_NAME,
      moduleName: 'entry',
      abilityName: VPN_EXTENSION_NAME,
      parameters: {
        'p2Diagnostic': true
      }
    };
    return want;
  }
}

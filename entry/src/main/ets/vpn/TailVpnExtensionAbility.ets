import { Want } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { vpnExtension, VpnExtensionAbility } from '@kit.NetworkKit';
import { NativeTunBridge } from '../native/NativeTunBridge';
import { ErrorNormalizer } from '../utils/AppError';
import { Logger } from '../utils/Logger';
import { VpnConfigFactory } from './VpnConfigFactory';
import { VpnRuntime, VpnState, VpnStopDelegate } from './VpnState';

export default class TailVpnExtensionAbility extends VpnExtensionAbility implements VpnStopDelegate {
  private connection: vpnExtension.VpnConnection | undefined = undefined;
  private tunFd: number = -1;
  private cleanupPromise: Promise<void> | undefined = undefined;

  onCreate(want: Want): void {
    Logger.info('VpnExtensionAbility onCreate');
    VpnRuntime.registerStopDelegate(this);
    const current: VpnState = VpnRuntime.snapshot().state;
    if (current === VpnState.Idle || current === VpnState.RequestingAuthorization) {
      VpnRuntime.transition(VpnState.StartingExtension, 'VPN extension created by the system');
    }
    this.createTunnel().catch((error: Error) => {
      this.handleCreateFailure(error);
    });
  }

  onDestroy(): void {
    Logger.info('VpnExtensionAbility onDestroy');
    NativeTunBridge.stopTunReader();
    VpnRuntime.setTunFd(-1);
    this.stopTunnel().then(() => {
      VpnRuntime.unregisterStopDelegate(this);
      if (VpnRuntime.snapshot().state === VpnState.Stopping) {
        VpnRuntime.transition(VpnState.Idle, 'Test tunnel is stopped');
      }
    }).catch((error: Error) => {
      const normalized = ErrorNormalizer.fromError(error, 'Destroy VPN connection');
      VpnRuntime.transition(VpnState.Error, normalized.message);
    });
  }

  async stopTunnel(): Promise<void> {
    if (this.cleanupPromise !== undefined) {
      await this.cleanupPromise;
      return;
    }

    this.cleanupPromise = this.cleanup();
    try {
      await this.cleanupPromise;
    } catch (error) {
      this.cleanupPromise = undefined;
      const cleanupError: Error = error as Error;
      throw new Error(cleanupError.message);
    }
  }

  private async createTunnel(): Promise<void> {
    if (!NativeTunBridge.nativeSelfTest()) {
      throw new Error('Native TUN bridge self-test failed');
    }

    const state: VpnState = VpnRuntime.snapshot().state;
    if (state === VpnState.StartingExtension || state === VpnState.RequestingAuthorization) {
      VpnRuntime.transition(VpnState.CreatingTunnel, 'Creating isolated 198.18.0.0/15 test tunnel');
    } else if (state !== VpnState.CreatingTunnel) {
      throw new Error('VPN extension started in invalid state ' + state);
    }

    this.connection = vpnExtension.createVpnConnection(this.context);
    try {
      this.tunFd = await this.connection.create(VpnConfigFactory.createP0Config());
    } catch (error) {
      const createError: Error = error as Error;
      throw new Error(createError.message);
    }
    VpnRuntime.setTunFd(this.tunFd);

    try {
      NativeTunBridge.startTunReader(this.tunFd);
    } catch (error) {
      await this.cleanup();
      const nativeError: Error = error as Error;
      throw new Error(nativeError.message);
    }

    VpnRuntime.transition(VpnState.Running, 'Native TUN reader active; packets are counted and dropped');
  }

  private async cleanup(): Promise<void> {
    NativeTunBridge.stopTunReader();
    VpnRuntime.setTunFd(-1);

    const activeConnection: vpnExtension.VpnConnection | undefined = this.connection;
    const hadTunnel: boolean = this.tunFd >= 0;
    this.tunFd = -1;
    this.connection = undefined;

    if (activeConnection !== undefined && hadTunnel) {
      try {
        await activeConnection.destroy();
      } catch (error) {
        const destroyError: Error = error as Error;
        throw new Error(destroyError.message);
      }
    }
  }

  private handleCreateFailure(error: Error): void {
    const normalized = ErrorNormalizer.fromError(error, 'Create isolated test tunnel');
    Logger.error(normalized.message);
    NativeTunBridge.stopTunReader();
    VpnRuntime.setTunFd(-1);
    VpnRuntime.transition(VpnState.Error, normalized.message);

    this.cleanup().catch((cleanupError: BusinessError) => {
      const cleanup = ErrorNormalizer.fromBusinessError(cleanupError, 'Clean up failed tunnel');
      Logger.error(cleanup.message);
    });
  }
}

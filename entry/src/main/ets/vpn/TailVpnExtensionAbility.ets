import { Want } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { vpnExtension, VpnExtensionAbility } from '@kit.NetworkKit';
import { ProductionRuntime } from '../app/ProductionRuntime';
import {
  ProductionCoordinatorResult
} from '../integration/TailscaleApplicationCoordinator';
import {
  GoProbeStats,
  GoRuntimeInfo,
  NativeReaderMode,
  NativeTunBridge,
  TunStats
} from '../native/NativeTunBridge';
import { ErrorNormalizer } from '../utils/AppError';
import { Logger } from '../utils/Logger';
import { VpnConfigFactory } from './VpnConfigFactory';
import { VpnRuntime, VpnState, VpnStopDelegate } from './VpnState';

const P2_RUNTIME_STRESS_ITERATIONS: number = 10000;

export default class TailVpnExtensionAbility extends VpnExtensionAbility implements VpnStopDelegate {
  private connection: vpnExtension.VpnConnection | undefined = undefined;
  private tunFd: number = -1;
  private cleanupPromise: Promise<void> | undefined = undefined;
  private startupPromise: Promise<void> | undefined = undefined;
  private startupGeneration: number = 0;
  private stopRequested: boolean = false;
  private readerMode: NativeReaderMode = 'CppReader';
  private healthTimerId: number = -1;
  private productionMode: boolean = false;
  private modeRejected: boolean = false;
  private productionStartup:
    Promise<ProductionCoordinatorResult> | undefined = undefined;
  private productionCleanup:
    Promise<ProductionCoordinatorResult> | undefined = undefined;

  onCreate(want: Want): void {
    Logger.info('VpnExtensionAbility onCreate');
    this.modeRejected = false;
    this.productionMode = false;
    try {
      const runtime: GoRuntimeInfo =
        NativeTunBridge.getGoRuntimeInfo();
      const productionRequested: boolean =
        want.parameters !== undefined &&
        want.parameters['productionClient'] === true;
      const diagnosticRequested: boolean =
        want.parameters !== undefined &&
        want.parameters['p2Diagnostic'] === true;
      if (runtime.mode === 'Tailscale') {
        if (!productionRequested || diagnosticRequested) {
          this.modeRejected = true;
          Logger.error(
            'Rejected production VPN startup without the production Want gate');
          return;
        }
        this.productionMode = true;
        this.productionCleanup = undefined;
        this.productionStartup =
          ProductionRuntime.extensionCreated(this.context);
        this.productionStartup.then(
          (result: ProductionCoordinatorResult): void => {
            if (result.accepted) {
              return;
            }
            Logger.error(
              'Production VPN initialization was rejected: ' +
              result.code);
            this.stopProductionRuntime().catch(
              (error: Error): void => {
                Logger.error(
                  'Rejected production initialization cleanup failed: ' +
                  ErrorNormalizer.fromError(
                    error,
                    'Clean up Tailscale engine').message);
              });
          },
          (error: Error): void => {
            Logger.error(
              'Production VPN initialization failed: ' +
              ErrorNormalizer.fromError(
                error,
                'Initialize Tailscale engine').message);
            this.stopProductionRuntime().catch(
              (cleanupError: Error): void => {
                Logger.error(
                  'Failed production initialization cleanup failed: ' +
                  ErrorNormalizer.fromError(
                    cleanupError,
                    'Clean up Tailscale engine').message);
              });
          });
        return;
      }
      if (!diagnosticRequested || productionRequested) {
        this.modeRejected = true;
        Logger.error(
          'Rejected diagnostic VPN startup without the diagnostic Want gate');
        return;
      }
    } catch (error) {
      this.modeRejected = true;
      const runtimeError: Error = error as Error;
      Logger.error(
        'Unable to detect native engine mode: ' +
        ErrorNormalizer.fromError(
          runtimeError,
          'Detect native engine mode').message);
      return;
    }
    this.stopRequested = false;
    this.cleanupPromise = undefined;
    VpnRuntime.registerStopDelegate(this);
    const current: VpnState = VpnRuntime.snapshot().state;
    if (current === VpnState.Idle || current === VpnState.RequestingAuthorization) {
      VpnRuntime.transition(VpnState.StartingExtension, 'VPN extension created by the system');
    }
    const generation: number = this.startupGeneration + 1;
    this.startupGeneration = generation;
    this.startupPromise = this.createTunnel(generation);
    this.startupPromise.catch((error: Error) => {
      if (!this.isStartupCancelled(generation)) {
        this.handleCreateFailure(error);
      }
    });
  }

  onDestroy(): void {
    Logger.info('VpnExtensionAbility onDestroy');
    if (this.modeRejected) {
      return;
    }
    if (this.productionMode) {
      this.stopProductionRuntime().catch(
        (error: Error): void => {
          Logger.error(
            'Production VPN cleanup failed: ' +
            ErrorNormalizer.fromError(
              error,
              'Stop Tailscale engine').message);
        });
      return;
    }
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
    if (this.productionMode) {
      const result: ProductionCoordinatorResult =
        await this.stopProductionRuntime();
      if (!result.accepted) {
        throw new Error(result.detail);
      }
      return;
    }
    this.stopRequested = true;
    this.startupGeneration += 1;
    if (this.cleanupPromise !== undefined) {
      await this.cleanupPromise;
      return;
    }

    this.cleanupPromise = this.cleanupAfterStartup();
    try {
      await this.cleanupPromise;
    } catch (error) {
      this.cleanupPromise = undefined;
      const cleanupError: Error = error as Error;
      throw new Error(cleanupError.message);
    }
  }

  private stopProductionRuntime():
    Promise<ProductionCoordinatorResult> {
    const existing: Promise<ProductionCoordinatorResult> | undefined =
      this.productionCleanup;
    if (existing !== undefined) {
      return existing;
    }
    const operation: Promise<ProductionCoordinatorResult> =
      ProductionRuntime.extensionDestroyed();
    this.productionCleanup = operation;
    operation.then(
      (result: ProductionCoordinatorResult): void => {
        if (!result.accepted &&
          this.productionCleanup === operation) {
          this.productionCleanup = undefined;
        }
      },
      (): void => {
        if (this.productionCleanup === operation) {
          this.productionCleanup = undefined;
        }
      });
    return operation;
  }

  private async createTunnel(generation: number): Promise<void> {
    if (!NativeTunBridge.nativeSelfTest()) {
      throw new Error('Native TUN bridge self-test failed');
    }

    const runtime: GoRuntimeInfo = NativeTunBridge.getGoRuntimeInfo();
    this.readerMode = runtime.mode === 'GoProbe' ? 'GoProbeReader' : 'CppReader';
    if (this.readerMode === 'GoProbeReader' &&
      (!runtime.available || !runtime.sharedLibraryLoaded)) {
      throw new Error('GoProbe build is unavailable or failed its ABI preflight');
    }

    const state: VpnState = VpnRuntime.snapshot().state;
    if (state === VpnState.StartingExtension || state === VpnState.RequestingAuthorization) {
      VpnRuntime.transition(VpnState.CreatingTunnel, 'Creating isolated 198.18.0.0/15 test tunnel');
    } else if (state !== VpnState.CreatingTunnel) {
      throw new Error('VPN extension started in invalid state ' + state);
    }

    const activeConnection: vpnExtension.VpnConnection =
      vpnExtension.createVpnConnection(this.context);
    this.connection = activeConnection;
    try {
      this.tunFd = await activeConnection.create(VpnConfigFactory.createP0Config());
    } catch (error) {
      const createError: Error = error as Error;
      throw new Error(createError.message);
    }
    if (this.isStartupCancelled(generation)) {
      await this.rollbackCreatedTunnel(activeConnection);
      throw new Error('VPN startup was cancelled');
    }
    VpnRuntime.setTunFd(this.tunFd);

    try {
      if (this.readerMode === 'GoProbeReader') {
        await NativeTunBridge.startGoProbe();
        if (this.isStartupCancelled(generation)) {
          await NativeTunBridge.stopGoProbe();
          await this.rollbackCreatedTunnel(activeConnection);
          throw new Error('VPN startup was cancelled');
        }
        NativeTunBridge.attachTunToGoProbe(this.tunFd);
        await NativeTunBridge.runGoStressCycle(P2_RUNTIME_STRESS_ITERATIONS);
        const stress: GoProbeStats = NativeTunBridge.getGoProbeStats();
        if (!stress.running ||
          stress.calls < 10002 ||
          stress.goroutinesStarted < 1002 ||
          stress.goroutinesStopped < 1000 ||
          stress.goroutinesStarted - stress.goroutinesStopped > 2 ||
          stress.gcCycles < 100 ||
          stress.lastErrorCode !== 0) {
          throw new Error('GoProbe did not satisfy the bounded P2 runtime stress gate');
        }
      } else {
        NativeTunBridge.startTunReader(this.tunFd);
      }
      if (this.isStartupCancelled(generation)) {
        await this.stopSelectedReader();
        await this.rollbackCreatedTunnel(activeConnection);
        throw new Error('VPN startup was cancelled');
      }
    } catch (error) {
      await this.stopSelectedReader();
      await this.rollbackCreatedTunnel(activeConnection);
      const nativeError: Error = error as Error;
      throw new Error(nativeError.message);
    }

    const detail: string = this.readerMode === 'GoProbeReader' ?
      'Go runtime probe reader active; packets are counted and dropped' :
      'Native C++ TUN reader active; packets are counted and dropped';
    VpnRuntime.transition(VpnState.Running, detail);
    this.startHealthMonitor();
  }

  private async cleanupAfterStartup(): Promise<void> {
    const pendingStartup: Promise<void> | undefined = this.startupPromise;
    if (pendingStartup !== undefined) {
      try {
        await pendingStartup;
      } catch (error) {
        // Startup owns its rollback. Continue with idempotent cleanup.
      }
    }
    await this.cleanup();
  }

  private async cleanup(): Promise<void> {
    this.stopHealthMonitor();
    // A Go stop waits for cancellation, all goroutines, and fd release on a
    // native worker. VpnConnection.destroy must never run before it resolves.
    await this.stopSelectedReader();

    const activeConnection: vpnExtension.VpnConnection | undefined = this.connection;
    const hadTunnel: boolean = this.tunFd >= 0;
    if (activeConnection !== undefined && hadTunnel) {
      try {
        await activeConnection.destroy();
      } catch (error) {
        const destroyError: Error = error as Error;
        throw new Error(destroyError.message);
      }
    }
    if (this.connection === activeConnection) {
      this.tunFd = -1;
      this.connection = undefined;
      VpnRuntime.setTunFd(-1);
    }
  }

  private async stopSelectedReader(): Promise<void> {
    if (this.readerMode === 'GoProbeReader') {
      await NativeTunBridge.stopGoProbe();
    } else {
      NativeTunBridge.stopTunReader();
    }
  }

  private async rollbackCreatedTunnel(
    activeConnection: vpnExtension.VpnConnection
  ): Promise<void> {
    const ownsConnection: boolean = this.connection === activeConnection;
    const hadTunnel: boolean = ownsConnection && this.tunFd >= 0;
    if (hadTunnel) {
      try {
        await activeConnection.destroy();
      } catch (error) {
        const destroyError: Error = error as Error;
        throw new Error(destroyError.message);
      }
    }
    if (ownsConnection && this.connection === activeConnection) {
      this.stopHealthMonitor();
      this.connection = undefined;
      this.tunFd = -1;
      VpnRuntime.setTunFd(-1);
    }
  }

  private isStartupCancelled(generation: number): boolean {
    return this.stopRequested || generation !== this.startupGeneration;
  }

  private startHealthMonitor(): void {
    this.stopHealthMonitor();
    this.healthTimerId = setInterval(() => {
      if (VpnRuntime.snapshot().state !== VpnState.Running) {
        return;
      }
      try {
        let failed: boolean = false;
        let detail: string = '';
        if (this.readerMode === 'GoProbeReader') {
          const stats: GoProbeStats = NativeTunBridge.getGoProbeStats();
          failed = !stats.running || stats.lastErrorCode !== 0;
          detail = stats.lastError.length > 0 ?
            stats.lastError : 'GoProbe TUN reader stopped unexpectedly';
        } else {
          const stats: TunStats = NativeTunBridge.getTunStats();
          failed = !stats.running || stats.lastErrno !== 0;
          detail = stats.lastError.length > 0 ?
            stats.lastError : 'Native C++ TUN reader stopped unexpectedly';
        }
        if (failed) {
          this.stopHealthMonitor();
          const normalized = ErrorNormalizer.fromError(
            new Error(detail), 'Monitor test tunnel');
          VpnRuntime.transition(VpnState.Error, normalized.message);
          this.stopTunnel().catch((error: Error) => {
            const cleanup = ErrorNormalizer.fromError(
              error, 'Clean up failed packet reader');
            Logger.error(cleanup.message);
          });
        }
      } catch (error) {
        this.stopHealthMonitor();
        const healthError: Error = error as Error;
        const normalized = ErrorNormalizer.fromError(
          healthError, 'Read native packet-reader health');
        VpnRuntime.transition(VpnState.Error, normalized.message);
        this.stopTunnel().catch((cleanupError: Error) => {
          const cleanup = ErrorNormalizer.fromError(
            cleanupError, 'Clean up unavailable packet reader');
          Logger.error(cleanup.message);
        });
      }
    }, 500);
  }

  private stopHealthMonitor(): void {
    if (this.healthTimerId >= 0) {
      clearInterval(this.healthTimerId);
      this.healthTimerId = -1;
    }
  }

  private handleCreateFailure(error: Error): void {
    const normalized = ErrorNormalizer.fromError(error, 'Create isolated test tunnel');
    Logger.error(normalized.message);
    VpnRuntime.setTunFd(-1);
    VpnRuntime.transition(VpnState.Error, normalized.message);

    this.stopTunnel().catch((cleanupError: BusinessError) => {
      const cleanup = ErrorNormalizer.fromBusinessError(cleanupError, 'Clean up failed tunnel');
      Logger.error(cleanup.message);
    });
  }
}

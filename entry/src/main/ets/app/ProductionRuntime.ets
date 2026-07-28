import { common, Want } from '@kit.AbilityKit';
import { vpnExtension } from '@kit.NetworkKit';
import {
  LinkOpener
} from '../auth/AuthBrowserLauncher';
import {
  DEFAULT_TAILSCALE_CONTROL_URL
} from '../auth/LoginController';
import {
  TailscaleLoginProfileView
} from '../backend/LocalApiModels';
import {
  HarmonyAuthenticationFactory
} from '../integration/HarmonyAuthenticationFactory';
import {
  HarmonyProductionFactory
} from '../integration/HarmonyProductionFactory';
import {
  ProductionApplicationSnapshot,
  ProductionCoordinatorResult,
  ProductionCoordinatorResultCode,
  ProductionLifecyclePhase,
  TailscaleApplicationCoordinator
} from '../integration/TailscaleApplicationCoordinator';
import {
  ProductionIpcCommand,
  ProductionIpcCommandAction,
  ProductionIpcStateKind,
  ProductionIpcStateMessage
} from './ProductionIpcCodec';
import {
  ProductionIpcAuthenticationHandler,
  ProductionIpcCommandHandler,
  ProductionIpcCommandOutcome,
  ProductionIpcExtensionHost,
  ProductionIpcUiClient
} from './ProductionIpcBridge';
import {
  ProductionExtensionLifecycleGate,
  ProductionExtensionEpochGate,
  ProductionHostLifecycleGate,
  ProductionHostObservationGate,
  ProductionHostStopObservation
} from './ProductionRuntimeGates';

const APP_BUNDLE_NAME: string =
  'com.macroxie04.tailscaleharmonyos';
const APP_MODULE_NAME: string = 'entry';
const VPN_EXTENSION_NAME: string = 'TailVpnExtensionAbility';
const COORDINATOR_ATTACH_TIMEOUT_MS: number = 30000;
const EXTENSION_CONTROL_TIMEOUT_MS: number = 15000;
const HOST_DISCOVERY_TIMEOUT_MS: number = 2000;
const INTERACTIVE_LOGIN_TIMEOUT_MS: number = 10 * 60 * 1000;
const VPN_AUTHORIZATION_TIMEOUT_MS: number = 2 * 60 * 1000;
const EXTENSION_TEARDOWN_TIMEOUT_MS: number = 15000;
const AUTHENTICATION_RESTORE_ATTEMPTS: number = 3;
const AUTHENTICATION_RESTORE_RETRY_MS: number = 250;

enum BoundedVoidOutcome {
  Resolved = 'Resolved',
  Rejected = 'Rejected',
  TimedOut = 'TimedOut'
}

export enum ProductionRuntimePhase {
  Inactive = 'Inactive',
  RequestingAuthorization = 'RequestingAuthorization',
  Initializing = 'Initializing',
  Ready = 'Ready',
  Stopping = 'Stopping',
  Error = 'Error'
}

export enum ProductionRuntimeOwner {
  None = 'None',
  Authentication = 'Authentication',
  VpnExtension = 'VpnExtension'
}

export class ProductionRuntimeSnapshot {
  readonly revision: number;
  readonly phase: ProductionRuntimePhase;
  readonly foreground: boolean;
  readonly owner: ProductionRuntimeOwner;
  readonly detail: string;
  readonly truncated: boolean;
  readonly coordinator: ProductionApplicationSnapshot | undefined;

  constructor(
    revision: number,
    phase: ProductionRuntimePhase,
    foreground: boolean,
    owner: ProductionRuntimeOwner,
    detail: string,
    truncated: boolean,
    coordinator: ProductionApplicationSnapshot | undefined
  ) {
    this.revision = revision;
    this.phase = phase;
    this.foreground = foreground;
    this.owner = owner;
    this.detail = detail;
    this.truncated = truncated;
    this.coordinator = coordinator;
  }
}

export type ProductionRuntimeListener =
  (snapshot: ProductionRuntimeSnapshot) => void;

class CrossProcessUiLinkOpener implements LinkOpener {
  private readonly host: ProductionIpcExtensionHost;

  constructor(host: ProductionIpcExtensionHost) {
    this.host = host;
  }

  async openLink(link: string): Promise<void> {
    const accepted: boolean =
      await this.host.requestAuthenticationOpen(link, false);
    if (!accepted) {
      throw new Error(
        'The foreground UI did not open the authentication URL');
    }
  }
}

class RuntimeIpcCommandHandler
implements ProductionIpcCommandHandler {
  handleCommand(
    command: ProductionIpcCommand
  ): Promise<ProductionIpcCommandOutcome> {
    return ProductionRuntime.handleExtensionCommand(command);
  }
}

/**
 * Cross-process application/runtime integration.
 *
 * Account authentication runs in the UI process without a TUN. VPN packet
 * forwarding runs only in VpnExtensionAbility. A native state-directory lock
 * and the handoff sequence ensure that only one process can own LocalBackend
 * and HUKS callbacks at a time.
 */
export class ProductionRuntime {
  // Extension-process state. These statics are never used as a UI handoff.
  private static coordinatorValue:
    TailscaleApplicationCoordinator | undefined = undefined;
  private static extensionHostValue:
    ProductionIpcExtensionHost | undefined = undefined;
  private static readonly extensionEpochGate:
    ProductionExtensionEpochGate =
      new ProductionExtensionEpochGate();
  private static readonly extensionLifecycleGate:
    ProductionExtensionLifecycleGate =
      new ProductionExtensionLifecycleGate();

  // UI-process state. VpnExtensionAbility cannot observe these statics.
  private static uiClientValue:
    ProductionIpcUiClient | undefined = undefined;
  private static uiClientStartPromise:
    Promise<void> | undefined = undefined;
  private static uiContextValue:
    common.UIAbilityContext | undefined = undefined;
  private static hostObservedValue: boolean = false;
  private static readonly hostObservationGate:
    ProductionHostObservationGate =
      new ProductionHostObservationGate();
  private static authenticationCoordinatorValue:
    TailscaleApplicationCoordinator | undefined = undefined;
  private static authenticationRetiringCoordinatorValue:
    TailscaleApplicationCoordinator | undefined = undefined;
  private static authenticationEpochValue: number = 0;
  private static authenticationStartPromise:
    Promise<ProductionCoordinatorResult> | undefined = undefined;
  private static authenticationStopPromise:
    Promise<ProductionCoordinatorResult> | undefined = undefined;
  private static connectPromise:
    Promise<ProductionCoordinatorResult> | undefined = undefined;
  private static connectEpochValue: number = 0;
  private static readonly hostLifecycleGate:
    ProductionHostLifecycleGate =
      new ProductionHostLifecycleGate();
  private static suppressHostStopRecoveryValue: boolean = false;

  private static coordinatorSnapshotValue:
    ProductionApplicationSnapshot | undefined = undefined;
  private static listenerValue:
    ProductionRuntimeListener | undefined = undefined;
  private static phaseValue: ProductionRuntimePhase =
    ProductionRuntimePhase.Inactive;
  private static foregroundValue: boolean = false;
  private static ownerValue: ProductionRuntimeOwner =
    ProductionRuntimeOwner.None;
  private static detailValue: string =
    'The production VPN extension is stopped';
  private static truncatedValue: boolean = false;
  private static revisionValue: number = 0;
  static snapshot(): ProductionRuntimeSnapshot {
    return new ProductionRuntimeSnapshot(
      ProductionRuntime.revisionValue,
      ProductionRuntime.phaseValue,
      ProductionRuntime.foregroundValue,
      ProductionRuntime.ownerValue,
      ProductionRuntime.detailValue,
      ProductionRuntime.truncatedValue,
      ProductionRuntime.coordinatorSnapshotValue);
  }

  static setListener(
    listener: ProductionRuntimeListener | undefined
  ): void {
    ProductionRuntime.listenerValue = listener;
    ProductionRuntime.emit();
  }

  static attachUiContext(context: common.UIAbilityContext): void {
    ProductionRuntime.uiContextValue = context;
    ProductionRuntime.ensureUiClient().catch((): void => {
      ProductionRuntime.detailValue =
        'Account sign-in is available; VPN extension discovery is unavailable';
      ProductionRuntime.touch();
    });
    ProductionRuntime.touch();
  }

  static detachUiContext(context: common.UIAbilityContext): void {
    if (ProductionRuntime.uiContextValue !== context) {
      return;
    }
    ProductionRuntime.uiContextValue = undefined;
    ProductionRuntime.foregroundValue = false;
    ProductionRuntime.authenticationEpochValue += 1;
    const authentication:
      TailscaleApplicationCoordinator | undefined =
      ProductionRuntime.authenticationCoordinatorValue;
    ProductionRuntime.authenticationCoordinatorValue = undefined;
    ProductionRuntime.authenticationStartPromise = undefined;
    if (authentication !== undefined) {
      authentication.setSnapshotListener(undefined);
      const stopOperation: Promise<ProductionCoordinatorResult> =
        ProductionRuntime.retireAuthenticationCoordinator(authentication);
      stopOperation.catch((): void => {
      });
    }
    if (!ProductionRuntime.hostObservedValue) {
      ProductionRuntime.ownerValue = ProductionRuntimeOwner.None;
      ProductionRuntime.coordinatorSnapshotValue = undefined;
      ProductionRuntime.phaseValue = ProductionRuntimePhase.Inactive;
      ProductionRuntime.detailValue =
        'The account authentication runtime is stopped';
    }
    const client: ProductionIpcUiClient | undefined =
      ProductionRuntime.uiClientValue;
    ProductionRuntime.uiClientValue = undefined;
    ProductionRuntime.uiClientStartPromise = undefined;
    ProductionRuntime.hostObservedValue = false;
    ProductionRuntime.hostObservationGate.reset();
    if (client !== undefined) {
      client.stop().catch((): void => {
      });
    }
    ProductionRuntime.touch();
  }

  static setForeground(foreground: boolean): void {
    ProductionRuntime.foregroundValue = foreground;
    const authentication:
      TailscaleApplicationCoordinator | undefined =
      ProductionRuntime.authenticationCoordinatorValue;
    if (authentication !== undefined) {
      authentication.setForeground(foreground);
    }
    ProductionRuntime.touch();
    if (ProductionRuntime.uiContextValue === undefined) {
      // Extension-process foreground state arrives only through IPC.
      return;
    }
    if (ProductionRuntime.hostObservedValue) {
      ProductionRuntime.requestResult(
        ProductionIpcCommandAction.SetForeground,
        '',
        '',
        '',
        false,
        foreground,
        EXTENSION_CONTROL_TIMEOUT_MS).catch((): void => {
      });
    }
  }

  static isForeground(): boolean {
    return ProductionRuntime.foregroundValue;
  }

  static uiContext(): common.UIAbilityContext | undefined {
    return ProductionRuntime.uiContextValue;
  }

  /**
   * Called only from TailVpnExtensionAbility.onCreate in Tailscale mode.
   * The CommonEvent host is subscribed before coordinator initialization so a
   * foreground UI can receive all state and authentication events.
   */
  static extensionCreated(
    context: vpnExtension.VpnExtensionContext
  ): Promise<ProductionCoordinatorResult> {
    return ProductionRuntime.extensionLifecycleGate.run(
      (): Promise<ProductionCoordinatorResult> => {
        return ProductionRuntime.prepareAndCreateExtensionRuntime(
          context);
      });
  }

  /**
   * Called from TailVpnExtensionAbility.onDestroy. Normal UI shutdown first
   * sends StopExtension and waits for coordinator cleanup, so this path is
   * idempotent. System-driven teardown still performs the same bounded stop.
   */
  static extensionDestroyed(): Promise<ProductionCoordinatorResult> {
    // Invalidate in-flight startup synchronously. The serialized destroy still
    // waits for that cancelled startup to finish its own bounded cleanup before
    // any later extensionCreated operation may acquire the state lock.
    ProductionRuntime.extensionEpochGate.cancel();
    return ProductionRuntime.extensionLifecycleGate.run(
      (): Promise<ProductionCoordinatorResult> => {
        return ProductionRuntime.destroyExtensionRuntime();
      });
  }

  private static async destroyExtensionRuntime():
    Promise<ProductionCoordinatorResult> {
    const coordinator: TailscaleApplicationCoordinator | undefined =
      ProductionRuntime.coordinatorValue;
    const host: ProductionIpcExtensionHost | undefined =
      ProductionRuntime.extensionHostValue;
    let result: ProductionCoordinatorResult =
      ProductionCoordinatorResult.noChange(
        'The production VPN extension is already stopped');
    if (coordinator !== undefined) {
      try {
        result = await coordinator.stop();
      } catch (error) {
        result = ProductionCoordinatorResult.rejected(
          ProductionCoordinatorResultCode.CleanupFailed,
          'The production coordinator did not complete bounded cleanup');
      }
      coordinator.setSnapshotListener(undefined);
    }
    let hostStopped: boolean = true;
    if (host !== undefined) {
      try {
        await host.publishHostStopping(
          coordinator?.snapshot());
      } catch (error) {
      }
      try {
        await host.stop();
      } catch (error) {
        hostStopped = false;
      }
    }
    const coordinatorStopped: boolean =
      coordinator === undefined ||
      (result.accepted &&
        coordinator.snapshot().lifecycle ===
          ProductionLifecyclePhase.Stopped);
    if (!coordinatorStopped || !hostStopped) {
      // Retain the exact coordinator/host pair so a later serialized create
      // retries teardown instead of acquiring the native state lock while the
      // previous engine may still own it.
      return ProductionCoordinatorResult.rejected(
        ProductionCoordinatorResultCode.CleanupFailed,
        !coordinatorStopped ?
          'The previous production coordinator remains fail closed; a new engine was not created' :
          'The previous extension host cleanup is incomplete; a new engine was not created');
    }
    if (ProductionRuntime.coordinatorValue === coordinator) {
      ProductionRuntime.coordinatorValue = undefined;
    }
    if (ProductionRuntime.extensionHostValue === host) {
      ProductionRuntime.extensionHostValue = undefined;
    }
    return result;
  }

  static ensureStartedAndRecovered(): Promise<ProductionCoordinatorResult> {
    const snapshot: ProductionApplicationSnapshot | undefined =
      ProductionRuntime.coordinatorSnapshotValue;
    if (ProductionRuntime.hostObservedValue &&
      snapshot !== undefined &&
      snapshot.lifecycle === ProductionLifecyclePhase.Ready) {
      ProductionRuntime.ownerValue =
        ProductionRuntimeOwner.VpnExtension;
      return Promise.resolve(
        ProductionCoordinatorResult.noChange(
          'The production Tailscale engine is already ready'));
    }
    if (ProductionRuntime.hostLifecycleGate.recoveryQuarantined()) {
      return Promise.resolve(
        ProductionRuntime.rejectAuthenticationRecovery(
          'VPN extension cleanup is unresolved; account recovery remains quarantined'));
    }
    const authentication:
      TailscaleApplicationCoordinator | undefined =
      ProductionRuntime.authenticationCoordinatorValue;
    if (authentication !== undefined &&
      authentication.snapshot().lifecycle ===
        ProductionLifecyclePhase.Ready) {
      ProductionRuntime.ownerValue =
        ProductionRuntimeOwner.Authentication;
      const authenticationSnapshot: ProductionApplicationSnapshot =
        authentication.snapshot();
      ProductionRuntime.coordinatorSnapshotValue =
        authenticationSnapshot;
      ProductionRuntime.reflectCoordinator(
        authenticationSnapshot,
        false);
      return Promise.resolve(
        ProductionCoordinatorResult.noChange(
          'The account authentication engine is already ready'));
    }
    if (ProductionRuntime.connectPromise !== undefined) {
      // A page reattachment can call recovery while the authentication owner
      // has been destroyed and HarmonyOS is still resolving VPN authorization.
      // Never recreate that owner inside the single-owner handoff window.
      return Promise.resolve(
        ProductionCoordinatorResult.noChange(
          'VPN authorization and engine ownership handoff are in progress'));
    }
    if (ProductionRuntime.suppressHostStopRecoveryValue &&
      ProductionRuntime.phaseValue === ProductionRuntimePhase.Stopping) {
      return Promise.resolve(
        ProductionCoordinatorResult.noChange(
          'Explicit engine shutdown is still in progress'));
    }
    const pending: Promise<ProductionCoordinatorResult> | undefined =
      ProductionRuntime.authenticationStartPromise;
    if (pending !== undefined) {
      return pending;
    }

    ProductionRuntime.phaseValue =
      ProductionRuntimePhase.Initializing;
    ProductionRuntime.detailValue =
      'Recovering Tailscale account state without starting a VPN';
    ProductionRuntime.touch();
    const operation: Promise<ProductionCoordinatorResult> =
      ProductionRuntime.discoverOrStartAuthenticationRuntime();
    ProductionRuntime.authenticationStartPromise = operation;
    operation.finally((): void => {
      if (ProductionRuntime.authenticationStartPromise === operation) {
        ProductionRuntime.authenticationStartPromise = undefined;
      }
    });
    return operation;
  }

  static async stopExtension(): Promise<ProductionCoordinatorResult> {
    ProductionRuntime.phaseValue = ProductionRuntimePhase.Stopping;
    ProductionRuntime.detailValue =
      'Stopping the Tailscale engine before the VPN extension';
    ProductionRuntime.touch();

    const authentication:
      TailscaleApplicationCoordinator | undefined =
      ProductionRuntime.authenticationCoordinatorValue;
    if (authentication !== undefined &&
      !ProductionRuntime.hostObservedValue) {
      ProductionRuntime.authenticationEpochValue += 1;
      ProductionRuntime.authenticationCoordinatorValue = undefined;
      authentication.setSnapshotListener(undefined);
      const stoppedAuthentication: ProductionCoordinatorResult =
        await ProductionRuntime.retireAuthenticationCoordinator(
          authentication);
      if (!stoppedAuthentication.accepted ||
        authentication.snapshot().lifecycle !==
          ProductionLifecyclePhase.Stopped) {
        ProductionRuntime.phaseValue = ProductionRuntimePhase.Error;
        ProductionRuntime.detailValue =
          'The account authentication engine did not complete cleanup';
        ProductionRuntime.touch();
        return stoppedAuthentication;
      }
      ProductionRuntime.ownerValue = ProductionRuntimeOwner.None;
      ProductionRuntime.coordinatorSnapshotValue = undefined;
      ProductionRuntime.phaseValue = ProductionRuntimePhase.Inactive;
      ProductionRuntime.detailValue =
        'The account authentication engine is stopped';
      ProductionRuntime.touch();
      return stoppedAuthentication;
    }

    ProductionRuntime.suppressHostStopRecoveryValue = true;
    const lifecycleEpoch: number =
      ProductionRuntime.hostLifecycleGate.currentEpoch();
    let engineResult: ProductionCoordinatorResult =
      ProductionCoordinatorResult.noChange(
        'No live extension control channel was available');
    if (ProductionRuntime.hostObservedValue) {
      try {
        engineResult = await ProductionRuntime.requestResult(
          ProductionIpcCommandAction.StopExtension,
          '',
          '',
          '',
          false,
          false,
          EXTENSION_CONTROL_TIMEOUT_MS);
      } catch (error) {
        if (ProductionRuntime.hostLifecycleGate.cleanupConfirmed(
          lifecycleEpoch)) {
          engineResult = ProductionCoordinatorResult.applied(
            'The extension host confirmed clean shutdown');
        } else {
          ProductionRuntime.phaseValue = ProductionRuntimePhase.Error;
          ProductionRuntime.detailValue =
            'The Tailscale engine did not confirm bounded shutdown';
          ProductionRuntime.touch();
          return ProductionCoordinatorResult.rejected(
            ProductionCoordinatorResultCode.CleanupFailed,
            ProductionRuntime.detailValue);
        }
      }
      if (!engineResult.accepted) {
        return engineResult;
      }
      ProductionRuntime.hostLifecycleGate.confirmExplicitCleanup(
        lifecycleEpoch);
    }

    let stopOperation: Promise<void>;
    try {
      stopOperation = vpnExtension.stopVpnExtensionAbility(
        ProductionRuntime.extensionWant());
    } catch (error) {
      stopOperation = Promise.reject(
        new Error('HarmonyOS rejected the extension stop request'));
    }
    const stopped: boolean = await ProductionRuntime.awaitVoidBounded(
      stopOperation,
      EXTENSION_CONTROL_TIMEOUT_MS);
    if (!stopped) {
      ProductionRuntime.phaseValue = ProductionRuntimePhase.Error;
      ProductionRuntime.detailValue =
        'HarmonyOS did not confirm VPN extension shutdown';
      ProductionRuntime.touch();
      return ProductionCoordinatorResult.rejected(
        ProductionCoordinatorResultCode.CleanupFailed,
        ProductionRuntime.detailValue);
    }
    if (ProductionRuntime.hostLifecycleGate
      .blocksAuthenticationRecovery()) {
      ProductionRuntime.phaseValue = ProductionRuntimePhase.Error;
      ProductionRuntime.detailValue =
        'VPN extension shutdown returned without authoritative engine cleanup';
      ProductionRuntime.touch();
      return ProductionCoordinatorResult.rejected(
        ProductionCoordinatorResultCode.CleanupFailed,
        ProductionRuntime.detailValue);
    }
    ProductionRuntime.hostObservedValue = false;
    ProductionRuntime.hostObservationGate.reset();
    ProductionRuntime.ownerValue = ProductionRuntimeOwner.None;
    ProductionRuntime.coordinatorSnapshotValue = undefined;
    ProductionRuntime.phaseValue = ProductionRuntimePhase.Inactive;
    ProductionRuntime.detailValue =
      'The production VPN extension is stopped';
    ProductionRuntime.touch();
    return engineResult.accepted ?
      ProductionCoordinatorResult.applied(
        'The Tailscale engine and VPN extension stopped') :
      engineResult;
  }

  static async signIn(
    controlUrl: string = DEFAULT_TAILSCALE_CONTROL_URL
  ): Promise<ProductionCoordinatorResult> {
    const ready: ProductionCoordinatorResult =
      await ProductionRuntime.ensureStartedAndRecovered();
    if (!ready.accepted) {
      return ready;
    }
    const authentication:
      TailscaleApplicationCoordinator | undefined =
      ProductionRuntime.authenticationCoordinatorValue;
    if (!ProductionRuntime.hostObservedValue &&
      authentication !== undefined) {
      return authentication.startFirstLogin(controlUrl, false);
    }
    return ProductionRuntime.requestResult(
      ProductionIpcCommandAction.SignIn,
      controlUrl,
      '',
      '',
      false,
      false,
      INTERACTIVE_LOGIN_TIMEOUT_MS);
  }

  static reopenAuthenticationUrl(): Promise<ProductionCoordinatorResult> {
    const authentication:
      TailscaleApplicationCoordinator | undefined =
      ProductionRuntime.authenticationCoordinatorValue;
    if (!ProductionRuntime.hostObservedValue &&
      authentication !== undefined) {
      return authentication.reopenAuthenticationUrl(false);
    }
    return ProductionRuntime.requestResult(
      ProductionIpcCommandAction.ReopenAuthenticationUrl);
  }

  static cancelInteractiveLogin(): Promise<ProductionCoordinatorResult> {
    const authentication:
      TailscaleApplicationCoordinator | undefined =
      ProductionRuntime.authenticationCoordinatorValue;
    if (!ProductionRuntime.hostObservedValue &&
      authentication !== undefined) {
      return authentication.cancelInteractiveLogin();
    }
    return ProductionRuntime.requestResult(
      ProductionIpcCommandAction.CancelInteractiveLogin);
  }

  static disconnectTailnet(): Promise<ProductionCoordinatorResult> {
    const authentication:
      TailscaleApplicationCoordinator | undefined =
      ProductionRuntime.authenticationCoordinatorValue;
    if (!ProductionRuntime.hostObservedValue &&
      authentication !== undefined) {
      return authentication.disconnectTailnet();
    }
    return ProductionRuntime.requestResult(
      ProductionIpcCommandAction.DisconnectTailnet);
  }

  static connectTailnet(): Promise<ProductionCoordinatorResult> {
    if (ProductionRuntime.hostObservedValue) {
      return ProductionRuntime.requestResult(
        ProductionIpcCommandAction.ConnectTailnet);
    }
    const pending: Promise<ProductionCoordinatorResult> | undefined =
      ProductionRuntime.connectPromise;
    if (pending !== undefined) {
      return pending;
    }
    ProductionRuntime.connectEpochValue = 0;
    const operation: Promise<ProductionCoordinatorResult> =
      ProductionRuntime.connectWithAuthenticationHandoff();
    ProductionRuntime.connectPromise = operation;
    operation.then(
      (): void => {
        ProductionRuntime.finishConnectOperation(operation);
      },
      (): void => {
        ProductionRuntime.finishConnectOperation(operation);
      });
    return operation;
  }

  static async logout(): Promise<ProductionCoordinatorResult> {
    const authentication:
      TailscaleApplicationCoordinator | undefined =
      ProductionRuntime.authenticationCoordinatorValue;
    if (!ProductionRuntime.hostObservedValue &&
      authentication !== undefined) {
      return authentication.logout();
    }
    const loggedOut: ProductionCoordinatorResult =
      await ProductionRuntime.requestResult(
      ProductionIpcCommandAction.Logout);
    if (!loggedOut.accepted) {
      return loggedOut;
    }
    const stopped: ProductionCoordinatorResult =
      await ProductionRuntime.stopExtension();
    if (!stopped.accepted) {
      return stopped;
    }
    await ProductionRuntime.ensureStartedAndRecovered();
    return loggedOut;
  }

  static async listProfiles(): Promise<TailscaleLoginProfileView[]> {
    const authentication:
      TailscaleApplicationCoordinator | undefined =
      ProductionRuntime.authenticationCoordinatorValue;
    if (!ProductionRuntime.hostObservedValue &&
      authentication !== undefined) {
      return authentication.listProfiles();
    }
    const message: ProductionIpcStateMessage =
      await ProductionRuntime.requestMessage(
        ProductionIpcCommandAction.ListProfiles);
    if (message.result === undefined ||
      !message.result.accepted ||
      !message.profilesIncluded ||
      message.truncated) {
      throw new Error('Profile listing failed in the VPN extension');
    }
    return message.profiles;
  }

  static switchProfile(
    profileId: string
  ): Promise<ProductionCoordinatorResult> {
    const authentication:
      TailscaleApplicationCoordinator | undefined =
      ProductionRuntime.authenticationCoordinatorValue;
    if (!ProductionRuntime.hostObservedValue &&
      authentication !== undefined) {
      return authentication.switchProfile(profileId);
    }
    return ProductionRuntime.requestResult(
      ProductionIpcCommandAction.SwitchProfile,
      '',
      profileId);
  }

  static selectExitNode(
    stableNodeId: string,
    allowLanAccess: boolean
  ): Promise<ProductionCoordinatorResult> {
    const authentication:
      TailscaleApplicationCoordinator | undefined =
      ProductionRuntime.authenticationCoordinatorValue;
    if (!ProductionRuntime.hostObservedValue &&
      authentication !== undefined) {
      return authentication.selectExitNode(
        stableNodeId,
        allowLanAccess);
    }
    return ProductionRuntime.requestResult(
      ProductionIpcCommandAction.SelectExitNode,
      '',
      '',
      stableNodeId,
      allowLanAccess);
  }

  static disableExitNode(): Promise<ProductionCoordinatorResult> {
    const authentication:
      TailscaleApplicationCoordinator | undefined =
      ProductionRuntime.authenticationCoordinatorValue;
    if (!ProductionRuntime.hostObservedValue &&
      authentication !== undefined) {
      return authentication.disableExitNode();
    }
    return ProductionRuntime.requestResult(
      ProductionIpcCommandAction.DisableExitNode);
  }

  static setExitNodeLanAccess(
    allowLanAccess: boolean
  ): Promise<ProductionCoordinatorResult> {
    const authentication:
      TailscaleApplicationCoordinator | undefined =
      ProductionRuntime.authenticationCoordinatorValue;
    if (!ProductionRuntime.hostObservedValue &&
      authentication !== undefined) {
      return authentication.setExitNodeLanAccess(allowLanAccess);
    }
    return ProductionRuntime.requestResult(
      ProductionIpcCommandAction.SetExitNodeLanAccess,
      '',
      '',
      '',
      allowLanAccess);
  }

  static refreshOperationalState(): Promise<ProductionCoordinatorResult> {
    const authentication:
      TailscaleApplicationCoordinator | undefined =
      ProductionRuntime.authenticationCoordinatorValue;
    if (!ProductionRuntime.hostObservedValue &&
      authentication !== undefined) {
      return authentication.refreshOperationalState();
    }
    return ProductionRuntime.requestResult(
      ProductionIpcCommandAction.RefreshOperationalState);
  }

  /**
   * Extension-process command dispatcher. It never runs in the UI process.
   */
  static async handleExtensionCommand(
    command: ProductionIpcCommand
  ): Promise<ProductionIpcCommandOutcome> {
    const coordinator: TailscaleApplicationCoordinator | undefined =
      ProductionRuntime.coordinatorValue;
    if (coordinator === undefined) {
      return new ProductionIpcCommandOutcome(
        ProductionCoordinatorResult.rejected(
          ProductionCoordinatorResultCode.InvalidState,
          'The Tailscale coordinator is not available'));
    }

    let result: ProductionCoordinatorResult;
    let profiles: TailscaleLoginProfileView[] = [];
    let profilesIncluded: boolean = false;
    switch (command.action) {
      case ProductionIpcCommandAction.RequestSnapshot:
        result = ProductionCoordinatorResult.noChange(
          'The current extension snapshot is attached');
        break;
      case ProductionIpcCommandAction.SignIn:
        result = await coordinator.startFirstLogin(
          command.controlUrl,
          false);
        break;
      case ProductionIpcCommandAction.ReopenAuthenticationUrl:
        result = await coordinator.reopenAuthenticationUrl(false);
        break;
      case ProductionIpcCommandAction.CancelInteractiveLogin:
        result = await coordinator.cancelInteractiveLogin();
        break;
      case ProductionIpcCommandAction.DisconnectTailnet:
        result = await coordinator.disconnectTailnet();
        break;
      case ProductionIpcCommandAction.ConnectTailnet:
        result = await coordinator.connectTailnet();
        break;
      case ProductionIpcCommandAction.Logout:
        result = await coordinator.logout();
        break;
      case ProductionIpcCommandAction.ListProfiles:
        try {
          profiles = await coordinator.listProfiles();
          profilesIncluded = true;
          result = ProductionCoordinatorResult.applied(
            'Tailscale profiles were loaded');
        } catch (error) {
          result = ProductionCoordinatorResult.rejected(
            ProductionCoordinatorResultCode.ProfileFailed,
            'Tailscale profiles could not be loaded');
        }
        break;
      case ProductionIpcCommandAction.SwitchProfile:
        result = await coordinator.switchProfile(command.profileId);
        break;
      case ProductionIpcCommandAction.SelectExitNode:
        result = await coordinator.selectExitNode(
          command.stableNodeId,
          command.allowLanAccess);
        break;
      case ProductionIpcCommandAction.DisableExitNode:
        result = await coordinator.disableExitNode();
        break;
      case ProductionIpcCommandAction.SetExitNodeLanAccess:
        result = await coordinator.setExitNodeLanAccess(
          command.allowLanAccess);
        break;
      case ProductionIpcCommandAction.RefreshOperationalState:
        result = await coordinator.refreshOperationalState();
        break;
      case ProductionIpcCommandAction.StopExtension:
        result = await coordinator.stop();
        break;
      case ProductionIpcCommandAction.SetForeground:
        coordinator.setForeground(command.foreground);
        result = ProductionCoordinatorResult.noChange(
          'Foreground state was synchronized with the VPN extension');
        break;
      case ProductionIpcCommandAction.ResetSecureState:
        result = ProductionCoordinatorResult.rejected(
          ProductionCoordinatorResultCode.InvalidState,
          'Secure-state reset is not exposed until engine teardown is verified');
        break;
      default:
        result = ProductionCoordinatorResult.rejected(
          ProductionCoordinatorResultCode.InvalidState,
          'The cross-process command is unsupported');
        break;
    }
    const responseSnapshot: ProductionApplicationSnapshot | undefined =
      command.action === ProductionIpcCommandAction.ListProfiles ?
        undefined :
        coordinator.snapshot();
    return new ProductionIpcCommandOutcome(
      result,
      responseSnapshot,
      profiles,
      profilesIncluded,
      false);
  }

  private static retireAuthenticationCoordinator(
    coordinator: TailscaleApplicationCoordinator
  ): Promise<ProductionCoordinatorResult> {
    const retiring: TailscaleApplicationCoordinator | undefined =
      ProductionRuntime.authenticationRetiringCoordinatorValue;
    if (retiring !== undefined && retiring !== coordinator) {
      return Promise.resolve(
        ProductionCoordinatorResult.rejected(
          ProductionCoordinatorResultCode.CleanupFailed,
          'A different authentication engine is still completing cleanup'));
    }
    const pending: Promise<ProductionCoordinatorResult> | undefined =
      ProductionRuntime.authenticationStopPromise;
    if (retiring === coordinator && pending !== undefined) {
      return pending;
    }

    ProductionRuntime.authenticationRetiringCoordinatorValue = coordinator;
    let operation: Promise<ProductionCoordinatorResult>;
    try {
      operation = coordinator.stop();
    } catch (error) {
      operation = Promise.reject(
        new Error('Authentication coordinator stop failed'));
    }
    ProductionRuntime.authenticationStopPromise = operation;
    operation.then(
      (result: ProductionCoordinatorResult): void => {
        if (ProductionRuntime.authenticationStopPromise === operation) {
          ProductionRuntime.authenticationStopPromise = undefined;
        }
        if (result.accepted &&
          coordinator.snapshot().lifecycle ===
            ProductionLifecyclePhase.Stopped &&
          ProductionRuntime.authenticationRetiringCoordinatorValue ===
            coordinator) {
          ProductionRuntime.authenticationRetiringCoordinatorValue =
            undefined;
        }
      },
      (): void => {
        if (ProductionRuntime.authenticationStopPromise === operation) {
          ProductionRuntime.authenticationStopPromise = undefined;
        }
        // Keep the retiring coordinator so the next recovery can retry stop.
      });
    return operation;
  }

  private static rejectAuthenticationRecovery(
    detail: string
  ): ProductionCoordinatorResult {
    ProductionRuntime.ownerValue = ProductionRuntimeOwner.None;
    ProductionRuntime.phaseValue = ProductionRuntimePhase.Error;
    ProductionRuntime.detailValue = detail;
    ProductionRuntime.touch();
    return ProductionCoordinatorResult.rejected(
      ProductionCoordinatorResultCode.CleanupFailed,
      detail);
  }

  private static async finishAuthenticationRetirement():
    Promise<ProductionCoordinatorResult> {
    const retiring: TailscaleApplicationCoordinator | undefined =
      ProductionRuntime.authenticationRetiringCoordinatorValue;
    if (retiring === undefined) {
      return ProductionCoordinatorResult.noChange(
        'No authentication engine cleanup is pending');
    }
    let stopped: ProductionCoordinatorResult;
    try {
      stopped =
        await ProductionRuntime.retireAuthenticationCoordinator(retiring);
    } catch (error) {
      return ProductionCoordinatorResult.rejected(
        ProductionCoordinatorResultCode.CleanupFailed,
        'The previous authentication engine rejected cleanup');
    }
    if (!stopped.accepted ||
      retiring.snapshot().lifecycle !== ProductionLifecyclePhase.Stopped) {
      return ProductionCoordinatorResult.rejected(
        ProductionCoordinatorResultCode.CleanupFailed,
        'The previous authentication engine did not finish cleanup');
    }
    return stopped;
  }

  private static async retireNonReadyAuthenticationCoordinator():
    Promise<ProductionCoordinatorResult> {
    const existing: TailscaleApplicationCoordinator | undefined =
      ProductionRuntime.authenticationCoordinatorValue;
    if (existing === undefined ||
      existing.snapshot().lifecycle === ProductionLifecyclePhase.Ready) {
      return ProductionCoordinatorResult.noChange(
        'No non-ready authentication engine cleanup is pending');
    }

    let stopOperation: Promise<ProductionCoordinatorResult>;
    try {
      stopOperation =
        ProductionRuntime.retireAuthenticationCoordinator(existing);
    } catch (error) {
      return ProductionCoordinatorResult.rejected(
        ProductionCoordinatorResultCode.CleanupFailed,
        'The non-ready authentication engine rejected cleanup');
    }
    if (ProductionRuntime.authenticationRetiringCoordinatorValue !==
      existing) {
      return ProductionCoordinatorResult.rejected(
        ProductionCoordinatorResultCode.CleanupFailed,
        'Another authentication engine still owns the cleanup barrier');
    }
    ProductionRuntime.authenticationEpochValue += 1;
    if (ProductionRuntime.authenticationCoordinatorValue === existing) {
      ProductionRuntime.authenticationCoordinatorValue = undefined;
    }
    existing.setSnapshotListener(undefined);
    let stopped: ProductionCoordinatorResult;
    try {
      stopped = await stopOperation;
    } catch (error) {
      return ProductionCoordinatorResult.rejected(
        ProductionCoordinatorResultCode.CleanupFailed,
        'The non-ready authentication engine rejected cleanup');
    }
    if (!stopped.accepted ||
      existing.snapshot().lifecycle !== ProductionLifecyclePhase.Stopped) {
      return ProductionCoordinatorResult.rejected(
        ProductionCoordinatorResultCode.CleanupFailed,
        'The non-ready authentication engine did not finish cleanup');
    }
    return stopped;
  }

  private static async discoverOrStartAuthenticationRuntime():
    Promise<ProductionCoordinatorResult> {
    ProductionRuntime.suppressHostStopRecoveryValue = false;
    const retired: ProductionCoordinatorResult =
      await ProductionRuntime.finishAuthenticationRetirement();
    if (!retired.accepted) {
      ProductionRuntime.ownerValue = ProductionRuntimeOwner.None;
      ProductionRuntime.phaseValue = ProductionRuntimePhase.Error;
      ProductionRuntime.detailValue = retired.detail;
      ProductionRuntime.touch();
      return retired;
    }
    const currentRetired: ProductionCoordinatorResult =
      await ProductionRuntime.retireNonReadyAuthenticationCoordinator();
    if (!currentRetired.accepted) {
      ProductionRuntime.ownerValue = ProductionRuntimeOwner.None;
      ProductionRuntime.phaseValue = ProductionRuntimePhase.Error;
      ProductionRuntime.detailValue = currentRetired.detail;
      ProductionRuntime.touch();
      return currentRetired;
    }
    if (await ProductionRuntime.discoverExtensionHost()) {
      ProductionRuntime.ownerValue =
        ProductionRuntimeOwner.VpnExtension;
      return ProductionCoordinatorResult.noChange(
        'An existing VPN extension engine was recovered');
    }
    if (ProductionRuntime.hostLifecycleGate
      .blocksAuthenticationRecovery()) {
      return ProductionRuntime.rejectAuthenticationRecovery(
        'VPN extension ownership is unresolved; no authentication engine was created');
    }

    const existing: TailscaleApplicationCoordinator | undefined =
      ProductionRuntime.authenticationCoordinatorValue;
    if (existing !== undefined &&
      existing.snapshot().lifecycle === ProductionLifecyclePhase.Ready) {
      ProductionRuntime.ownerValue =
        ProductionRuntimeOwner.Authentication;
      return ProductionCoordinatorResult.noChange(
        'The account authentication engine is already ready');
    }
    const context: common.UIAbilityContext | undefined =
      ProductionRuntime.uiContextValue;
    if (context === undefined) {
      ProductionRuntime.phaseValue = ProductionRuntimePhase.Error;
      ProductionRuntime.detailValue =
        'A UI context is required to recover Tailscale account state';
      ProductionRuntime.touch();
      return ProductionCoordinatorResult.rejected(
        ProductionCoordinatorResultCode.InvalidState,
        ProductionRuntime.detailValue);
    }

    const epoch: number =
      ProductionRuntime.authenticationEpochValue + 1;
    ProductionRuntime.authenticationEpochValue = epoch;
    let coordinator: TailscaleApplicationCoordinator;
    try {
      coordinator = HarmonyAuthenticationFactory.create(context);
    } catch (error) {
      ProductionRuntime.phaseValue = ProductionRuntimePhase.Error;
      ProductionRuntime.detailValue =
        'The account authentication runtime could not be created';
      ProductionRuntime.touch();
      return ProductionCoordinatorResult.rejected(
        ProductionCoordinatorResultCode.EngineCreateFailed,
        ProductionRuntime.detailValue);
    }
    ProductionRuntime.authenticationCoordinatorValue = coordinator;
    ProductionRuntime.ownerValue =
      ProductionRuntimeOwner.Authentication;
    coordinator.setForeground(ProductionRuntime.foregroundValue);
    coordinator.setSnapshotListener(
      (snapshot: ProductionApplicationSnapshot): void => {
        if (epoch !== ProductionRuntime.authenticationEpochValue ||
          coordinator !==
            ProductionRuntime.authenticationCoordinatorValue ||
          ProductionRuntime.hostObservedValue) {
          return;
        }
        ProductionRuntime.coordinatorSnapshotValue = snapshot;
        ProductionRuntime.reflectCoordinator(snapshot, false);
      });

    const initialized: ProductionCoordinatorResult =
      await coordinator.initialize(context.filesDir);
    if (epoch !== ProductionRuntime.authenticationEpochValue ||
      coordinator !== ProductionRuntime.authenticationCoordinatorValue) {
      coordinator.setSnapshotListener(undefined);
      if (ProductionRuntime.authenticationCoordinatorValue === coordinator) {
        ProductionRuntime.authenticationCoordinatorValue = undefined;
      }
      const stopped: ProductionCoordinatorResult =
        await ProductionRuntime.retireAuthenticationCoordinator(coordinator);
      if (!stopped.accepted ||
        coordinator.snapshot().lifecycle !==
          ProductionLifecyclePhase.Stopped) {
        return ProductionCoordinatorResult.rejected(
          ProductionCoordinatorResultCode.CleanupFailed,
          'Superseded authentication startup did not complete cleanup');
      }
      return ProductionCoordinatorResult.rejected(
        ProductionCoordinatorResultCode.InvalidState,
        'Authentication runtime startup was superseded');
    }
    if (!initialized.accepted) {
      coordinator.setSnapshotListener(undefined);
      if (ProductionRuntime.authenticationCoordinatorValue ===
        coordinator) {
        ProductionRuntime.authenticationCoordinatorValue = undefined;
      }
      const stopped: ProductionCoordinatorResult =
        await ProductionRuntime.retireAuthenticationCoordinator(coordinator);
      if (!stopped.accepted ||
        coordinator.snapshot().lifecycle !==
          ProductionLifecyclePhase.Stopped) {
        ProductionRuntime.ownerValue = ProductionRuntimeOwner.None;
        ProductionRuntime.phaseValue = ProductionRuntimePhase.Error;
        ProductionRuntime.detailValue =
          'Failed authentication startup retained its engine lock';
        ProductionRuntime.touch();
        return ProductionCoordinatorResult.rejected(
          ProductionCoordinatorResultCode.CleanupFailed,
          ProductionRuntime.detailValue);
      }
      ProductionRuntime.ownerValue = ProductionRuntimeOwner.None;
      if (await ProductionRuntime.discoverExtensionHost()) {
        ProductionRuntime.ownerValue =
          ProductionRuntimeOwner.VpnExtension;
        return ProductionCoordinatorResult.noChange(
          'A concurrently running VPN extension owns the saved profile');
      }
      ProductionRuntime.phaseValue = ProductionRuntimePhase.Error;
      ProductionRuntime.detailValue = initialized.detail;
      ProductionRuntime.touch();
      return initialized;
    }

    const recovered: ProductionCoordinatorResult =
      await coordinator.recoverSavedProfile(false);
    if (epoch !== ProductionRuntime.authenticationEpochValue ||
      coordinator !== ProductionRuntime.authenticationCoordinatorValue) {
      coordinator.setSnapshotListener(undefined);
      if (ProductionRuntime.authenticationCoordinatorValue === coordinator) {
        ProductionRuntime.authenticationCoordinatorValue = undefined;
      }
      const stopped: ProductionCoordinatorResult =
        await ProductionRuntime.retireAuthenticationCoordinator(coordinator);
      if (!stopped.accepted ||
        coordinator.snapshot().lifecycle !==
          ProductionLifecyclePhase.Stopped) {
        return ProductionCoordinatorResult.rejected(
          ProductionCoordinatorResultCode.CleanupFailed,
          'Superseded authentication recovery did not complete cleanup');
      }
      return ProductionCoordinatorResult.rejected(
        ProductionCoordinatorResultCode.InvalidState,
        'Authentication recovery was superseded');
    }
    if (recovered.accepted) {
      await coordinator.refreshOperationalState();
    }
    ProductionRuntime.ownerValue =
      ProductionRuntimeOwner.Authentication;
    ProductionRuntime.phaseValue = ProductionRuntimePhase.Ready;
    ProductionRuntime.detailValue = recovered.accepted ?
      'Tailscale account state is ready; VPN is disconnected' :
      'Sign in to Tailscale; VPN permission has not been requested';
    ProductionRuntime.touch();
    return initialized;
  }

  private static async connectWithAuthenticationHandoff():
    Promise<ProductionCoordinatorResult> {
    const ready: ProductionCoordinatorResult =
      await ProductionRuntime.ensureStartedAndRecovered();
    if (!ready.accepted) {
      return ready;
    }
    if (ProductionRuntime.hostObservedValue) {
      return ProductionRuntime.requestResult(
        ProductionIpcCommandAction.ConnectTailnet);
    }
    const authentication: TailscaleApplicationCoordinator | undefined =
      ProductionRuntime.authenticationCoordinatorValue;
    if (authentication === undefined) {
      return ProductionCoordinatorResult.rejected(
        ProductionCoordinatorResultCode.InvalidState,
        'The account authentication engine is unavailable');
    }

    ProductionRuntime.phaseValue = ProductionRuntimePhase.Stopping;
    ProductionRuntime.detailValue =
      'Saving the account and releasing the authentication engine';
    ProductionRuntime.touch();
    const handoff: ProductionCoordinatorResult =
      await authentication.prepareVpnHandoff();
    if (!handoff.accepted) {
      ProductionRuntime.reflectCoordinator(
        authentication.snapshot(),
        false);
      return handoff;
    }
    authentication.setSnapshotListener(undefined);
    if (ProductionRuntime.authenticationCoordinatorValue ===
      authentication) {
      ProductionRuntime.authenticationCoordinatorValue = undefined;
    }
    ProductionRuntime.authenticationEpochValue += 1;
    ProductionRuntime.ownerValue = ProductionRuntimeOwner.None;

    try {
      await ProductionRuntime.ensureUiClient();
    } catch (error) {
      return ProductionRuntime.restoreAuthenticationAfterHandoffFailure(
        'The VPN extension control channel is unavailable');
    }
    ProductionRuntime.phaseValue =
      ProductionRuntimePhase.RequestingAuthorization;
    ProductionRuntime.detailValue =
      'Approve HarmonyOS VPN access to connect this signed-in account';
    ProductionRuntime.suppressHostStopRecoveryValue = false;
    ProductionRuntime.touch();

    const startEpoch: number =
      ProductionRuntime.hostLifecycleGate.beginStart();
    if (startEpoch <= 0) {
      return ProductionRuntime.rejectAuthenticationRecovery(
        'A previous VPN extension lifecycle still owns the recovery barrier');
    }
    ProductionRuntime.connectEpochValue = startEpoch;
    let startOperation: Promise<void>;
    try {
      startOperation = vpnExtension.startVpnExtensionAbility(
        ProductionRuntime.extensionWant());
    } catch (error) {
      startOperation = Promise.reject(
        new Error('HarmonyOS rejected the extension start request'));
    }
    startOperation.then(
      (): void => {
      },
      (): void => {
        ProductionRuntime.handleVpnStartRejected(startEpoch);
      });
    const authorization: BoundedVoidOutcome =
      await ProductionRuntime.awaitVoidOutcome(
        startOperation,
        VPN_AUTHORIZATION_TIMEOUT_MS);
    if (authorization === BoundedVoidOutcome.Rejected) {
      let stopped: boolean =
        ProductionRuntime.hostLifecycleGate.cleanupConfirmed(
          startEpoch);
      if (!stopped) {
        stopped = ProductionRuntime.hostLifecycleGate
          .confirmNoExtensionStarted(startEpoch);
      }
      if (!stopped) {
        stopped =
          await ProductionRuntime.confirmExtensionStoppedAfterFailedStart(
            startEpoch);
      }
      if (!stopped) {
        ProductionRuntime.ownerValue = ProductionRuntimeOwner.None;
        ProductionRuntime.phaseValue = ProductionRuntimePhase.Error;
        ProductionRuntime.detailValue =
          'VPN authorization was rejected and extension cleanup is unresolved';
        ProductionRuntime.touch();
        return ProductionCoordinatorResult.rejected(
          ProductionCoordinatorResultCode.CleanupFailed,
          ProductionRuntime.detailValue);
      }
      return ProductionRuntime.restoreAuthenticationAfterHandoffFailure(
        'HarmonyOS VPN authorization was not granted');
    }
    if (authorization === BoundedVoidOutcome.TimedOut) {
      const stopped: boolean =
        await ProductionRuntime.confirmExtensionStoppedAfterFailedStart(
          startEpoch);
      if (!stopped) {
        ProductionRuntime.ownerValue = ProductionRuntimeOwner.None;
        ProductionRuntime.phaseValue = ProductionRuntimePhase.Error;
        ProductionRuntime.detailValue =
          'VPN authorization timed out and extension cleanup is unresolved';
        ProductionRuntime.touch();
        return ProductionCoordinatorResult.rejected(
          ProductionCoordinatorResultCode.CleanupFailed,
          ProductionRuntime.detailValue);
      }
      return ProductionRuntime.restoreAuthenticationAfterHandoffFailure(
        'HarmonyOS VPN authorization timed out');
    }

    const extensionSnapshot: ProductionApplicationSnapshot | undefined =
      await ProductionRuntime.waitForCoordinator();
    if (extensionSnapshot === undefined ||
      extensionSnapshot.lifecycle !== ProductionLifecyclePhase.Ready) {
      const stopped: boolean =
        await ProductionRuntime.confirmExtensionStoppedAfterFailedStart(
          startEpoch);
      if (!stopped) {
        ProductionRuntime.ownerValue = ProductionRuntimeOwner.None;
        ProductionRuntime.phaseValue = ProductionRuntimePhase.Error;
        ProductionRuntime.detailValue =
          'VPN startup is unresolved; account recovery is paused to prevent two engines';
        ProductionRuntime.touch();
        return ProductionCoordinatorResult.rejected(
          ProductionCoordinatorResultCode.CleanupFailed,
          ProductionRuntime.detailValue);
      }
      return ProductionRuntime.restoreAuthenticationAfterHandoffFailure(
        'The VPN extension did not publish a ready protected engine');
    }

    ProductionRuntime.ownerValue =
      ProductionRuntimeOwner.VpnExtension;
    if (ProductionRuntime.foregroundValue) {
      const foregroundResult: ProductionCoordinatorResult =
        await ProductionRuntime.requestResult(
          ProductionIpcCommandAction.SetForeground,
          '',
          '',
          '',
          false,
          true,
          EXTENSION_CONTROL_TIMEOUT_MS);
      if (!foregroundResult.accepted) {
        return foregroundResult;
      }
    }
    return ProductionRuntime.requestResult(
      ProductionIpcCommandAction.ConnectTailnet);
  }

  private static async restoreAuthenticationAfterHandoffFailure(
    detail: string
  ): Promise<ProductionCoordinatorResult> {
    ProductionRuntime.hostObservedValue = false;
    ProductionRuntime.hostObservationGate.reset();
    ProductionRuntime.ownerValue = ProductionRuntimeOwner.None;
    ProductionRuntime.phaseValue = ProductionRuntimePhase.Initializing;
    ProductionRuntime.detailValue =
      'Restoring the signed-in account without VPN';
    ProductionRuntime.touch();
    let restored: ProductionCoordinatorResult =
      ProductionCoordinatorResult.rejected(
        ProductionCoordinatorResultCode.EngineCreateFailed,
        'Account runtime recovery has not started');
    for (let attempt: number = 0;
      attempt < AUTHENTICATION_RESTORE_ATTEMPTS;
      attempt++) {
      restored =
        await ProductionRuntime.discoverOrStartAuthenticationRuntime();
      if (restored.accepted ||
        restored.code !==
          ProductionCoordinatorResultCode.EngineCreateFailed) {
        break;
      }
      await ProductionRuntime.delay(
        AUTHENTICATION_RESTORE_RETRY_MS);
    }
    if (!restored.accepted) {
      ProductionRuntime.phaseValue = ProductionRuntimePhase.Error;
      ProductionRuntime.detailValue =
        detail + '; account runtime recovery also failed';
      ProductionRuntime.touch();
      return ProductionCoordinatorResult.rejected(
        ProductionCoordinatorResultCode.CleanupFailed,
        ProductionRuntime.detailValue);
    }
    return ProductionCoordinatorResult.rejected(
      ProductionCoordinatorResultCode.ConnectFailed,
      detail + '; the signed-in account was preserved');
  }

  private static async confirmExtensionStoppedAfterFailedStart(
    startEpoch: number
  ): Promise<boolean> {
    let engineCleanupConfirmed: boolean = false;
    if (ProductionRuntime.hostObservedValue) {
      try {
        const cleanup: ProductionCoordinatorResult =
          await ProductionRuntime.requestResult(
          ProductionIpcCommandAction.StopExtension,
          '',
          '',
          '',
          false,
          false,
          EXTENSION_CONTROL_TIMEOUT_MS);
        engineCleanupConfirmed = cleanup.accepted &&
          ProductionRuntime.hostLifecycleGate
            .confirmExplicitCleanup(startEpoch);
      } catch (error) {
      }
    }
    if (!engineCleanupConfirmed) {
      engineCleanupConfirmed =
        ProductionRuntime.hostLifecycleGate.cleanupConfirmed(
          startEpoch);
    }
    let stopOperation: Promise<void>;
    try {
      stopOperation = vpnExtension.stopVpnExtensionAbility(
        ProductionRuntime.extensionWant());
    } catch (error) {
      ProductionRuntime.hostLifecycleGate.quarantine(startEpoch);
      return false;
    }
    const stopOutcome: BoundedVoidOutcome =
      await ProductionRuntime.awaitVoidOutcome(
        stopOperation,
        EXTENSION_CONTROL_TIMEOUT_MS);
    if (stopOutcome !== BoundedVoidOutcome.Resolved) {
      ProductionRuntime.hostLifecycleGate.quarantine(startEpoch);
      return false;
    }
    if (!engineCleanupConfirmed &&
      !await ProductionRuntime.waitForExtensionTeardown(
        startEpoch)) {
      ProductionRuntime.hostLifecycleGate.quarantine(startEpoch);
      return false;
    }
    ProductionRuntime.hostObservedValue = false;
    ProductionRuntime.hostObservationGate.reset();
    ProductionRuntime.ownerValue = ProductionRuntimeOwner.None;
    return true;
  }

  private static async discoverExtensionHost(): Promise<boolean> {
    if (ProductionRuntime.hostObservedValue) {
      return true;
    }
    try {
      await ProductionRuntime.ensureUiClient();
      const client: ProductionIpcUiClient | undefined =
        ProductionRuntime.uiClientValue;
      if (client === undefined) {
        return false;
      }
      await client.request(
        ProductionIpcCommandAction.RequestSnapshot,
        '',
        '',
        '',
        false,
        false,
        HOST_DISCOVERY_TIMEOUT_MS);
    } catch (error) {
      return ProductionRuntime.hostObservedValue;
    }
    return ProductionRuntime.hostObservedValue;
  }

  private static async prepareAndCreateExtensionRuntime(
    context: vpnExtension.VpnExtensionContext
  ): Promise<ProductionCoordinatorResult> {
    const existing: TailscaleApplicationCoordinator | undefined =
      ProductionRuntime.coordinatorValue;
    const existingHost: ProductionIpcExtensionHost | undefined =
      ProductionRuntime.extensionHostValue;
    if (existing !== undefined &&
      existingHost !== undefined &&
      existing.snapshot().lifecycle ===
        ProductionLifecyclePhase.Ready) {
      return ProductionCoordinatorResult.noChange(
        'The production extension runtime already exists');
    }
    if (existing !== undefined || existingHost !== undefined) {
      const retired: ProductionCoordinatorResult =
        await ProductionRuntime.destroyExtensionRuntime();
      if (!retired.accepted ||
        ProductionRuntime.coordinatorValue !== undefined ||
        ProductionRuntime.extensionHostValue !== undefined) {
        return ProductionCoordinatorResult.rejected(
          ProductionCoordinatorResultCode.CleanupFailed,
          'The previous production extension did not confirm cleanup; a new engine was not created');
      }
    }
    return ProductionRuntime.createExtensionRuntime(context);
  }

  private static async createExtensionRuntime(
    context: vpnExtension.VpnExtensionContext
  ): Promise<ProductionCoordinatorResult> {
    const existing: TailscaleApplicationCoordinator | undefined =
      ProductionRuntime.coordinatorValue;
    if (existing !== undefined) {
      return ProductionCoordinatorResult.noChange(
        'The production extension runtime already exists');
    }
    const epoch: number =
      ProductionRuntime.extensionEpochGate.begin();

    const host: ProductionIpcExtensionHost =
      new ProductionIpcExtensionHost(
        new RuntimeIpcCommandHandler());
    try {
      await host.start();
    } catch (error) {
      try {
        await host.stop();
      } catch (cleanupError) {
      }
      return ProductionCoordinatorResult.rejected(
        ProductionCoordinatorResultCode.HandlerRegistrationFailed,
        'The cross-process extension control channel could not start');
    }
    if (!ProductionRuntime.extensionEpochGate.isCurrent(epoch)) {
      await host.stop();
      return ProductionCoordinatorResult.rejected(
        ProductionCoordinatorResultCode.InvalidState,
        'VPN extension startup was cancelled during control-channel setup');
    }
    ProductionRuntime.extensionHostValue = host;

    let coordinator: TailscaleApplicationCoordinator;
    try {
      coordinator = HarmonyProductionFactory.create(
        context,
        new CrossProcessUiLinkOpener(host));
    } catch (error) {
      return ProductionRuntime.rejectExtensionStartupAfterCleanup(
        undefined,
        host,
        ProductionCoordinatorResultCode.EngineCreateFailed,
        'The production coordinator could not be created');
    }
    ProductionRuntime.coordinatorValue = coordinator;
    coordinator.setSnapshotListener(
      (snapshot: ProductionApplicationSnapshot): void => {
        if (!ProductionRuntime.extensionEpochGate.isCurrent(epoch) ||
          coordinator !== ProductionRuntime.coordinatorValue) {
          return;
        }
        host.publishSnapshot(snapshot);
      });

    let result: ProductionCoordinatorResult;
    try {
      result = await ProductionRuntime.initializeAndRecover(
        coordinator,
        context.filesDir,
        epoch);
    } catch (error) {
      return ProductionRuntime.rejectExtensionStartupAfterCleanup(
        coordinator,
        host,
        ProductionCoordinatorResultCode.EngineStartFailed,
        'The production coordinator failed during initialization');
    }
    if (!ProductionRuntime.extensionEpochGate.isCurrent(epoch) ||
      coordinator !== ProductionRuntime.coordinatorValue) {
      return ProductionRuntime.rejectExtensionStartupAfterCleanup(
        coordinator,
        host,
        ProductionCoordinatorResultCode.InvalidState,
        'A newer VPN extension lifecycle superseded initialization');
    }
    try {
      await host.publishHostReady(coordinator.snapshot());
    } catch (error) {
      return ProductionRuntime.rejectExtensionStartupAfterCleanup(
        coordinator,
        host,
        ProductionCoordinatorResultCode.HandlerRegistrationFailed,
        'The initialized extension could not publish its ready state');
    }
    if (!ProductionRuntime.extensionEpochGate.isCurrent(epoch) ||
      coordinator !== ProductionRuntime.coordinatorValue) {
      return ProductionRuntime.rejectExtensionStartupAfterCleanup(
        coordinator,
        host,
        ProductionCoordinatorResultCode.InvalidState,
        'VPN extension startup was cancelled while publishing readiness');
    }
    return result;
  }

  private static async rejectExtensionStartupAfterCleanup(
    coordinator: TailscaleApplicationCoordinator | undefined,
    host: ProductionIpcExtensionHost,
    code: ProductionCoordinatorResultCode,
    detail: string
  ): Promise<ProductionCoordinatorResult> {
    ProductionRuntime.extensionEpochGate.cancel();
    if (ProductionRuntime.extensionHostValue !== host ||
      (coordinator !== undefined &&
        ProductionRuntime.coordinatorValue !== coordinator)) {
      return ProductionCoordinatorResult.rejected(
        ProductionCoordinatorResultCode.CleanupFailed,
        detail +
          '; extension ownership changed before cleanup could be verified');
    }
    if (coordinator !== undefined) {
      coordinator.setSnapshotListener(undefined);
    }
    const cleanup: ProductionCoordinatorResult =
      await ProductionRuntime.destroyExtensionRuntime();
    if (!cleanup.accepted ||
      ProductionRuntime.coordinatorValue !== undefined ||
      ProductionRuntime.extensionHostValue !== undefined) {
      return ProductionCoordinatorResult.rejected(
        ProductionCoordinatorResultCode.CleanupFailed,
        detail +
          '; cleanup remains unresolved, so a replacement engine is blocked');
    }
    return ProductionCoordinatorResult.rejected(code, detail);
  }

  private static async initializeAndRecover(
    coordinator: TailscaleApplicationCoordinator,
    stateDirectory: string,
    epoch: number
  ): Promise<ProductionCoordinatorResult> {
    const initialized: ProductionCoordinatorResult =
      await coordinator.initialize(stateDirectory);
    if (!ProductionRuntime.extensionEpochGate.isCurrent(epoch) ||
      coordinator !== ProductionRuntime.coordinatorValue) {
      return ProductionCoordinatorResult.rejected(
        ProductionCoordinatorResultCode.InvalidState,
        'A newer VPN extension lifecycle superseded initialization');
    }
    if (!initialized.accepted) {
      return initialized;
    }

    const recovered: ProductionCoordinatorResult =
      await coordinator.recoverSavedProfile(false);
    // Missing saved state is a normal first-install condition. The ready
    // engine remains available for interactive login.
    if (!recovered.accepted) {
      return initialized;
    }
    await coordinator.refreshOperationalState();
    return initialized;
  }

  private static waitForCoordinator():
    Promise<ProductionApplicationSnapshot | undefined> {
    return new Promise<ProductionApplicationSnapshot | undefined>((
      resolve: (
        value: ProductionApplicationSnapshot | undefined
      ) => void
    ): void => {
      const startedAt: number = Date.now();
      const poll: () => void = (): void => {
        const snapshot: ProductionApplicationSnapshot | undefined =
          ProductionRuntime.coordinatorSnapshotValue;
        if (ProductionRuntime.hostObservedValue &&
          snapshot !== undefined &&
          (snapshot.lifecycle === ProductionLifecyclePhase.Ready ||
            snapshot.lifecycle ===
              ProductionLifecyclePhase.FailedClosed)) {
          resolve(snapshot);
          return;
        }
        if (Date.now() - startedAt >= COORDINATOR_ATTACH_TIMEOUT_MS) {
          resolve(undefined);
          return;
        }
        setTimeout(poll, 50);
      };
      poll();
    });
  }

  private static ensureUiClient(): Promise<void> {
    const existing: Promise<void> | undefined =
      ProductionRuntime.uiClientStartPromise;
    if (existing !== undefined) {
      return existing;
    }
    if (ProductionRuntime.uiContextValue === undefined) {
      return Promise.reject(
        new Error('A UIAbility context is required for the IPC client'));
    }

    const client: ProductionIpcUiClient =
      new ProductionIpcUiClient();
    client.setStateListener(
      (message: ProductionIpcStateMessage): void => {
        ProductionRuntime.receiveIpcState(message);
      });
    const authHandler: ProductionIpcAuthenticationHandler =
      (
        url: string,
        allowDebugLocalHttp: boolean
      ): Promise<void> => {
        // URL syntax and scheme were validated on both IPC codec boundaries.
        // AuthBrowserLauncher already enforces the control-plane origin.
        const context: common.UIAbilityContext | undefined =
          ProductionRuntime.uiContextValue;
        if (context === undefined ||
          !ProductionRuntime.foregroundValue ||
          allowDebugLocalHttp) {
          return Promise.reject(
            new Error('A foreground production UI is required'));
        }
        return context.openLink(url);
      };
    client.setAuthenticationHandler(authHandler);
    ProductionRuntime.uiClientValue = client;
    const operation: Promise<void> = client.start();
    ProductionRuntime.uiClientStartPromise = operation;
    operation.then((): void => {
      if (ProductionRuntime.uiClientValue !== client ||
        ProductionRuntime.hostObservedValue) {
        return;
      }
      // Reattaching the UI must also discover an extension that remained
      // alive while the UIAbility was destroyed. This request deliberately
      // bypasses requestMessage(), whose normal operations require a verified
      // host response first.
      client.request(
        ProductionIpcCommandAction.RequestSnapshot,
        '',
        '',
        '',
        false,
        false,
        HOST_DISCOVERY_TIMEOUT_MS).catch((): void => {
      });
    });
    operation.catch((): void => {
      if (ProductionRuntime.uiClientStartPromise === operation) {
        ProductionRuntime.uiClientStartPromise = undefined;
        ProductionRuntime.uiClientValue = undefined;
      }
    });
    return operation;
  }

  private static receiveIpcState(
    message: ProductionIpcStateMessage
  ): void {
    const cleanHostStop: boolean =
      message.kind === ProductionIpcStateKind.HostStopping &&
      (message.snapshot === undefined ||
        message.snapshot.lifecycle === ProductionLifecyclePhase.Stopped);
    let recoverAfterHostStop: boolean = false;
    let synchronizeForeground: boolean = false;
    if (message.kind === ProductionIpcStateKind.HostStopping) {
      const stopping: ProductionHostStopObservation =
        ProductionRuntime.hostLifecycleGate.observeHostStopping(
          message.hostId,
          cleanHostStop,
          ProductionRuntime.connectPromise !== undefined,
          ProductionRuntime.suppressHostStopRecoveryValue,
          ProductionRuntime.uiContextValue !== undefined);
      if (!stopping.accepted) {
        return;
      }
      recoverAfterHostStop =
        stopping.recoverNow;
      synchronizeForeground =
        ProductionRuntime.hostObservationGate.observe(message);
      ProductionRuntime.hostObservedValue = false;
      ProductionRuntime.ownerValue =
        ProductionRuntime.authenticationCoordinatorValue === undefined ?
          ProductionRuntimeOwner.None :
          ProductionRuntimeOwner.Authentication;
      ProductionRuntime.phaseValue = ProductionRuntimePhase.Stopping;
    } else {
      // Any sequence-gated state response is proof that the bundle-restricted
      // extension host is alive. This includes discovery CommandResult
      // messages from an extension that predated the current UIAbility.
      if (ProductionRuntime.hostLifecycleGate.observeHostActive(
        message.hostId) <= 0) {
        return;
      }
      synchronizeForeground =
        ProductionRuntime.hostObservationGate.observe(message);
      ProductionRuntime.hostObservedValue = true;
      ProductionRuntime.ownerValue =
        ProductionRuntimeOwner.VpnExtension;
      const authentication:
        TailscaleApplicationCoordinator | undefined =
        ProductionRuntime.authenticationCoordinatorValue;
      if (authentication !== undefined) {
        ProductionRuntime.authenticationEpochValue += 1;
        ProductionRuntime.authenticationCoordinatorValue = undefined;
        authentication.setSnapshotListener(undefined);
        const stopOperation: Promise<ProductionCoordinatorResult> =
          ProductionRuntime.retireAuthenticationCoordinator(authentication);
        stopOperation.catch((): void => {
        });
      }
    }
    if (synchronizeForeground) {
      ProductionRuntime.replayForegroundToObservedHost();
    }
    if (message.snapshot !== undefined) {
      ProductionRuntime.coordinatorSnapshotValue = message.snapshot;
      ProductionRuntime.reflectCoordinator(
        message.snapshot,
        message.truncated);
      if (recoverAfterHostStop) {
        ProductionRuntime.recoverAuthenticationAfterHostStop();
      }
      return;
    }
    ProductionRuntime.truncatedValue = message.truncated;
    if (message.result !== undefined) {
      ProductionRuntime.detailValue = message.result.detail;
    }
    if (message.truncated) {
      ProductionRuntime.detailValue +=
        ' Some cross-process list details were omitted by the payload bound.';
    }
    ProductionRuntime.touch();
    if (recoverAfterHostStop) {
      ProductionRuntime.recoverAuthenticationAfterHostStop();
    }
  }

  private static reflectCoordinator(
    snapshot: ProductionApplicationSnapshot,
    truncated: boolean
  ): void {
    switch (snapshot.lifecycle) {
      case ProductionLifecyclePhase.Ready:
        ProductionRuntime.phaseValue = ProductionRuntimePhase.Ready;
        break;
      case ProductionLifecyclePhase.Stopping:
        ProductionRuntime.phaseValue = ProductionRuntimePhase.Stopping;
        break;
      case ProductionLifecyclePhase.FailedClosed:
        ProductionRuntime.phaseValue = ProductionRuntimePhase.Error;
        break;
      case ProductionLifecyclePhase.Stopped:
        ProductionRuntime.phaseValue = ProductionRuntimePhase.Inactive;
        break;
      default:
        ProductionRuntime.phaseValue = ProductionRuntimePhase.Initializing;
        break;
    }
    ProductionRuntime.truncatedValue = truncated;
    ProductionRuntime.detailValue = snapshot.detail;
    if (truncated) {
      ProductionRuntime.detailValue +=
        ' Some cross-process list details were omitted by the payload bound.';
    }
    ProductionRuntime.touch();
  }

  private static requestResult(
    action: ProductionIpcCommandAction,
    controlUrl: string = '',
    profileId: string = '',
    stableNodeId: string = '',
    allowLanAccess: boolean = false,
    foreground: boolean = false,
    timeoutMs: number = EXTENSION_CONTROL_TIMEOUT_MS
  ): Promise<ProductionCoordinatorResult> {
    return ProductionRuntime.requestMessage(
      action,
      controlUrl,
      profileId,
      stableNodeId,
      allowLanAccess,
      foreground,
      timeoutMs).then(
      (
        message: ProductionIpcStateMessage
      ): ProductionCoordinatorResult => {
        if (message.result === undefined) {
          return ProductionCoordinatorResult.rejected(
            ProductionCoordinatorResultCode.InvalidState,
            'The VPN extension response omitted its result');
        }
        return message.result;
      },
      (): ProductionCoordinatorResult => {
        return ProductionCoordinatorResult.rejected(
          ProductionCoordinatorResultCode.InvalidState,
          'The VPN extension command did not complete');
      });
  }

  private static async requestMessage(
    action: ProductionIpcCommandAction,
    controlUrl: string = '',
    profileId: string = '',
    stableNodeId: string = '',
    allowLanAccess: boolean = false,
    foreground: boolean = false,
    timeoutMs: number = EXTENSION_CONTROL_TIMEOUT_MS
  ): Promise<ProductionIpcStateMessage> {
    await ProductionRuntime.ensureUiClient();
    const client: ProductionIpcUiClient | undefined =
      ProductionRuntime.uiClientValue;
    if (client === undefined || !ProductionRuntime.hostObservedValue) {
      throw new Error(
        'The VPN extension control channel is not ready');
    }
    return client.request(
      action,
      controlUrl,
      profileId,
      stableNodeId,
      allowLanAccess,
      foreground,
      timeoutMs);
  }

  private static extensionWant(): Want {
    const want: Want = {
      deviceId: '',
      bundleName: APP_BUNDLE_NAME,
      moduleName: APP_MODULE_NAME,
      abilityName: VPN_EXTENSION_NAME,
      parameters: {
        productionClient: true
      }
    };
    return want;
  }

  private static replayForegroundToObservedHost(): void {
    const client: ProductionIpcUiClient | undefined =
      ProductionRuntime.uiClientValue;
    if (client === undefined) {
      return;
    }
    client.request(
      ProductionIpcCommandAction.SetForeground,
      '',
      '',
      '',
      false,
      ProductionRuntime.foregroundValue,
      EXTENSION_CONTROL_TIMEOUT_MS).catch((): void => {
      });
  }

  private static finishConnectOperation(
    operation: Promise<ProductionCoordinatorResult>
  ): void {
    if (ProductionRuntime.connectPromise !== operation) {
      return;
    }
    ProductionRuntime.connectPromise = undefined;
    const startEpoch: number =
      ProductionRuntime.connectEpochValue;
    ProductionRuntime.connectEpochValue = 0;
    const recover: boolean =
      ProductionRuntime.hostLifecycleGate.finishConnect(
        startEpoch,
        ProductionRuntime.hostObservedValue,
        ProductionRuntime.uiContextValue !== undefined,
        ProductionRuntime.suppressHostStopRecoveryValue);
    if (recover) {
      ProductionRuntime.recoverAuthenticationAfterHostStop();
    }
  }

  private static handleVpnStartRejected(startEpoch: number): void {
    const rejected: ProductionHostStopObservation =
      ProductionRuntime.hostLifecycleGate.observeStartRejected(
        startEpoch,
        ProductionRuntime.connectPromise !== undefined,
        ProductionRuntime.suppressHostStopRecoveryValue,
        ProductionRuntime.uiContextValue !== undefined);
    if (rejected.accepted && rejected.recoverNow &&
      !ProductionRuntime.hostObservedValue) {
      ProductionRuntime.recoverAuthenticationAfterHostStop();
    }
  }

  private static recoverAuthenticationAfterHostStop(): void {
    ProductionRuntime.ensureStartedAndRecovered().then(
      (result: ProductionCoordinatorResult): void => {
        if (!result.accepted) {
          ProductionRuntime.ownerValue = ProductionRuntimeOwner.None;
          ProductionRuntime.phaseValue = ProductionRuntimePhase.Error;
          ProductionRuntime.detailValue =
            'The VPN extension stopped, but account recovery did not complete';
          ProductionRuntime.touch();
        }
      },
      (): void => {
        ProductionRuntime.ownerValue = ProductionRuntimeOwner.None;
        ProductionRuntime.phaseValue = ProductionRuntimePhase.Error;
        ProductionRuntime.detailValue =
          'The VPN extension stopped, but account recovery did not complete';
        ProductionRuntime.touch();
      });
  }

  private static waitForExtensionTeardown(
    startEpoch: number
  ): Promise<boolean> {
    return new Promise<boolean>(
      (resolve: (stopped: boolean) => void): void => {
        const startedAt: number = Date.now();
        const poll: () => void = (): void => {
          if (ProductionRuntime.hostLifecycleGate.cleanupConfirmed(
            startEpoch)) {
            resolve(true);
            return;
          }
          if (Date.now() - startedAt >=
            EXTENSION_TEARDOWN_TIMEOUT_MS) {
            resolve(false);
            return;
          }
          setTimeout(poll, 50);
        };
        poll();
      });
  }

  private static awaitVoidOutcome(
    operation: Promise<void>,
    timeoutMs: number
  ): Promise<BoundedVoidOutcome> {
    return new Promise<BoundedVoidOutcome>(
      (resolve: (outcome: BoundedVoidOutcome) => void): void => {
        let settled: boolean = false;
        operation.then(
          (): void => {
            if (!settled) {
              settled = true;
              resolve(BoundedVoidOutcome.Resolved);
            }
          },
          (): void => {
            if (!settled) {
              settled = true;
              resolve(BoundedVoidOutcome.Rejected);
            }
          });
        setTimeout((): void => {
          if (!settled) {
            settled = true;
            resolve(BoundedVoidOutcome.TimedOut);
          }
        }, timeoutMs);
      });
  }

  private static delay(timeoutMs: number): Promise<void> {
    return new Promise<void>((resolve: () => void): void => {
      setTimeout(resolve, timeoutMs);
    });
  }

  private static awaitVoidBounded(
    operation: Promise<void>,
    timeoutMs: number
  ): Promise<boolean> {
    return new Promise<boolean>(
      (resolve: (accepted: boolean) => void): void => {
        let settled: boolean = false;
        operation.then(
          (): void => {
            if (!settled) {
              settled = true;
              resolve(true);
            }
          },
          (): void => {
            if (!settled) {
              settled = true;
              resolve(false);
            }
          });
        setTimeout((): void => {
          if (!settled) {
            settled = true;
            resolve(false);
          }
        }, timeoutMs);
      });
  }

  private static touch(): void {
    ProductionRuntime.revisionValue += 1;
    ProductionRuntime.emit();
  }

  private static emit(): void {
    const listener: ProductionRuntimeListener | undefined =
      ProductionRuntime.listenerValue;
    if (listener === undefined) {
      return;
    }
    try {
      listener(ProductionRuntime.snapshot());
    } catch (error) {
      // A view observer cannot break VPN lifecycle state.
    }
  }
}

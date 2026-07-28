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
  ProductionExtensionEpochGate,
  ProductionHostObservationGate
} from './ProductionRuntimeGates';

const APP_BUNDLE_NAME: string =
  'com.macroxie04.tailscaleharmonyos';
const APP_MODULE_NAME: string = 'entry';
const VPN_EXTENSION_NAME: string = 'TailVpnExtensionAbility';
const COORDINATOR_ATTACH_TIMEOUT_MS: number = 10000;
const EXTENSION_CONTROL_TIMEOUT_MS: number = 15000;
const HOST_DISCOVERY_TIMEOUT_MS: number = 2000;
const INTERACTIVE_LOGIN_TIMEOUT_MS: number = 10 * 60 * 1000;

export enum ProductionRuntimePhase {
  Inactive = 'Inactive',
  RequestingAuthorization = 'RequestingAuthorization',
  Initializing = 'Initializing',
  Ready = 'Ready',
  Stopping = 'Stopping',
  Error = 'Error'
}

export class ProductionRuntimeSnapshot {
  readonly revision: number;
  readonly phase: ProductionRuntimePhase;
  readonly foreground: boolean;
  readonly detail: string;
  readonly truncated: boolean;
  readonly coordinator: ProductionApplicationSnapshot | undefined;

  constructor(
    revision: number,
    phase: ProductionRuntimePhase,
    foreground: boolean,
    detail: string,
    truncated: boolean,
    coordinator: ProductionApplicationSnapshot | undefined
  ) {
    this.revision = revision;
    this.phase = phase;
    this.foreground = foreground;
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
 * HarmonyOS runs VpnExtensionAbility in an extension process. The extension
 * process is the only owner of TailscaleApplicationCoordinator, the native
 * engine, HUKS state, VpnConnection, and LocalAPI. The UI process owns only a
 * bundle-restricted CommonEvent client and immutable decoded snapshots.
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

  private static coordinatorSnapshotValue:
    ProductionApplicationSnapshot | undefined = undefined;
  private static listenerValue:
    ProductionRuntimeListener | undefined = undefined;
  private static phaseValue: ProductionRuntimePhase =
    ProductionRuntimePhase.Inactive;
  private static foregroundValue: boolean = false;
  private static detailValue: string =
    'The production VPN extension is stopped';
  private static truncatedValue: boolean = false;
  private static revisionValue: number = 0;
  private static startPromise:
    Promise<ProductionCoordinatorResult> | undefined = undefined;

  static snapshot(): ProductionRuntimeSnapshot {
    return new ProductionRuntimeSnapshot(
      ProductionRuntime.revisionValue,
      ProductionRuntime.phaseValue,
      ProductionRuntime.foregroundValue,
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
      ProductionRuntime.phaseValue = ProductionRuntimePhase.Error;
      ProductionRuntime.detailValue =
        'The secure VPN extension control channel is unavailable';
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
    ProductionRuntime.touch();
    if (ProductionRuntime.uiContextValue === undefined) {
      // Extension-process foreground state arrives only through IPC.
      return;
    }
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
    return ProductionRuntime.createExtensionRuntime(context);
  }

  /**
   * Called from TailVpnExtensionAbility.onDestroy. Normal UI shutdown first
   * sends StopExtension and waits for coordinator cleanup, so this path is
   * idempotent. System-driven teardown still performs the same bounded stop.
   */
  static async extensionDestroyed(): Promise<ProductionCoordinatorResult> {
    const coordinator: TailscaleApplicationCoordinator | undefined =
      ProductionRuntime.coordinatorValue;
    const host: ProductionIpcExtensionHost | undefined =
      ProductionRuntime.extensionHostValue;
    // Invalidate startup before the first await. This also cancels a startup
    // still awaiting host.start() that has not published either global yet.
    ProductionRuntime.extensionEpochGate.cancel();
    if (ProductionRuntime.coordinatorValue === coordinator) {
      ProductionRuntime.coordinatorValue = undefined;
    }
    if (ProductionRuntime.extensionHostValue === host) {
      ProductionRuntime.extensionHostValue = undefined;
    }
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
    if (host !== undefined) {
      try {
        await host.publishHostStopping(
          coordinator?.snapshot());
      } catch (error) {
      }
      await host.stop();
    }
    return result;
  }

  static ensureStartedAndRecovered(): Promise<ProductionCoordinatorResult> {
    const snapshot: ProductionApplicationSnapshot | undefined =
      ProductionRuntime.coordinatorSnapshotValue;
    if (ProductionRuntime.hostObservedValue &&
      snapshot !== undefined &&
      snapshot.lifecycle === ProductionLifecyclePhase.Ready) {
      return Promise.resolve(
        ProductionCoordinatorResult.noChange(
          'The production Tailscale engine is already ready'));
    }
    const pending: Promise<ProductionCoordinatorResult> | undefined =
      ProductionRuntime.startPromise;
    if (pending !== undefined) {
      return pending;
    }

    ProductionRuntime.phaseValue =
      ProductionRuntimePhase.RequestingAuthorization;
    ProductionRuntime.detailValue =
      'Waiting for HarmonyOS VPN authorization';
    ProductionRuntime.touch();
    const operation: Promise<ProductionCoordinatorResult> =
      ProductionRuntime.startAndWaitForCoordinator();
    ProductionRuntime.startPromise = operation;
    operation.finally((): void => {
      if (ProductionRuntime.startPromise === operation) {
        ProductionRuntime.startPromise = undefined;
      }
    });
    return operation;
  }

  static async stopExtension(): Promise<ProductionCoordinatorResult> {
    ProductionRuntime.phaseValue = ProductionRuntimePhase.Stopping;
    ProductionRuntime.detailValue =
      'Stopping the Tailscale engine before the VPN extension';
    ProductionRuntime.touch();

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
        ProductionRuntime.phaseValue = ProductionRuntimePhase.Error;
        ProductionRuntime.detailValue =
          'The Tailscale engine did not confirm bounded shutdown';
        ProductionRuntime.touch();
        return ProductionCoordinatorResult.rejected(
          ProductionCoordinatorResultCode.CleanupFailed,
          ProductionRuntime.detailValue);
      }
      if (!engineResult.accepted) {
        return engineResult;
      }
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
    ProductionRuntime.hostObservedValue = false;
    ProductionRuntime.hostObservationGate.reset();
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
    return ProductionRuntime.requestResult(
      ProductionIpcCommandAction.ReopenAuthenticationUrl);
  }

  static cancelInteractiveLogin(): Promise<ProductionCoordinatorResult> {
    return ProductionRuntime.requestResult(
      ProductionIpcCommandAction.CancelInteractiveLogin);
  }

  static disconnectTailnet(): Promise<ProductionCoordinatorResult> {
    return ProductionRuntime.requestResult(
      ProductionIpcCommandAction.DisconnectTailnet);
  }

  static connectTailnet(): Promise<ProductionCoordinatorResult> {
    return ProductionRuntime.requestResult(
      ProductionIpcCommandAction.ConnectTailnet);
  }

  static logout(): Promise<ProductionCoordinatorResult> {
    return ProductionRuntime.requestResult(
      ProductionIpcCommandAction.Logout);
  }

  static async listProfiles(): Promise<TailscaleLoginProfileView[]> {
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
    return ProductionRuntime.requestResult(
      ProductionIpcCommandAction.SwitchProfile,
      '',
      profileId);
  }

  static selectExitNode(
    stableNodeId: string,
    allowLanAccess: boolean
  ): Promise<ProductionCoordinatorResult> {
    return ProductionRuntime.requestResult(
      ProductionIpcCommandAction.SelectExitNode,
      '',
      '',
      stableNodeId,
      allowLanAccess);
  }

  static disableExitNode(): Promise<ProductionCoordinatorResult> {
    return ProductionRuntime.requestResult(
      ProductionIpcCommandAction.DisableExitNode);
  }

  static setExitNodeLanAccess(
    allowLanAccess: boolean
  ): Promise<ProductionCoordinatorResult> {
    return ProductionRuntime.requestResult(
      ProductionIpcCommandAction.SetExitNodeLanAccess,
      '',
      '',
      '',
      allowLanAccess);
  }

  static refreshOperationalState(): Promise<ProductionCoordinatorResult> {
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
      if (ProductionRuntime.extensionHostValue === host) {
        ProductionRuntime.extensionHostValue = undefined;
      }
      await host.stop();
      return ProductionCoordinatorResult.rejected(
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
      coordinator.setSnapshotListener(undefined);
      try {
        await coordinator.stop();
      } catch (cleanupError) {
      }
      await host.stop();
      if (ProductionRuntime.coordinatorValue === coordinator) {
        ProductionRuntime.coordinatorValue = undefined;
      }
      if (ProductionRuntime.extensionHostValue === host) {
        ProductionRuntime.extensionHostValue = undefined;
      }
      return ProductionCoordinatorResult.rejected(
        ProductionCoordinatorResultCode.EngineStartFailed,
        'The production coordinator failed during initialization');
    }
    if (!ProductionRuntime.extensionEpochGate.isCurrent(epoch) ||
      coordinator !== ProductionRuntime.coordinatorValue) {
      await coordinator.stop();
      await host.stop();
      return ProductionCoordinatorResult.rejected(
        ProductionCoordinatorResultCode.InvalidState,
        'A newer VPN extension lifecycle superseded initialization');
    }
    try {
      await host.publishHostReady(coordinator.snapshot());
    } catch (error) {
      coordinator.setSnapshotListener(undefined);
      try {
        await coordinator.stop();
      } catch (cleanupError) {
      }
      await host.stop();
      if (ProductionRuntime.coordinatorValue === coordinator) {
        ProductionRuntime.coordinatorValue = undefined;
      }
      if (ProductionRuntime.extensionHostValue === host) {
        ProductionRuntime.extensionHostValue = undefined;
      }
      return ProductionCoordinatorResult.rejected(
        ProductionCoordinatorResultCode.HandlerRegistrationFailed,
        'The initialized extension could not publish its ready state');
    }
    if (!ProductionRuntime.extensionEpochGate.isCurrent(epoch) ||
      coordinator !== ProductionRuntime.coordinatorValue) {
      coordinator.setSnapshotListener(undefined);
      try {
        await coordinator.stop();
      } catch (cleanupError) {
      }
      await host.stop();
      return ProductionCoordinatorResult.rejected(
        ProductionCoordinatorResultCode.InvalidState,
        'VPN extension startup was cancelled while publishing readiness');
    }
    return result;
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

  private static async startAndWaitForCoordinator():
    Promise<ProductionCoordinatorResult> {
    try {
      await ProductionRuntime.ensureUiClient();
    } catch (error) {
      return ProductionCoordinatorResult.rejected(
        ProductionCoordinatorResultCode.HandlerRegistrationFailed,
        'The secure VPN extension control channel is unavailable');
    }
    let startOperation: Promise<void>;
    try {
      startOperation = vpnExtension.startVpnExtensionAbility(
        ProductionRuntime.extensionWant());
    } catch (error) {
      startOperation = Promise.reject(
        new Error('HarmonyOS rejected the extension start request'));
    }
    const started: boolean = await ProductionRuntime.awaitVoidBounded(
      startOperation,
      COORDINATOR_ATTACH_TIMEOUT_MS);
    if (!started) {
      ProductionRuntime.phaseValue = ProductionRuntimePhase.Error;
      ProductionRuntime.detailValue =
        'HarmonyOS VPN authorization or extension startup timed out';
      ProductionRuntime.touch();
      return ProductionCoordinatorResult.rejected(
        ProductionCoordinatorResultCode.InvalidState,
        ProductionRuntime.detailValue);
    }

    const ready: ProductionApplicationSnapshot | undefined =
      await ProductionRuntime.waitForCoordinator();
    if (ready === undefined ||
      ready.lifecycle !== ProductionLifecyclePhase.Ready) {
      ProductionRuntime.phaseValue = ProductionRuntimePhase.Error;
      ProductionRuntime.detailValue =
        'The VPN extension started without a ready Tailscale coordinator';
      ProductionRuntime.touch();
      return ProductionCoordinatorResult.rejected(
        ProductionCoordinatorResultCode.InvalidState,
        ProductionRuntime.detailValue);
    }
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
    return ProductionCoordinatorResult.applied(
      'The protected Tailscale engine is ready');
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
    const synchronizeForeground: boolean =
      ProductionRuntime.hostObservationGate.observe(message);
    if (message.kind === ProductionIpcStateKind.HostStopping) {
      ProductionRuntime.hostObservedValue = false;
      ProductionRuntime.phaseValue = ProductionRuntimePhase.Stopping;
    } else {
      // Any sequence-gated state response is proof that the bundle-restricted
      // extension host is alive. This includes discovery CommandResult
      // messages from an extension that predated the current UIAbility.
      ProductionRuntime.hostObservedValue = true;
    }
    if (synchronizeForeground) {
      ProductionRuntime.replayForegroundToObservedHost();
    }
    if (message.snapshot !== undefined) {
      ProductionRuntime.coordinatorSnapshotValue = message.snapshot;
      ProductionRuntime.reflectCoordinator(
        message.snapshot,
        message.truncated);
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

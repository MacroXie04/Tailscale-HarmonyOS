import { util } from '@kit.ArkTS';
import {
  AuthBrowserLauncher
} from '../auth/AuthBrowserLauncher';
import {
  DEFAULT_TAILSCALE_CONTROL_URL,
  LoginController,
  LoginRuntimeMode
} from '../auth/LoginController';
import {
  LocalApiClock,
  SystemLocalApiClock,
  TailscaleLocalApiClient
} from '../backend/LocalApiClient';
import {
  TailscaleBackendState,
  TailscaleExitNodeCandidateView,
  TailscaleLoginProfileView,
  TailscaleProfileStatusView,
  TailscalePrefsView,
  TailscaleStatusView
} from '../backend/LocalApiModels';
import {
  ExitNodeActivation,
  ExitNodeActivationEvidence,
  ExitNodeActivationPolicy,
  ExitNodeActivationState,
  ExitNodeCandidate,
  ExitNodeCandidateSet,
  ExitNodePreferencePatch,
  ExitNodeRecoveryAction,
  ExitNodeSource
} from '../exitnode/ExitNodePolicy';
import {
  ApplicationStatePatch,
  ApplicationStateSnapshot,
  ApplicationStateStore,
  AsyncOperationContext,
  AuthenticationState,
  EngineState,
  EngineStateSnapshot,
  ExitNodeCandidateSnapshot,
  ExitNodeState,
  ExitNodeStateSnapshot,
  NetworkState,
  NetworkStateSnapshot,
  VpnConnectionState,
  VpnStateSnapshot
} from '../state/ApplicationState';
import { ErrorOrigin } from '../state/StructuredError';
import {
  EngineEvent,
  EnginePhysicalNetworkSnapshot,
  EngineResultCode,
  PlatformRequest
} from '../native/NativeEngineBridge';
import {
  NetworkChangeSink,
  NetworkSnapshot
} from '../network/HarmonyNetworkMonitor';
import {
  NativeEngineLocalApiTransport,
  NativeOperationObserver,
  EngineGenerationSource,
  ProductionEngineBridge,
  ProductionNetworkMonitor,
  ProductionNetworkMonitorFactory
} from './ProductionAdapters';
import {
  PlatformVpnBroker,
  PlatformVpnFailureCode,
  PlatformVpnFlushResult,
  PlatformVpnPhase,
  PlatformVpnSnapshot,
  PlatformRequestCompletionDisposition,
  SecureStorePlatformReply,
  SecureStorePlatformService
} from './PlatformVpnBroker';

const MAXIMUM_STATE_DIRECTORY_LENGTH: number = 4096;
const CLEANUP_WAIT_BOUND_MS: number = 1500;
const EXIT_NODE_CONFIRMATION_TIMEOUT_MS: number = 15000;

export enum ProductionLifecyclePhase {
  New = 'New',
  PrimingPlatform = 'PrimingPlatform',
  CreatedPlatformNotReady = 'CreatedPlatformNotReady',
  StartingEngine = 'StartingEngine',
  Ready = 'Ready',
  Stopping = 'Stopping',
  Stopped = 'Stopped',
  FailedClosed = 'FailedClosed'
}

export enum ProductionCoordinatorRole {
  Authentication = 'Authentication',
  Vpn = 'Vpn'
}

export enum ProductionCoordinatorResultCode {
  Applied = 'Applied',
  NoChange = 'NoChange',
  InvalidState = 'InvalidState',
  InvalidStateDirectory = 'InvalidStateDirectory',
  HandlerRegistrationFailed = 'HandlerRegistrationFailed',
  SecureStoreUnavailable = 'SecureStoreUnavailable',
  ProtectionUnavailable = 'ProtectionUnavailable',
  EngineCreateFailed = 'EngineCreateFailed',
  PlatformReadinessFailed = 'PlatformReadinessFailed',
  EngineStartFailed = 'EngineStartFailed',
  NotificationWatchFailed = 'NotificationWatchFailed',
  NetworkMonitorFailed = 'NetworkMonitorFailed',
  GenerationMismatch = 'GenerationMismatch',
  LoginFailed = 'LoginFailed',
  ProfileFailed = 'ProfileFailed',
  ExitNodeFailed = 'ExitNodeFailed',
  StatusRefreshFailed = 'StatusRefreshFailed',
  ConnectFailed = 'ConnectFailed',
  DisconnectFailed = 'DisconnectFailed',
  CleanupFailed = 'CleanupFailed'
}

export enum NetworkPropagationMode {
  PhysicalSnapshotV1 = 'PhysicalSnapshotV1'
}

export class ProductionCoordinatorResult {
  readonly accepted: boolean;
  readonly code: ProductionCoordinatorResultCode;
  readonly detail: string;

  constructor(
    accepted: boolean,
    code: ProductionCoordinatorResultCode,
    detail: string
  ) {
    this.accepted = accepted;
    this.code = code;
    this.detail = detail;
  }

  static applied(detail: string): ProductionCoordinatorResult {
    return new ProductionCoordinatorResult(
      true,
      ProductionCoordinatorResultCode.Applied,
      detail);
  }

  static noChange(detail: string): ProductionCoordinatorResult {
    return new ProductionCoordinatorResult(
      true,
      ProductionCoordinatorResultCode.NoChange,
      detail);
  }

  static rejected(
    code: ProductionCoordinatorResultCode,
    detail: string
  ): ProductionCoordinatorResult {
    return new ProductionCoordinatorResult(false, code, detail);
  }
}

export class ProductionApplicationSnapshot {
  readonly revision: number;
  readonly lifecycle: ProductionLifecyclePhase;
  readonly engineGeneration: number;
  readonly foreground: boolean;
  readonly platformReady: boolean;
  readonly notificationWatchActive: boolean;
  readonly loginGenerationBound: boolean;
  readonly platformRequestsInFlight: number;
  readonly nativeEventCount: number;
  readonly staleEventCount: number;
  readonly networkPropagationMode: NetworkPropagationMode;
  readonly latestPhysicalNetwork: NetworkSnapshot;
  readonly vpn: PlatformVpnSnapshot;
  readonly application: ApplicationStateSnapshot;
  readonly lastResultCode: ProductionCoordinatorResultCode;
  readonly detail: string;

  constructor(
    revision: number,
    lifecycle: ProductionLifecyclePhase,
    engineGeneration: number,
    foreground: boolean,
    platformReady: boolean,
    notificationWatchActive: boolean,
    loginGenerationBound: boolean,
    platformRequestsInFlight: number,
    nativeEventCount: number,
    staleEventCount: number,
    latestPhysicalNetwork: NetworkSnapshot,
    vpn: PlatformVpnSnapshot,
    application: ApplicationStateSnapshot,
    lastResultCode: ProductionCoordinatorResultCode,
    detail: string
  ) {
    this.revision = revision;
    this.lifecycle = lifecycle;
    this.engineGeneration = engineGeneration;
    this.foreground = foreground;
    this.platformReady = platformReady;
    this.notificationWatchActive = notificationWatchActive;
    this.loginGenerationBound = loginGenerationBound;
    this.platformRequestsInFlight = platformRequestsInFlight;
    this.nativeEventCount = nativeEventCount;
    this.staleEventCount = staleEventCount;
    this.networkPropagationMode = NetworkPropagationMode.PhysicalSnapshotV1;
    this.latestPhysicalNetwork = latestPhysicalNetwork;
    this.vpn = vpn;
    this.application = application;
    this.lastResultCode = lastResultCode;
    this.detail = detail;
  }
}

export type ProductionSnapshotListener =
  (snapshot: ProductionApplicationSnapshot) => void;

class PlatformDispatchReply {
  readonly resultCode: EngineResultCode;
  readonly value: Uint8Array;

  constructor(
    resultCode: EngineResultCode,
    value: Uint8Array = new Uint8Array(0)
  ) {
    this.resultCode = resultCode;
    this.value = PlatformDispatchReply.copy(value);
  }

  private static copy(value: Uint8Array): Uint8Array {
    const copied: Uint8Array = new Uint8Array(value.length);
    copied.set(value);
    return copied;
  }
}

interface NotificationGenerationWire {
  generation?: number;
}

/**
 * Process-lifetime application integration for the native Tailscale engine.
 *
 * Startup security order:
 *  1. register event and platform handlers;
 *  2. prime VpnConnection protection and verify secure storage;
 *  3. create the engine while platform-not-ready;
 *  4. bind the returned generation and enable the platform broker;
 *  5. start the engine;
 *  6. flush any deferred initial TUN attach;
 *  7. start notification watching;
 *  8. only then permit interactive login or profile recovery.
 *
 * Platform-request handlers always acknowledge Go before scheduling an engine
 * operation. An explicit native caller and the post-completion lifecycle queue
 * both flush deferred VPN work; broker serialization makes this idempotent.
 */
export class TailscaleApplicationCoordinator
implements NetworkChangeSink, NativeOperationObserver,
EngineGenerationSource {
  private readonly engine: ProductionEngineBridge;
  private readonly vpnBroker: PlatformVpnBroker;
  private readonly secureStore: SecureStorePlatformService;
  private readonly networkMonitor: ProductionNetworkMonitor;
  private readonly clock: LocalApiClock;
  private readonly stateStore: ApplicationStateStore;
  private readonly backend: TailscaleLocalApiClient;
  private readonly login: LoginController;
  private readonly role: ProductionCoordinatorRole;
  private lifecycleTail: Promise<void> = Promise.resolve();
  private notificationTail: Promise<void> = Promise.resolve();
  private networkTail: Promise<void> = Promise.resolve();
  private lifecycleValue: ProductionLifecyclePhase =
    ProductionLifecyclePhase.New;
  private generationValue: number = 0;
  private foregroundValue: boolean = false;
  private platformReadyValue: boolean = false;
  private notificationWatchValue: boolean = false;
  private loginGenerationBoundValue: boolean = false;
  private handlersRegistered: boolean = false;
  private platformRequestsEnabled: boolean = false;
  private platformRequestsInFlightValue: number = 0;
  private platformIdleWaiters: Array<() => void> = [];
  private nativeEventCountValue: number = 0;
  private staleEventCountValue: number = 0;
  private derivedEventSequenceValue: number = 0;
  private requestedExitNodeIdValue: string = '';
  private requestedExitNodeLanAccessValue: boolean = false;
  private exitNodePreferencePendingValue: boolean = false;
  private exitNodePreferenceDeadlineMsValue: number = 0;
  private exitNodeConfirmationTimerValue: number = 0;
  private lastPlatformAxesFingerprintValue: string = '';
  private latestNetworkValue: NetworkSnapshot =
    NetworkSnapshot.offline();
  private networkPropagationGenerationValue: number = 0;
  private revisionValue: number = 0;
  private listener: ProductionSnapshotListener | undefined = undefined;
  private lastResultCodeValue: ProductionCoordinatorResultCode =
    ProductionCoordinatorResultCode.NoChange;
  private detailValue: string =
    'Production Tailscale integration is not initialized';
  private failureTeardownRunning: boolean = false;
  private teardownRequested: boolean = false;
  private engineDetachedConfirmed: boolean = false;
  private engineStoppedConfirmed: boolean = false;
  private engineDestroyedConfirmed: boolean = false;
  private vpnReleasedConfirmed: boolean = false;
  private platformDisablePromise: Promise<boolean> | undefined = undefined;
  private engineStopPromise: Promise<boolean> | undefined = undefined;
  private engineDestroyPromise: Promise<boolean> | undefined = undefined;
  private vpnReleasePromise:
    Promise<PlatformVpnFlushResult> | undefined = undefined;

  constructor(
    engine: ProductionEngineBridge,
    vpnBroker: PlatformVpnBroker,
    secureStore: SecureStorePlatformService,
    networkFactory: ProductionNetworkMonitorFactory,
    browser: AuthBrowserLauncher,
    clock: LocalApiClock = new SystemLocalApiClock(),
    stateStore?: ApplicationStateStore,
    role: ProductionCoordinatorRole = ProductionCoordinatorRole.Vpn
  ) {
    this.engine = engine;
    this.vpnBroker = vpnBroker;
    this.secureStore = secureStore;
    this.clock = clock;
    this.role = role;
    this.stateStore =
      stateStore ?? new ApplicationStateStore(clock.nowMs());
    const transport: NativeEngineLocalApiTransport =
      new NativeEngineLocalApiTransport(this.engine, this, this);
    this.backend = new TailscaleLocalApiClient(transport, clock);
    this.login = new LoginController(
      this.backend,
      this.stateStore,
      browser,
      clock,
      role === ProductionCoordinatorRole.Authentication ?
        LoginRuntimeMode.AuthenticationOnly :
        LoginRuntimeMode.ExplicitConnect);
    this.networkMonitor = networkFactory.create(this);
  }

  snapshot(): ProductionApplicationSnapshot {
    return new ProductionApplicationSnapshot(
      this.revisionValue,
      this.lifecycleValue,
      this.generationValue,
      this.foregroundValue,
      this.platformReadyValue,
      this.notificationWatchValue,
      this.loginGenerationBoundValue,
      this.platformRequestsInFlightValue,
      this.nativeEventCountValue,
      this.staleEventCountValue,
      this.latestNetworkValue,
      this.vpnBroker.snapshot(),
      this.stateStore.snapshot(),
      this.lastResultCodeValue,
      this.detailValue);
  }

  setSnapshotListener(
    listener: ProductionSnapshotListener | undefined
  ): void {
    this.listener = listener;
    this.emitSnapshot();
  }

  setForeground(foreground: boolean): void {
    this.foregroundValue = foreground;
    this.touch();
  }

  currentGeneration(): number {
    return this.generationValue;
  }

  initialize(
    stateDirectory: string
  ): Promise<ProductionCoordinatorResult> {
    return this.serializeLifecycle(
      async (): Promise<ProductionCoordinatorResult> => {
        return this.initializeInternal(stateDirectory);
      });
  }

  startFirstLogin(
    controlUrl: string = DEFAULT_TAILSCALE_CONTROL_URL,
    allowDebugLocalHttp: boolean = false
  ): Promise<ProductionCoordinatorResult> {
    return this.serializeLifecycle(
      async (): Promise<ProductionCoordinatorResult> => {
        if (this.lifecycleValue !== ProductionLifecyclePhase.Ready) {
          return this.recordRejected(
            ProductionCoordinatorResultCode.InvalidState,
            'Interactive login requires a ready production engine');
        }
        if (!this.canBeginLoginGeneration()) {
          return this.recordRejected(
            ProductionCoordinatorResultCode.GenerationMismatch,
            'A native engine generation is not available for login');
        }
        const previousApplicationGeneration: number =
          this.stateStore.snapshot().engineGeneration;
        this.clearExitNodePreferenceTracking();
        const loginPromise: Promise<boolean> =
          this.login.startFirstLogin(
            controlUrl,
            this.foregroundValue,
            allowDebugLocalHttp);
        this.loginGenerationBoundValue =
          this.stateStore.snapshot().engineGeneration ===
            previousApplicationGeneration + 1;
        this.touch();
        const accepted: boolean = await loginPromise;
        if (!accepted) {
          return this.recordRejected(
            ProductionCoordinatorResultCode.LoginFailed,
            'Interactive login did not reach a stable application state');
        }
        if (!await this.refreshOperationalStateInternal()) {
          return this.recordRejected(
            ProductionCoordinatorResultCode.StatusRefreshFailed,
            'Interactive login started, but its operational state could not be verified');
        }
        return this.recordApplied(
          'Interactive login is driven by the current engine generation');
      });
  }

  recoverSavedProfile(
    allowDebugLocalHttp: boolean = false
  ): Promise<ProductionCoordinatorResult> {
    return this.serializeLifecycle(
      async (): Promise<ProductionCoordinatorResult> => {
        if (this.lifecycleValue !== ProductionLifecyclePhase.Ready) {
          return this.recordRejected(
            ProductionCoordinatorResultCode.InvalidState,
            'Profile recovery requires a ready production engine');
        }
        if (!this.canBeginLoginGeneration()) {
          return this.recordRejected(
            ProductionCoordinatorResultCode.GenerationMismatch,
            'A native engine generation is not available for recovery');
        }
        const previousApplicationGeneration: number =
          this.stateStore.snapshot().engineGeneration;
        this.clearExitNodePreferenceTracking();
        const recovery: Promise<boolean> =
          this.login.recoverAfterRestart(allowDebugLocalHttp);
        this.loginGenerationBoundValue =
          this.stateStore.snapshot().engineGeneration ===
            previousApplicationGeneration + 1;
        this.touch();
        const accepted: boolean = await recovery;
        if (!accepted) {
          return this.recordRejected(
            ProductionCoordinatorResultCode.LoginFailed,
            'Saved-profile recovery did not reach a stable state');
        }
        if (!await this.refreshOperationalStateInternal()) {
          return this.recordRejected(
            ProductionCoordinatorResultCode.StatusRefreshFailed,
            'The saved profile recovered, but its operational state could not be verified');
        }
        return this.recordApplied(
          'Saved Tailscale profile recovery completed');
      });
  }

  reopenAuthenticationUrl(
    allowDebugLocalHttp: boolean = false
  ): Promise<ProductionCoordinatorResult> {
    return this.serializeLifecycle(
      async (): Promise<ProductionCoordinatorResult> => {
        if (!this.isReadyAndBound()) {
          return this.recordRejected(
            ProductionCoordinatorResultCode.InvalidState,
            'Authentication URL reopening requires an active login generation');
        }
        const accepted: boolean =
          await this.login.reopenAuthUrl(
            this.foregroundValue,
            allowDebugLocalHttp);
        if (!accepted) {
          return this.recordRejected(
            ProductionCoordinatorResultCode.LoginFailed,
            'No validated authentication URL was available to reopen');
        }
        return this.recordApplied(
          'The validated authentication URL was reopened');
      });
  }

  cancelInteractiveLogin(): Promise<ProductionCoordinatorResult> {
    return this.serializeLifecycle(
      async (): Promise<ProductionCoordinatorResult> => {
        if (!this.isReadyAndBound()) {
          return this.recordRejected(
            ProductionCoordinatorResultCode.InvalidState,
            'Login cancellation requires an active login generation');
        }
        this.vpnBroker.authorizeExplicitDisconnect(this.generationValue);
        let accepted: boolean = false;
        try {
          accepted = await this.login.cancelLogin();
        } finally {
          this.vpnBroker.revokeExplicitDisconnect();
        }
        if (!accepted) {
          return this.recordRejected(
            ProductionCoordinatorResultCode.LoginFailed,
            'Interactive login cancellation was not accepted');
        }
        this.clearExitNodePreferenceTracking();
        return this.recordApplied('Interactive login was cancelled');
      });
  }

  disconnectTailnet(): Promise<ProductionCoordinatorResult> {
    return this.serializeLifecycle(
      async (): Promise<ProductionCoordinatorResult> => {
        if (!this.isReadyAndBound()) {
          return this.recordRejected(
            ProductionCoordinatorResultCode.InvalidState,
            'Tailnet disconnect requires an active login generation');
        }
        this.login.requireExplicitConnection();
        if (!this.vpnBroker.authorizeExplicitDisconnect(
          this.generationValue)) {
          return this.recordRejected(
            ProductionCoordinatorResultCode.GenerationMismatch,
            'Tailnet disconnect generation is stale');
        }
        try {
          await this.backend.setWantRunning(false);
        } catch (error) {
          return this.recordRejected(
            ProductionCoordinatorResultCode.DisconnectFailed,
            'The backend did not accept explicit disconnect');
        } finally {
          this.vpnBroker.revokeExplicitDisconnect();
        }
        this.clearExitNodePreferenceTracking();
        const disconnected: PlatformVpnFlushResult =
          await this.vpnBroker.disconnectExplicitly(
            this.generationValue);
        if (!disconnected.accepted) {
          await this.failClosedAfterPlatformFailure(
            this.generationValue,
            'Explicit VPN disconnect cleanup failed');
          return this.recordRejected(
            ProductionCoordinatorResultCode.DisconnectFailed,
            'VPN disconnect failed closed');
        }
        await this.refreshOperationalStateInternal();
        return this.recordApplied(
          'Tailnet packet forwarding was disconnected explicitly');
      });
  }

  connectTailnet(): Promise<ProductionCoordinatorResult> {
    return this.serializeLifecycle(
      async (): Promise<ProductionCoordinatorResult> => {
        if (this.role === ProductionCoordinatorRole.Authentication) {
          return this.recordRejected(
            ProductionCoordinatorResultCode.InvalidState,
            'VPN connection requires a completed authentication-engine handoff');
        }
        if (!this.isReadyAndBound()) {
          return this.recordRejected(
            ProductionCoordinatorResultCode.InvalidState,
            'Tailnet connection requires an active login generation');
        }
        let prefs: TailscalePrefsView;
        try {
          prefs = await this.backend.prefs();
        } catch (error) {
          return this.recordRejected(
            ProductionCoordinatorResultCode.ConnectFailed,
            'The current Tailscale connection preference could not be loaded');
        }
        const platform: PlatformVpnSnapshot =
          this.vpnBroker.snapshot();
        if (prefs.wantRunning &&
          platform.phase === PlatformVpnPhase.Running) {
          if (!await this.refreshOperationalStateInternal()) {
            return this.recordRejected(
              ProductionCoordinatorResultCode.StatusRefreshFailed,
              'The active Tailnet connection could not be verified');
          }
          return this.recordNoChange(
            'Tailnet packet forwarding is already connected');
        }
        this.clearExitNodePreferenceTracking();
        this.login.allowExplicitConnection();
        try {
          await this.backend.setWantRunning(true);
        } catch (error) {
          this.login.requireExplicitConnection();
          return this.recordRejected(
            ProductionCoordinatorResultCode.ConnectFailed,
            'The backend did not accept the Tailnet connection request');
        }
        const refreshed: boolean =
          await this.refreshOperationalStateInternal();
        return this.recordApplied(
          refreshed ?
            'Tailnet reconnection started with protected route attachment' :
            'Tailnet reconnection was accepted; operational confirmation is pending');
      });
  }

  /**
   * Makes encrypted identity state authoritative and then releases every
   * authentication-process engine/platform callback before HarmonyOS is
   * allowed to start the VPN extension. Identity bytes never cross IPC.
   */
  prepareVpnHandoff(): Promise<ProductionCoordinatorResult> {
    return this.serializeLifecycle(
      async (): Promise<ProductionCoordinatorResult> => {
        if (this.role !== ProductionCoordinatorRole.Authentication) {
          return this.recordRejected(
            ProductionCoordinatorResultCode.InvalidState,
            'Only the authentication runtime can prepare a VPN handoff');
        }
        if (!this.isReadyAndBound()) {
          return this.recordRejected(
            ProductionCoordinatorResultCode.InvalidState,
            'VPN handoff requires a ready authenticated runtime');
        }

        let prefs: TailscalePrefsView;
        let status: TailscaleStatusView;
        let profiles: TailscaleProfileStatusView;
        try {
          prefs = await this.backend.prefs();
          if (prefs.wantRunning) {
            await this.backend.setWantRunning(false);
          }
          prefs = await this.backend.prefs();
          status = await this.backend.status();
          profiles = await this.backend.profileStatus();
        } catch (error) {
          return this.recordRejected(
            ProductionCoordinatorResultCode.ConnectFailed,
            'Saved identity could not be verified before VPN handoff');
        }
        if (prefs.loggedOut ||
          prefs.wantRunning ||
          !status.haveNodeKey ||
          profiles.current.id.length === 0) {
          return this.recordRejected(
            ProductionCoordinatorResultCode.ConnectFailed,
            'Sign in to a valid Tailscale profile before connecting the VPN');
        }

        const stopped: ProductionCoordinatorResult =
          await this.stopInternal();
        if (!stopped.accepted ||
          this.lifecycleValue !== ProductionLifecyclePhase.Stopped) {
          return this.recordRejected(
            ProductionCoordinatorResultCode.CleanupFailed,
            'Authentication engine cleanup did not complete before VPN handoff');
        }
        return ProductionCoordinatorResult.applied(
          'Encrypted identity is saved and the authentication engine is released');
      });
  }

  logout(): Promise<ProductionCoordinatorResult> {
    return this.serializeLifecycle(
      async (): Promise<ProductionCoordinatorResult> => {
        if (!this.isReadyAndBound()) {
          return this.recordRejected(
            ProductionCoordinatorResultCode.InvalidState,
            'Logout requires an active login generation');
        }
        this.vpnBroker.authorizeExplicitDisconnect(this.generationValue);
        let accepted: boolean = false;
        try {
          accepted = await this.login.logout();
        } finally {
          this.vpnBroker.revokeExplicitDisconnect();
        }
        if (!accepted) {
          return this.recordRejected(
            ProductionCoordinatorResultCode.LoginFailed,
            'Tailscale logout did not complete');
        }
        this.clearExitNodePreferenceTracking();
        const disconnected: PlatformVpnFlushResult =
          await this.vpnBroker.disconnectExplicitly(
            this.generationValue);
        if (!disconnected.accepted) {
          await this.failClosedAfterPlatformFailure(
            this.generationValue,
            'Logout VPN cleanup failed');
          return this.recordRejected(
            ProductionCoordinatorResultCode.CleanupFailed,
            'Logout completed but VPN cleanup failed closed');
        }
        return this.recordApplied(
          'Tailscale logout and VPN cleanup completed');
      });
  }

  listProfiles(): Promise<TailscaleLoginProfileView[]> {
    return this.serializeLifecycle(
      async (): Promise<TailscaleLoginProfileView[]> => {
        if (!this.isReadyAndBound()) {
          this.recordRejected(
            ProductionCoordinatorResultCode.InvalidState,
            'Profile listing requires an active login generation');
          throw new Error('Profile listing requires a ready engine');
        }
        try {
          return await this.login.listProfiles();
        } catch (error) {
          this.recordRejected(
            ProductionCoordinatorResultCode.ProfileFailed,
            'Tailscale profiles could not be loaded');
          throw new Error('Tailscale profiles could not be loaded');
        }
      });
  }

  switchProfile(
    profileId: string
  ): Promise<ProductionCoordinatorResult> {
    return this.serializeLifecycle(
      async (): Promise<ProductionCoordinatorResult> => {
        if (!this.isReadyAndBound()) {
          return this.recordRejected(
            ProductionCoordinatorResultCode.InvalidState,
            'Profile switching requires an active login generation');
        }
        if (this.exitNodePreferencePendingValue) {
          return this.recordRejected(
            ProductionCoordinatorResultCode.ProfileFailed,
            'Wait for the pending Exit Node change or disconnect before switching profiles');
        }
        let profileStatus: TailscaleProfileStatusView;
        try {
          profileStatus = await this.backend.profileStatus();
        } catch (error) {
          return this.recordRejected(
            ProductionCoordinatorResultCode.ProfileFailed,
            'Tailscale profiles could not be loaded');
        }
        let found: boolean = false;
        const profiles: TailscaleLoginProfileView[] =
          profileStatus.profiles;
        for (let index: number = 0; index < profiles.length; index += 1) {
          if (profiles[index].id === profileId) {
            found = true;
            break;
          }
        }
        if (!found) {
          return this.recordRejected(
            ProductionCoordinatorResultCode.ProfileFailed,
            'The selected Tailscale profile does not exist');
        }
        if (profileStatus.current.id === profileId) {
          if (!await this.refreshOperationalStateInternal()) {
            return this.recordRejected(
              ProductionCoordinatorResultCode.StatusRefreshFailed,
              'The active profile state could not be verified');
          }
          return this.recordNoChange(
            'The selected Tailscale profile is already active');
        }
        if (this.liveVpnMutationRequiresDisconnect()) {
          return this.recordRejected(
            ProductionCoordinatorResultCode.ProfileFailed,
            'HarmonyOS API 21 cannot atomically replace live VPN routes; disconnect before switching profiles');
        }
        const accepted: boolean =
          await this.login.switchProfile(profileId, false);
        this.clearExitNodePreferenceTracking();
        if (!accepted) {
          await this.refreshOperationalStateInternal();
          return this.recordRejected(
            ProductionCoordinatorResultCode.ProfileFailed,
            'The selected Tailscale profile could not be activated');
        }
        if (!await this.refreshOperationalStateInternal()) {
          return this.recordRejected(
            ProductionCoordinatorResultCode.StatusRefreshFailed,
            'The profile switched, but its operational state could not be verified');
        }
        return this.recordApplied(
          'The selected Tailscale profile is active');
      });
  }

  selectExitNode(
    stableNodeId: string,
    allowLanAccess: boolean
  ): Promise<ProductionCoordinatorResult> {
    return this.serializeLifecycle(
      async (): Promise<ProductionCoordinatorResult> => {
        return this.setExitNodePreferenceInternal(
          stableNodeId,
          allowLanAccess);
      });
  }

  disableExitNode(): Promise<ProductionCoordinatorResult> {
    return this.serializeLifecycle(
      async (): Promise<ProductionCoordinatorResult> => {
        return this.setExitNodePreferenceInternal('', false);
      });
  }

  setExitNodeLanAccess(
    allowLanAccess: boolean
  ): Promise<ProductionCoordinatorResult> {
    return this.serializeLifecycle(
      async (): Promise<ProductionCoordinatorResult> => {
        if (!this.isReadyAndBound()) {
          return this.recordRejected(
            ProductionCoordinatorResultCode.InvalidState,
            'Exit Node LAN access requires an active login generation');
        }
        const current: ExitNodeStateSnapshot =
          this.stateStore.snapshot().exitNode;
        if (current.selectedNodeId.length === 0) {
          return this.recordRejected(
            ProductionCoordinatorResultCode.ExitNodeFailed,
            'Select an Exit Node before changing LAN access');
        }
        return this.setExitNodePreferenceInternal(
          current.selectedNodeId,
          allowLanAccess);
      });
  }

  refreshOperationalState(): Promise<ProductionCoordinatorResult> {
    return this.serializeLifecycle(
      async (): Promise<ProductionCoordinatorResult> => {
        if (!this.isReadyAndBound()) {
          return this.recordRejected(
            ProductionCoordinatorResultCode.InvalidState,
            'Status refresh requires an active login generation');
        }
        if (!await this.refreshOperationalStateInternal()) {
          return this.recordRejected(
            ProductionCoordinatorResultCode.StatusRefreshFailed,
            'Tailscale operational state could not be refreshed');
        }
        return this.recordApplied(
          'Tailscale operational state was refreshed');
      });
  }

  stop(): Promise<ProductionCoordinatorResult> {
    return this.serializeLifecycle(
      async (): Promise<ProductionCoordinatorResult> => {
        return this.stopInternal();
      });
  }

  networkChanged(snapshot: NetworkSnapshot): void {
    this.latestNetworkValue = snapshot;
    const generation: number = this.generationValue;
    this.networkTail = this.networkTail.then(
      async (): Promise<void> => {
        if ((this.lifecycleValue !== ProductionLifecyclePhase.Ready &&
          this.lifecycleValue !== ProductionLifecyclePhase.StartingEngine) ||
          generation !== this.generationValue) {
          this.touch();
          return;
        }
        const routePolicy: PlatformVpnFlushResult =
          await this.vpnBroker.observePhysicalNetwork(
            generation,
            snapshot.available,
            snapshot.ipv6Available);
        this.touch();
        const signalled: boolean =
          await this.executeNativeAndFlush(
            generation,
            (): Promise<void> => {
              const physical: EnginePhysicalNetworkSnapshot = {
                available: snapshot.available,
                defaultRouteInterface:
                  snapshot.available ? snapshot.interfaceName : '',
                dnsServers:
                  snapshot.available ? snapshot.dnsServers : []
              };
              return this.engine.networkChanged(
                generation,
                physical);
            });
        if (!signalled || !routePolicy.accepted) {
          return;
        }
        this.networkPropagationGenerationValue = generation;
        if (this.loginGenerationBoundValue) {
          const applicationGeneration: number =
            this.stateStore.snapshot().engineGeneration;
          this.serializeLifecycle(async (): Promise<void> => {
            if (!this.operationalContextCurrent(
              generation,
              applicationGeneration)) {
              return;
            }
            const observed: boolean =
              await this.login.observeNetworkAvailable(
                snapshot.available);
            if (observed &&
              this.operationalContextCurrent(
                generation,
                applicationGeneration)) {
              await this.refreshOperationalStateInternal();
            }
            this.touch();
          }).then(
            (): void => {
            },
            (): void => {
            });
        }
        this.touch();
      },
      async (): Promise<void> => {
      });
  }

  async afterNativeOperation(generation: number): Promise<boolean> {
    if (generation !== this.generationValue ||
      generation <= 0) {
      return false;
    }
    if (this.lifecycleValue === ProductionLifecyclePhase.Stopping ||
      this.lifecycleValue === ProductionLifecyclePhase.Stopped ||
      this.lifecycleValue === ProductionLifecyclePhase.FailedClosed) {
      return false;
    }
    const flushed: PlatformVpnFlushResult =
      await this.vpnBroker.flushAfterNativeOperation(generation);
    if (flushed.accepted) {
      this.touch();
      return true;
    }
    await this.failClosedAfterPlatformFailure(
      generation,
      'Deferred VPN platform work failed');
    return false;
  }

  private async setExitNodePreferenceInternal(
    stableNodeId: string,
    allowLanAccess: boolean
  ): Promise<ProductionCoordinatorResult> {
    if (!this.isReadyAndBound()) {
      return this.recordRejected(
        ProductionCoordinatorResultCode.InvalidState,
        'Exit Node changes require an active login generation');
    }

    let candidates: ExitNodeCandidateSet;
    let patch: ExitNodePreferencePatch;
    let prefs: TailscalePrefsView;
    try {
      const status: TailscaleStatusView = await this.backend.status();
      prefs = await this.backend.prefs();
      candidates = this.exitNodeCandidates(status);
      patch = stableNodeId.length === 0 ?
        ExitNodeCandidateSet.deselectionPatch() :
        candidates.selectionPatch(stableNodeId, allowLanAccess);
    } catch (error) {
      return this.recordRejected(
        ProductionCoordinatorResultCode.ExitNodeFailed,
        stableNodeId.length === 0 ?
          'Exit Node disablement could not be prepared' :
          'The selected Exit Node is unavailable or invalid');
    }

    const samePendingRequest: boolean =
      this.exitNodePreferencePendingValue &&
      patch.ExitNodeID === this.requestedExitNodeIdValue &&
      patch.ExitNodeAllowLANAccess ===
        this.requestedExitNodeLanAccessValue;
    if (this.exitNodePreferencePendingValue &&
      !samePendingRequest) {
      return this.recordRejected(
        ProductionCoordinatorResultCode.ExitNodeFailed,
        'Another Exit Node change is awaiting protected route confirmation');
    }
    if (samePendingRequest ||
      (patch.ExitNodeID === prefs.exitNodeId &&
        patch.ExitNodeAllowLANAccess ===
          prefs.exitNodeAllowLanAccess)) {
      if (!await this.refreshOperationalStateInternal()) {
        return this.recordRejected(
          ProductionCoordinatorResultCode.StatusRefreshFailed,
          'The current Exit Node state could not be verified');
      }
      const existingExitNode: ExitNodeStateSnapshot =
        this.stateStore.snapshot().exitNode;
      if ((patch.ExitNodeID.length === 0 &&
        existingExitNode.state === ExitNodeState.Disabled) ||
        (patch.ExitNodeID.length > 0 &&
          (existingExitNode.state === ExitNodeState.Active ||
            ((!prefs.wantRunning || prefs.loggedOut) &&
              existingExitNode.state === ExitNodeState.Selecting)) &&
          existingExitNode.selectedNodeId === patch.ExitNodeID &&
          existingExitNode.allowLanAccess ===
            patch.ExitNodeAllowLANAccess)) {
        return this.recordNoChange(
          patch.ExitNodeID.length === 0 ?
            'Exit Node routing is already disabled' :
            existingExitNode.detail);
      }
      return this.recordRejected(
        ProductionCoordinatorResultCode.ExitNodeFailed,
        existingExitNode.state === ExitNodeState.Selecting ?
          'The existing Exit Node change is still awaiting protected route confirmation' :
          existingExitNode.detail);
    }
    if (this.liveVpnMutationRequiresDisconnect()) {
      return this.recordRejected(
        ProductionCoordinatorResultCode.ExitNodeFailed,
        'HarmonyOS API 21 cannot atomically replace live VPN routes; disconnect before changing Exit Node settings');
    }

    const previousExitNode: ExitNodeStateSnapshot =
      this.stateStore.snapshot().exitNode;
    this.cancelExitNodeConfirmationTimer();
    this.requestedExitNodeIdValue = patch.ExitNodeID;
    this.requestedExitNodeLanAccessValue =
      patch.ExitNodeAllowLANAccess;
    this.exitNodePreferencePendingValue = true;
    this.exitNodePreferenceDeadlineMsValue =
      this.clock.nowMs() + EXIT_NODE_CONFIRMATION_TIMEOUT_MS;
    this.applyDerivedPatch(
      ApplicationStatePatch.exitNodeOnly(
        new ExitNodeStateSnapshot(
          ExitNodeState.Selecting,
          patch.ExitNodeID,
          patch.ExitNodeAllowLANAccess,
          this.vpnBroker.snapshot().defaultRouteActive,
          false,
          this.exitNodeCandidateSnapshots(candidates),
          patch.ExitNodeID.length === 0 ?
            'Disabling Exit Node routing fail closed' :
            'Applying protected Exit Node routing',
          undefined)));
    this.touch();

    try {
      await this.backend.setExitNodePreference(
        patch.ExitNodeID,
        patch.ExitNodeAllowLANAccess);
      this.scheduleExitNodeConfirmation(
        this.generationValue,
        this.stateStore.snapshot().engineGeneration,
        this.exitNodePreferenceDeadlineMsValue);
    } catch (error) {
      const brokerFailedClosed: boolean =
        this.vpnBroker.snapshot().phase ===
          PlatformVpnPhase.FailedClosed ||
        this.lifecycleValue === ProductionLifecyclePhase.FailedClosed;
      const authoritativeRefreshed: boolean =
        !brokerFailedClosed &&
        await this.refreshOperationalStateInternal();
      if (!brokerFailedClosed && !authoritativeRefreshed) {
        this.requestedExitNodeIdValue =
          previousExitNode.selectedNodeId;
        this.requestedExitNodeLanAccessValue =
          previousExitNode.allowLanAccess;
        this.exitNodePreferencePendingValue = false;
        this.exitNodePreferenceDeadlineMsValue = 0;
        this.cancelExitNodeConfirmationTimer();
        this.applyDerivedPatch(
          ApplicationStatePatch.exitNodeOnly(previousExitNode));
      }
      this.synchronizePlatformAxes();
      this.touch();
      return this.recordRejected(
        ProductionCoordinatorResultCode.ExitNodeFailed,
        brokerFailedClosed ?
          'The Exit Node change failed and networking remains fail closed' :
          (authoritativeRefreshed ?
            'The Exit Node response failed; current backend state was reloaded without asserting success' :
            'The Exit Node change was rejected; the previous protected configuration remains active'));
    }

    if (!await this.refreshOperationalStateInternal()) {
      return this.recordRejected(
        ProductionCoordinatorResultCode.ExitNodeFailed,
        'The Exit Node preference changed, but protected routing could not be verified');
    }
    const exitNode: ExitNodeStateSnapshot =
      this.stateStore.snapshot().exitNode;
    if (patch.ExitNodeID.length === 0) {
      if (exitNode.state === ExitNodeState.Selecting) {
        return this.recordApplied(exitNode.detail);
      }
      if (exitNode.state !== ExitNodeState.Disabled) {
        return this.recordRejected(
          ProductionCoordinatorResultCode.ExitNodeFailed,
          'Exit Node disablement is not yet settled; networking remains fail closed');
      }
      return this.recordApplied('Exit Node routing is disabled');
    }
    if (exitNode.state === ExitNodeState.Selecting) {
      return this.recordApplied(exitNode.detail);
    }
    if (exitNode.state !== ExitNodeState.Active) {
      return this.recordRejected(
        ProductionCoordinatorResultCode.ExitNodeFailed,
        exitNode.detail);
    }
    return this.recordApplied(
      exitNode.dataPlaneHealthy ?
        'Exit Node routing is active on the protected data plane' :
        'Exit Node routing has not reached a healthy data plane');
  }

  private async refreshOperationalStateInternal(): Promise<boolean> {
    if (!this.isReadyAndBound()) {
      return false;
    }
    const nativeGeneration: number = this.generationValue;
    const applicationGeneration: number =
      this.stateStore.snapshot().engineGeneration;
    try {
      const loginRefreshed: boolean =
        await this.login.refreshCurrentState(false);
      if (!loginRefreshed ||
        !this.operationalContextCurrent(
          nativeGeneration,
          applicationGeneration)) {
        return false;
      }
      const status: TailscaleStatusView = await this.backend.status();
      if (!this.operationalContextCurrent(
        nativeGeneration,
        applicationGeneration)) {
        return false;
      }
      const prefs: TailscalePrefsView = await this.backend.prefs();
      if (!this.operationalContextCurrent(
        nativeGeneration,
        applicationGeneration)) {
        return false;
      }
      this.synchronizePlatformAxes();
      const candidates: ExitNodeCandidateSet =
        this.exitNodeCandidates(status);
      const vpn: PlatformVpnSnapshot = this.vpnBroker.snapshot();
      if (!this.exitNodePreferencePendingValue) {
        this.requestedExitNodeIdValue = prefs.exitNodeId;
        this.requestedExitNodeLanAccessValue =
          prefs.exitNodeAllowLanAccess;
      }
      const selectedCandidate: ExitNodeCandidate | undefined =
        candidates.find(this.requestedExitNodeIdValue);
      const backendReady: boolean =
        status.backendState === TailscaleBackendState.Running &&
        prefs.wantRunning &&
        !prefs.loggedOut;
      const physicalNetworkReady: boolean =
        this.latestNetworkValue.available &&
        this.latestNetworkValue.validated &&
        !this.latestNetworkValue.captivePortal;
      const platformSettled: boolean =
        vpn.phase !== PlatformVpnPhase.AwaitingTunAttach &&
        vpn.phase !== PlatformVpnPhase.AwaitingAtomicReplacement &&
        this.platformRequestsInFlightValue === 0 &&
        (!prefs.wantRunning ||
          prefs.loggedOut ||
          vpn.phase === PlatformVpnPhase.Running ||
          vpn.phase === PlatformVpnPhase.FailedClosed);
      const prefsConfirmed: boolean =
        prefs.exitNodeId === this.requestedExitNodeIdValue &&
        prefs.exitNodeAllowLanAccess ===
          this.requestedExitNodeLanAccessValue;
      const preferenceConfirmed: boolean =
        prefsConfirmed &&
        ((!prefs.wantRunning || prefs.loggedOut) ||
          status.selectedExitNodeId === this.requestedExitNodeIdValue);
      const routeConfirmed: boolean =
        !prefs.wantRunning || prefs.loggedOut ||
        (this.requestedExitNodeIdValue.length === 0 ?
          !vpn.defaultRouteActive :
          vpn.phase === PlatformVpnPhase.Running &&
            vpn.defaultRouteActive);
      if (this.exitNodePreferencePendingValue &&
        preferenceConfirmed &&
        routeConfirmed &&
        platformSettled) {
        this.exitNodePreferencePendingValue = false;
        this.exitNodePreferenceDeadlineMsValue = 0;
        this.cancelExitNodeConfirmationTimer();
      }
      const confirmationTimedOut: boolean =
        this.exitNodePreferencePendingValue &&
        (this.exitNodePreferenceDeadlineMsValue === 0 ||
          this.clock.nowMs() >=
            this.exitNodePreferenceDeadlineMsValue);
      const configurationSettled: boolean =
        !this.exitNodePreferencePendingValue ||
        confirmationTimedOut;
      const pathHealthy: boolean =
        selectedCandidate !== undefined &&
        selectedCandidate.online &&
        selectedCandidate.keyValid &&
        status.health.length === 0 &&
        backendReady &&
        physicalNetworkReady;
      const dataPlaneHealthy: boolean =
        vpn.phase === PlatformVpnPhase.Running &&
        vpn.engineTunAttached &&
        vpn.defaultRouteActive &&
        vpn.socketProtectionReady &&
        pathHealthy;
      const evidencePreferenceNodeId: string =
        preferenceConfirmed ?
          this.requestedExitNodeIdValue :
          (this.requestedExitNodeIdValue.length === 0 ?
            'unconfirmed-exit-node' : '');
      const activation: ExitNodeActivation =
        (!prefs.wantRunning || prefs.loggedOut) &&
          preferenceConfirmed ?
          new ExitNodeActivation(
            this.requestedExitNodeIdValue.length === 0 ?
              ExitNodeActivationState.Disabled :
              ExitNodeActivationState.Selecting,
            this.requestedExitNodeIdValue,
            false,
            this.requestedExitNodeIdValue.length === 0 ?
              'Exit Node is disabled while disconnected' :
              'Exit Node preference is saved; reconnect to activate protected routing',
            ExitNodeRecoveryAction.None) :
          ExitNodeActivationPolicy.evaluate(
            candidates,
            new ExitNodeActivationEvidence(
              this.requestedExitNodeIdValue,
              evidencePreferenceNodeId,
              vpn.phase === PlatformVpnPhase.Running,
              vpn.defaultRouteActive,
              vpn.socketProtectionReady,
              pathHealthy,
              dataPlaneHealthy,
              platformSettled && configurationSettled,
              false));
      this.applyDerivedPatch(
        ApplicationStatePatch.exitNodeOnly(
          new ExitNodeStateSnapshot(
            TailscaleApplicationCoordinator.exitNodeState(
              activation.state),
            activation.selectedNodeId,
            this.requestedExitNodeLanAccessValue,
            vpn.defaultRouteActive,
            dataPlaneHealthy,
            this.exitNodeCandidateSnapshots(candidates),
            activation.detail,
            undefined)));
      this.touch();
      return true;
    } catch (error) {
      const currentExitNode: ExitNodeStateSnapshot =
        this.stateStore.snapshot().exitNode;
      if (this.exitNodePreferencePendingValue &&
        this.exitNodePreferenceDeadlineMsValue === 0) {
        this.applyDerivedPatch(
          ApplicationStatePatch.exitNodeOnly(
            new ExitNodeStateSnapshot(
              ExitNodeState.ErrorFailClosed,
              this.requestedExitNodeIdValue,
              this.requestedExitNodeLanAccessValue,
              currentExitNode.defaultRouteApplied,
              false,
              currentExitNode.candidates,
              'Exit Node confirmation timed out and backend state could not be verified',
              currentExitNode.error)));
      } else if (currentExitNode.state === ExitNodeState.Active) {
        this.applyDerivedPatch(
          ApplicationStatePatch.exitNodeOnly(
            new ExitNodeStateSnapshot(
              ExitNodeState.DegradedFailClosed,
              currentExitNode.selectedNodeId,
              currentExitNode.allowLanAccess,
              currentExitNode.defaultRouteApplied,
              false,
              currentExitNode.candidates,
              'Exit Node health could not be refreshed; routing is not asserted healthy',
              currentExitNode.error)));
      }
      this.synchronizePlatformAxes();
      this.touch();
      return false;
    }
  }

  private exitNodeCandidates(
    status: TailscaleStatusView
  ): ExitNodeCandidateSet {
    const sourceValues: ExitNodeSource[] = [];
    const views: TailscaleExitNodeCandidateView[] =
      status.exitNodes;
    for (let index: number = 0; index < views.length; index += 1) {
      const view: TailscaleExitNodeCandidateView = views[index];
      const source: ExitNodeSource = {
        stableNodeId: view.stableNodeId,
        displayName: view.displayName,
        dnsName: view.dnsName,
        online: view.online,
        keyValid: view.keyValid,
        exitNodeCapable: true,
        suggested: view.suggested,
        addresses: view.addresses
      };
      sourceValues.push(source);
    }
    return ExitNodeCandidateSet.fromSources(sourceValues);
  }

  private exitNodeCandidateSnapshots(
    candidates: ExitNodeCandidateSet
  ): ExitNodeCandidateSnapshot[] {
    const result: ExitNodeCandidateSnapshot[] = [];
    const values: ExitNodeCandidate[] = candidates.candidates;
    for (let index: number = 0; index < values.length; index += 1) {
      const candidate: ExitNodeCandidate = values[index];
      result.push(new ExitNodeCandidateSnapshot(
        candidate.stableNodeId,
        candidate.displayName,
        candidate.dnsName,
        candidate.online,
        candidate.keyValid,
        candidate.suggested,
        candidate.addresses));
    }
    return result;
  }

  private synchronizePlatformAxes(): void {
    if (!this.loginGenerationBoundValue) {
      this.lastPlatformAxesFingerprintValue = '';
      return;
    }
    const current: ApplicationStateSnapshot = this.stateStore.snapshot();
    if (current.engineGeneration <= 0 ||
      current.vpnGeneration <= 0) {
      return;
    }
    const platform: PlatformVpnSnapshot = this.vpnBroker.snapshot();
    const coordinatorFailedClosed: boolean =
      this.lifecycleValue === ProductionLifecyclePhase.FailedClosed ||
      this.failureTeardownRunning;
    let effectivePlatformPhase: PlatformVpnPhase = platform.phase;
    if (this.role === ProductionCoordinatorRole.Authentication &&
      !coordinatorFailedClosed) {
      effectivePlatformPhase = PlatformVpnPhase.Unprepared;
    } else if (coordinatorFailedClosed) {
      effectivePlatformPhase = PlatformVpnPhase.FailedClosed;
    } else if (this.lifecycleValue === ProductionLifecyclePhase.Stopping) {
      effectivePlatformPhase = PlatformVpnPhase.DisconnectPending;
    } else if (this.lifecycleValue === ProductionLifecyclePhase.Stopped) {
      effectivePlatformPhase = PlatformVpnPhase.Unprepared;
    }
    let vpnState: VpnConnectionState;
    switch (effectivePlatformPhase) {
      case PlatformVpnPhase.AwaitingTunAttach:
        vpnState = VpnConnectionState.Starting;
        break;
      case PlatformVpnPhase.Running:
        vpnState = VpnConnectionState.Running;
        break;
      case PlatformVpnPhase.AwaitingAtomicReplacement:
        vpnState = VpnConnectionState.Reconfiguring;
        break;
      case PlatformVpnPhase.DisconnectPending:
        vpnState = VpnConnectionState.Stopping;
        break;
      case PlatformVpnPhase.FailedClosed:
        vpnState = VpnConnectionState.ErrorFailClosed;
        break;
      default:
        vpnState = VpnConnectionState.Stopped;
        break;
    }
    const authorizationGranted: boolean =
      this.role === ProductionCoordinatorRole.Vpn &&
      platform.tunFd >= 0;
    const failClosed: boolean =
      coordinatorFailedClosed ||
      platform.phase === PlatformVpnPhase.AwaitingTunAttach ||
      platform.phase === PlatformVpnPhase.AwaitingAtomicReplacement ||
      platform.phase === PlatformVpnPhase.FailedClosed;
    const vpn: VpnStateSnapshot = new VpnStateSnapshot(
      vpnState,
      current.vpnGeneration,
      authorizationGranted,
      coordinatorFailedClosed ? false : platform.engineTunAttached,
      coordinatorFailedClosed ||
        this.role === ProductionCoordinatorRole.Authentication ?
        false : platform.socketProtectionReady,
      failClosed,
      coordinatorFailedClosed ?
        this.detailValue :
        (this.role === ProductionCoordinatorRole.Authentication ?
          'Account authentication is ready; VPN is disconnected' :
          platform.detail),
        undefined);
    let engine: EngineStateSnapshot | undefined = undefined;
    if (coordinatorFailedClosed) {
      engine = new EngineStateSnapshot(
        EngineState.Error,
        current.engineGeneration,
        false,
        this.detailValue,
        undefined);
    } else if (this.lifecycleValue === ProductionLifecyclePhase.Stopping) {
      engine = new EngineStateSnapshot(
        EngineState.Stopping,
        current.engineGeneration,
        false,
        this.detailValue,
        undefined);
    } else if (this.lifecycleValue === ProductionLifecyclePhase.Stopped) {
      engine = new EngineStateSnapshot(
        EngineState.Stopped,
        current.engineGeneration,
        false,
        this.detailValue,
        undefined);
    }

    let networkState: NetworkState = NetworkState.Offline;
    if (this.latestNetworkValue.available) {
      networkState = this.latestNetworkValue.validated ?
        NetworkState.Available : NetworkState.Degraded;
    }
    const network: NetworkStateSnapshot =
      new NetworkStateSnapshot(
        networkState,
        this.latestNetworkValue.bearer,
        this.latestNetworkValue.ipv4Available,
        this.latestNetworkValue.ipv6Available,
        this.latestNetworkValue.metered,
        this.latestNetworkValue.captivePortal,
        this.latestNetworkValue.available ?
          (this.latestNetworkValue.validated ?
            'Physical Internet network is available' :
            'Physical network is present but not validated') :
          'No physical Internet network is available',
        undefined);
    const fingerprint: string = [
      this.lifecycleValue,
      this.role,
      platform.phase,
      platform.generation.toString(),
      platform.tunFd.toString(),
      platform.engineTunAttached.toString(),
      platform.defaultRouteActive.toString(),
      platform.socketProtectionReady.toString(),
      platform.liveReplacementSupported.toString(),
      this.latestNetworkValue.available.toString(),
      this.latestNetworkValue.validated.toString(),
      this.latestNetworkValue.bearer,
      this.latestNetworkValue.ipv4Available.toString(),
      this.latestNetworkValue.ipv6Available.toString(),
      this.latestNetworkValue.metered.toString(),
      this.latestNetworkValue.captivePortal.toString(),
      current.engineGeneration.toString(),
      current.vpnGeneration.toString(),
      engine === undefined ?
        current.engine.state : engine.state,
      engine === undefined ?
        current.engine.platformReady.toString() :
        engine.platformReady.toString(),
      coordinatorFailedClosed ||
        this.lifecycleValue === ProductionLifecyclePhase.Stopping ||
        this.lifecycleValue === ProductionLifecyclePhase.Stopped ?
        this.detailValue : ''
    ].join('|');
    if (fingerprint === this.lastPlatformAxesFingerprintValue) {
      return;
    }
    this.lastPlatformAxesFingerprintValue = fingerprint;
    this.applyDerivedPatch(
      new ApplicationStatePatch(
        engine,
        undefined,
        vpn,
        undefined,
        network,
        undefined,
        undefined,
        undefined));
  }

  private applyDerivedPatch(patch: ApplicationStatePatch): void {
    const current: ApplicationStateSnapshot = this.stateStore.snapshot();
    if (current.engineGeneration <= 0) {
      return;
    }
    this.derivedEventSequenceValue += 1;
    this.stateStore.applyEngineEvent(
      new AsyncOperationContext(
        current.engineGeneration,
        current.vpnGeneration,
        'platform-state-' +
          this.derivedEventSequenceValue.toString(),
        false,
        this.clock.nowMs(),
        ErrorOrigin.Platform),
      patch);
  }

  private static exitNodeState(
    state: ExitNodeActivationState
  ): ExitNodeState {
    switch (state) {
      case ExitNodeActivationState.Selecting:
        return ExitNodeState.Selecting;
      case ExitNodeActivationState.Active:
        return ExitNodeState.Active;
      case ExitNodeActivationState.DegradedFailClosed:
        return ExitNodeState.DegradedFailClosed;
      case ExitNodeActivationState.ErrorFailClosed:
        return ExitNodeState.ErrorFailClosed;
      default:
        return ExitNodeState.Disabled;
    }
  }

  private async initializeInternal(
    stateDirectory: string
  ): Promise<ProductionCoordinatorResult> {
    if (this.lifecycleValue === ProductionLifecyclePhase.Ready) {
      return this.recordNoChange(
        'Production Tailscale integration is already ready');
    }
    if (this.lifecycleValue !== ProductionLifecyclePhase.New &&
      this.lifecycleValue !== ProductionLifecyclePhase.Stopped) {
      return this.recordRejected(
        ProductionCoordinatorResultCode.InvalidState,
        'Production integration cannot initialize from its current state');
    }
    if (!TailscaleApplicationCoordinator.validStateDirectory(
      stateDirectory)) {
      return this.recordRejected(
        ProductionCoordinatorResultCode.InvalidStateDirectory,
        'The engine state-directory path is invalid');
    }

    this.lifecycleValue = ProductionLifecyclePhase.PrimingPlatform;
    this.resetCleanupTracking();
    this.detailValue =
      'Registering handlers and priming mandatory platform services';
    this.lastResultCodeValue = ProductionCoordinatorResultCode.NoChange;
    this.touch();
    try {
      this.registerHandlersOnce();
    } catch (error) {
      this.lifecycleValue = ProductionLifecyclePhase.FailedClosed;
      return this.recordRejected(
        ProductionCoordinatorResultCode.HandlerRegistrationFailed,
        'Native event or platform handler registration failed');
    }
    if (!this.secureStore.isAvailable()) {
      this.lifecycleValue = ProductionLifecyclePhase.FailedClosed;
      return this.recordRejected(
        ProductionCoordinatorResultCode.SecureStoreUnavailable,
        'HUKS-backed Tailscale state storage is unavailable');
    }
    const primed: PlatformVpnFlushResult =
      await this.vpnBroker.primeProtectionContext();
    if (!primed.accepted) {
      this.lifecycleValue = ProductionLifecyclePhase.FailedClosed;
      return this.recordRejected(
        ProductionCoordinatorResultCode.ProtectionUnavailable,
        'Mandatory pre-TUN socket protection could not be prepared');
    }

    let generation: number;
    try {
      generation = await this.engine.create(stateDirectory);
    } catch (error) {
      await this.vpnBroker.releaseAfterEngineDetached(0);
      this.lifecycleValue = ProductionLifecyclePhase.FailedClosed;
      return this.recordRejected(
        ProductionCoordinatorResultCode.EngineCreateFailed,
        'The native Tailscale engine could not be created');
    }
    this.generationValue = generation;
    this.lifecycleValue =
      ProductionLifecyclePhase.CreatedPlatformNotReady;
    const bound: PlatformVpnFlushResult =
      this.vpnBroker.bindGeneration(generation);
    if (!bound.accepted) {
      await this.stopFailedInitialization(
        ProductionCoordinatorResultCode.GenerationMismatch);
      return this.recordRejected(
        ProductionCoordinatorResultCode.GenerationMismatch,
        'VPN platform services rejected the native generation');
    }
    await this.vpnBroker.observePhysicalNetwork(
      generation,
      this.latestNetworkValue.available,
      this.latestNetworkValue.ipv6Available);
    this.touch();

    this.platformRequestsEnabled = true;
    try {
      await this.engine.setPlatformReady(generation, true);
      this.platformReadyValue = true;
    } catch (error) {
      this.platformRequestsEnabled = false;
      await this.stopFailedInitialization(
        ProductionCoordinatorResultCode.PlatformReadinessFailed);
      return this.recordRejected(
        ProductionCoordinatorResultCode.PlatformReadinessFailed,
        'The native engine rejected mandatory platform readiness');
    }

    this.lifecycleValue = ProductionLifecyclePhase.StartingEngine;
    this.detailValue =
      'Starting the engine with socket protection already active';
    this.touch();
    const started: boolean =
      await this.executeNativeAndFlush(
        generation,
        (): Promise<void> => {
          return this.engine.start(generation);
        });
    if (!started) {
      if (!this.isFailedClosedLifecycle()) {
        await this.stopFailedInitialization(
          ProductionCoordinatorResultCode.EngineStartFailed);
      }
      return this.recordRejected(
        ProductionCoordinatorResultCode.EngineStartFailed,
        'The native Tailscale backend did not start');
    }

    try {
      await this.engine.watchNotifications(generation, true);
      this.notificationWatchValue = true;
    } catch (error) {
      await this.stopFailedInitialization(
        ProductionCoordinatorResultCode.NotificationWatchFailed);
      return this.recordRejected(
        ProductionCoordinatorResultCode.NotificationWatchFailed,
        'Engine notification watching could not start');
    }
    try {
      await this.networkMonitor.start();
    } catch (error) {
      await this.stopFailedInitialization(
        ProductionCoordinatorResultCode.NetworkMonitorFailed);
      return this.recordRejected(
        ProductionCoordinatorResultCode.NetworkMonitorFailed,
        'Physical-network monitoring could not start');
    }
    await this.networkTail;
    if (this.networkPropagationGenerationValue !== generation ||
      this.isFailedClosedLifecycle()) {
      await this.stopFailedInitialization(
        ProductionCoordinatorResultCode.NetworkMonitorFailed);
      return this.recordRejected(
        ProductionCoordinatorResultCode.NetworkMonitorFailed,
        'Initial physical interface and DNS state did not reach the engine');
    }

    this.lifecycleValue = ProductionLifecyclePhase.Ready;
    this.detailValue =
      'Production engine is ready; notification watching precedes login';
    return this.recordApplied(this.detailValue);
  }

  private registerHandlersOnce(): void {
    if (this.handlersRegistered) {
      return;
    }
    this.engine.registerEventHandler((event: EngineEvent): void => {
      this.receiveEngineEvent(event);
    });
    this.engine.registerPlatformRequestHandler(
      (request: PlatformRequest): void => {
        this.receivePlatformRequest(request);
      });
    this.handlersRegistered = true;
  }

  private receiveEngineEvent(event: EngineEvent): void {
    this.nativeEventCountValue += 1;
    if (event.generation !== this.generationValue ||
      event.generation <= 0) {
      this.staleEventCountValue += 1;
      this.touch();
      return;
    }
    if (event.type === 'log') {
      // Native log text is intentionally not copied into application state.
      // It may contain user or control-plane metadata even after Go redaction.
      return;
    }
    if (!this.loginGenerationBoundValue ||
      this.lifecycleValue !== ProductionLifecyclePhase.Ready) {
      this.touch();
      return;
    }
    const generation: number = event.generation;
    const applicationGeneration: number =
      this.stateStore.snapshot().engineGeneration;
    const payload: Uint8Array =
      TailscaleApplicationCoordinator.normalizeNotificationGeneration(
        event.payload,
        applicationGeneration);
    this.notificationTail = this.notificationTail.then(
      async (): Promise<void> => {
        if (generation !== this.generationValue ||
          this.lifecycleValue !== ProductionLifecyclePhase.Ready ||
          !this.loginGenerationBoundValue ||
          payload.length === 0) {
          return;
        }
        this.serializeLifecycle(async (): Promise<void> => {
          if (!this.operationalContextCurrent(
            generation,
            applicationGeneration)) {
            return;
          }
          const handled: boolean =
            await this.login.handleNotification(
              payload,
              this.foregroundValue);
          if (!handled &&
            this.operationalContextCurrent(
              generation,
              applicationGeneration) &&
            this.stateStore.snapshot().authentication.state ===
              AuthenticationState.Error &&
            this.role === ProductionCoordinatorRole.Vpn) {
            await this.failClosedAfterPlatformFailure(
              generation,
              'Authentication notification failed before reauthentication ' +
                'could continue safely');
            return;
          }
          if (handled &&
            this.operationalContextCurrent(
              generation,
              applicationGeneration)) {
            await this.refreshOperationalStateInternal();
          }
          this.touch();
        }).then(
          (): void => {
          },
          (): void => {
          });
      },
      async (): Promise<void> => {
      });
  }

  private receivePlatformRequest(request: PlatformRequest): void {
    if (!this.platformRequestsEnabled ||
      request.generation !== this.generationValue ||
      request.generation <= 0 ||
      this.lifecycleValue === ProductionLifecyclePhase.Stopping ||
      this.lifecycleValue === ProductionLifecyclePhase.Stopped ||
      this.lifecycleValue === ProductionLifecyclePhase.FailedClosed) {
      this.engine.completePlatformRequest(
        request.id,
        EngineResultCode.Cancelled);
      return;
    }

    this.platformRequestsInFlightValue += 1;
    this.touch();
    this.dispatchPlatformRequest(request).then(
      (reply: PlatformDispatchReply): void => {
        let completed: boolean;
        if (reply.value.length === 0) {
          completed = this.engine.completePlatformRequest(
            request.id,
            reply.resultCode);
        } else {
          completed = this.engine.completePlatformRequest(
            request.id,
            reply.resultCode,
            reply.value);
        }
        this.receivePlatformRequestCompletion(
          request,
          reply.resultCode,
          completed);
      },
      (): void => {
        const completed: boolean =
          this.engine.completePlatformRequest(
          request.id,
          EngineResultCode.SystemError);
        this.receivePlatformRequestCompletion(
          request,
          EngineResultCode.SystemError,
          completed);
      }).finally((): void => {
        this.platformRequestsInFlightValue -= 1;
        if (this.platformRequestsInFlightValue === 0) {
          const waiters: Array<() => void> =
            this.platformIdleWaiters.splice(
              0,
              this.platformIdleWaiters.length);
          for (let index: number = 0; index < waiters.length; index += 1) {
            waiters[index]();
          }
        }
        if (this.teardownRequested &&
          this.engineDetachedConfirmed) {
          this.scheduleVpnRelease(request.generation);
        }
        this.touch();
      });
  }

  private receivePlatformRequestCompletion(
    request: PlatformRequest,
    resultCode: EngineResultCode,
    completed: boolean
  ): void {
    if (request.type !== 'vpnReconfigure') {
      if (TailscaleApplicationCoordinator.platformRequestFailed(
        request,
        resultCode,
        completed)) {
        this.schedulePlatformFailure(
          request.generation,
          request.type === 'protectSocket' ?
            'Mandatory outer-socket protection failed' :
            'HUKS-backed Tailscale state access failed');
      }
      return;
    }

    const disposition: PlatformRequestCompletionDisposition =
      this.vpnBroker.platformRequestCompletion(
        request.generation,
        request.id,
        completed);
    if (!completed ||
      disposition ===
        PlatformRequestCompletionDisposition.ExpiredFailClosed) {
      this.schedulePlatformFailure(
        request.generation,
        'VPN platform acknowledgement expired after OS configuration');
      return;
    }
    if (disposition ===
      PlatformRequestCompletionDisposition.Accepted) {
      this.schedulePlatformFlush(request.generation);
      return;
    }
    if (resultCode !== EngineResultCode.Ok) {
      this.schedulePlatformFailure(
        request.generation,
        'The native VPN configuration request failed');
    }
  }

  /**
   * Reconfiguration can originate from a LocalBackend background goroutine,
   * after the ArkTS call that started the backend has already returned. Queue
   * the deferred TUN work after acknowledging Go; the broker is serialized, so
   * an explicit caller's normal afterNativeOperation flush remains idempotent.
   */
  private schedulePlatformFlush(generation: number): void {
    this.serializeLifecycle(async (): Promise<void> => {
      if (this.ignorePlatformFollowUp(generation)) {
        return;
      }
      try {
        await this.afterNativeOperation(generation);
      } catch (error) {
        await this.failClosedAfterPlatformFailure(
          generation,
          'Deferred background VPN platform work failed');
      }
    }).then(
      (): void => {
      },
      (): void => {
        this.failureTeardownRunning = false;
        this.touch();
      });
  }

  /**
   * Socket and secure-state callbacks can also arrive without an enclosing
   * ArkTS native operation. Complete the callback first, then serialize full
   * engine teardown while retaining the OS VPN as a fail-closed capture.
   */
  private schedulePlatformFailure(
    generation: number,
    detail: string
  ): void {
    this.serializeLifecycle(async (): Promise<void> => {
      if (this.ignorePlatformFollowUp(generation)) {
        return;
      }
      await this.failClosedAfterPlatformFailure(generation, detail);
    }).then(
      (): void => {
      },
      (): void => {
        this.failureTeardownRunning = false;
        this.touch();
      });
  }

  private ignorePlatformFollowUp(generation: number): boolean {
    return this.teardownRequested ||
      generation !== this.generationValue ||
      generation <= 0 ||
      this.lifecycleValue === ProductionLifecyclePhase.Stopping ||
      this.lifecycleValue === ProductionLifecyclePhase.Stopped ||
      this.lifecycleValue === ProductionLifecyclePhase.FailedClosed;
  }

  private static platformRequestFailed(
    request: PlatformRequest,
    resultCode: EngineResultCode,
    completed: boolean
  ): boolean {
    if (!completed) {
      return true;
    }
    if (request.type === 'protectSocket') {
      return resultCode !== EngineResultCode.Ok;
    }
    if (request.type === 'secureStoreGet' &&
      resultCode === EngineResultCode.InvalidState) {
      // A missing key is the StateStore contract for a first installation.
      return false;
    }
    if (request.type === 'secureStoreSet' ||
      request.type === 'secureStoreGet' ||
      request.type === 'secureStoreDelete') {
      return resultCode !== EngineResultCode.Ok;
    }
    return false;
  }

  private async dispatchPlatformRequest(
    request: PlatformRequest
  ): Promise<PlatformDispatchReply> {
    switch (request.type) {
      case 'protectSocket':
        return new PlatformDispatchReply(
          await this.vpnBroker.protectSocket(
            request.generation,
            request.socketFd));
      case 'vpnReconfigure':
        return new PlatformDispatchReply(
          await this.vpnBroker.reconfigure(
            request.generation,
            request.routerConfig,
            request.dnsConfig,
            request.id));
      case 'secureStoreSet':
        return new PlatformDispatchReply(
          await this.secureStore.set(
            request.key,
            request.value));
      case 'secureStoreGet':
        const getReply: SecureStorePlatformReply =
          await this.secureStore.get(request.key);
        return new PlatformDispatchReply(
          getReply.resultCode,
          getReply.value);
      case 'secureStoreDelete':
        return new PlatformDispatchReply(
          await this.secureStore.delete(request.key));
      default:
        return new PlatformDispatchReply(
          EngineResultCode.NotSupported);
    }
  }

  private async executeNativeAndFlush(
    generation: number,
    operation: () => Promise<void>
  ): Promise<boolean> {
    let operationAccepted: boolean = true;
    try {
      await operation();
    } catch (error) {
      operationAccepted = false;
    }
    const platformAccepted: boolean =
      await this.afterNativeOperation(generation);
    return operationAccepted && platformAccepted;
  }

  private async stopInternal(): Promise<ProductionCoordinatorResult> {
    if (this.lifecycleValue === ProductionLifecyclePhase.New ||
      this.lifecycleValue === ProductionLifecyclePhase.Stopped) {
      this.lifecycleValue = ProductionLifecyclePhase.Stopped;
      return this.recordNoChange(
        'Production Tailscale integration is already stopped');
    }
    const generation: number = this.generationValue;
    this.lifecycleValue = ProductionLifecyclePhase.Stopping;
    this.clearExitNodePreferenceTracking();
    this.teardownRequested = true;
    this.platformRequestsEnabled = false;
    this.detailValue =
      'Stopping notifications and network callbacks before engine teardown';
    this.touch();

    await this.awaitVoidBounded(this.networkMonitor.stop());
    await this.awaitBooleanBounded(
      this.waitForPlatformIdle().then((): boolean => true),
      CLEANUP_WAIT_BOUND_MS);
    await this.awaitVoidBounded(this.notificationTail);
    await this.awaitVoidBounded(this.networkTail);

    if (generation <= 0) {
      this.engineDetachedConfirmed = true;
      this.engineStoppedConfirmed = true;
      this.engineDestroyedConfirmed = true;
      await this.awaitVpnReleaseBounded(0);
      if (this.vpnReleasedConfirmed) {
        this.clearStoppedState();
        return this.recordApplied(
          'Production integration stopped before engine creation');
      }
      return this.recordCleanupIncomplete();
    }

    if (this.notificationWatchValue) {
      const disabled: boolean =
        await this.awaitBooleanBounded(
          this.engine.watchNotifications(generation, false).then(
            (): boolean => {
              this.notificationWatchValue = false;
              this.touch();
              return true;
            },
            (): boolean => false),
          CLEANUP_WAIT_BOUND_MS);
      if (!disabled) {
        this.detailValue =
          'Notification cancellation is pending during bounded teardown';
      }
    }

    await this.awaitBooleanBounded(
      this.schedulePlatformDisable(generation),
      CLEANUP_WAIT_BOUND_MS);
    if (this.engineDetachedConfirmed) {
      await this.awaitVpnReleaseBounded(generation);
    }
    await this.awaitBooleanBounded(
      this.scheduleEngineStop(generation),
      CLEANUP_WAIT_BOUND_MS);
    if (this.engineDetachedConfirmed &&
      !this.vpnReleasedConfirmed) {
      await this.awaitVpnReleaseBounded(generation);
    }
    await this.awaitBooleanBounded(
      this.scheduleEngineDestroy(generation),
      CLEANUP_WAIT_BOUND_MS);
    if (this.engineDetachedConfirmed &&
      !this.vpnReleasedConfirmed) {
      await this.awaitVpnReleaseBounded(generation);
    }

    if (!this.engineStoppedConfirmed ||
      !this.engineDestroyedConfirmed ||
      !this.vpnReleasedConfirmed) {
      return this.recordCleanupIncomplete();
    }

    this.clearStoppedState();
    return this.recordApplied(
      'Notifications stopped, engine TUN detached, VPN destroyed, and engine released');
  }

  private async stopFailedInitialization(
    code: ProductionCoordinatorResultCode
  ): Promise<void> {
    this.lastResultCodeValue = code;
    await this.stopInternal();
    this.lifecycleValue = ProductionLifecyclePhase.FailedClosed;
  }

  private async failClosedAfterPlatformFailure(
    generation: number,
    detail: string
  ): Promise<void> {
    if (this.failureTeardownRunning ||
      generation !== this.generationValue ||
      generation <= 0) {
      return;
    }
    this.failureTeardownRunning = true;
    this.lifecycleValue = ProductionLifecyclePhase.FailedClosed;
    this.platformRequestsEnabled = false;
    this.lastResultCodeValue =
      ProductionCoordinatorResultCode.CleanupFailed;
    this.detailValue = detail;
    this.touch();
    try {
      await this.awaitVoidBounded(this.networkMonitor.stop());
    } catch (error) {
    }
    if (this.notificationWatchValue) {
      await this.awaitBooleanBounded(
        this.engine.watchNotifications(generation, false).then(
          (): boolean => {
            this.notificationWatchValue = false;
            this.touch();
            return true;
          },
          (): boolean => false),
        CLEANUP_WAIT_BOUND_MS);
    }
    await this.awaitBooleanBounded(
      this.schedulePlatformDisable(generation),
      CLEANUP_WAIT_BOUND_MS);
    await this.awaitBooleanBounded(
      this.scheduleEngineStop(generation),
      CLEANUP_WAIT_BOUND_MS);
    await this.awaitBooleanBounded(
      this.scheduleEngineDestroy(generation),
      CLEANUP_WAIT_BOUND_MS);
    // Internal failures retain the active HarmonyOS VPN capture. Releasing it
    // here would restore ordinary physical routing and turn a route/protect
    // failure into a cleartext fail-open. Only stop() or an explicit user
    // disconnect authorizes OS VPN destruction.
    if (!this.engineDestroyedConfirmed) {
      this.detailValue =
        'Fail-closed engine teardown is incomplete and remains retryable';
    } else {
      this.detailValue =
        'Engine stopped; HarmonyOS VPN capture is retained fail closed';
    }
    this.failureTeardownRunning = false;
    this.touch();
  }

  private clearStoppedState(): void {
    this.lifecycleValue = ProductionLifecyclePhase.Stopped;
    this.detailValue = 'Production engine and VPN are stopped';
    this.synchronizePlatformAxes();
    this.generationValue = 0;
    this.platformReadyValue = false;
    this.notificationWatchValue = false;
    this.loginGenerationBoundValue = false;
    this.requestedExitNodeIdValue = '';
    this.requestedExitNodeLanAccessValue = false;
    this.exitNodePreferencePendingValue = false;
    this.exitNodePreferenceDeadlineMsValue = 0;
    this.lastPlatformAxesFingerprintValue = '';
    this.platformRequestsEnabled = false;
    this.failureTeardownRunning = false;
    this.resetCleanupTracking();
  }

  private waitForPlatformIdle(): Promise<void> {
    if (this.platformRequestsInFlightValue === 0) {
      return Promise.resolve();
    }
    return new Promise<void>((resolve: () => void): void => {
      this.platformIdleWaiters.push(resolve);
    });
  }

  private schedulePlatformDisable(generation: number): Promise<boolean> {
    if (this.engineDetachedConfirmed || !this.platformReadyValue) {
      if (!this.platformReadyValue) {
        this.engineDetachedConfirmed = true;
      }
      return Promise.resolve(this.engineDetachedConfirmed);
    }
    const existing: Promise<boolean> | undefined =
      this.platformDisablePromise;
    if (existing !== undefined) {
      return existing;
    }
    const pending: Promise<boolean> =
      this.engine.setPlatformReady(generation, false).then(
        (): boolean => {
          this.engineDetachedConfirmed = true;
          this.platformReadyValue = false;
          this.platformDisablePromise = undefined;
          this.touch();
          return true;
        },
        (): boolean => {
          this.platformDisablePromise = undefined;
          return false;
        });
    this.platformDisablePromise = pending;
    return pending;
  }

  private scheduleEngineStop(generation: number): Promise<boolean> {
    if (this.engineStoppedConfirmed) {
      return Promise.resolve(true);
    }
    const existing: Promise<boolean> | undefined =
      this.engineStopPromise;
    if (existing !== undefined) {
      return existing;
    }
    const pending: Promise<boolean> =
      this.engine.stop(generation).then(
        (): boolean => {
          this.engineDetachedConfirmed = true;
          this.engineStoppedConfirmed = true;
          this.engineStopPromise = undefined;
          this.touch();
          return true;
        },
        (): boolean => {
          this.engineStopPromise = undefined;
          return false;
        });
    this.engineStopPromise = pending;
    return pending;
  }

  private scheduleEngineDestroy(generation: number): Promise<boolean> {
    if (this.engineDestroyedConfirmed) {
      return Promise.resolve(true);
    }
    const existing: Promise<boolean> | undefined =
      this.engineDestroyPromise;
    if (existing !== undefined) {
      return existing;
    }
    const pending: Promise<boolean> =
      this.engine.destroy(generation).then(
        (): boolean => {
          this.engineDetachedConfirmed = true;
          this.engineStoppedConfirmed = true;
          this.engineDestroyedConfirmed = true;
          this.platformReadyValue = false;
          this.engineDestroyPromise = undefined;
          this.touch();
          return true;
        },
        (): boolean => {
          this.engineDestroyPromise = undefined;
          return false;
        });
    this.engineDestroyPromise = pending;
    return pending;
  }

  private scheduleVpnRelease(
    generation: number
  ): Promise<PlatformVpnFlushResult> {
    if (this.vpnReleasedConfirmed) {
      return Promise.resolve(
        PlatformVpnFlushResult.success(
          'VPN resources are already released'));
    }
    const existing:
      Promise<PlatformVpnFlushResult> | undefined =
      this.vpnReleasePromise;
    if (existing !== undefined) {
      return existing;
    }
    const pending: Promise<PlatformVpnFlushResult> =
      this.vpnBroker.releaseAfterEngineDetached(generation).then(
        (result: PlatformVpnFlushResult): PlatformVpnFlushResult => {
          this.vpnReleasedConfirmed = result.accepted;
          this.vpnReleasePromise = undefined;
          this.touch();
          return result;
        },
        (): PlatformVpnFlushResult => {
          this.vpnReleasePromise = undefined;
          return PlatformVpnFlushResult.failed(
            PlatformVpnFailureCode.CleanupFailed,
            'VPN release promise rejected');
        });
    this.vpnReleasePromise = pending;
    return pending;
  }

  private async awaitVpnReleaseBounded(generation: number): Promise<boolean> {
    const result: PlatformVpnFlushResult | undefined =
      await this.awaitResultBounded(
        this.scheduleVpnRelease(generation),
        CLEANUP_WAIT_BOUND_MS);
    return result?.accepted ?? false;
  }

  private awaitVoidBounded(operation: Promise<void>): Promise<boolean> {
    return this.awaitBooleanBounded(
      operation.then(
        (): boolean => true,
        (): boolean => false),
      CLEANUP_WAIT_BOUND_MS);
  }

  private awaitBooleanBounded(
    operation: Promise<boolean>,
    timeoutMs: number
  ): Promise<boolean> {
    return new Promise<boolean>(
      (resolve: (value: boolean) => void): void => {
        let settled: boolean = false;
        operation.then(
          (accepted: boolean): void => {
            if (!settled) {
              settled = true;
              resolve(accepted);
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

  private awaitResultBounded<T>(
    operation: Promise<T>,
    timeoutMs: number
  ): Promise<T | undefined> {
    return new Promise<T | undefined>(
      (resolve: (value: T | undefined) => void): void => {
        let settled: boolean = false;
        operation.then(
          (result: T): void => {
            if (!settled) {
              settled = true;
              resolve(result);
            }
          },
          (): void => {
            if (!settled) {
              settled = true;
              resolve(undefined);
            }
          });
        setTimeout((): void => {
          if (!settled) {
            settled = true;
            resolve(undefined);
          }
        }, timeoutMs);
      });
  }

  private recordCleanupIncomplete(): ProductionCoordinatorResult {
    this.lifecycleValue = ProductionLifecyclePhase.FailedClosed;
    this.lastResultCodeValue =
      ProductionCoordinatorResultCode.CleanupFailed;
    this.detailValue =
      'Engine or VPN cleanup is incomplete; networking remains fail closed and retryable';
    this.touch();
    return ProductionCoordinatorResult.rejected(
      this.lastResultCodeValue,
      this.detailValue);
  }

  private resetCleanupTracking(): void {
    this.teardownRequested = false;
    this.engineDetachedConfirmed = false;
    this.engineStoppedConfirmed = false;
    this.engineDestroyedConfirmed = false;
    this.vpnReleasedConfirmed = false;
    this.platformDisablePromise = undefined;
    this.engineStopPromise = undefined;
    this.engineDestroyPromise = undefined;
    this.vpnReleasePromise = undefined;
    this.networkPropagationGenerationValue = 0;
  }

  private canBeginLoginGeneration(): boolean {
    return this.generationValue > 0 &&
      this.networkPropagationGenerationValue === this.generationValue;
  }

  private isFailedClosedLifecycle(): boolean {
    return this.lifecycleValue === ProductionLifecyclePhase.FailedClosed;
  }

  private isReadyAndBound(): boolean {
    return this.lifecycleValue === ProductionLifecyclePhase.Ready &&
      this.loginGenerationBoundValue;
  }

  private operationalContextCurrent(
    nativeGeneration: number,
    applicationGeneration: number
  ): boolean {
    return this.isReadyAndBound() &&
      nativeGeneration > 0 &&
      nativeGeneration === this.generationValue &&
      applicationGeneration > 0 &&
      applicationGeneration ===
        this.stateStore.snapshot().engineGeneration &&
      this.vpnBroker.snapshot().generation === nativeGeneration;
  }

  private liveVpnMutationRequiresDisconnect(): boolean {
    const platform: PlatformVpnSnapshot =
      this.vpnBroker.snapshot();
    return platform.phase === PlatformVpnPhase.Running &&
      !platform.liveReplacementSupported;
  }

  private scheduleExitNodeConfirmation(
    nativeGeneration: number,
    applicationGeneration: number,
    deadlineMs: number
  ): void {
    this.cancelExitNodeConfirmationTimer();
    const delayMs: number =
      Math.max(0, deadlineMs - this.clock.nowMs());
    this.exitNodeConfirmationTimerValue =
      setTimeout((): void => {
        this.exitNodeConfirmationTimerValue = 0;
        this.serializeLifecycle(async (): Promise<void> => {
          if (!this.exitNodePreferencePendingValue ||
            this.exitNodePreferenceDeadlineMsValue !== deadlineMs ||
            !this.operationalContextCurrent(
              nativeGeneration,
              applicationGeneration)) {
            return;
          }
          this.exitNodePreferenceDeadlineMsValue = 0;
          await this.refreshOperationalStateInternal();
          this.touch();
        }).then(
          (): void => {
          },
          (): void => {
          });
      }, delayMs);
  }

  private cancelExitNodeConfirmationTimer(): void {
    if (this.exitNodeConfirmationTimerValue === 0) {
      return;
    }
    clearTimeout(this.exitNodeConfirmationTimerValue);
    this.exitNodeConfirmationTimerValue = 0;
  }

  private clearExitNodePreferenceTracking(): void {
    this.cancelExitNodeConfirmationTimer();
    this.requestedExitNodeIdValue = '';
    this.requestedExitNodeLanAccessValue = false;
    this.exitNodePreferencePendingValue = false;
    this.exitNodePreferenceDeadlineMsValue = 0;
  }

  private recordApplied(detail: string): ProductionCoordinatorResult {
    this.lastResultCodeValue =
      ProductionCoordinatorResultCode.Applied;
    this.detailValue = detail;
    this.touch();
    return ProductionCoordinatorResult.applied(detail);
  }

  private recordNoChange(detail: string): ProductionCoordinatorResult {
    this.lastResultCodeValue =
      ProductionCoordinatorResultCode.NoChange;
    this.detailValue = detail;
    this.touch();
    return ProductionCoordinatorResult.noChange(detail);
  }

  private recordRejected(
    code: ProductionCoordinatorResultCode,
    detail: string
  ): ProductionCoordinatorResult {
    this.lastResultCodeValue = code;
    this.detailValue = detail;
    this.touch();
    return ProductionCoordinatorResult.rejected(code, detail);
  }

  private touch(): void {
    this.synchronizePlatformAxes();
    this.revisionValue += 1;
    this.emitSnapshot();
  }

  private emitSnapshot(): void {
    const activeListener: ProductionSnapshotListener | undefined =
      this.listener;
    if (activeListener === undefined) {
      return;
    }
    try {
      activeListener(this.snapshot());
    } catch (error) {
      // UI observer failures do not cross the production lifecycle boundary.
    }
  }

  private serializeLifecycle<T>(
    operation: () => Promise<T>
  ): Promise<T> {
    const result: Promise<T> =
      this.lifecycleTail.then(operation, operation);
    this.lifecycleTail = result.then(
      (): void => {
      },
      (): void => {
      });
    return result;
  }

  private static validStateDirectory(value: string): boolean {
    return value.length > 0 &&
      value.length <= MAXIMUM_STATE_DIRECTORY_LENGTH &&
      !value.includes('\u0000');
  }

  /**
   * The bridge generation is authoritative for rejecting stale native events.
   * LoginController owns a separate logical application generation which may
   * advance independently when a backend is prepared or recovered. Normalize
   * only that field in the already-bounded notification JSON; never inspect
   * or expose auth data.
   */
  private static normalizeNotificationGeneration(
    payload: Uint8Array,
    generation: number
  ): Uint8Array {
    if (payload.length === 0 || payload.length > 16 * 1024) {
      return new Uint8Array(0);
    }
    try {
      const text: string = util.TextDecoder
        .create('utf-8', {
          fatal: true,
          ignoreBOM: true
        })
        .decodeToString(payload);
      const wire: NotificationGenerationWire =
        JSON.parse(text) as NotificationGenerationWire;
      if (wire === null || typeof wire !== 'object' ||
        wire.generation === undefined ||
        !Number.isSafeInteger(wire.generation) ||
        wire.generation < 0) {
        return new Uint8Array(0);
      }
      wire.generation = generation;
      return new util.TextEncoder().encodeInto(JSON.stringify(wire));
    } catch (error) {
      return new Uint8Array(0);
    }
  }
}

import { url } from '@kit.ArkTS';
import {
  EngineNotification,
  EngineNotificationDecoder,
  EngineNotificationType
} from '../backend/EngineNotification';
import {
  LocalApiClock,
  LoginBackend,
  SystemLocalApiClock
} from '../backend/LocalApiClient';
import {
  TailscaleBackendState,
  TailscaleLoginProfileView,
  TailscalePeerView,
  TailscalePrefsView,
  TailscaleProfileStatusView,
  TailscaleStatusView
} from '../backend/LocalApiModels';
import { LocalApiError } from '../backend/LocalApiTransport';
import {
  ApplicationStatePatch,
  ApplicationStateSnapshot,
  ApplicationStateStore,
  AsyncOperationContext,
  AuthenticationState,
  AuthenticationStateSnapshot,
  EngineState,
  EngineStateSnapshot,
  HealthState,
  HealthStateSnapshot,
  PeerStateSnapshot,
  StateUpdateResult,
  TailnetState,
  TailnetStateSnapshot
} from '../state/ApplicationState';
import {
  ErrorCategory,
  ErrorOrigin,
  StructuredError,
  StructuredErrorCatalogue
} from '../state/StructuredError';
import {
  AuthBrowserLauncher,
  AuthUrlPolicy
} from './AuthBrowserLauncher';

export const DEFAULT_TAILSCALE_CONTROL_URL: string =
  'https://controlplane.tailscale.com';
export const NON_SAAS_CONTROL_WARNING: string =
  'This profile uses a non-Tailscale control server. Trust, identity, and ' +
    'tailnet policy are controlled by that server.';

const MAX_CONTROL_URL_LENGTH: number = 4096;

export enum LoginRuntimeMode {
  ConnectAfterAuthentication = 'ConnectAfterAuthentication',
  ExplicitConnect = 'ExplicitConnect',
  AuthenticationOnly = 'AuthenticationOnly'
}

export class ControlServerSelection {
  readonly controlUrl: string;
  readonly nonSaas: boolean;
  readonly warning: string;

  constructor(controlUrl: string, nonSaas: boolean, warning: string) {
    this.controlUrl = controlUrl;
    this.nonSaas = nonSaas;
    this.warning = warning;
  }
}

export class ControlServerPolicy {
  static validate(candidate: string,
    allowDebugLocalHttp: boolean = false): ControlServerSelection {
    if (candidate.length === 0 ||
      candidate.length > MAX_CONTROL_URL_LENGTH ||
      /[\u0000-\u0020\u007f]/.test(candidate)) {
      throw new Error('the control-server URL is invalid');
    }
    let parsed: url.URL;
    try {
      parsed = url.URL.parseURL(candidate);
    } catch (error) {
      throw new Error('the control-server URL is invalid');
    }
    if (parsed.username.length > 0 || parsed.password.length > 0) {
      throw new Error('control-server credentials are not allowed');
    }
    const host: string = parsed.hostname.toLowerCase();
    const debugLocal: boolean =
      allowDebugLocalHttp &&
      parsed.protocol === 'http:' &&
      (host === 'localhost' || host === '127.0.0.1' ||
        host === '[::1]' || host === '::1');
    if (parsed.protocol !== 'https:' && !debugLocal) {
      throw new Error('control-server URLs must use HTTPS');
    }
    const saasControl: boolean =
      parsed.protocol === 'https:' &&
      (host === 'controlplane.tailscale.com' ||
        host === 'login.tailscale.com');
    const nonSaas: boolean = !saasControl;
    return new ControlServerSelection(
      candidate,
      nonSaas,
      nonSaas ? NON_SAAS_CONTROL_WARNING : '');
  }
}

export class LoginController {
  private readonly backend: LoginBackend;
  private readonly stateStore: ApplicationStateStore;
  private readonly browser: AuthBrowserLauncher;
  private readonly clock: LocalApiClock;
  private readonly runtimeMode: LoginRuntimeMode;
  private explicitConnectionAllowedValue: boolean;
  private activeOperation: AsyncOperationContext | undefined = undefined;
  private activeOperationRevision: number = 0;
  private selectionValue: ControlServerSelection =
    new ControlServerSelection(
      DEFAULT_TAILSCALE_CONTROL_URL, false, '');
  private pendingAuthUrl: string = '';
  private networkAvailable: boolean = true;
  private requestSequence: number = 0;

  constructor(backend: LoginBackend, stateStore: ApplicationStateStore,
    browser: AuthBrowserLauncher,
    clock: LocalApiClock = new SystemLocalApiClock(),
    runtimeMode: LoginRuntimeMode =
      LoginRuntimeMode.ConnectAfterAuthentication) {
    this.backend = backend;
    this.stateStore = stateStore;
    this.browser = browser;
    this.clock = clock;
    this.runtimeMode = runtimeMode;
    // A recovered VPN extension may legitimately own an already-running
    // profile. Starting any new interactive login revokes this allowance
    // until the coordinator receives an explicit Connect action.
    this.explicitConnectionAllowedValue =
      runtimeMode === LoginRuntimeMode.ExplicitConnect;
  }

  snapshot(): ApplicationStateSnapshot {
    return this.stateStore.snapshot();
  }

  controlServer(): ControlServerSelection {
    return this.selectionValue;
  }

  async startFirstLogin(controlUrl: string, foreground: boolean,
    allowDebugLocalHttp: boolean = false): Promise<boolean> {
    const prepared: boolean = await this.prepareBackend(
      controlUrl, allowDebugLocalHttp);
    if (!prepared ||
      this.isAuthenticatedState(
        this.stateStore.snapshot().authentication.state)) {
      return prepared;
    }
    return this.beginInteractiveLogin(
      foreground, false, allowDebugLocalHttp);
  }

  async prepareBackend(controlUrl: string =
    DEFAULT_TAILSCALE_CONTROL_URL,
  allowDebugLocalHttp: boolean = false): Promise<boolean> {
    const operation: AsyncOperationContext =
      this.beginEngineOperation('prepare');
    this.browser.cancel();
    this.pendingAuthUrl = '';
    try {
      this.selectionValue =
        ControlServerPolicy.validate(controlUrl, allowDebugLocalHttp);
    } catch (error) {
      return this.failOperation(
        operation,
        ErrorCategory.Authentication,
        'Control-server URL validation failed',
        'The selected control server is not allowed.');
    }

    this.stateStore.applyOperationProgress(
      operation,
      ApplicationStatePatch.authenticationOnly(
        this.authenticationSnapshot(
          AuthenticationState.PreparingBackend,
          undefined,
          undefined,
          false,
          'Preparing the Tailscale backend')),
      this.clock.nowMs());

    try {
      await this.backend.startBackend(
        this.selectionValue.controlUrl, this.shouldConnectAfterAuthentication());
      if (!this.isCurrentGeneration(operation.engineGeneration)) {
        return false;
      }
      const prefs: TailscalePrefsView = await this.backend.prefs();
      if (!this.isCurrentGeneration(operation.engineGeneration)) {
        return false;
      }
      this.selectionValue = ControlServerPolicy.validate(
        prefs.controlUrl, allowDebugLocalHttp);
      const status: TailscaleStatusView = await this.backend.status();
      if (!this.isCurrentGeneration(operation.engineGeneration)) {
        return false;
      }
      if (!this.rememberStatusAuthUrl(
        status, allowDebugLocalHttp, operation)) {
        return false;
      }
      const profiles: TailscaleProfileStatusView =
        await this.backend.profileStatus();
      if (!this.isCurrentGeneration(operation.engineGeneration)) {
        return false;
      }
      return this.reconcile(
        status, prefs, profiles, operation, true);
    } catch (error) {
      return this.failFromError(
        operation,
        error as Error,
        ErrorCategory.EngineInitialization,
        'Backend preparation failed');
    }
  }

  async recoverAfterRestart(
    allowDebugLocalHttp: boolean = false): Promise<boolean> {
    const operation: AsyncOperationContext =
      this.beginEngineOperation('recover');
    this.browser.cancel();
    this.pendingAuthUrl = '';
    this.stateStore.applyOperationProgress(
      operation,
      ApplicationStatePatch.authenticationOnly(
        this.authenticationSnapshot(
          AuthenticationState.PreparingBackend,
          undefined,
          undefined,
          false,
          'Recovering the saved Tailscale profile')),
      this.clock.nowMs());
    try {
      let savedPrefs: TailscalePrefsView = await this.backend.prefs();
      if (!this.isCurrentGeneration(operation.engineGeneration)) {
        return false;
      }
      this.selectionValue = ControlServerPolicy.validate(
        savedPrefs.controlUrl, allowDebugLocalHttp);
      await this.backend.resumeBackend();
      if (!this.isCurrentGeneration(operation.engineGeneration)) {
        return false;
      }
      if (this.shouldKeepRuntimeDisconnected() &&
        savedPrefs.wantRunning) {
        savedPrefs = await this.backend.setWantRunning(false);
        if (!this.isCurrentGeneration(operation.engineGeneration)) {
          return false;
        }
      }
      const status: TailscaleStatusView = await this.backend.status();
      if (!this.rememberStatusAuthUrl(
        status, allowDebugLocalHttp, operation)) {
        return false;
      }
      const profiles: TailscaleProfileStatusView =
        await this.backend.profileStatus();
      if (!this.isCurrentGeneration(operation.engineGeneration)) {
        return false;
      }
      return this.reconcile(
        status, savedPrefs, profiles, operation, true);
    } catch (error) {
      return this.failFromError(
        operation,
        error as Error,
        ErrorCategory.Lifecycle,
        'Backend restart recovery failed');
    }
  }

  async beginInteractiveLogin(foreground: boolean,
    reauthentication: boolean = false,
    allowDebugLocalHttp: boolean = false): Promise<boolean> {
    this.requireExplicitConnection();
    this.cancelActiveOperation();
    const operation: AsyncOperationContext =
      this.beginRegularOperation(
        reauthentication ? 'reauth' : 'login');
    this.pendingAuthUrl = '';
    this.browser.cancel();
    const waitingState: AuthenticationState =
      reauthentication ?
        AuthenticationState.ReauthenticationRequired :
        AuthenticationState.WaitingForAuthURL;
    this.stateStore.applyOperationProgress(
      operation,
      ApplicationStatePatch.authenticationOnly(
        this.authenticationSnapshot(
          waitingState,
          undefined,
          undefined,
          false,
          reauthentication ?
            'Reauthentication is required' :
            'Waiting for an authentication URL')),
      this.clock.nowMs());
    try {
      await this.backend.setWantRunning(
        this.shouldConnectAfterAuthentication());
      if (!this.isActive(operation)) {
        return false;
      }
      await this.backend.startLoginInteractive();
      if (!this.isActive(operation)) {
        return false;
      }
      const status: TailscaleStatusView = await this.backend.status();
      if (!this.isActive(operation)) {
        return false;
      }
      if (status.authUrl.length > 0) {
        return this.openAuthUrl(
          status.authUrl,
          foreground,
          operation.engineGeneration,
          allowDebugLocalHttp);
      }
      let prefs: TailscalePrefsView = await this.backend.prefs();
      if (this.shouldKeepRuntimeDisconnected() &&
        status.haveNodeKey &&
        prefs.wantRunning) {
        // LocalBackend intentionally enables WantRunning when an interactive
        // login completes. Explicit-connect owners must immediately persist
        // the signed-in profile as paused before publishing success.
        prefs = await this.backend.setWantRunning(false);
      }
      const profiles: TailscaleProfileStatusView =
        await this.backend.profileStatus();
      if (!this.isActive(operation)) {
        return false;
      }
      return this.reconcile(
        status, prefs, profiles, operation, false);
    } catch (error) {
      return this.failFromError(
        operation,
        error as Error,
        ErrorCategory.Authentication,
        reauthentication ?
          'Reauthentication request failed' :
          'Interactive login request failed');
    }
  }

  async reauthenticate(foreground: boolean,
    allowDebugLocalHttp: boolean = false): Promise<boolean> {
    return this.beginInteractiveLogin(
      foreground, true, allowDebugLocalHttp);
  }

  async handleNotification(payload: Uint8Array, foreground: boolean,
    allowDebugLocalHttp: boolean = false): Promise<boolean> {
    let notification: EngineNotification;
    try {
      notification =
        EngineNotificationDecoder.decode(payload, this.clock.nowMs());
    } catch (error) {
      this.failCurrentGeneration(
        error as Error,
        ErrorCategory.Runtime,
        'Engine notification decoding failed');
      return false;
    }
    if (!this.isCurrentGeneration(notification.generation)) {
      return false;
    }
    switch (notification.type) {
      case EngineNotificationType.BrowseToURL:
        return this.openAuthUrl(
          notification.authUrl,
          foreground,
          notification.generation,
          allowDebugLocalHttp);
      case EngineNotificationType.BackendStateChanged:
        return this.handleBackendStateNotification(notification);
      case EngineNotificationType.PrefsChanged:
      case EngineNotificationType.NetMapChanged:
      case EngineNotificationType.HealthChanged:
      case EngineNotificationType.LoginProfilesChanged:
        return this.refreshGeneration(
          notification.generation, allowDebugLocalHttp);
      case EngineNotificationType.Error:
        return this.failCurrentGeneration(
          new Error('redacted engine error notification'),
          ErrorCategory.ControlPlane,
          'The Tailscale backend reported a control-plane error.');
      case EngineNotificationType.EngineStatusChanged:
        return true;
      default:
        return false;
    }
  }

  async reopenAuthUrl(foreground: boolean,
    allowDebugLocalHttp: boolean = false): Promise<boolean> {
    if (this.pendingAuthUrl.length === 0) {
      return false;
    }
    return this.openAuthUrl(
      this.pendingAuthUrl,
      foreground,
      this.stateStore.snapshot().engineGeneration,
      allowDebugLocalHttp);
  }

  async cancelLogin(): Promise<boolean> {
    const operation: AsyncOperationContext | undefined =
      this.activeOperation;
    if (operation === undefined) {
      return false;
    }
    const cancellation: StateUpdateResult =
      this.stateStore.cancelOperation(
        operation, this.clock.nowMs(), ErrorOrigin.User);
    if (!cancellation.accepted) {
      return false;
    }
    this.updateActiveOperation(undefined);
    this.pendingAuthUrl = '';
    this.browser.cancel();
    const cancelled: AuthenticationStateSnapshot =
      this.authenticationSnapshot(
        AuthenticationState.Cancelled,
        undefined,
        undefined,
        false,
        'Interactive login was cancelled');
    const cancelledResult: StateUpdateResult =
      this.stateStore.applyEngineEvent(
        this.engineEvent(
          'login-cancelled', operation.engineGeneration),
        ApplicationStatePatch.authenticationOnly(cancelled));
    if (!cancelledResult.accepted) {
      return false;
    }
    try {
      await this.backend.setWantRunning(false);
    } catch (error) {
      const cancellationError: StructuredError = this.structuredError(
        error as Error,
        ErrorCategory.ControlPlane,
        'Failed to stop a cancelled login request');
      if (this.isCurrentGeneration(operation.engineGeneration)) {
        this.stateStore.applyEngineEvent(
          this.engineEvent(
            'login-cancel-failed', operation.engineGeneration),
          ApplicationStatePatch.authenticationOnly(
            this.authenticationSnapshot(
              AuthenticationState.Cancelled,
              undefined,
              cancellationError,
              false,
              'Interactive login was cancelled; backend stop needs retry')));
      }
    }
    if (!this.isCurrentGeneration(operation.engineGeneration)) {
      return false;
    }
    return true;
  }

  async logout(): Promise<boolean> {
    this.requireExplicitConnection();
    this.cancelActiveOperation();
    const operation: AsyncOperationContext =
      this.beginRegularOperation('logout');
    this.pendingAuthUrl = '';
    this.browser.cancel();
    this.stateStore.applyOperationProgress(
      operation,
      ApplicationStatePatch.authenticationOnly(
        this.authenticationSnapshot(
          AuthenticationState.LoggingOut,
          undefined,
          undefined,
          false,
          'Logging out of the current Tailscale profile')),
      this.clock.nowMs());
    try {
      await this.backend.logout();
      if (!this.isActive(operation)) {
        return false;
      }
      const engine: EngineStateSnapshot =
        new EngineStateSnapshot(
          EngineState.Idle,
          operation.engineGeneration,
          this.stateStore.snapshot().engine.platformReady,
          'The Tailscale backend is signed out',
          undefined);
      const signedOut: AuthenticationStateSnapshot =
        this.authenticationSnapshot(
          AuthenticationState.SignedOut,
          undefined,
          undefined,
          false,
          'Signed out');
      const tailnet: TailnetStateSnapshot =
        new TailnetStateSnapshot(
          TailnetState.Unavailable,
          '',
          '',
          [],
          false,
          [],
          'Tailnet is unavailable while signed out',
          undefined);
      const result: StateUpdateResult =
        this.stateStore.completeOperation(
          operation,
          new ApplicationStatePatch(
            engine, signedOut, undefined, tailnet,
            undefined, undefined, undefined, undefined),
          this.clock.nowMs());
      if (result.accepted) {
        this.updateActiveOperation(undefined);
      }
      return result.accepted;
    } catch (error) {
      return this.failFromError(
        operation,
        error as Error,
        ErrorCategory.Authentication,
        'Logout failed');
    }
  }

  async listProfiles(): Promise<TailscaleLoginProfileView[]> {
    const status: TailscaleProfileStatusView =
      await this.backend.profileStatus();
    this.applyProfileControlServer(status.current);
    return status.profiles;
  }

  async refreshCurrentState(
    allowDebugLocalHttp: boolean = false
  ): Promise<boolean> {
    return this.refreshGeneration(
      this.stateStore.snapshot().engineGeneration,
      allowDebugLocalHttp);
  }

  async switchProfile(profileId: string,
    allowDebugLocalHttp: boolean = false): Promise<boolean> {
    this.requireExplicitConnection();
    const startingGeneration: number =
      this.stateStore.snapshot().engineGeneration;
    let profileStatus: TailscaleProfileStatusView;
    try {
      profileStatus = await this.backend.profileStatus();
    } catch (error) {
      return this.failCurrentGeneration(
        error as Error,
        ErrorCategory.ControlPlane,
        'Loading Tailscale profiles failed');
    }
    if (!this.isCurrentGeneration(startingGeneration)) {
      return false;
    }
    let selected: TailscaleLoginProfileView | undefined = undefined;
    const profiles: TailscaleLoginProfileView[] = profileStatus.profiles;
    for (let index: number = 0; index < profiles.length; index++) {
      if (profiles[index].id === profileId) {
        selected = profiles[index];
        break;
      }
    }
    if (selected === undefined) {
      return this.failCurrentGeneration(
        new Error('profile not found'),
        ErrorCategory.Authentication,
        'The selected Tailscale profile does not exist.');
    }
    let selectedControlServer: ControlServerSelection;
    try {
      selectedControlServer = ControlServerPolicy.validate(
        selected.controlUrl, allowDebugLocalHttp);
    } catch (error) {
      return this.failCurrentGeneration(
        new Error('invalid profile control server'),
        ErrorCategory.Authentication,
        'The selected profile uses a control server that is not allowed.');
    }

    this.cancelActiveOperation();
    const operation: AsyncOperationContext =
      this.beginRegularOperation('switch-profile');
    this.stateStore.applyOperationProgress(
      operation,
      ApplicationStatePatch.authenticationOnly(
        this.authenticationSnapshot(
          AuthenticationState.Connecting,
          selected,
          undefined,
          false,
          'Switching Tailscale profiles')),
      this.clock.nowMs());
    try {
      await this.backend.switchProfile(profileId);
      if (!this.isActive(operation)) {
        return false;
      }
      if (this.shouldKeepRuntimeDisconnected()) {
        await this.backend.setWantRunning(false);
        if (!this.isActive(operation)) {
          return false;
        }
      }
      this.selectionValue = selectedControlServer;
      const status: TailscaleStatusView = await this.backend.status();
      const prefs: TailscalePrefsView = await this.backend.prefs();
      const updatedProfiles: TailscaleProfileStatusView =
        await this.backend.profileStatus();
      if (!this.isActive(operation)) {
        return false;
      }
      this.selectionValue = ControlServerPolicy.validate(
        prefs.controlUrl, allowDebugLocalHttp);
      if (!this.rememberStatusAuthUrl(
        status, allowDebugLocalHttp, operation)) {
        return false;
      }
      return this.reconcile(
        status, prefs, updatedProfiles, operation, true);
    } catch (error) {
      return this.failFromError(
        operation,
        error as Error,
        ErrorCategory.Authentication,
        'Profile switch failed');
    }
  }

  async observeNetworkAvailable(available: boolean,
    allowDebugLocalHttp: boolean = false): Promise<boolean> {
    this.networkAvailable = available;
    const generation: number =
      this.stateStore.snapshot().engineGeneration;
    if (available) {
      return this.refreshGeneration(generation, allowDebugLocalHttp);
    }
    const current: AuthenticationStateSnapshot =
      this.stateStore.snapshot().authentication;
    if (current.state !== AuthenticationState.Running &&
      current.state !== AuthenticationState.Connecting) {
      return true;
    }
    const event: AsyncOperationContext =
      this.engineEvent('network-offline', generation);
    const offline: AuthenticationStateSnapshot =
      new AuthenticationStateSnapshot(
        AuthenticationState.Connecting,
        current.selectedProfileId,
        current.accountDisplayName,
        current.tailnetName,
        this.pendingAuthUrl.length > 0,
        'Network unavailable; the saved identity is preserved',
        undefined);
    return this.stateStore.applyEngineEvent(
      event,
      ApplicationStatePatch.authenticationOnly(offline)).accepted;
  }

  private async handleBackendStateNotification(
    notification: EngineNotification): Promise<boolean> {
    if (notification.backendState === undefined) {
      return false;
    }
    let authenticationPausePersisted: boolean = false;
    if (notification.backendState === TailscaleBackendState.NeedsLogin ||
      notification.backendState ===
        TailscaleBackendState.NeedsMachineAuth) {
      if (!await this.pauseRuntimeForAuthentication(
        notification.generation,
        'Reauthentication was blocked because the VPN pause could not be ' +
          'persisted.')) {
        return false;
      }
      authenticationPausePersisted = true;
    }
    if (notification.backendState ===
      TailscaleBackendState.NeedsMachineAuth) {
      return this.applyAuthenticationEvent(
        notification.generation,
        AuthenticationState.WaitingForDeviceApproval,
        'Waiting for an administrator to approve this device',
        undefined,
        this.pendingAuthUrl.length > 0);
    }
    if (notification.backendState === TailscaleBackendState.Starting ||
      notification.backendState === TailscaleBackendState.NoState) {
      return this.applyAuthenticationEvent(
        notification.generation,
        AuthenticationState.Connecting,
        'Connecting to the Tailscale coordination service',
        undefined,
        this.pendingAuthUrl.length > 0);
    }
    return this.refreshGeneration(
      notification.generation, false, authenticationPausePersisted);
  }

  private async refreshGeneration(generation: number,
    allowDebugLocalHttp: boolean,
    authenticationPausePersisted: boolean = false): Promise<boolean> {
    if (!this.isCurrentGeneration(generation)) {
      return false;
    }
    try {
      const status: TailscaleStatusView = await this.backend.status();
      if (!authenticationPausePersisted &&
        LoginController.authenticationRequired(status) &&
        !await this.pauseRuntimeForAuthentication(
          generation,
          'Authentication refresh was blocked because the VPN pause could ' +
            'not be persisted.')) {
        return false;
      }
      let prefs: TailscalePrefsView = await this.backend.prefs();
      if (this.shouldKeepRuntimeDisconnected() &&
        status.haveNodeKey &&
        prefs.wantRunning) {
        // Successful interactive login changes WantRunning to true upstream.
        // Keep the login process disconnected until the explicit VPN handoff.
        prefs = await this.backend.setWantRunning(false);
      }
      const profiles: TailscaleProfileStatusView =
        await this.backend.profileStatus();
      if (!this.isCurrentGeneration(generation)) {
        return false;
      }
      this.selectionValue = ControlServerPolicy.validate(
        prefs.controlUrl, allowDebugLocalHttp);
      if (!this.rememberStatusAuthUrl(
        status, allowDebugLocalHttp, this.activeOperation)) {
        return false;
      }
      return this.reconcile(
        status, prefs, profiles, this.activeOperation, false);
    } catch (error) {
      return this.failCurrentGeneration(
        error as Error,
        ErrorCategory.ControlPlane,
        'Refreshing Tailscale status failed');
    }
  }

  private async openAuthUrl(candidate: string, foreground: boolean,
    generation: number, allowDebugLocalHttp: boolean): Promise<boolean> {
    if (!this.isCurrentGeneration(generation)) {
      return false;
    }
    const hadActiveOperation: boolean =
      this.activeOperation !== undefined;
    const activeRequestId: string =
      this.activeOperation === undefined ?
        '' : this.activeOperation.requestId;
    const activeOperationRevision: number =
      this.activeOperationRevision;
    if (!await this.pauseRuntimeForAuthentication(
      generation,
      'The authentication page was blocked because the VPN pause could not ' +
        'be persisted.')) {
      return false;
    }
    if (!this.activeOperationMatches(
      hadActiveOperation,
      activeRequestId,
      activeOperationRevision)) {
      return false;
    }
    try {
      AuthUrlPolicy.validate(
        candidate,
        this.selectionValue.controlUrl,
        allowDebugLocalHttp);
      this.pendingAuthUrl = candidate;
      if (!foreground) {
        return this.applyAuthenticationEvent(
          generation,
          AuthenticationState.WaitingForAuthorization,
          this.detailWithControlWarning(
            'Authentication is ready to open when the app is foregrounded'),
          undefined,
          true);
      }
      if (!this.applyAuthenticationEvent(
        generation,
        AuthenticationState.OpeningBrowser,
        this.detailWithControlWarning(
          'Opening the authentication page'),
        undefined,
        true)) {
        return false;
      }
      await this.browser.open(
        candidate,
        this.selectionValue.controlUrl,
        true,
        allowDebugLocalHttp);
      if (!this.isCurrentGeneration(generation)) {
        return false;
      }
      if (!this.activeOperationMatches(
        hadActiveOperation,
        activeRequestId,
        activeOperationRevision)) {
        return false;
      }
      return this.applyAuthenticationEvent(
        generation,
        AuthenticationState.WaitingForAuthorization,
        this.detailWithControlWarning(
          'Waiting for browser authentication to finish'),
        undefined,
        true);
    } catch (error) {
      if (!this.isCurrentGeneration(generation) ||
        !this.activeOperationMatches(
          hadActiveOperation,
          activeRequestId,
          activeOperationRevision)) {
        return false;
      }
      const browserError: StructuredError =
        StructuredErrorCatalogue.create(
          ErrorCategory.Browser,
          'Authentication URL validation or browser launch failed',
          'Authentication URL contents are omitted',
          ErrorOrigin.Platform,
          this.clock.nowMs());
      return this.applyAuthenticationEvent(
        generation,
        AuthenticationState.Error,
        'The authentication page could not be opened',
        browserError,
        this.pendingAuthUrl.length > 0);
    }
  }

  private rememberStatusAuthUrl(status: TailscaleStatusView,
    allowDebugLocalHttp: boolean,
    operation: AsyncOperationContext | undefined): boolean {
    if (status.authUrl.length === 0) {
      return true;
    }
    try {
      AuthUrlPolicy.validate(
        status.authUrl,
        this.selectionValue.controlUrl,
        allowDebugLocalHttp);
      this.pendingAuthUrl = status.authUrl;
      return true;
    } catch (error) {
      if (operation !== undefined && this.isActive(operation)) {
        this.failOperation(
          operation,
          ErrorCategory.Authentication,
          'Status contained an invalid authentication URL',
          'The authentication URL supplied by the backend was rejected.');
      } else {
        this.failCurrentGeneration(
          new Error('invalid status authentication URL'),
          ErrorCategory.Authentication,
          'The authentication URL supplied by the backend was rejected.');
      }
      return false;
    }
  }

  private reconcile(status: TailscaleStatusView, prefs: TailscalePrefsView,
    profiles: TailscaleProfileStatusView,
    operation: AsyncOperationContext | undefined,
    completeOperation: boolean): boolean {
    this.applyProfileControlServer(profiles.current);
    let authenticationState: AuthenticationState;
    let authenticationDetail: string;
    if (prefs.loggedOut) {
      authenticationState = AuthenticationState.SignedOut;
      authenticationDetail = 'Signed out';
    } else {
      switch (status.backendState) {
        case TailscaleBackendState.Running:
          if (!prefs.wantRunning && status.haveNodeKey) {
            authenticationState = AuthenticationState.SignedIn;
            authenticationDetail = 'Signed in; VPN disconnected';
          } else {
            authenticationState = this.networkAvailable ?
              AuthenticationState.Running :
              AuthenticationState.Connecting;
            authenticationDetail = this.networkAvailable ?
              'Authenticated and running' :
              'Network unavailable; the saved identity is preserved';
          }
          break;
        case TailscaleBackendState.NeedsMachineAuth:
          authenticationState =
            AuthenticationState.WaitingForDeviceApproval;
          authenticationDetail =
            'Waiting for an administrator to approve this device';
          break;
        case TailscaleBackendState.NeedsLogin:
          if (status.keyExpired) {
            authenticationState =
              AuthenticationState.ReauthenticationRequired;
            authenticationDetail =
              'The node key expired; sign in again to reconnect';
          } else if (this.pendingAuthUrl.length > 0) {
            authenticationState =
              AuthenticationState.WaitingForAuthorization;
            authenticationDetail =
              'Waiting for browser authentication to finish';
          } else if (operation !== undefined) {
            authenticationState =
              AuthenticationState.WaitingForAuthURL;
            authenticationDetail =
              'Waiting for an authentication URL';
          } else {
            authenticationState = AuthenticationState.SignedOut;
            authenticationDetail = 'Sign in is required';
          }
          break;
        case TailscaleBackendState.Starting:
        case TailscaleBackendState.NoState:
          authenticationState = AuthenticationState.Connecting;
          authenticationDetail =
            'Connecting to the Tailscale coordination service';
          break;
        case TailscaleBackendState.Stopped:
          if (status.haveNodeKey && !prefs.wantRunning) {
            authenticationState = AuthenticationState.SignedIn;
            authenticationDetail = 'Signed in; VPN disconnected';
          } else {
            authenticationState = status.haveNodeKey ?
              AuthenticationState.Connecting :
              AuthenticationState.SignedOut;
            authenticationDetail = status.haveNodeKey ?
              'The saved profile is stopped' :
              'Sign in is required';
          }
          break;
        case TailscaleBackendState.InUseOtherUser:
          authenticationState = AuthenticationState.Error;
          authenticationDetail =
            'The Tailscale backend is in use by another identity';
          break;
        default:
          authenticationState = AuthenticationState.Error;
          authenticationDetail =
            'The Tailscale backend returned an unsupported state';
          break;
      }
    }

    const profile: TailscaleLoginProfileView = profiles.current;
    const authentication: AuthenticationStateSnapshot =
      this.authenticationSnapshot(
        authenticationState,
        profile,
        undefined,
        this.pendingAuthUrl.length > 0 || status.authUrl.length > 0,
        this.detailWithControlWarning(authenticationDetail));
    const engineState: EngineState =
      status.backendState === TailscaleBackendState.Running ?
        EngineState.Running :
        (status.backendState === TailscaleBackendState.Starting ||
          status.backendState === TailscaleBackendState.NoState ?
          EngineState.Starting : EngineState.Idle);
    const engine: EngineStateSnapshot =
      new EngineStateSnapshot(
        engineState,
        this.stateStore.snapshot().engineGeneration,
        this.stateStore.snapshot().engine.platformReady,
        'Tailscale LocalBackend state: ' + status.backendState,
        undefined);
    const tailnet: TailnetStateSnapshot =
      this.tailnetSnapshot(status);
    const health: HealthStateSnapshot =
      new HealthStateSnapshot(
        status.health.length === 0 ?
          HealthState.Healthy : HealthState.Warning,
        status.health,
        status.health.length === 0 ?
          'No Tailscale health warnings' :
          'Tailscale reported health warnings',
        undefined);
    const patch: ApplicationStatePatch =
      new ApplicationStatePatch(
        engine, authentication, undefined, tailnet,
        undefined, undefined, health, undefined);

    let result: StateUpdateResult;
    if (operation !== undefined &&
      completeOperation &&
      this.isActive(operation)) {
      result = this.stateStore.completeOperation(
        operation, patch, this.clock.nowMs());
      if (result.accepted) {
        this.updateActiveOperation(undefined);
      }
    } else if (operation !== undefined && this.isActive(operation)) {
      if (this.isAuthenticatedState(authenticationState)) {
        result = this.stateStore.completeOperation(
          operation, patch, this.clock.nowMs());
        if (result.accepted) {
          this.updateActiveOperation(undefined);
        }
      } else {
        result = this.stateStore.applyOperationProgress(
          operation, patch, this.clock.nowMs());
      }
    } else {
      result = this.stateStore.applyEngineEvent(
        this.engineEvent(
          'status-refresh',
          this.stateStore.snapshot().engineGeneration),
        patch);
    }
    if (result.accepted &&
      this.isAuthenticatedState(authenticationState)) {
      this.pendingAuthUrl = '';
      this.browser.cancel();
    }
    return result.accepted;
  }

  private tailnetSnapshot(
    status: TailscaleStatusView): TailnetStateSnapshot {
    const peers: PeerStateSnapshot[] = [];
    const statusPeers: TailscalePeerView[] = status.peers;
    for (let index: number = 0; index < statusPeers.length; index++) {
      const peer: TailscalePeerView = statusPeers[index];
      peers.push(new PeerStateSnapshot(
        peer.stableNodeId,
        peer.displayName,
        peer.dnsName,
        peer.online,
        peer.active,
        peer.currentEndpoint,
        peer.relayRegion,
        peer.lastSeen,
        peer.keyExpiry,
        peer.exitNodeOption,
        peer.addresses));
    }
    let tailnetName: string = '';
    let magicDns: boolean = false;
    if (status.tailnet !== undefined) {
      tailnetName = status.tailnet.name;
      magicDns = status.tailnet.magicDnsEnabled;
    }
    const ready: boolean =
      status.backendState === TailscaleBackendState.Running;
    let localName: string = '';
    if (status.self !== undefined) {
      localName = status.self.displayName;
    }
    return new TailnetStateSnapshot(
      ready ?
        (this.networkAvailable ? TailnetState.Ready : TailnetState.Stale) :
        TailnetState.Unavailable,
      tailnetName,
      localName,
      status.localAddresses,
      magicDns,
      peers,
      ready ?
        (this.networkAvailable ?
          'Tailnet status is ready' :
          'Tailnet status is stale while offline') :
        'Tailnet is unavailable',
      undefined);
  }

  private authenticationSnapshot(state: AuthenticationState,
    profile: TailscaleLoginProfileView | undefined,
    error: StructuredError | undefined, authUrlAvailable: boolean,
    detail: string): AuthenticationStateSnapshot {
    let selectedProfileId: string =
      this.stateStore.snapshot().authentication.selectedProfileId;
    let accountDisplayName: string =
      this.stateStore.snapshot().authentication.accountDisplayName;
    let tailnetName: string =
      this.stateStore.snapshot().authentication.tailnetName;
    if (profile !== undefined) {
      selectedProfileId = profile.id;
      accountDisplayName = profile.accountDisplayName;
      tailnetName = profile.networkProfile.tailnetDisplayName;
    }
    if (state === AuthenticationState.SignedOut) {
      accountDisplayName = '';
      tailnetName = '';
    }
    return new AuthenticationStateSnapshot(
      state,
      selectedProfileId,
      accountDisplayName,
      tailnetName,
      authUrlAvailable,
      detail,
      error);
  }

  private applyAuthenticationEvent(generation: number,
    state: AuthenticationState, detail: string,
    error: StructuredError | undefined,
    authUrlAvailable: boolean): boolean {
    if (!this.isCurrentGeneration(generation)) {
      return false;
    }
    const result: StateUpdateResult =
      this.stateStore.applyEngineEvent(
        this.engineEvent('authentication', generation),
        ApplicationStatePatch.authenticationOnly(
          this.authenticationSnapshot(
            state, undefined, error, authUrlAvailable, detail)));
    return result.accepted;
  }

  private failOperation(operation: AsyncOperationContext,
    category: ErrorCategory, technicalDiagnostic: string,
    detail: string): boolean {
    const error: StructuredError =
      StructuredErrorCatalogue.create(
        category,
        technicalDiagnostic,
        'Authentication operation failed; sensitive values are omitted',
        ErrorOrigin.ArkTS,
        this.clock.nowMs());
    const result: StateUpdateResult =
      this.stateStore.completeOperation(
        operation,
        ApplicationStatePatch.authenticationOnly(
          this.authenticationSnapshot(
            AuthenticationState.Error,
            undefined,
            error,
            this.pendingAuthUrl.length > 0,
            detail)),
        this.clock.nowMs());
    if (result.accepted) {
      this.updateActiveOperation(undefined);
    }
    return false;
  }

  private failFromError(operation: AsyncOperationContext, error: Error,
    fallbackCategory: ErrorCategory, diagnostic: string): boolean {
    const structured: StructuredError =
      this.structuredError(error, fallbackCategory, diagnostic);
    const result: StateUpdateResult =
      this.stateStore.completeOperation(
        operation,
        ApplicationStatePatch.authenticationOnly(
          this.authenticationSnapshot(
            AuthenticationState.Error,
            undefined,
            structured,
            this.pendingAuthUrl.length > 0,
            'The authentication operation failed')),
        this.clock.nowMs());
    if (result.accepted) {
      this.updateActiveOperation(undefined);
    }
    return false;
  }

  private failCurrentGeneration(error: Error,
    fallbackCategory: ErrorCategory, diagnostic: string): boolean {
    const generation: number =
      this.stateStore.snapshot().engineGeneration;
    return this.applyAuthenticationEvent(
      generation,
      AuthenticationState.Error,
      diagnostic,
      this.structuredError(error, fallbackCategory, diagnostic),
      this.pendingAuthUrl.length > 0);
  }

  private structuredError(error: Error,
    fallbackCategory: ErrorCategory, diagnostic: string): StructuredError {
    if (error instanceof LocalApiError) {
      return error.structuredError;
    }
    return StructuredErrorCatalogue.create(
      fallbackCategory,
      diagnostic,
      'Authentication operation failed; sensitive values are omitted',
      ErrorOrigin.ArkTS,
      this.clock.nowMs());
  }

  private shouldConnectAfterAuthentication(): boolean {
    return this.runtimeMode ===
      LoginRuntimeMode.ConnectAfterAuthentication;
  }

  private static authenticationRequired(
    status: TailscaleStatusView
  ): boolean {
    return status.backendState === TailscaleBackendState.NeedsLogin ||
      status.backendState === TailscaleBackendState.NeedsMachineAuth ||
      status.authUrl.length > 0;
  }

  private async pauseRuntimeForAuthentication(
    generation: number, diagnostic: string): Promise<boolean> {
    if (this.runtimeMode ===
      LoginRuntimeMode.ConnectAfterAuthentication) {
      return true;
    }
    const hadActiveOperation: boolean =
      this.activeOperation !== undefined;
    const activeRequestId: string =
      this.activeOperation === undefined ?
        '' : this.activeOperation.requestId;
    const activeOperationRevision: number =
      this.activeOperationRevision;
    this.requireExplicitConnection();
    try {
      const paused: TailscalePrefsView =
        await this.backend.setWantRunning(false);
      if (paused.wantRunning) {
        throw new Error(
          'the backend did not persist WantRunning=false');
      }
    } catch (error) {
      if (!this.isCurrentGeneration(generation) ||
        !this.activeOperationMatches(
          hadActiveOperation,
          activeRequestId,
          activeOperationRevision)) {
        return false;
      }
      this.failCurrentGeneration(
        error as Error,
        ErrorCategory.ControlPlane,
        diagnostic);
      return false;
    }
    return this.isCurrentGeneration(generation) &&
      this.activeOperationMatches(
        hadActiveOperation,
        activeRequestId,
        activeOperationRevision);
  }

  allowExplicitConnection(): void {
    if (this.runtimeMode === LoginRuntimeMode.ExplicitConnect) {
      this.explicitConnectionAllowedValue = true;
    }
  }

  requireExplicitConnection(): void {
    if (this.runtimeMode === LoginRuntimeMode.ExplicitConnect) {
      this.explicitConnectionAllowedValue = false;
    }
  }

  private shouldKeepRuntimeDisconnected(): boolean {
    return this.runtimeMode === LoginRuntimeMode.AuthenticationOnly ||
      (this.runtimeMode === LoginRuntimeMode.ExplicitConnect &&
        !this.explicitConnectionAllowedValue);
  }

  private isAuthenticatedState(state: AuthenticationState): boolean {
    return state === AuthenticationState.SignedIn ||
      state === AuthenticationState.Running;
  }

  private beginEngineOperation(prefix: string): AsyncOperationContext {
    this.requestSequence++;
    const operation: AsyncOperationContext =
      this.stateStore.beginEngineLifecycle(
        prefix + '-' + this.requestSequence.toString(),
        this.clock.nowMs(),
        ErrorOrigin.ArkTS);
    this.updateActiveOperation(operation);
    return operation;
  }

  private beginRegularOperation(prefix: string): AsyncOperationContext {
    this.requestSequence++;
    const operation: AsyncOperationContext =
      this.stateStore.beginOperation(
        prefix + '-' + this.requestSequence.toString(),
        this.clock.nowMs(),
        ErrorOrigin.ArkTS);
    this.updateActiveOperation(operation);
    return operation;
  }

  private cancelActiveOperation(): void {
    if (this.activeOperation !== undefined) {
      this.stateStore.cancelOperation(
        this.activeOperation,
        this.clock.nowMs(),
        ErrorOrigin.ArkTS);
      this.updateActiveOperation(undefined);
    }
  }

  private engineEvent(prefix: string,
    generation: number): AsyncOperationContext {
    this.requestSequence++;
    return new AsyncOperationContext(
      generation,
      this.stateStore.snapshot().vpnGeneration,
      prefix + '-' + this.requestSequence.toString(),
      false,
      this.clock.nowMs(),
      ErrorOrigin.GoRuntime);
  }

  private isCurrentGeneration(generation: number): boolean {
    return generation === this.stateStore.snapshot().engineGeneration;
  }

  private isActive(operation: AsyncOperationContext): boolean {
    return this.activeOperation !== undefined &&
      this.activeOperation.requestId === operation.requestId &&
      this.isCurrentGeneration(operation.engineGeneration);
  }

  private activeOperationMatches(
    hadActiveOperation: boolean,
    requestId: string,
    revision: number
  ): boolean {
    if (revision !== this.activeOperationRevision) {
      return false;
    }
    if (!hadActiveOperation) {
      return this.activeOperation === undefined;
    }
    return this.activeOperation !== undefined &&
      this.activeOperation.requestId === requestId;
  }

  private updateActiveOperation(
    operation: AsyncOperationContext | undefined
  ): void {
    if (this.activeOperation === operation) {
      return;
    }
    this.activeOperation = operation;
    this.activeOperationRevision += 1;
  }

  private applyProfileControlServer(
    profile: TailscaleLoginProfileView): void {
    if (profile.controlUrl.length > 0) {
      try {
        this.selectionValue =
          ControlServerPolicy.validate(profile.controlUrl);
      } catch (error) {
        // The validated prefs value remains authoritative if old profile
        // metadata is malformed. No profile or URL data is logged here.
      }
    }
  }

  private detailWithControlWarning(detail: string): string {
    if (!this.selectionValue.nonSaas) {
      return detail;
    }
    return detail + '. ' + NON_SAAS_CONTROL_WARNING;
  }
}

import { describe, expect, it } from '@ohos/hypium';
import {
  LocalApiClock,
  LoginBackend
} from '../main/ets/backend/LocalApiClient';
import {
  TailscaleBackendState,
  TailscaleLoginProfileView,
  TailscaleNetworkProfileView,
  TailscalePeerView,
  TailscalePrefsView,
  TailscaleProfileStatusView,
  TailscaleStatusView,
  TailscaleTailnetView,
  TailscaleUserProfileView
} from '../main/ets/backend/LocalApiModels';
import { LocalApiCodec } from '../main/ets/backend/LocalApiTransport';
import {
  DEFAULT_TAILSCALE_CONTROL_URL,
  LoginController,
  LoginRuntimeMode,
  NON_SAAS_CONTROL_WARNING
} from '../main/ets/auth/LoginController';
import {
  AuthBrowserLauncher,
  LinkOpener
} from '../main/ets/auth/AuthBrowserLauncher';
import {
  ApplicationStateStore,
  AuthenticationState
} from '../main/ets/state/ApplicationState';

class IncrementingClock implements LocalApiClock {
  private value: number = 100;

  nowMs(): number {
    this.value++;
    return this.value;
  }
}

class RecordingOpener implements LinkOpener {
  readonly opened: string[] = [];
  fail: boolean = false;

  openLink(link: string): Promise<void> {
    if (this.fail) {
      return Promise.reject(new Error('synthetic browser failure'));
    }
    this.opened.push(link);
    return Promise.resolve();
  }
}

class FakeLoginBackend implements LoginBackend {
  readonly calls: string[] = [];
  failWantRunning: boolean = false;
  wantRunningPauseBarrier: Promise<void> | undefined = undefined;
  statusValue: TailscaleStatusView = makeStatus(
    TailscaleBackendState.NeedsLogin, false);
  prefsValue: TailscalePrefsView = new TailscalePrefsView(
    DEFAULT_TAILSCALE_CONTROL_URL, true, false, true, '', false);
  profileStatusValue: TailscaleProfileStatusView =
    new TailscaleProfileStatusView(emptyProfile(), []);

  status(): Promise<TailscaleStatusView> {
    this.calls.push('status');
    return Promise.resolve(this.statusValue);
  }

  prefs(): Promise<TailscalePrefsView> {
    this.calls.push('prefs');
    return Promise.resolve(this.prefsValue);
  }

  profileStatus(): Promise<TailscaleProfileStatusView> {
    this.calls.push('profiles');
    return Promise.resolve(this.profileStatusValue);
  }

  startBackend(controlUrl: string,
    wantRunning: boolean): Promise<void> {
    this.calls.push('start:' + (wantRunning ? 'running' : 'stopped'));
    this.prefsValue = new TailscalePrefsView(
      controlUrl,
      wantRunning,
      this.prefsValue.loggedOut,
      this.prefsValue.corpDns,
      this.prefsValue.exitNodeId,
      this.prefsValue.exitNodeAllowLanAccess);
    return Promise.resolve();
  }

  resumeBackend(): Promise<void> {
    this.calls.push('resume');
    return Promise.resolve();
  }

  setWantRunning(
    wantRunning: boolean): Promise<TailscalePrefsView> {
    this.calls.push('want:' + (wantRunning ? 'true' : 'false'));
    if (this.failWantRunning) {
      return Promise.reject(
        new Error('synthetic WantRunning persistence failure'));
    }
    const persist: () => TailscalePrefsView =
      (): TailscalePrefsView => {
        this.prefsValue = new TailscalePrefsView(
          this.prefsValue.controlUrl,
          wantRunning,
          false,
          this.prefsValue.corpDns,
          this.prefsValue.exitNodeId,
          this.prefsValue.exitNodeAllowLanAccess);
        return this.prefsValue;
      };
    const barrier: Promise<void> | undefined =
      !wantRunning ? this.wantRunningPauseBarrier : undefined;
    if (barrier !== undefined) {
      return barrier.then(persist);
    }
    return Promise.resolve(persist());
  }

  startLoginInteractive(): Promise<void> {
    this.calls.push('login-interactive');
    return Promise.resolve();
  }

  logout(): Promise<void> {
    this.calls.push('logout');
    this.prefsValue = new TailscalePrefsView(
      this.prefsValue.controlUrl,
      false,
      true,
      this.prefsValue.corpDns,
      '',
      false);
    this.statusValue = makeStatus(
      TailscaleBackendState.NeedsLogin, false);
    return Promise.resolve();
  }

  switchProfile(profileId: string): Promise<void> {
    this.calls.push('switch:' + profileId);
    const profiles: TailscaleLoginProfileView[] =
      this.profileStatusValue.profiles;
    for (let index: number = 0; index < profiles.length; index++) {
      if (profiles[index].id === profileId) {
        this.profileStatusValue =
          new TailscaleProfileStatusView(
            profiles[index], profiles);
        break;
      }
    }
    return Promise.resolve();
  }
}

class ControllerFixture {
  readonly backend: FakeLoginBackend = new FakeLoginBackend();
  readonly store: ApplicationStateStore =
    new ApplicationStateStore(0);
  readonly opener: RecordingOpener = new RecordingOpener();
  readonly clock: IncrementingClock = new IncrementingClock();
  readonly controller: LoginController;

  constructor(runtimeMode: LoginRuntimeMode =
    LoginRuntimeMode.ConnectAfterAuthentication) {
    this.controller = new LoginController(
      this.backend,
      this.store,
      new AuthBrowserLauncher(this.opener),
      this.clock,
      runtimeMode);
  }
}

function emptyProfile(): TailscaleLoginProfileView {
  return makeProfile('', '', '');
}

function makeProfile(id: string, account: string,
  controlUrl: string): TailscaleLoginProfileView {
  return new TailscaleLoginProfileView(
    id,
    account,
    new TailscaleNetworkProfileView(
      'example.ts.net', 'example.ts.net', 'Example Tailnet'),
    new TailscaleUserProfileView(
      id.length > 0 ? '1' : '',
      account.length > 0 ? account + '@example.com' : '',
      account),
    id.length > 0 ? 'node-' + id : '',
    controlUrl);
}

function makeStatus(state: TailscaleBackendState, haveNodeKey: boolean,
  expired: boolean = false, authUrl: string = ''): TailscaleStatusView {
  let self: TailscalePeerView | undefined = undefined;
  let tailnet: TailscaleTailnetView | undefined = undefined;
  let addresses: string[] = [];
  if (haveNodeKey) {
    self = new TailscalePeerView(
      'self-1',
      'harmony',
      'harmony.example.ts.net.',
      state === TailscaleBackendState.Running,
      state === TailscaleBackendState.Running,
      expired,
      expired ? '2026-01-01T00:00:00Z' : '',
      '',
      '',
      '',
      false,
      false,
      ['100.64.0.1']);
    tailnet = new TailscaleTailnetView(
      'Example Tailnet', 'example.ts.net', true);
    addresses = ['100.64.0.1'];
  }
  return new TailscaleStatusView(
    state,
    haveNodeKey,
    authUrl,
    addresses,
    self,
    [],
    [],
    tailnet,
    '',
    []);
}

function notification(generation: number, type: string,
  fields: string): Uint8Array {
  return LocalApiCodec.encodeUtf8(
    '{"schema":1,"generation":' + generation.toString() +
      ',"type":"' + type + '"' + fields + '}');
}

export default function loginControllerTest(): void {
  describe('LoginController', () => {
    it('runsFirstLoginBrowserDeviceApprovalAndAuthenticatedSuccess',
      0, async () => {
        const fixture: ControllerFixture = new ControllerFixture();
        expect(await fixture.controller.startFirstLogin(
          DEFAULT_TAILSCALE_CONTROL_URL, true)).assertTrue();
        expect(fixture.controller.snapshot().authentication.state)
          .assertEqual(AuthenticationState.WaitingForAuthURL);
        const generation: number =
          fixture.controller.snapshot().engineGeneration;

        expect(await fixture.controller.handleNotification(
          notification(
            generation,
            'BrowseToURL',
            ',"url":"https://login.tailscale.com/a/synthetic"'),
          true)).assertTrue();
        expect(fixture.opener.opened.length).assertEqual(1);
        expect(fixture.controller.snapshot().authentication.state)
          .assertEqual(AuthenticationState.WaitingForAuthorization);

        expect(await fixture.controller.handleNotification(
          notification(
            generation,
            'BackendStateChanged',
            ',"state":"NeedsMachineAuth"'),
          true)).assertTrue();
        expect(fixture.controller.snapshot().authentication.state)
          .assertEqual(AuthenticationState.WaitingForDeviceApproval);

        const alice: TailscaleLoginProfileView =
          makeProfile('a001', 'Alice', DEFAULT_TAILSCALE_CONTROL_URL);
        fixture.backend.profileStatusValue =
          new TailscaleProfileStatusView(alice, [alice]);
        fixture.backend.statusValue =
          makeStatus(TailscaleBackendState.Running, true);
        expect(await fixture.controller.handleNotification(
          notification(
            generation,
            'BackendStateChanged',
            ',"state":"Running"'),
          true)).assertTrue();
        expect(fixture.controller.snapshot().authentication.state)
          .assertEqual(AuthenticationState.Running);
        expect(fixture.controller.snapshot().authentication.selectedProfileId)
          .assertEqual('a001');
        expect(fixture.backend.calls.includes('want:true')).assertTrue();
        expect(fixture.backend.calls.includes('start:running')).assertTrue();
        expect(fixture.backend.calls.includes('login-interactive')).assertTrue();
      });

    it('authenticatesWithoutStartingVpnAndCompletesInSignedInState',
      0, async () => {
        const fixture: ControllerFixture =
          new ControllerFixture(LoginRuntimeMode.AuthenticationOnly);
        expect(await fixture.controller.startFirstLogin(
          DEFAULT_TAILSCALE_CONTROL_URL, true)).assertTrue();
        expect(fixture.backend.calls.includes('start:stopped')).assertTrue();
        expect(fixture.backend.calls.includes('want:false')).assertTrue();
        expect(fixture.backend.calls.includes('want:true')).assertFalse();
        expect(fixture.backend.calls.includes('login-interactive')).assertTrue();

        const alice: TailscaleLoginProfileView =
          makeProfile('a001', 'Alice', DEFAULT_TAILSCALE_CONTROL_URL);
        fixture.backend.profileStatusValue =
          new TailscaleProfileStatusView(alice, [alice]);
        fixture.backend.statusValue =
          makeStatus(TailscaleBackendState.Running, true);
        fixture.backend.prefsValue = new TailscalePrefsView(
          DEFAULT_TAILSCALE_CONTROL_URL, true, false, true, '', false);
        const generation: number =
          fixture.controller.snapshot().engineGeneration;
        const callsBeforeCompletion: number =
          fixture.backend.calls.length;

        expect(await fixture.controller.handleNotification(
          notification(
            generation,
            'BackendStateChanged',
            ',"state":"Running"'),
          true)).assertTrue();
        expect(fixture.controller.snapshot().authentication.state)
          .assertEqual(AuthenticationState.SignedIn);
        expect(fixture.controller.snapshot().authentication.selectedProfileId)
          .assertEqual('a001');
        expect(fixture.backend.prefsValue.wantRunning).assertFalse();
        expect(fixture.backend.calls.slice(callsBeforeCompletion)
          .includes('want:false')).assertTrue();
        expect(await fixture.controller.cancelLogin()).assertFalse();
      });

    it('recoversPausedIdentityAsSignedInWithoutInteractiveLogin',
      0, async () => {
        const fixture: ControllerFixture =
          new ControllerFixture(LoginRuntimeMode.AuthenticationOnly);
        const alice: TailscaleLoginProfileView =
          makeProfile('a001', 'Alice', DEFAULT_TAILSCALE_CONTROL_URL);
        fixture.backend.profileStatusValue =
          new TailscaleProfileStatusView(alice, [alice]);
        fixture.backend.statusValue =
          makeStatus(TailscaleBackendState.Stopped, true);
        fixture.backend.prefsValue = new TailscalePrefsView(
          DEFAULT_TAILSCALE_CONTROL_URL, false, false, true, '', false);

        expect(await fixture.controller.recoverAfterRestart()).assertTrue();
        expect(fixture.controller.snapshot().authentication.state)
          .assertEqual(AuthenticationState.SignedIn);
        expect(fixture.controller.snapshot().authentication.accountDisplayName)
          .assertEqual('Alice');
        expect(fixture.backend.calls.includes('resume')).assertTrue();
        expect(fixture.backend.calls.includes('want:false')).assertTrue();
        expect(fixture.backend.calls.includes('login-interactive')).assertFalse();
      });

    it('pausesVpnRoleReloginUntilAnExplicitConnectAction',
      0, async () => {
        const fixture: ControllerFixture =
          new ControllerFixture(LoginRuntimeMode.ExplicitConnect);
        expect(await fixture.controller.startFirstLogin(
          DEFAULT_TAILSCALE_CONTROL_URL, true)).assertTrue();

        const alice: TailscaleLoginProfileView =
          makeProfile('a001', 'Alice', DEFAULT_TAILSCALE_CONTROL_URL);
        fixture.backend.profileStatusValue =
          new TailscaleProfileStatusView(alice, [alice]);
        fixture.backend.statusValue =
          makeStatus(TailscaleBackendState.Running, true);
        // LocalBackend turns this on when browser authentication completes.
        fixture.backend.prefsValue = new TailscalePrefsView(
          DEFAULT_TAILSCALE_CONTROL_URL, true, false, true, '', false);
        const generation: number =
          fixture.controller.snapshot().engineGeneration;

        expect(await fixture.controller.handleNotification(
          notification(
            generation,
            'BackendStateChanged',
            ',"state":"Running"'),
          true)).assertTrue();
        expect(fixture.backend.prefsValue.wantRunning).assertFalse();
        expect(fixture.controller.snapshot().authentication.state)
          .assertEqual(AuthenticationState.SignedIn);

        fixture.controller.allowExplicitConnection();
        fixture.backend.prefsValue = new TailscalePrefsView(
          DEFAULT_TAILSCALE_CONTROL_URL, true, false, true, '', false);
        const callsBeforeConnectRefresh: number =
          fixture.backend.calls.length;
        expect(await fixture.controller.refreshCurrentState()).assertTrue();
        expect(fixture.controller.snapshot().authentication.state)
          .assertEqual(AuthenticationState.Running);
        expect(fixture.backend.calls.slice(callsBeforeConnectRefresh)
          .includes('want:false')).assertFalse();
      });

    it('preservesAnExplicitlyRunningVpnDuringExtensionRecovery',
      0, async () => {
        const fixture: ControllerFixture =
          new ControllerFixture(LoginRuntimeMode.ExplicitConnect);
        const alice: TailscaleLoginProfileView =
          makeProfile('a001', 'Alice', DEFAULT_TAILSCALE_CONTROL_URL);
        fixture.backend.profileStatusValue =
          new TailscaleProfileStatusView(alice, [alice]);
        fixture.backend.statusValue =
          makeStatus(TailscaleBackendState.Running, true);
        fixture.backend.prefsValue = new TailscalePrefsView(
          DEFAULT_TAILSCALE_CONTROL_URL, true, false, true, '', false);

        expect(await fixture.controller.recoverAfterRestart()).assertTrue();
        expect(fixture.controller.snapshot().authentication.state)
          .assertEqual(AuthenticationState.Running);
        expect(fixture.backend.calls.includes('want:false')).assertFalse();
      });

    it('persistsExplicitConnectPauseBeforeNeedsLoginNotificationReturns',
      0, async () => {
        const fixture: ControllerFixture =
          new ControllerFixture(LoginRuntimeMode.ExplicitConnect);
        const alice: TailscaleLoginProfileView =
          makeProfile('a001', 'Alice', DEFAULT_TAILSCALE_CONTROL_URL);
        fixture.backend.profileStatusValue =
          new TailscaleProfileStatusView(alice, [alice]);
        fixture.backend.statusValue =
          makeStatus(TailscaleBackendState.Running, true);
        fixture.backend.prefsValue = new TailscalePrefsView(
          DEFAULT_TAILSCALE_CONTROL_URL, true, false, true, '', false);
        expect(await fixture.controller.recoverAfterRestart()).assertTrue();
        const generation: number =
          fixture.controller.snapshot().engineGeneration;

        fixture.backend.statusValue =
          makeStatus(TailscaleBackendState.NeedsLogin, true, true);
        const callsBeforeNeedsLogin: number =
          fixture.backend.calls.length;
        expect(await fixture.controller.handleNotification(
          notification(
            generation,
            'BackendStateChanged',
            ',"state":"NeedsLogin"'),
          true)).assertTrue();
        expect(fixture.backend.prefsValue.wantRunning).assertFalse();
        expect(fixture.backend.calls.slice(callsBeforeNeedsLogin)
          .includes('want:false')).assertTrue();
        expect(fixture.controller.snapshot().authentication.state)
          .assertEqual(AuthenticationState.ReauthenticationRequired);

        // LocalBackend enables WantRunning again when reauthentication
        // completes. The revoked allowance must pause it until Connect.
        fixture.backend.statusValue =
          makeStatus(TailscaleBackendState.Running, true);
        fixture.backend.prefsValue = new TailscalePrefsView(
          DEFAULT_TAILSCALE_CONTROL_URL, true, false, true, '', false);
        const callsBeforeCompletion: number =
          fixture.backend.calls.length;
        expect(await fixture.controller.handleNotification(
          notification(
            generation,
            'BackendStateChanged',
            ',"state":"Running"'),
          true)).assertTrue();
        expect(fixture.backend.prefsValue.wantRunning).assertFalse();
        expect(fixture.backend.calls.slice(callsBeforeCompletion)
          .includes('want:false')).assertTrue();
        expect(fixture.controller.snapshot().authentication.state)
          .assertEqual(AuthenticationState.SignedIn);
      });

    it('persistsExplicitConnectPauseBeforeBrowseToUrlNotificationReturns',
      0, async () => {
        const fixture: ControllerFixture =
          new ControllerFixture(LoginRuntimeMode.ExplicitConnect);
        const alice: TailscaleLoginProfileView =
          makeProfile('a001', 'Alice', DEFAULT_TAILSCALE_CONTROL_URL);
        fixture.backend.profileStatusValue =
          new TailscaleProfileStatusView(alice, [alice]);
        fixture.backend.statusValue =
          makeStatus(TailscaleBackendState.Running, true);
        fixture.backend.prefsValue = new TailscalePrefsView(
          DEFAULT_TAILSCALE_CONTROL_URL, true, false, true, '', false);
        expect(await fixture.controller.recoverAfterRestart()).assertTrue();
        const generation: number =
          fixture.controller.snapshot().engineGeneration;

        const callsBeforeBrowseToUrl: number =
          fixture.backend.calls.length;
        expect(await fixture.controller.handleNotification(
          notification(
            generation,
            'BrowseToURL',
            ',"url":"https://login.tailscale.com/a/reauth"'),
          true)).assertTrue();
        expect(fixture.backend.prefsValue.wantRunning).assertFalse();
        expect(fixture.backend.calls.slice(callsBeforeBrowseToUrl)
          .includes('want:false')).assertTrue();
        expect(fixture.controller.snapshot().authentication.state)
          .assertEqual(AuthenticationState.WaitingForAuthorization);

        fixture.backend.statusValue =
          makeStatus(TailscaleBackendState.Running, true);
        fixture.backend.prefsValue = new TailscalePrefsView(
          DEFAULT_TAILSCALE_CONTROL_URL, true, false, true, '', false);
        const callsBeforeCompletion: number =
          fixture.backend.calls.length;
        expect(await fixture.controller.handleNotification(
          notification(
            generation,
            'BackendStateChanged',
            ',"state":"Running"'),
          true)).assertTrue();
        expect(fixture.backend.prefsValue.wantRunning).assertFalse();
        expect(fixture.backend.calls.slice(callsBeforeCompletion)
          .includes('want:false')).assertTrue();
        expect(fixture.controller.snapshot().authentication.state)
          .assertEqual(AuthenticationState.SignedIn);
      });

    it('doesNotOpenStaleAuthUrlAfterOperationChangesDuringPause',
      0, async () => {
        const fixture: ControllerFixture =
          new ControllerFixture(LoginRuntimeMode.ExplicitConnect);
        const alice: TailscaleLoginProfileView =
          makeProfile('a001', 'Alice', DEFAULT_TAILSCALE_CONTROL_URL);
        fixture.backend.profileStatusValue =
          new TailscaleProfileStatusView(alice, [alice]);
        fixture.backend.statusValue =
          makeStatus(TailscaleBackendState.Running, true);
        fixture.backend.prefsValue = new TailscalePrefsView(
          DEFAULT_TAILSCALE_CONTROL_URL, true, false, true, '', false);
        expect(await fixture.controller.recoverAfterRestart()).assertTrue();
        const generation: number =
          fixture.controller.snapshot().engineGeneration;

        let releasePause: () => void = (): void => {
        };
        fixture.backend.wantRunningPauseBarrier =
          new Promise<void>((resolve: () => void): void => {
            releasePause = resolve;
          });
        const staleNotification: Promise<boolean> =
          fixture.controller.handleNotification(
            notification(
              generation,
              'BrowseToURL',
              ',"url":"https://login.tailscale.com/a/stale"'),
            true);
        await Promise.resolve();
        expect(await fixture.controller.logout()).assertTrue();
        expect(fixture.controller.snapshot().authentication.state)
          .assertEqual(AuthenticationState.SignedOut);

        releasePause();
        expect(await staleNotification).assertFalse();
        expect(fixture.opener.opened.length).assertEqual(0);
        expect(fixture.controller.snapshot().authentication.state)
          .assertEqual(AuthenticationState.SignedOut);
      });

    it('blocksBrowseToUrlWhenVpnPauseCannotBePersisted',
      0, async () => {
        const fixture: ControllerFixture =
          new ControllerFixture(LoginRuntimeMode.ExplicitConnect);
        const alice: TailscaleLoginProfileView =
          makeProfile('a001', 'Alice', DEFAULT_TAILSCALE_CONTROL_URL);
        fixture.backend.profileStatusValue =
          new TailscaleProfileStatusView(alice, [alice]);
        fixture.backend.statusValue =
          makeStatus(TailscaleBackendState.Running, true);
        fixture.backend.prefsValue = new TailscalePrefsView(
          DEFAULT_TAILSCALE_CONTROL_URL, true, false, true, '', false);
        expect(await fixture.controller.recoverAfterRestart()).assertTrue();
        const generation: number =
          fixture.controller.snapshot().engineGeneration;
        fixture.backend.failWantRunning = true;

        expect(await fixture.controller.handleNotification(
          notification(
            generation,
            'BrowseToURL',
            ',"url":"https://login.tailscale.com/a/blocked"'),
          true)).assertFalse();
        expect(fixture.backend.prefsValue.wantRunning).assertTrue();
        expect(fixture.opener.opened.length).assertEqual(0);
        expect(fixture.controller.snapshot().authentication.state)
          .assertEqual(AuthenticationState.Error);
        expect(fixture.controller.snapshot().authentication.detail
          .includes('VPN pause could not be persisted')).assertTrue();
      });

    it('abandonsLoginWithoutLoggingOutOrDeletingIdentity', 0, async () => {
      const fixture: ControllerFixture = new ControllerFixture();
      await fixture.controller.prepareBackend();
      await fixture.controller.beginInteractiveLogin(false);

      expect(await fixture.controller.cancelLogin()).assertTrue();
      expect(fixture.controller.snapshot().authentication.state)
        .assertEqual(AuthenticationState.Cancelled);
      expect(fixture.backend.calls.includes('want:false')).assertTrue();
      expect(fixture.backend.calls.includes('logout')).assertFalse();
    });

    it('keepsAuthUrlAvailableAfterBrowserFailureAndReopensIt',
      0, async () => {
        const fixture: ControllerFixture = new ControllerFixture();
        await fixture.controller.prepareBackend();
        await fixture.controller.beginInteractiveLogin(false);
        fixture.opener.fail = true;
        const generation: number =
          fixture.controller.snapshot().engineGeneration;
        await fixture.controller.handleNotification(
          notification(
            generation,
            'BrowseToURL',
            ',"url":"https://login.tailscale.com/a/reopen"'),
          true);
        expect(fixture.controller.snapshot().authentication.state)
          .assertEqual(AuthenticationState.Error);
        expect(fixture.controller.snapshot().authentication.authUrlAvailable)
          .assertTrue();

        fixture.opener.fail = false;
        expect(await fixture.controller.reopenAuthUrl(true)).assertTrue();
        expect(fixture.controller.snapshot().authentication.state)
          .assertEqual(AuthenticationState.WaitingForAuthorization);
        expect(fixture.opener.opened.length).assertEqual(1);
      });

    it('recoversSavedIdentityAfterKillWithoutStartingAnotherLogin',
      0, async () => {
        const fixture: ControllerFixture = new ControllerFixture();
        const alice: TailscaleLoginProfileView =
          makeProfile('a001', 'Alice', DEFAULT_TAILSCALE_CONTROL_URL);
        fixture.backend.profileStatusValue =
          new TailscaleProfileStatusView(alice, [alice]);
        fixture.backend.statusValue =
          makeStatus(TailscaleBackendState.Running, true);
        fixture.backend.prefsValue = new TailscalePrefsView(
          DEFAULT_TAILSCALE_CONTROL_URL, true, false, true, '', false);

        expect(await fixture.controller.recoverAfterRestart()).assertTrue();
        expect(fixture.controller.snapshot().authentication.state)
          .assertEqual(AuthenticationState.Running);
        expect(fixture.controller.snapshot().authentication.selectedProfileId)
          .assertEqual('a001');
        expect(fixture.backend.calls.includes('resume')).assertTrue();
        expect(fixture.backend.calls.includes('login-interactive')).assertFalse();
      });

    it('recoversAnInProgressAuthUrlAfterProcessKillWithoutPersistingIt',
      0, async () => {
        const fixture: ControllerFixture = new ControllerFixture();
        fixture.backend.statusValue = makeStatus(
          TailscaleBackendState.NeedsLogin,
          false,
          false,
          'https://login.tailscale.com/a/recovered');

        expect(await fixture.controller.recoverAfterRestart()).assertTrue();
        expect(fixture.controller.snapshot().authentication.state)
          .assertEqual(AuthenticationState.WaitingForAuthorization);
        expect(fixture.controller.snapshot().authentication.authUrlAvailable)
          .assertTrue();
        expect(fixture.opener.opened.length).assertEqual(0);
        expect(await fixture.controller.reopenAuthUrl(true)).assertTrue();
        expect(fixture.opener.opened.length).assertEqual(1);
        expect(fixture.backend.calls.includes('login-interactive')).assertFalse();
      });

    it('logsOutAndAllowsASeparateReloginAttempt', 0, async () => {
      const fixture: ControllerFixture = new ControllerFixture();
      const alice: TailscaleLoginProfileView =
        makeProfile('a001', 'Alice', DEFAULT_TAILSCALE_CONTROL_URL);
      fixture.backend.profileStatusValue =
        new TailscaleProfileStatusView(alice, [alice]);
      fixture.backend.statusValue =
        makeStatus(TailscaleBackendState.Running, true);
      await fixture.controller.recoverAfterRestart();

      expect(await fixture.controller.logout()).assertTrue();
      expect(fixture.controller.snapshot().authentication.state)
        .assertEqual(AuthenticationState.SignedOut);
      fixture.backend.prefsValue = new TailscalePrefsView(
        DEFAULT_TAILSCALE_CONTROL_URL, true, false, true, '', false);
      expect(await fixture.controller.beginInteractiveLogin(false))
        .assertTrue();
      expect(fixture.controller.snapshot().authentication.state)
        .assertEqual(AuthenticationState.WaitingForAuthURL);
      expect(fixture.backend.calls.includes('logout')).assertTrue();
    });

    it('makesExpiredKeysAnExplicitReauthenticationState', 0, async () => {
      const fixture: ControllerFixture = new ControllerFixture();
      const alice: TailscaleLoginProfileView =
        makeProfile('a001', 'Alice', DEFAULT_TAILSCALE_CONTROL_URL);
      fixture.backend.profileStatusValue =
        new TailscaleProfileStatusView(alice, [alice]);
      fixture.backend.statusValue =
        makeStatus(TailscaleBackendState.NeedsLogin, true, true);

      expect(await fixture.controller.recoverAfterRestart()).assertTrue();
      expect(fixture.controller.snapshot().authentication.state)
        .assertEqual(AuthenticationState.ReauthenticationRequired);
    });

    it('listsAndSwitchesExistingProfilesWithoutCreatingIdentity',
      0, async () => {
        const fixture: ControllerFixture = new ControllerFixture();
        const alice: TailscaleLoginProfileView =
          makeProfile('a001', 'Alice', DEFAULT_TAILSCALE_CONTROL_URL);
        const bob: TailscaleLoginProfileView =
          makeProfile('b002', 'Bob', DEFAULT_TAILSCALE_CONTROL_URL);
        fixture.backend.profileStatusValue =
          new TailscaleProfileStatusView(alice, [alice, bob]);
        fixture.backend.statusValue =
          makeStatus(TailscaleBackendState.Running, true);
        await fixture.controller.recoverAfterRestart();

        const profiles: TailscaleLoginProfileView[] =
          await fixture.controller.listProfiles();
        expect(profiles.length).assertEqual(2);
        expect(await fixture.controller.switchProfile('b002')).assertTrue();
        expect(fixture.controller.snapshot().authentication.selectedProfileId)
          .assertEqual('b002');
        expect(fixture.backend.calls.includes('switch:b002')).assertTrue();
        expect(fixture.backend.calls.includes('login-interactive')).assertFalse();
      });

    it('validatesAProfileControlServerBeforeBackendActivation',
      0, async () => {
        const fixture: ControllerFixture = new ControllerFixture();
        const alice: TailscaleLoginProfileView =
          makeProfile('a001', 'Alice', DEFAULT_TAILSCALE_CONTROL_URL);
        const unsafe: TailscaleLoginProfileView =
          makeProfile('b002', 'Bob', 'http://control.example.test');
        fixture.backend.profileStatusValue =
          new TailscaleProfileStatusView(alice, [alice, unsafe]);
        fixture.backend.statusValue =
          makeStatus(TailscaleBackendState.Running, true);
        await fixture.controller.recoverAfterRestart();

        expect(await fixture.controller.switchProfile('b002')).assertFalse();
        expect(fixture.backend.calls.includes('switch:b002')).assertFalse();
        expect(fixture.controller.snapshot().authentication.state)
          .assertEqual(AuthenticationState.Error);
      });

    it('rejectsStaleAndMalformedEventsBeforeOpeningBrowser',
      0, async () => {
        const fixture: ControllerFixture = new ControllerFixture();
        await fixture.controller.prepareBackend();
        const generation: number =
          fixture.controller.snapshot().engineGeneration;

        expect(await fixture.controller.handleNotification(
          notification(
            generation - 1,
            'BrowseToURL',
            ',"url":"https://login.tailscale.com/a/stale"'),
          true)).assertFalse();
        expect(fixture.opener.opened.length).assertEqual(0);

        expect(await fixture.controller.handleNotification(
          LocalApiCodec.encodeUtf8(
            '{"schema":1,"generation":' + generation.toString() +
              ',"type":"BackendStateChanged","state":"Invented"}'),
          true)).assertFalse();
        expect(fixture.controller.snapshot().authentication.state)
          .assertEqual(AuthenticationState.Error);
      });

    it('keepsNetworkLossExplicitAndRestoresRunningOnRefresh',
      0, async () => {
        const fixture: ControllerFixture = new ControllerFixture();
        const alice: TailscaleLoginProfileView =
          makeProfile('a001', 'Alice', DEFAULT_TAILSCALE_CONTROL_URL);
        fixture.backend.profileStatusValue =
          new TailscaleProfileStatusView(alice, [alice]);
        fixture.backend.statusValue =
          makeStatus(TailscaleBackendState.Running, true);
        await fixture.controller.recoverAfterRestart();

        expect(await fixture.controller.observeNetworkAvailable(false))
          .assertTrue();
        expect(fixture.controller.snapshot().authentication.state)
          .assertEqual(AuthenticationState.Connecting);
        expect(await fixture.controller.observeNetworkAvailable(true))
          .assertTrue();
        expect(fixture.controller.snapshot().authentication.state)
          .assertEqual(AuthenticationState.Running);
      });

    it('preservesCustomControlServerAndShowsNonSaasWarning',
      0, async () => {
        const fixture: ControllerFixture = new ControllerFixture();
        const customControl: string = 'https://headscale.example.test';
        fixture.backend.prefsValue = new TailscalePrefsView(
          customControl, true, false, true, '', false);

        expect(await fixture.controller.prepareBackend(customControl))
          .assertTrue();
        expect(fixture.controller.controlServer().controlUrl)
          .assertEqual(customControl);
        expect(fixture.controller.controlServer().nonSaas).assertTrue();
        expect(fixture.controller.snapshot().authentication.detail)
          .assertContain(NON_SAAS_CONTROL_WARNING);
      });
  });
}

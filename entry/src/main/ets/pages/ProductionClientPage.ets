import {
  ProductionRuntime,
  ProductionRuntimePhase,
  ProductionRuntimeSnapshot
} from '../app/ProductionRuntime';
import {
  ProductionClientStatePolicy
} from '../app/ProductionClientStatePolicy';
import {
  DEFAULT_TAILSCALE_CONTROL_URL
} from '../auth/LoginController';
import {
  TailscaleLoginProfileView
} from '../backend/LocalApiModels';
import {
  ProductionApplicationSnapshot,
  ProductionCoordinatorResult
} from '../integration/TailscaleApplicationCoordinator';
import {
  AuthenticationState,
  AuthenticationStateSnapshot,
  ExitNodeCandidateSnapshot,
  ExitNodeState,
  PeerStateSnapshot
} from '../state/ApplicationState';

@Component
export struct ProductionClientPage {
  @State runtime: ProductionRuntimeSnapshot =
    ProductionRuntime.snapshot();
  @State busy: boolean = false;
  @State actionDetail: string = '';
  @State actionFailed: boolean = false;
  @State diagnosticsExpanded: boolean = false;
  @State advancedServerExpanded: boolean = false;
  @State controlServer: string = DEFAULT_TAILSCALE_CONTROL_URL;
  @State profiles: Array<TailscaleLoginProfileView> = [];
  @State profilesLoading: boolean = false;
  private loadedProfileGeneration: string = '';

  aboutToAppear(): void {
    ProductionRuntime.setListener(
      (snapshot: ProductionRuntimeSnapshot): void => {
        this.runtime = snapshot;
        this.loadProfilesWhenNeeded();
      });
    this.runtime = ProductionRuntime.snapshot();
    // Account recovery never requests VPN authorization. A live extension is
    // reused when present; otherwise a login-only engine restores HUKS state.
    ProductionRuntime.ensureStartedAndRecovered().then(
      (result: ProductionCoordinatorResult): void => {
        this.applyResult(result);
        this.loadProfilesWhenNeeded();
      },
      (): void => {
        this.actionFailed = true;
        this.actionDetail =
          'Tailscale account state could not be recovered';
      });
  }

  aboutToDisappear(): void {
    ProductionRuntime.setListener(undefined);
  }

  private coordinator(): ProductionApplicationSnapshot | undefined {
    return this.runtime.coordinator;
  }

  private authenticationState(): AuthenticationState {
    const coordinator: ProductionApplicationSnapshot | undefined =
      this.coordinator();
    if (coordinator === undefined) {
      return AuthenticationState.SignedOut;
    }
    return coordinator.application.authentication.state;
  }

  private authenticationSnapshot():
    AuthenticationStateSnapshot | undefined {
    const coordinator: ProductionApplicationSnapshot | undefined =
      this.coordinator();
    return coordinator === undefined ?
      undefined :
      coordinator.application.authentication;
  }

  private hasSavedIdentity(): boolean {
    const authentication: AuthenticationStateSnapshot | undefined =
      this.authenticationSnapshot();
    return authentication !== undefined &&
      ProductionClientStatePolicy.hasSavedIdentity(authentication);
  }

  private isConnected(): boolean {
    const coordinator: ProductionApplicationSnapshot | undefined =
      this.coordinator();
    return coordinator !== undefined &&
      ProductionClientStatePolicy.isConnected(
        coordinator.application.authentication,
        coordinator.application.vpn);
  }

  private authenticationInProgress(): boolean {
    const state: AuthenticationState = this.authenticationState();
    return state !== AuthenticationState.SignedOut &&
      state !== AuthenticationState.SignedIn &&
      state !== AuthenticationState.Running &&
      state !== AuthenticationState.Cancelled &&
      state !== AuthenticationState.Error;
  }

  private authUrlAvailable(): boolean {
    const coordinator: ProductionApplicationSnapshot | undefined =
      this.coordinator();
    return coordinator !== undefined &&
      coordinator.application.authentication.authUrlAvailable;
  }

  private accountName(): string {
    const coordinator: ProductionApplicationSnapshot | undefined =
      this.coordinator();
    return coordinator === undefined ? '' :
      coordinator.application.authentication.accountDisplayName;
  }

  private tailnetName(): string {
    const coordinator: ProductionApplicationSnapshot | undefined =
      this.coordinator();
    return coordinator === undefined ? '' :
      coordinator.application.tailnet.tailnetName;
  }

  private localDeviceName(): string {
    const coordinator: ProductionApplicationSnapshot | undefined =
      this.coordinator();
    return coordinator === undefined ? '' :
      coordinator.application.tailnet.localDeviceName;
  }

  private localAddresses(): Array<string> {
    const coordinator: ProductionApplicationSnapshot | undefined =
      this.coordinator();
    return coordinator === undefined ? [] :
      coordinator.application.tailnet.localAddresses;
  }

  private peers(): Array<PeerStateSnapshot> {
    const coordinator: ProductionApplicationSnapshot | undefined =
      this.coordinator();
    return coordinator === undefined ? [] :
      coordinator.application.tailnet.peers;
  }

  private exitNodes(): Array<ExitNodeCandidateSnapshot> {
    const coordinator: ProductionApplicationSnapshot | undefined =
      this.coordinator();
    return coordinator === undefined ? [] :
      coordinator.application.exitNode.candidates;
  }

  private selectedExitNodeId(): string {
    const coordinator: ProductionApplicationSnapshot | undefined =
      this.coordinator();
    return coordinator === undefined ? '' :
      coordinator.application.exitNode.selectedNodeId;
  }

  private exitNodeLanAccess(): boolean {
    const coordinator: ProductionApplicationSnapshot | undefined =
      this.coordinator();
    return coordinator !== undefined &&
      coordinator.application.exitNode.allowLanAccess;
  }

  private exitNodeState(): ExitNodeState {
    const coordinator: ProductionApplicationSnapshot | undefined =
      this.coordinator();
    return coordinator === undefined ?
      ExitNodeState.Disabled :
      coordinator.application.exitNode.state;
  }

  private runtimeStatusTitle(): string {
    switch (this.runtime.phase) {
      case ProductionRuntimePhase.Ready:
        return this.isConnected() ?
          'Connected' :
          (this.hasSavedIdentity() ? 'Signed in' : 'Ready to sign in');
      case ProductionRuntimePhase.RequestingAuthorization:
        return 'VPN Authorization Required';
      case ProductionRuntimePhase.Initializing:
        return 'Starting Tailscale';
      case ProductionRuntimePhase.Stopping:
        return 'Disconnecting';
      case ProductionRuntimePhase.Error:
        return 'Action Required';
      default:
        return 'Disconnected';
    }
  }

  private signIn(): void {
    const candidate: string = this.controlServer.trim();
    const controlUrl: string = candidate.length === 0 ?
      DEFAULT_TAILSCALE_CONTROL_URL : candidate;
    this.runAction(ProductionRuntime.signIn(controlUrl), true);
  }

  private reopenBrowser(): void {
    this.runAction(
      ProductionRuntime.reopenAuthenticationUrl(),
      false);
  }

  private cancelSignIn(): void {
    this.runAction(
      ProductionRuntime.cancelInteractiveLogin(),
      false);
  }

  private disconnect(): void {
    this.runAction(
      ProductionRuntime.disconnectTailnet(),
      true);
  }

  private connect(): void {
    this.runAction(
      ProductionRuntime.connectTailnet(),
      true);
  }

  private logout(): void {
    this.runAction(ProductionRuntime.logout(), true);
  }

  private switchProfile(profileId: string): void {
    this.runAction(
      ProductionRuntime.switchProfile(profileId),
      true);
  }

  private selectExitNode(stableNodeId: string): void {
    this.runAction(
      ProductionRuntime.selectExitNode(
        stableNodeId,
        this.exitNodeLanAccess()),
      true);
  }

  private disableExitNode(): void {
    this.runAction(
      ProductionRuntime.disableExitNode(),
      true);
  }

  private toggleLanAccess(): void {
    this.runAction(
      ProductionRuntime.setExitNodeLanAccess(
        !this.exitNodeLanAccess()),
      true);
  }

  private refreshStatus(): void {
    this.runAction(
      ProductionRuntime.refreshOperationalState(),
      true);
  }

  private stopExtension(): void {
    this.runAction(ProductionRuntime.stopExtension(), true);
  }

  private runAction(
    operation: Promise<ProductionCoordinatorResult>,
    refreshProfiles: boolean
  ): void {
    this.busy = true;
    this.actionFailed = false;
    operation.then(
      (result: ProductionCoordinatorResult): void => {
        this.applyResult(result);
        if (refreshProfiles) {
          this.loadedProfileGeneration = '';
          this.loadProfilesWhenNeeded();
        }
      },
      (): void => {
        this.actionFailed = true;
        this.actionDetail =
          'The requested Tailscale operation did not complete';
      }).finally((): void => {
        this.busy = false;
      });
  }

  private applyResult(result: ProductionCoordinatorResult): void {
    this.actionFailed = !result.accepted;
    this.actionDetail = result.detail;
  }

  private loadProfilesWhenNeeded(): void {
    const coordinator: ProductionApplicationSnapshot | undefined =
      this.coordinator();
    if (coordinator === undefined ||
      !this.hasSavedIdentity() ||
      this.profilesLoading) {
      return;
    }
    const key: string =
      coordinator.engineGeneration.toString() + ':' +
      coordinator.application.authentication.selectedProfileId;
    if (this.loadedProfileGeneration === key) {
      return;
    }
    this.profilesLoading = true;
    ProductionRuntime.listProfiles().then(
      (profiles: Array<TailscaleLoginProfileView>): void => {
        this.profiles = profiles;
        this.loadedProfileGeneration = key;
      },
      (): void => {
        this.actionFailed = true;
        this.actionDetail =
          'Saved Tailscale profiles could not be listed';
      }).finally((): void => {
        this.profilesLoading = false;
      });
  }

  build() {
    Scroll() {
      Column({ space: 16 }) {
        Column({ space: 6 }) {
          Text('TAILSCALE FOR HARMONYOS')
            .fontSize(13)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.accent'))
            .letterSpacing(1.3)
            .width('100%')
          Text('Your tailnet, native on HarmonyOS')
            .fontSize(28)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.primary_text'))
            .width('100%')
          Text('Independent community client')
            .fontSize(14)
            .fontColor($r('app.color.secondary_text'))
            .width('100%')
        }
        .width('100%')

        Column({ space: 10 }) {
          Row() {
            Column({ space: 4 }) {
              Text(this.runtimeStatusTitle())
                .fontSize(20)
                .fontWeight(FontWeight.Bold)
                .fontColor(
                  this.runtime.phase === ProductionRuntimePhase.Error ?
                    $r('app.color.danger') :
                    (this.isConnected() ?
                      $r('app.color.success') :
                      $r('app.color.primary_text')))
                .width('100%')
              Text(this.runtime.detail)
                .fontSize(14)
                .fontColor($r('app.color.secondary_text'))
                .width('100%')
            }
            .layoutWeight(1)
            Text(this.isConnected() ?
              'ACTIVE' :
              (this.hasSavedIdentity() ? 'SIGNED IN' : this.runtime.phase))
              .fontSize(12)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.isConnected() ?
                $r('app.color.success') :
                $r('app.color.secondary_text'))
          }
          .width('100%')
          if (this.runtime.phase ===
            ProductionRuntimePhase.RequestingAuthorization) {
            Text(
              'Approve the system VPN dialog to continue. If no dialog ' +
              'appears, this system image may not include the VPN dialog.')
              .fontSize(13)
              .fontColor($r('app.color.secondary_text'))
              .width('100%')
          }
        }
        .width('100%')
        .padding(20)
        .backgroundColor($r('app.color.surface'))
        .borderRadius(20)

        if (!this.hasSavedIdentity()) {
          Column({ space: 12 }) {
            Text(this.authenticationInProgress() ?
              'Finish signing in' : 'Sign in to Tailscale')
              .fontSize(19)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.primary_text'))
              .width('100%')
            if (this.coordinator() !== undefined) {
              Text(
                this.coordinator()!.application.authentication.detail)
                .fontSize(14)
                .fontColor($r('app.color.secondary_text'))
                .width('100%')
            }
            Button(this.busy ? 'Working…' : 'Sign in with Tailscale')
              .height(48)
              .width('100%')
              .enabled(!this.busy)
              .opacity(this.busy ? 0.45 : 1.0)
              .backgroundColor($r('app.color.accent'))
              .fontColor($r('app.color.surface'))
              .accessibilityText(
                'Open the browser and sign in with Tailscale')
              .onClick(() => {
                this.signIn();
              })
            Text(
              'Signing in opens your browser. HarmonyOS asks for VPN ' +
              'permission only after you choose Connect.')
              .fontSize(12)
              .fontColor($r('app.color.secondary_text'))
              .width('100%')
            Row() {
              Text('Custom control server')
                .fontSize(14)
                .fontColor($r('app.color.accent'))
              Blank()
              Text(this.advancedServerExpanded ? 'Hide' : 'Advanced')
                .fontSize(13)
                .fontColor($r('app.color.secondary_text'))
            }
            .width('100%')
            .accessibilityText('Toggle custom control server settings')
            .onClick(() => {
              this.advancedServerExpanded =
                !this.advancedServerExpanded;
            })
            if (this.advancedServerExpanded) {
              TextInput({
                text: this.controlServer,
                placeholder: DEFAULT_TAILSCALE_CONTROL_URL
              })
                .height(44)
                .fontColor($r('app.color.primary_text'))
                .backgroundColor($r('app.color.page_background'))
                .onChange((value: string): void => {
                  this.controlServer = value;
                })
                .accessibilityText(
                  'HTTPS Tailscale or Headscale control server URL')
              Text(
                'Only HTTPS is accepted. A custom server controls identity, ' +
                'trust, and tailnet policy.')
                .fontSize(12)
                .fontColor($r('app.color.secondary_text'))
                .width('100%')
            }
            if (this.authUrlAvailable()) {
              Row({ space: 10 }) {
                Button('Open browser again')
                  .layoutWeight(1)
                  .height(44)
                  .backgroundColor(Color.Transparent)
                  .fontColor($r('app.color.accent'))
                  .border({
                    width: 1,
                    color: $r('app.color.accent'),
                    radius: 22
                  })
                  .accessibilityText(
                    'Open the validated authentication page again')
                  .onClick(() => {
                    this.reopenBrowser();
                  })
                Button('Cancel sign-in')
                  .layoutWeight(1)
                  .height(44)
                  .backgroundColor(Color.Transparent)
                  .fontColor($r('app.color.danger'))
                  .border({
                    width: 1,
                    color: $r('app.color.danger'),
                    radius: 22
                  })
                  .accessibilityText('Cancel the current sign-in request')
                  .onClick(() => {
                    this.cancelSignIn();
                  })
              }
              .width('100%')
            }
          }
          .width('100%')
          .padding(20)
          .backgroundColor($r('app.color.surface'))
          .borderRadius(20)
        }

        if (this.hasSavedIdentity() &&
          this.coordinator() !== undefined) {
          Column({ space: 10 }) {
            Text('Tailnet')
              .fontSize(19)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.primary_text'))
              .width('100%')
            Row() {
              Text('Account')
                .fontColor($r('app.color.secondary_text'))
              Blank()
              Text(this.accountName())
                .fontColor($r('app.color.primary_text'))
            }
            .width('100%')
            Row() {
              Text('Tailnet')
                .fontColor($r('app.color.secondary_text'))
              Blank()
              Text(this.tailnetName())
                .fontColor($r('app.color.primary_text'))
            }
            .width('100%')
            Row() {
              Text('This device')
                .fontColor($r('app.color.secondary_text'))
              Blank()
              Text(this.localDeviceName())
                .fontColor($r('app.color.primary_text'))
            }
            .width('100%')
            Row() {
              Text('MagicDNS')
                .fontColor($r('app.color.secondary_text'))
              Blank()
              Text(
                this.coordinator()!.application.tailnet.magicDnsEnabled ?
                  'Enabled' : 'Disabled')
                .fontColor(
                  this.coordinator()!.application.tailnet.magicDnsEnabled ?
                    $r('app.color.success') :
                    $r('app.color.secondary_text'))
            }
            .width('100%')
            Text('Tailscale addresses')
              .fontSize(13)
              .fontColor($r('app.color.secondary_text'))
              .width('100%')
            if (this.localAddresses().length === 0) {
              Text('No address assigned')
                .fontSize(14)
                .fontColor($r('app.color.secondary_text'))
                .width('100%')
            } else {
              ForEach(
                this.localAddresses(),
                (address: string): void => {
                  Text(address)
                    .fontSize(14)
                    .fontColor($r('app.color.primary_text'))
                    .width('100%')
                },
                (address: string): string => address)
            }
          }
          .width('100%')
          .padding(20)
          .backgroundColor($r('app.color.surface'))
          .borderRadius(20)

          Column({ space: 10 }) {
            Row() {
              Text('Profiles')
                .fontSize(19)
                .fontWeight(FontWeight.Bold)
                .fontColor($r('app.color.primary_text'))
              Blank()
              Text(this.profilesLoading ? 'Loading…' : 'Saved identities')
                .fontSize(12)
                .fontColor($r('app.color.secondary_text'))
            }
            .width('100%')
            if (this.profiles.length === 0) {
              Text('No additional profiles reported')
                .fontSize(14)
                .fontColor($r('app.color.secondary_text'))
                .width('100%')
            } else {
              ForEach(
                this.profiles,
                (profile: TailscaleLoginProfileView): void => {
                  Row({ space: 8 }) {
                    Column({ space: 2 }) {
                      Text(profile.accountDisplayName)
                        .fontSize(14)
                        .fontWeight(FontWeight.Medium)
                        .fontColor($r('app.color.primary_text'))
                        .width('100%')
                      Text(profile.networkProfile.tailnetDisplayName)
                        .fontSize(12)
                        .fontColor($r('app.color.secondary_text'))
                        .width('100%')
                    }
                    .layoutWeight(1)
                    Button(
                      profile.id ===
                        this.coordinator()!.application.authentication
                          .selectedProfileId ?
                        'Current' : 'Switch')
                      .height(36)
                      .enabled(
                        !this.busy &&
                        profile.id !==
                          this.coordinator()!.application.authentication
                            .selectedProfileId)
                      .opacity(
                        profile.id ===
                          this.coordinator()!.application.authentication
                            .selectedProfileId ? 0.55 : 1.0)
                      .backgroundColor(Color.Transparent)
                      .fontColor($r('app.color.accent'))
                      .accessibilityText(
                        'Switch to profile ' + profile.accountDisplayName)
                      .onClick(() => {
                        this.switchProfile(profile.id);
                      })
                  }
                  .width('100%')
                },
                (profile: TailscaleLoginProfileView): string => profile.id)
            }
          }
          .width('100%')
          .padding(20)
          .backgroundColor($r('app.color.surface'))
          .borderRadius(20)

          Column({ space: 10 }) {
            Row() {
              Text('Peers')
                .fontSize(19)
                .fontWeight(FontWeight.Bold)
                .fontColor($r('app.color.primary_text'))
              Blank()
              Text(this.peers().length.toString())
                .fontSize(13)
                .fontColor($r('app.color.secondary_text'))
            }
            .width('100%')
            if (this.peers().length === 0) {
              Text('No peers reported by LocalAPI')
                .fontSize(14)
                .fontColor($r('app.color.secondary_text'))
                .width('100%')
            } else {
              ForEach(
                this.peers(),
                (peer: PeerStateSnapshot): void => {
                  Column({ space: 3 }) {
                    Row() {
                      Text(peer.displayName)
                        .fontSize(15)
                        .fontWeight(FontWeight.Medium)
                        .fontColor($r('app.color.primary_text'))
                      Blank()
                      Text(peer.online ? 'ONLINE' : 'OFFLINE')
                        .fontSize(11)
                        .fontWeight(FontWeight.Bold)
                        .fontColor(peer.online ?
                          $r('app.color.success') :
                          $r('app.color.secondary_text'))
                    }
                    .width('100%')
                    Text(peer.dnsName)
                      .fontSize(12)
                      .fontColor($r('app.color.secondary_text'))
                      .width('100%')
                    Text(peer.addresses.join(' · '))
                      .fontSize(12)
                      .fontColor($r('app.color.secondary_text'))
                      .width('100%')
                    Text(
                      'Path: ' +
                      (peer.currentEndpoint.length > 0 ?
                        'Direct ' + peer.currentEndpoint :
                        (peer.relayRegion.length > 0 ?
                          'DERP ' + peer.relayRegion :
                          'Not reported')))
                      .fontSize(12)
                      .fontColor($r('app.color.secondary_text'))
                      .width('100%')
                    if (peer.lastSeen.length > 0) {
                      Text('Last seen: ' + peer.lastSeen)
                        .fontSize(12)
                        .fontColor($r('app.color.secondary_text'))
                        .width('100%')
                    }
                    if (peer.keyExpiry.length > 0) {
                      Text('Key expiry: ' + peer.keyExpiry)
                        .fontSize(12)
                        .fontColor($r('app.color.secondary_text'))
                        .width('100%')
                    }
                    Text(peer.exitNodeCapable ?
                      'Exit Node capable' : 'Standard peer')
                      .fontSize(12)
                      .fontColor($r('app.color.secondary_text'))
                      .width('100%')
                  }
                  .width('100%')
                  .padding({ top: 7, bottom: 7 })
                },
                (peer: PeerStateSnapshot): string => peer.stableNodeId)
            }
          }
          .width('100%')
          .padding(20)
          .backgroundColor($r('app.color.surface'))
          .borderRadius(20)

          Column({ space: 10 }) {
            Row() {
              Text('Exit Node')
                .fontSize(19)
                .fontWeight(FontWeight.Bold)
                .fontColor($r('app.color.primary_text'))
              Blank()
              Text(this.exitNodeState())
                .fontSize(12)
                .fontWeight(FontWeight.Bold)
                .fontColor(
                  this.exitNodeState() === ExitNodeState.Active ?
                    $r('app.color.success') :
                    (this.exitNodeState() ===
                      ExitNodeState.DegradedFailClosed ||
                      this.exitNodeState() ===
                        ExitNodeState.ErrorFailClosed ?
                      $r('app.color.danger') :
                      $r('app.color.secondary_text')))
            }
            .width('100%')
            Text(this.coordinator()!.application.exitNode.detail)
              .fontSize(13)
              .fontColor($r('app.color.secondary_text'))
              .width('100%')
            Button(
              this.selectedExitNodeId().length === 0 ?
                'None — selected' : 'None')
              .height(40)
              .width('100%')
              .enabled(
                !this.busy &&
                this.selectedExitNodeId().length > 0)
              .backgroundColor(Color.Transparent)
              .fontColor($r('app.color.accent'))
              .border({
                width: 1,
                color: $r('app.color.divider'),
                radius: 20
              })
              .accessibilityText('Disable Exit Node routing')
              .onClick(() => {
                this.disableExitNode();
              })
            ForEach(
              this.exitNodes(),
              (candidate: ExitNodeCandidateSnapshot): void => {
                Row({ space: 8 }) {
                  Column({ space: 2 }) {
                    Text(candidate.displayName)
                      .fontSize(14)
                      .fontWeight(FontWeight.Medium)
                      .fontColor($r('app.color.primary_text'))
                      .width('100%')
                    Text(
                      candidate.dnsName + ' · ' +
                      (candidate.online ? 'Online' : 'Offline'))
                      .fontSize(12)
                      .fontColor($r('app.color.secondary_text'))
                      .width('100%')
                    Text(candidate.addresses.join(' · '))
                      .fontSize(12)
                      .fontColor($r('app.color.secondary_text'))
                      .width('100%')
                  }
                  .layoutWeight(1)
                  Button(
                    candidate.stableNodeId ===
                      this.selectedExitNodeId() ?
                      'Selected' : 'Use')
                    .height(36)
                    .enabled(
                      !this.busy &&
                      candidate.online &&
                      candidate.keyValid &&
                      candidate.stableNodeId !==
                        this.selectedExitNodeId())
                    .opacity(
                      candidate.online && candidate.keyValid ?
                        1.0 : 0.45)
                    .backgroundColor(Color.Transparent)
                    .fontColor($r('app.color.accent'))
                    .accessibilityText(
                      'Use Exit Node ' + candidate.displayName)
                    .onClick(() => {
                      this.selectExitNode(candidate.stableNodeId);
                    })
                }
                .width('100%')
              },
              (candidate: ExitNodeCandidateSnapshot): string =>
                candidate.stableNodeId)
            if (this.selectedExitNodeId().length > 0) {
              Button(this.exitNodeLanAccess() ?
                'LAN access: On' : 'LAN access: Off')
                .height(42)
                .width('100%')
                .enabled(!this.busy)
                .backgroundColor(Color.Transparent)
                .fontColor($r('app.color.accent'))
                .border({
                  width: 1,
                  color: $r('app.color.accent'),
                  radius: 21
                })
                .accessibilityText(
                  'Toggle local LAN access while using the Exit Node')
                .onClick(() => {
                  this.toggleLanAccess();
                })
              Text(
                'Route status: ' +
                (this.coordinator()!.application.exitNode
                  .defaultRouteApplied ?
                  'default route applied' :
                  'default route not verified') +
                '. Public egress: not independently verified.')
                .fontSize(12)
                .fontColor($r('app.color.secondary_text'))
                .width('100%')
            }
          }
          .width('100%')
          .padding(20)
          .backgroundColor($r('app.color.surface'))
          .borderRadius(20)

          if (this.coordinator()!.application.health.warnings.length > 0) {
            Column({ space: 6 }) {
              Text('Health warnings')
                .fontSize(17)
                .fontWeight(FontWeight.Bold)
                .fontColor($r('app.color.danger'))
                .width('100%')
              ForEach(
                this.coordinator()!.application.health.warnings,
                (warning: string): void => {
                  Text(warning)
                    .fontSize(13)
                    .fontColor($r('app.color.primary_text'))
                    .width('100%')
                },
                (warning: string): string => warning)
            }
            .width('100%')
            .padding(18)
            .backgroundColor($r('app.color.surface'))
            .border({
              width: 1,
              color: $r('app.color.danger'),
              radius: 16
            })
          }

          Row({ space: 10 }) {
            Button(this.isConnected() ? 'Disconnect' : 'Connect')
              .layoutWeight(1)
              .height(46)
              .enabled(!this.busy)
              .backgroundColor(Color.Transparent)
              .fontColor(this.isConnected() ?
                $r('app.color.danger') :
                $r('app.color.accent'))
              .border({
                width: 1,
                color: this.isConnected() ?
                  $r('app.color.danger') :
                  $r('app.color.accent'),
                radius: 23
              })
              .accessibilityText(this.isConnected() ?
                'Disconnect packet forwarding and restore normal networking' :
                'Request VPN access and connect protected Tailnet packet forwarding')
              .onClick(() => {
                if (this.isConnected()) {
                  this.disconnect();
                } else {
                  this.connect();
                }
              })
            Button('Log out')
              .layoutWeight(1)
              .height(46)
              .enabled(!this.busy)
              .backgroundColor($r('app.color.danger'))
              .fontColor($r('app.color.surface'))
              .accessibilityText(
                'Log out of the active Tailscale profile')
              .onClick(() => {
                this.logout();
              })
          }
          .width('100%')
        }

        if (this.actionDetail.length > 0) {
          Column({ space: 5 }) {
            Text(this.actionFailed ? 'Action failed' : 'Status')
              .fontSize(15)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.actionFailed ?
                $r('app.color.danger') :
                $r('app.color.primary_text'))
              .width('100%')
            Text(this.actionDetail)
              .fontSize(13)
              .fontColor($r('app.color.secondary_text'))
              .width('100%')
          }
          .width('100%')
          .padding(16)
          .backgroundColor($r('app.color.surface'))
          .borderRadius(14)
        }

        Column({ space: 10 }) {
          Row() {
            Text('Diagnostics')
              .fontSize(17)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.primary_text'))
            Blank()
            Text(this.diagnosticsExpanded ? 'Hide' : 'Show')
              .fontSize(14)
              .fontColor($r('app.color.accent'))
          }
          .width('100%')
          .accessibilityText('Toggle production diagnostics')
          .onClick(() => {
            this.diagnosticsExpanded = !this.diagnosticsExpanded;
          })
          if (this.diagnosticsExpanded) {
            Divider()
              .color($r('app.color.divider'))
            Text('Runtime: ' + this.runtime.phase)
              .fontSize(13)
              .fontColor($r('app.color.secondary_text'))
              .width('100%')
            Text('Engine owner: ' + this.runtime.owner)
              .fontSize(13)
              .fontColor($r('app.color.secondary_text'))
              .width('100%')
            if (this.coordinator() !== undefined) {
              Text(
                'Engine generation: ' +
                this.coordinator()!.engineGeneration.toString())
                .fontSize(13)
                .fontColor($r('app.color.secondary_text'))
                .width('100%')
              Text(
                'VPN phase: ' + this.coordinator()!.vpn.phase)
                .fontSize(13)
                .fontColor($r('app.color.secondary_text'))
                .width('100%')
              Text(
                'Socket protection: ' +
                this.coordinator()!.vpn.socketProtectionReady.toString())
                .fontSize(13)
                .fontColor($r('app.color.secondary_text'))
                .width('100%')
              Text(
                'Default route: ' +
                this.coordinator()!.vpn.defaultRouteActive.toString())
                .fontSize(13)
                .fontColor($r('app.color.secondary_text'))
                .width('100%')
              Text(
                'Physical IPv6: ' +
                this.coordinator()!.vpn.physicalIpv6Available.toString())
                .fontSize(13)
                .fontColor($r('app.color.secondary_text'))
                .width('100%')
              Text(
                'Native events / stale: ' +
                this.coordinator()!.nativeEventCount.toString() + ' / ' +
                this.coordinator()!.staleEventCount.toString())
                .fontSize(13)
                .fontColor($r('app.color.secondary_text'))
                .width('100%')
            }
            Row({ space: 8 }) {
              Button('Refresh status')
                .layoutWeight(1)
                .height(40)
                .enabled(!this.busy)
                .backgroundColor(Color.Transparent)
                .fontColor($r('app.color.accent'))
                .onClick(() => {
                  this.refreshStatus();
                })
              Button('Stop engine')
                .layoutWeight(1)
                .height(40)
                .enabled(!this.busy)
                .backgroundColor(Color.Transparent)
                .fontColor($r('app.color.danger'))
                .onClick(() => {
                  this.stopExtension();
                })
            }
            .width('100%')
          }
        }
        .width('100%')
        .padding(18)
        .backgroundColor($r('app.color.surface'))
        .borderRadius(16)

        Text(
          'Independent community project — not affiliated with, endorsed ' +
          'by, or sponsored by Tailscale Inc.')
          .fontSize(12)
          .fontColor($r('app.color.secondary_text'))
          .textAlign(TextAlign.Center)
          .width('100%')
          .padding({ bottom: 12 })
      }
      .width('100%')
      .padding({
        top: 28,
        left: 20,
        right: 20,
        bottom: 28
      })
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.page_background'))
    .scrollBar(BarState.Auto)
  }
}

import { util } from '@kit.ArkTS';
import {
  AuthBrowserLauncher
} from '../auth/AuthBrowserLauncher';
import {
  DEFAULT_TAILSCALE_CONTROL_URL,
  LoginController
} from '../auth/LoginController';
import {
  LocalApiClock,
  SystemLocalApiClock,
  TailscaleLocalApiClient
} from '../backend/LocalApiClient';
import {
  ApplicationStateSnapshot,
  ApplicationStateStore
} from '../state/ApplicationState';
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
  PlatformVpnSnapshot,
  PlatformRequestCompletionDisposition,
  SecureStorePlatformReply,
  SecureStorePlatformService
} from './PlatformVpnBroker';

const MAXIMUM_STATE_DIRECTORY_LENGTH: number = 4096;
const CLEANUP_WAIT_BOUND_MS: number = 1500;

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
    stateStore?: ApplicationStateStore
  ) {
    this.engine = engine;
    this.vpnBroker = vpnBroker;
    this.secureStore = secureStore;
    this.clock = clock;
    this.stateStore =
      stateStore ?? new ApplicationStateStore(clock.nowMs());
    const transport: NativeEngineLocalApiTransport =
      new NativeEngineLocalApiTransport(this.engine, this, this);
    this.backend = new TailscaleLocalApiClient(transport, clock);
    this.login = new LoginController(
      this.backend,
      this.stateStore,
      browser,
      clock);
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
        return this.recordApplied(
          'Tailnet packet forwarding was disconnected explicitly');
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
          await this.login.observeNetworkAvailable(snapshot.available);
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
      this.touch();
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
        await this.login.handleNotification(
          payload,
          this.foregroundValue);
        this.touch();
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
    this.generationValue = 0;
    this.platformReadyValue = false;
    this.notificationWatchValue = false;
    this.loginGenerationBoundValue = false;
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
          this.loginGenerationBoundValue = false;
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

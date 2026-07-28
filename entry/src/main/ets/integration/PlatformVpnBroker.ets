import { util } from '@kit.ArkTS';
import { vpnExtension } from '@kit.NetworkKit';
import { EngineResultCode } from '../native/NativeEngineBridge';
import {
  SecureStore,
  SecureStoreError,
  SecureStoreErrorCode
} from '../security/SecureStore';
import {
  AtomicVpnReplacementProvider,
  EngineTunAdapter,
  PreparedAtomicVpnReplacement,
  VpnConnectionAdapter,
  VpnConnectionProvider
} from '../vpn/VpnSessionCoordinator';
import {
  DnsConfigPayload,
  DnsHostPayload,
  RouterConfigPayload,
  VpnRoutePlan,
  VpnRoutePlanner
} from '../vpn/VpnRoutePlanner';

const INVALID_FD: number = -1;
const MAXIMUM_PLATFORM_CONFIG_BYTES: number = 1024 * 1024;
const MAXIMUM_CONFIG_LIST_ITEMS: number = 4096;

export enum PlatformVpnPhase {
  Unprepared = 'Unprepared',
  ProtectionReady = 'ProtectionReady',
  AwaitingTunAttach = 'AwaitingTunAttach',
  Running = 'Running',
  AwaitingAtomicReplacement = 'AwaitingAtomicReplacement',
  DisconnectPending = 'DisconnectPending',
  FailedClosed = 'FailedClosed',
  Released = 'Released'
}

enum PendingVpnAction {
  None = 'None',
  AttachInitialTun = 'AttachInitialTun',
  CommitAtomicReplacement = 'CommitAtomicReplacement',
  ExplicitDisconnect = 'ExplicitDisconnect',
  FailClosedDisconnect = 'FailClosedDisconnect'
}

export enum PlatformVpnFailureCode {
  None = 'None',
  InvalidGeneration = 'InvalidGeneration',
  InvalidConfiguration = 'InvalidConfiguration',
  ProtectionUnavailable = 'ProtectionUnavailable',
  ProtectionFailed = 'ProtectionFailed',
  ProviderFailure = 'ProviderFailure',
  EngineAttachFailed = 'EngineAttachFailed',
  EngineDetachFailed = 'EngineDetachFailed',
  AtomicReplacementRequired = 'AtomicReplacementRequired',
  AtomicReplacementFailed = 'AtomicReplacementFailed',
  Ipv6LeakRisk = 'Ipv6LeakRisk',
  PlatformRequestExpired = 'PlatformRequestExpired',
  CleanupFailed = 'CleanupFailed'
}

export enum PlatformRequestCompletionDisposition {
  Ignored = 'Ignored',
  Accepted = 'Accepted',
  ExpiredFailClosed = 'ExpiredFailClosed'
}

export class PlatformVpnSnapshot {
  readonly phase: PlatformVpnPhase;
  readonly generation: number;
  readonly tunFd: number;
  readonly engineTunAttached: boolean;
  readonly defaultRouteActive: boolean;
  readonly socketProtectionReady: boolean;
  readonly liveReplacementSupported: boolean;
  readonly physicalIpv6Available: boolean;
  readonly failureCode: PlatformVpnFailureCode;
  readonly detail: string;

  constructor(
    phase: PlatformVpnPhase,
    generation: number,
    tunFd: number,
    engineTunAttached: boolean,
    defaultRouteActive: boolean,
    socketProtectionReady: boolean,
    liveReplacementSupported: boolean,
    physicalIpv6Available: boolean,
    failureCode: PlatformVpnFailureCode,
    detail: string
  ) {
    this.phase = phase;
    this.generation = generation;
    this.tunFd = tunFd;
    this.engineTunAttached = engineTunAttached;
    this.defaultRouteActive = defaultRouteActive;
    this.socketProtectionReady = socketProtectionReady;
    this.liveReplacementSupported = liveReplacementSupported;
    this.physicalIpv6Available = physicalIpv6Available;
    this.failureCode = failureCode;
    this.detail = detail;
  }
}

export class PlatformVpnFlushResult {
  readonly accepted: boolean;
  readonly failureCode: PlatformVpnFailureCode;
  readonly detail: string;

  constructor(
    accepted: boolean,
    failureCode: PlatformVpnFailureCode,
    detail: string
  ) {
    this.accepted = accepted;
    this.failureCode = failureCode;
    this.detail = detail;
  }

  static success(detail: string): PlatformVpnFlushResult {
    return new PlatformVpnFlushResult(
      true,
      PlatformVpnFailureCode.None,
      detail);
  }

  static failed(
    code: PlatformVpnFailureCode,
    detail: string
  ): PlatformVpnFlushResult {
    return new PlatformVpnFlushResult(false, code, detail);
  }
}

/**
 * Applies HarmonyOS VPN configuration without recursively entering the native
 * engine from a platform-request callback.
 *
 * The native bridge holds its engine-operation mutex while Go waits for a
 * platform reply. Calling attachTun or detachTun before completing that reply
 * would deadlock. The broker therefore creates or prepares the OS tunnel,
 * returns the platform result, and records a pending action. The enclosing
 * native operation's caller must invoke flushAfterNativeOperation only after
 * that operation resolves.
 *
 * A VpnConnection is allocated before engine creation. HarmonyOS protect()
 * does not require VpnConnection.create(), so initial control, DERP, STUN,
 * WireGuard, and DNS sockets can be protected before any TUN exists.
 */
export class PlatformVpnBroker {
  private readonly provider: VpnConnectionProvider;
  private readonly engine: EngineTunAdapter;
  private readonly atomicProvider: AtomicVpnReplacementProvider | undefined;
  private operationTail: Promise<void> = Promise.resolve();
  private phaseValue: PlatformVpnPhase = PlatformVpnPhase.Unprepared;
  private generationValue: number = 0;
  private connection: VpnConnectionAdapter | undefined = undefined;
  private connectionCreateAttempted: boolean = false;
  private tunFdValue: number = INVALID_FD;
  private engineTunAttachedValue: boolean = false;
  private engineDetachRequiredValue: boolean = false;
  private currentPlan: VpnRoutePlan | undefined = undefined;
  private currentFingerprint: string = '';
  private requestedPlan: VpnRoutePlan | undefined = undefined;
  private requestedFingerprint: string = '';
  private pendingReplacement: PreparedAtomicVpnReplacement | undefined =
    undefined;
  private pendingAction: PendingVpnAction = PendingVpnAction.None;
  private pendingRequestId: string = '';
  private explicitDisconnectAuthorized: boolean = false;
  private physicalIpv6AvailableValue: boolean = false;
  private failureCodeValue: PlatformVpnFailureCode =
    PlatformVpnFailureCode.None;
  private detailValue: string = 'VPN platform services are not prepared';

  constructor(
    provider: VpnConnectionProvider,
    engine: EngineTunAdapter,
    atomicProvider?: AtomicVpnReplacementProvider
  ) {
    this.provider = provider;
    this.engine = engine;
    this.atomicProvider = atomicProvider;
  }

  snapshot(): PlatformVpnSnapshot {
    return new PlatformVpnSnapshot(
      this.phaseValue,
      this.generationValue,
      this.tunFdValue,
      this.engineTunAttachedValue || this.engineDetachRequiredValue,
      (this.currentPlan?.defaultRouteActive ?? false) &&
        !this.physicalIpv6AvailableValue,
      this.connection !== undefined &&
        this.phaseValue !== PlatformVpnPhase.Unprepared &&
        this.phaseValue !== PlatformVpnPhase.Released &&
        this.phaseValue !== PlatformVpnPhase.FailedClosed,
      this.atomicProvider !== undefined,
      this.physicalIpv6AvailableValue,
      this.failureCodeValue,
      this.detailValue);
  }

  /**
   * Must run before engineCreate. It allocates only a protection context; it
   * does not create a VPN network or claim OS VPN authorization.
   */
  primeProtectionContext(): Promise<PlatformVpnFlushResult> {
    return this.serialize(async (): Promise<PlatformVpnFlushResult> => {
      if (this.phaseValue === PlatformVpnPhase.ProtectionReady &&
        this.connection !== undefined) {
        return PlatformVpnFlushResult.success(
          'Socket-protection context is already ready');
      }
      if (this.tunFdValue !== INVALID_FD ||
        this.engineTunAttachedValue ||
        this.pendingReplacement !== undefined) {
        return PlatformVpnFlushResult.failed(
          PlatformVpnFailureCode.CleanupFailed,
          'A previous VPN session was not released');
      }
      try {
        this.connection = this.provider.createConnection();
        this.connectionCreateAttempted = false;
      } catch (error) {
        this.enterFailure(
          PlatformVpnFailureCode.ProviderFailure,
          'HarmonyOS could not allocate a VPN protection context');
        return PlatformVpnFlushResult.failed(
          this.failureCodeValue,
          this.detailValue);
      }
      this.phaseValue = PlatformVpnPhase.ProtectionReady;
      this.failureCodeValue = PlatformVpnFailureCode.None;
      this.detailValue =
        'Socket protection is ready before engine creation';
      return PlatformVpnFlushResult.success(this.detailValue);
    });
  }

  bindGeneration(generation: number): PlatformVpnFlushResult {
    if (!PlatformVpnBroker.isValidGeneration(generation) ||
      this.phaseValue !== PlatformVpnPhase.ProtectionReady ||
      this.connection === undefined) {
      this.enterFailure(
        PlatformVpnFailureCode.InvalidGeneration,
        'VPN platform services could not bind the engine generation');
      return PlatformVpnFlushResult.failed(
        this.failureCodeValue,
        this.detailValue);
    }
    this.generationValue = generation;
    this.detailValue =
      'Socket protection is bound to the current engine generation';
    return PlatformVpnFlushResult.success(this.detailValue);
  }

  protectSocket(
    generation: number,
    socketFd: number
  ): Promise<EngineResultCode> {
    return this.serialize(async (): Promise<EngineResultCode> => {
      if (!this.isCurrentGeneration(generation)) {
        return EngineResultCode.Cancelled;
      }
      if (!Number.isInteger(socketFd) || socketFd < 0 ||
        socketFd === this.tunFdValue) {
        return EngineResultCode.InvalidArgument;
      }
      const activeConnection: VpnConnectionAdapter | undefined =
        this.connection;
      if (activeConnection === undefined ||
        this.phaseValue === PlatformVpnPhase.Unprepared ||
        this.phaseValue === PlatformVpnPhase.Released ||
        this.phaseValue === PlatformVpnPhase.FailedClosed) {
        this.enterFailure(
          PlatformVpnFailureCode.ProtectionUnavailable,
          'Mandatory outer-socket protection is unavailable');
        this.pendingAction = PendingVpnAction.FailClosedDisconnect;
        return EngineResultCode.PlatformNotReady;
      }
      try {
        await activeConnection.protect(socketFd);
        return EngineResultCode.Ok;
      } catch (error) {
        this.enterFailure(
          PlatformVpnFailureCode.ProtectionFailed,
          'Mandatory outer-socket protection failed');
        this.pendingAction = PendingVpnAction.FailClosedDisconnect;
        return EngineResultCode.SystemError;
      }
    });
  }

  reconfigure(
    generation: number,
    routerConfig: Uint8Array,
    dnsConfig: Uint8Array,
    requestId: string = ''
  ): Promise<EngineResultCode> {
    return this.serialize(async (): Promise<EngineResultCode> => {
      if (!this.isCurrentGeneration(generation)) {
        return EngineResultCode.Cancelled;
      }
      let plan: VpnRoutePlan;
      try {
        plan = PlatformVpnConfigDecoder.plan(routerConfig, dnsConfig);
      } catch (error) {
        this.enterFailure(
          PlatformVpnFailureCode.InvalidConfiguration,
          'The native engine supplied an invalid VPN configuration');
        this.pendingAction = PendingVpnAction.FailClosedDisconnect;
        this.pendingRequestId = requestId;
        return EngineResultCode.InvalidArgument;
      }
      let result: EngineResultCode;
      if (plan.defaultRouteActive &&
        this.physicalIpv6AvailableValue) {
        this.enterFailure(
          PlatformVpnFailureCode.Ipv6LeakRisk,
          'IPv4-only default routing was refused on a physical IPv6 network');
        this.pendingAction = PendingVpnAction.FailClosedDisconnect;
        this.pendingRequestId = requestId;
        return EngineResultCode.NotSupported;
      }
      if (!plan.active) {
        result = await this.stageInactivePlan();
      } else {
        result = await this.stageActivePlan(plan);
      }
      if (this.pendingAction !== PendingVpnAction.None) {
        this.pendingRequestId = requestId;
      }
      return result;
    });
  }

  /**
   * Records whether the native broker accepted the ArkTS reply before its
   * deadline. A timed-out reconfigure must never be flushed as successful.
   */
  platformRequestCompletion(
    generation: number,
    requestId: string,
    accepted: boolean
  ): PlatformRequestCompletionDisposition {
    if (!this.isCurrentGeneration(generation) ||
      requestId.length === 0 ||
      requestId !== this.pendingRequestId) {
      return PlatformRequestCompletionDisposition.Ignored;
    }
    this.pendingRequestId = '';
    if (accepted) {
      return PlatformRequestCompletionDisposition.Accepted;
    }
    this.enterFailure(
      PlatformVpnFailureCode.PlatformRequestExpired,
      'The native platform-request deadline expired before VPN acknowledgement');
    this.pendingAction = PendingVpnAction.FailClosedDisconnect;
    return PlatformRequestCompletionDisposition.ExpiredFailClosed;
  }

  authorizeExplicitDisconnect(generation: number): boolean {
    if (!this.isCurrentGeneration(generation)) {
      return false;
    }
    this.explicitDisconnectAuthorized = true;
    return true;
  }

  observePhysicalNetwork(
    generation: number,
    available: boolean,
    ipv6Available: boolean
  ): Promise<PlatformVpnFlushResult> {
    return this.serialize(async (): Promise<PlatformVpnFlushResult> => {
      if (!this.isCurrentGeneration(generation)) {
        return PlatformVpnFlushResult.failed(
          PlatformVpnFailureCode.InvalidGeneration,
          'A stale generation cannot update physical-network policy');
      }
      this.physicalIpv6AvailableValue =
        available && ipv6Available;
      const defaultRouteRequested: boolean =
        (this.currentPlan?.defaultRouteActive ?? false) ||
        (this.requestedPlan?.defaultRouteActive ?? false);
      if (!this.physicalIpv6AvailableValue ||
        !defaultRouteRequested) {
        return PlatformVpnFlushResult.success(
          'Physical IPv6 policy is compatible with current VPN routes');
      }
      this.enterFailure(
        PlatformVpnFailureCode.Ipv6LeakRisk,
        'Physical IPv6 appeared while only IPv4 default-route capture was installed');
      this.pendingAction = PendingVpnAction.FailClosedDisconnect;
      return PlatformVpnFlushResult.failed(
        this.failureCodeValue,
        this.detailValue);
    });
  }

  revokeExplicitDisconnect(): void {
    this.explicitDisconnectAuthorized = false;
  }

  /**
   * Runs only after the enclosing native operation has resolved.
   */
  flushAfterNativeOperation(
    generation: number
  ): Promise<PlatformVpnFlushResult> {
    return this.serialize(async (): Promise<PlatformVpnFlushResult> => {
      if (!this.isCurrentGeneration(generation)) {
        return PlatformVpnFlushResult.failed(
          PlatformVpnFailureCode.InvalidGeneration,
          'A stale generation cannot flush VPN platform work');
      }
      switch (this.pendingAction) {
        case PendingVpnAction.None:
          return PlatformVpnFlushResult.success(
            'No deferred VPN platform work is pending');
        case PendingVpnAction.AttachInitialTun:
          return this.attachInitialTun(generation);
        case PendingVpnAction.CommitAtomicReplacement:
          return this.commitAtomicReplacement(generation);
        case PendingVpnAction.ExplicitDisconnect:
          return this.disconnectAfterNativeOperation(generation, true);
        case PendingVpnAction.FailClosedDisconnect:
          return this.disconnectAfterNativeOperation(generation, false);
        default:
          this.enterFailure(
            PlatformVpnFailureCode.CleanupFailed,
            'Unknown deferred VPN platform work was rejected');
          return PlatformVpnFlushResult.failed(
            this.failureCodeValue,
            this.detailValue);
      }
    });
  }

  /**
   * Explicit user disconnect outside a platform callback. This never
   * substitutes destroy/create for an in-place API 21 route update.
   */
  disconnectExplicitly(
    generation: number
  ): Promise<PlatformVpnFlushResult> {
    return this.serialize(async (): Promise<PlatformVpnFlushResult> => {
      if (!this.isCurrentGeneration(generation)) {
        return PlatformVpnFlushResult.failed(
          PlatformVpnFailureCode.InvalidGeneration,
          'A stale generation cannot disconnect the VPN');
      }
      if (this.tunFdValue === INVALID_FD &&
        !this.engineDetachRequiredValue &&
        this.pendingReplacement === undefined &&
        this.phaseValue === PlatformVpnPhase.ProtectionReady) {
        return PlatformVpnFlushResult.success(
          'VPN is already disconnected and socket protection remains ready');
      }
      this.pendingAction = PendingVpnAction.ExplicitDisconnect;
      return this.disconnectAfterNativeOperation(generation, true);
    });
  }

  /**
   * Releases the OS-owned descriptor only after setPlatformReady(false),
   * engineStop, or engineDestroy has successfully detached Go's duplicate.
   */
  releaseAfterEngineDetached(
    generation: number
  ): Promise<PlatformVpnFlushResult> {
    return this.serialize(async (): Promise<PlatformVpnFlushResult> => {
      if (generation !== 0 &&
        this.generationValue !== 0 &&
        generation !== this.generationValue) {
        return PlatformVpnFlushResult.failed(
          PlatformVpnFailureCode.InvalidGeneration,
          'A stale generation cannot release VPN resources');
      }
      // The caller has confirmed setPlatformReady(false), engineStop, or
      // engineDestroy. That confirmation resolves any attach-promise
      // uncertainty before an OS-owned descriptor is destroyed.
      this.engineDetachRequiredValue = false;
      this.engineTunAttachedValue = false;
      const replacementReleased: boolean =
        await this.abortPendingReplacement(false);
      const connectionReleased: boolean =
        await this.destroyCurrentConnection();
      this.explicitDisconnectAuthorized = false;
      if (!replacementReleased || !connectionReleased) {
        this.enterFailure(
          PlatformVpnFailureCode.CleanupFailed,
          'VPN resources could not be fully released after engine detach');
        return PlatformVpnFlushResult.failed(
          this.failureCodeValue,
          this.detailValue);
      }
      this.clearPlans();
      this.generationValue = 0;
      this.phaseValue = PlatformVpnPhase.Released;
      this.failureCodeValue = PlatformVpnFailureCode.None;
      this.detailValue =
        'VPN resources were released after engine TUN detachment';
      return PlatformVpnFlushResult.success(this.detailValue);
    });
  }

  private async stageInactivePlan(): Promise<EngineResultCode> {
    if (this.tunFdValue === INVALID_FD &&
      this.pendingReplacement === undefined) {
      this.currentPlan = undefined;
      this.currentFingerprint = '';
      return EngineResultCode.Ok;
    }
    if (this.explicitDisconnectAuthorized) {
      this.explicitDisconnectAuthorized = false;
      this.pendingAction = PendingVpnAction.ExplicitDisconnect;
      this.phaseValue = PlatformVpnPhase.DisconnectPending;
      this.detailValue =
        'Explicit disconnect will run after the native operation resolves';
      return EngineResultCode.Ok;
    }
    this.enterFailure(
      PlatformVpnFailureCode.AtomicReplacementRequired,
      'An unsolicited active VPN removal was blocked fail closed');
    this.pendingAction = PendingVpnAction.FailClosedDisconnect;
    return EngineResultCode.InvalidState;
  }

  private async stageActivePlan(
    plan: VpnRoutePlan
  ): Promise<EngineResultCode> {
    const fingerprint: string =
      PlatformVpnBroker.fingerprint(plan);
    if (this.tunFdValue === INVALID_FD) {
      const activeConnection: VpnConnectionAdapter | undefined =
        this.connection;
      if (activeConnection === undefined || plan.config === undefined) {
        this.enterFailure(
          PlatformVpnFailureCode.ProtectionUnavailable,
          'VPN creation was refused without a primed protection context');
        this.pendingAction = PendingVpnAction.FailClosedDisconnect;
        return EngineResultCode.PlatformNotReady;
      }
      try {
        this.connectionCreateAttempted = true;
        const createdFd: number =
          await activeConnection.create(plan.config);
        if (!Number.isInteger(createdFd) || createdFd < 0) {
          throw new Error('invalid VPN descriptor');
        }
        this.tunFdValue = createdFd;
        this.requestedPlan = plan;
        this.requestedFingerprint = fingerprint;
        this.pendingAction = PendingVpnAction.AttachInitialTun;
        this.phaseValue = PlatformVpnPhase.AwaitingTunAttach;
        this.failureCodeValue = PlatformVpnFailureCode.None;
        this.detailValue =
          'HarmonyOS VPN is active fail closed while TUN attach is deferred';
        return EngineResultCode.Ok;
      } catch (error) {
        this.enterFailure(
          PlatformVpnFailureCode.ProviderFailure,
          'HarmonyOS rejected VPN tunnel creation');
        this.pendingAction = PendingVpnAction.FailClosedDisconnect;
        return EngineResultCode.SystemError;
      }
    }

    if (fingerprint === this.currentFingerprint ||
      (this.pendingAction === PendingVpnAction.AttachInitialTun &&
        fingerprint === this.requestedFingerprint)) {
      return EngineResultCode.Ok;
    }
    if (this.pendingAction === PendingVpnAction.AttachInitialTun &&
      !this.engineDetachRequiredValue) {
      return this.replaceStagedInitialPlan(plan, fingerprint);
    }
    if (this.pendingAction !== PendingVpnAction.None ||
      this.connection === undefined ||
      plan.config === undefined) {
      this.enterFailure(
        PlatformVpnFailureCode.AtomicReplacementRequired,
        'Concurrent VPN reconfiguration was blocked fail closed');
      this.pendingAction = PendingVpnAction.FailClosedDisconnect;
      return EngineResultCode.InvalidState;
    }
    if (this.atomicProvider === undefined) {
      this.enterFailure(
        PlatformVpnFailureCode.AtomicReplacementRequired,
        'API 21 has no verified atomic live VPN replacement');
      this.pendingAction = PendingVpnAction.FailClosedDisconnect;
      return EngineResultCode.NotSupported;
    }

    try {
      const prepared: PreparedAtomicVpnReplacement =
        await this.atomicProvider.prepareReplacement(
          this.connection,
          plan.config);
      if (!Number.isInteger(prepared.tunFd) ||
        prepared.tunFd < 0 ||
        prepared.tunFd === this.tunFdValue) {
        await prepared.abortAfterReplacementTunDetached();
        throw new Error('invalid replacement descriptor');
      }
      this.pendingReplacement = prepared;
      this.requestedPlan = plan;
      this.requestedFingerprint = fingerprint;
      this.pendingAction = PendingVpnAction.CommitAtomicReplacement;
      this.phaseValue = PlatformVpnPhase.AwaitingAtomicReplacement;
      this.detailValue =
        'A verified atomic VPN provider prepared live replacement';
      return EngineResultCode.Ok;
    } catch (error) {
      this.enterFailure(
        PlatformVpnFailureCode.AtomicReplacementFailed,
        'Verified atomic VPN replacement preparation failed');
      this.pendingAction = PendingVpnAction.FailClosedDisconnect;
      return EngineResultCode.SystemError;
    }
  }

  /**
   * Router and DNS callbacks can each publish a complete SetBoth snapshot
   * during one native operation. Before the first TUN attach, a later snapshot
   * may safely supersede the earlier OS tunnel by destroying it while no
   * engine descriptor exists, allocating a fresh protection context, and
   * creating the consolidated plan. This is initial fail-closed staging, not
   * an API 21 live route replacement.
   */
  private async replaceStagedInitialPlan(
    plan: VpnRoutePlan,
    fingerprint: string
  ): Promise<EngineResultCode> {
    const released: boolean = await this.destroyCurrentConnection();
    if (!released) {
      this.enterFailure(
        PlatformVpnFailureCode.CleanupFailed,
        'Superseded pre-attach VPN configuration could not be destroyed');
      this.pendingAction = PendingVpnAction.FailClosedDisconnect;
      return EngineResultCode.SystemError;
    }
    let replacementConnection: VpnConnectionAdapter;
    try {
      replacementConnection = this.provider.createConnection();
      this.connection = replacementConnection;
      this.connectionCreateAttempted = false;
    } catch (error) {
      this.enterFailure(
        PlatformVpnFailureCode.ProtectionUnavailable,
        'Socket protection could not be re-primed for consolidated VPN configuration');
      this.pendingAction = PendingVpnAction.FailClosedDisconnect;
      return EngineResultCode.PlatformNotReady;
    }
    try {
      this.connectionCreateAttempted = true;
      const createdFd: number =
        await replacementConnection.create(
          plan.config as vpnExtension.VpnConfig);
      if (!Number.isInteger(createdFd) || createdFd < 0) {
        throw new Error('invalid VPN descriptor');
      }
      this.tunFdValue = createdFd;
      this.requestedPlan = plan;
      this.requestedFingerprint = fingerprint;
      this.pendingAction = PendingVpnAction.AttachInitialTun;
      this.phaseValue = PlatformVpnPhase.AwaitingTunAttach;
      this.failureCodeValue = PlatformVpnFailureCode.None;
      this.detailValue =
        'Latest pre-attach router and DNS snapshot is staged fail closed';
      return EngineResultCode.Ok;
    } catch (error) {
      this.enterFailure(
        PlatformVpnFailureCode.ProviderFailure,
        'HarmonyOS rejected consolidated VPN tunnel creation');
      this.pendingAction = PendingVpnAction.FailClosedDisconnect;
      return EngineResultCode.SystemError;
    }
  }

  private async attachInitialTun(
    generation: number
  ): Promise<PlatformVpnFlushResult> {
    const plan: VpnRoutePlan | undefined = this.requestedPlan;
    if (plan === undefined || plan.config === undefined ||
      this.tunFdValue === INVALID_FD) {
      this.enterFailure(
        PlatformVpnFailureCode.InvalidConfiguration,
        'Deferred TUN attach lost its validated VPN plan');
      this.pendingAction = PendingVpnAction.FailClosedDisconnect;
      return this.disconnectAfterNativeOperation(generation, false);
    }
    this.engineDetachRequiredValue = true;
    try {
      await this.engine.attachTun(
        generation,
        this.tunFdValue,
        plan.config.mtu as number);
    } catch (error) {
      this.enterFailure(
        PlatformVpnFailureCode.EngineAttachFailed,
        'The engine could not attach the HarmonyOS TUN descriptor');
      this.pendingAction = PendingVpnAction.FailClosedDisconnect;
      return this.disconnectAfterNativeOperation(generation, false);
    }
    this.engineTunAttachedValue = true;
    this.currentPlan = plan;
    this.currentFingerprint = this.requestedFingerprint;
    this.requestedPlan = undefined;
    this.requestedFingerprint = '';
    this.pendingAction = PendingVpnAction.None;
    this.pendingRequestId = '';
    this.phaseValue = PlatformVpnPhase.Running;
    this.failureCodeValue = PlatformVpnFailureCode.None;
    this.detailValue = 'HarmonyOS VPN TUN is attached to the engine';
    return PlatformVpnFlushResult.success(this.detailValue);
  }

  private async commitAtomicReplacement(
    generation: number
  ): Promise<PlatformVpnFlushResult> {
    const replacement: PreparedAtomicVpnReplacement | undefined =
      this.pendingReplacement;
    const plan: VpnRoutePlan | undefined = this.requestedPlan;
    if (replacement === undefined || plan === undefined ||
      plan.config === undefined) {
      this.enterFailure(
        PlatformVpnFailureCode.AtomicReplacementFailed,
        'Prepared atomic VPN replacement state is incomplete');
      this.pendingAction = PendingVpnAction.FailClosedDisconnect;
      return this.disconnectAfterNativeOperation(generation, false);
    }

    if (this.engineDetachRequiredValue) {
      const detached: boolean =
        await this.detachEngineDuplicate(generation);
      if (!detached) {
        await this.abortPendingReplacement(false);
        this.enterFailure(
          PlatformVpnFailureCode.EngineDetachFailed,
          'The old engine TUN could not be detached for atomic replacement');
        this.pendingAction = PendingVpnAction.None;
        return PlatformVpnFlushResult.failed(
          this.failureCodeValue,
          this.detailValue);
      }
    }

    this.engineDetachRequiredValue = true;
    try {
      await this.engine.attachTun(
        generation,
        replacement.tunFd,
        plan.config.mtu as number);
      this.engineTunAttachedValue = true;
    } catch (error) {
      const detached: boolean =
        await this.detachEngineDuplicate(generation);
      if (detached) {
        await this.abortPendingReplacement(false);
      }
      this.enterFailure(
        PlatformVpnFailureCode.EngineAttachFailed,
        detached ?
          'The replacement TUN could not be attached' :
          'Replacement attach is uncertain and requires engine teardown');
      this.pendingAction = PendingVpnAction.None;
      return PlatformVpnFlushResult.failed(
        this.failureCodeValue,
        this.detailValue);
    }

    try {
      await replacement.commitAfterOldTunDetached();
    } catch (error) {
      const detached: boolean =
        await this.detachEngineDuplicate(generation);
      if (detached) {
        await this.abortPendingReplacement(false);
      }
      this.enterFailure(
        PlatformVpnFailureCode.AtomicReplacementFailed,
        detached ?
          'Verified atomic VPN route commit failed' :
          'Atomic commit failed and replacement detach is uncertain');
      this.pendingAction = PendingVpnAction.None;
      return PlatformVpnFlushResult.failed(
        this.failureCodeValue,
        this.detailValue);
    }

    this.connection = replacement.connection;
    this.tunFdValue = replacement.tunFd;
    this.pendingReplacement = undefined;
    this.currentPlan = plan;
    this.currentFingerprint = this.requestedFingerprint;
    this.requestedPlan = undefined;
    this.requestedFingerprint = '';
    this.pendingAction = PendingVpnAction.None;
    this.pendingRequestId = '';
    this.phaseValue = PlatformVpnPhase.Running;
    this.failureCodeValue = PlatformVpnFailureCode.None;
    this.detailValue = 'VPN routes were replaced by a verified atomic provider';
    return PlatformVpnFlushResult.success(this.detailValue);
  }

  private async disconnectAfterNativeOperation(
    generation: number,
    rePrimeProtection: boolean
  ): Promise<PlatformVpnFlushResult> {
    if (this.engineDetachRequiredValue) {
      const detached: boolean =
        await this.detachEngineDuplicate(generation);
      if (!detached) {
        this.enterFailure(
          PlatformVpnFailureCode.EngineDetachFailed,
          'Engine TUN detach failed; the OS VPN remains fail closed');
        this.pendingAction = PendingVpnAction.None;
        return PlatformVpnFlushResult.failed(
          this.failureCodeValue,
          this.detailValue);
      }
    }

    const replacementReleased: boolean =
      await this.abortPendingReplacement(false);
    if (!rePrimeProtection) {
      const retainedFailure: PlatformVpnFailureCode =
        this.failureCodeValue === PlatformVpnFailureCode.None ?
          PlatformVpnFailureCode.CleanupFailed :
          this.failureCodeValue;
      this.pendingAction = PendingVpnAction.None;
      this.pendingRequestId = '';
      this.explicitDisconnectAuthorized = false;
      if (!replacementReleased) {
        this.enterFailure(
          PlatformVpnFailureCode.CleanupFailed,
          'Fail-closed VPN capture is retained and replacement cleanup is incomplete');
      } else {
        this.enterFailure(
          retainedFailure,
          'VPN capture remains installed as a fail-closed packet blackhole');
      }
      return PlatformVpnFlushResult.failed(
        this.failureCodeValue,
        this.detailValue);
    }

    const connectionReleased: boolean =
      await this.destroyCurrentConnection();
    if (!replacementReleased || !connectionReleased) {
      this.enterFailure(
        PlatformVpnFailureCode.CleanupFailed,
        'VPN cleanup failed after engine TUN detachment');
      return PlatformVpnFlushResult.failed(
        this.failureCodeValue,
        this.detailValue);
    }
    this.clearPlans();

    try {
      this.connection = this.provider.createConnection();
      this.connectionCreateAttempted = false;
    } catch (error) {
      this.enterFailure(
        PlatformVpnFailureCode.ProtectionUnavailable,
        'A fresh socket-protection context could not be allocated');
      return PlatformVpnFlushResult.failed(
        this.failureCodeValue,
        this.detailValue);
    }
    this.phaseValue = PlatformVpnPhase.ProtectionReady;
    this.failureCodeValue = PlatformVpnFailureCode.None;
    this.detailValue =
      'VPN disconnected explicitly; socket protection remains available';
    return PlatformVpnFlushResult.success(this.detailValue);
  }

  private async abortPendingReplacement(
    engineUsedReplacement: boolean
  ): Promise<boolean> {
    const replacement: PreparedAtomicVpnReplacement | undefined =
      this.pendingReplacement;
    if (replacement === undefined) {
      return true;
    }
    if (engineUsedReplacement && this.engineDetachRequiredValue) {
      return false;
    }
    try {
      await replacement.abortAfterReplacementTunDetached();
      this.pendingReplacement = undefined;
      return true;
    } catch (error) {
      return false;
    }
  }

  private async destroyCurrentConnection(): Promise<boolean> {
    if (this.engineDetachRequiredValue) {
      return false;
    }
    const activeConnection: VpnConnectionAdapter | undefined =
      this.connection;
    const mustDestroy: boolean =
      this.connectionCreateAttempted ||
      this.tunFdValue !== INVALID_FD;
    if (activeConnection === undefined || !mustDestroy) {
      if (activeConnection === undefined ||
        this.connection === activeConnection) {
        this.connection = undefined;
        this.connectionCreateAttempted = false;
        this.tunFdValue = INVALID_FD;
      }
      return true;
    }
    try {
      await activeConnection.destroy();
      if (this.connection === activeConnection) {
        this.connection = undefined;
        this.connectionCreateAttempted = false;
        this.tunFdValue = INVALID_FD;
      }
      return true;
    } catch (error) {
      return false;
    }
  }

  private clearPlans(): void {
    this.currentPlan = undefined;
    this.currentFingerprint = '';
    this.requestedPlan = undefined;
    this.requestedFingerprint = '';
    this.pendingAction = PendingVpnAction.None;
    this.pendingRequestId = '';
  }

  private async detachEngineDuplicate(
    generation: number
  ): Promise<boolean> {
    if (!this.engineDetachRequiredValue) {
      this.engineTunAttachedValue = false;
      return true;
    }
    try {
      await this.engine.detachTun(generation);
      this.engineDetachRequiredValue = false;
      this.engineTunAttachedValue = false;
      return true;
    } catch (error) {
      return false;
    }
  }

  private enterFailure(
    code: PlatformVpnFailureCode,
    detail: string
  ): void {
    this.phaseValue = PlatformVpnPhase.FailedClosed;
    this.failureCodeValue = code;
    this.detailValue = detail;
  }

  private isCurrentGeneration(generation: number): boolean {
    return PlatformVpnBroker.isValidGeneration(generation) &&
      generation === this.generationValue;
  }

  private serialize<T>(operation: () => Promise<T>): Promise<T> {
    const result: Promise<T> =
      this.operationTail.then(operation, operation);
    this.operationTail = result.then(
      (): void => {
      },
      (): void => {
      });
    return result;
  }

  private static isValidGeneration(generation: number): boolean {
    return Number.isSafeInteger(generation) &&
      generation > 0 &&
      generation <= 0xffffffff;
  }

  private static fingerprint(plan: VpnRoutePlan): string {
    return [
      plan.defaultRouteActive ? 'default:1' : 'default:0',
      plan.ipv6Suppressed ? 'ipv6:1' : 'ipv6:0',
      plan.splitDnsDegraded ? 'split:1' : 'split:0',
      plan.hostsUnsupported ? 'hosts:1' : 'hosts:0',
      JSON.stringify(plan.config)
    ].join('|');
  }
}

export class SecureStorePlatformService {
  private readonly store: SecureStore;

  constructor(store: SecureStore) {
    this.store = store;
  }

  isAvailable(): boolean {
    return this.store.isAvailable();
  }

  async set(key: string, value: Uint8Array): Promise<EngineResultCode> {
    try {
      await this.store.writeState(key, PlatformVpnConfigDecoder.copy(value));
      return EngineResultCode.Ok;
    } catch (error) {
      return SecureStorePlatformService.resultFor(error as Error, false);
    }
  }

  async get(key: string): Promise<SecureStorePlatformReply> {
    try {
      const value: Uint8Array = await this.store.readState(key);
      return new SecureStorePlatformReply(
        EngineResultCode.Ok,
        PlatformVpnConfigDecoder.copy(value));
    } catch (error) {
      return new SecureStorePlatformReply(
        SecureStorePlatformService.resultFor(error as Error, true),
        new Uint8Array(0));
    }
  }

  async delete(key: string): Promise<EngineResultCode> {
    try {
      await this.store.deleteState(key);
      return EngineResultCode.Ok;
    } catch (error) {
      return SecureStorePlatformService.resultFor(error as Error, false);
    }
  }

  private static resultFor(
    error: Error,
    missingIsInvalidState: boolean
  ): EngineResultCode {
    if (error instanceof SecureStoreError) {
      if (error.code === SecureStoreErrorCode.InvalidKey) {
        return EngineResultCode.InvalidArgument;
      }
      if (missingIsInvalidState &&
        error.code === SecureStoreErrorCode.Missing) {
        return EngineResultCode.InvalidState;
      }
      return EngineResultCode.SecureStoreError;
    }
    return EngineResultCode.SecureStoreError;
  }
}

export class SecureStorePlatformReply {
  readonly resultCode: EngineResultCode;
  readonly value: Uint8Array;

  constructor(resultCode: EngineResultCode, value: Uint8Array) {
    this.resultCode = resultCode;
    this.value = PlatformVpnConfigDecoder.copy(value);
  }
}

class PlatformVpnConfigDecoder {
  static plan(
    routerBytes: Uint8Array,
    dnsBytes: Uint8Array
  ): VpnRoutePlan {
    const router: RouterConfigPayload =
      PlatformVpnConfigDecoder.router(routerBytes);
    const dns: DnsConfigPayload =
      PlatformVpnConfigDecoder.dns(dnsBytes);
    return VpnRoutePlanner.plan(router, dns);
  }

  static copy(value: Uint8Array): Uint8Array {
    const copied: Uint8Array = new Uint8Array(value.length);
    copied.set(value);
    return copied;
  }

  private static router(value: Uint8Array): RouterConfigPayload {
    const wire: RouterConfigPayload =
      PlatformVpnConfigDecoder.object(value) as RouterConfigPayload;
    if (!Number.isSafeInteger(wire.schema) ||
      typeof wire.active !== 'boolean') {
      throw new Error('invalid router envelope');
    }
    PlatformVpnConfigDecoder.optionalStringList(
      wire.localAddrs, 'localAddrs');
    PlatformVpnConfigDecoder.optionalStringList(
      wire.routes, 'routes');
    PlatformVpnConfigDecoder.optionalStringList(
      wire.localRoutes, 'localRoutes');
    PlatformVpnConfigDecoder.optionalStringList(
      wire.subnetRoutes, 'subnetRoutes');
    if (wire.mtu !== undefined &&
      (!Number.isInteger(wire.mtu) || wire.mtu < 0)) {
      throw new Error('invalid router MTU');
    }
    return wire;
  }

  private static dns(value: Uint8Array): DnsConfigPayload {
    const wire: DnsConfigPayload =
      PlatformVpnConfigDecoder.object(value) as DnsConfigPayload;
    if (!Number.isSafeInteger(wire.schema) ||
      typeof wire.active !== 'boolean') {
      throw new Error('invalid DNS envelope');
    }
    PlatformVpnConfigDecoder.optionalStringList(
      wire.nameservers, 'nameservers');
    PlatformVpnConfigDecoder.optionalStringList(
      wire.searchDomains, 'searchDomains');
    PlatformVpnConfigDecoder.optionalStringList(
      wire.matchDomains, 'matchDomains');
    if (wire.hosts !== undefined) {
      if (!Array.isArray(wire.hosts) ||
        wire.hosts.length > MAXIMUM_CONFIG_LIST_ITEMS) {
        throw new Error('invalid DNS hosts');
      }
      for (let index: number = 0; index < wire.hosts.length; index += 1) {
        const host: DnsHostPayload = wire.hosts[index];
        if (host === null || typeof host !== 'object' ||
          typeof host.address !== 'string') {
          throw new Error('invalid DNS host');
        }
        PlatformVpnConfigDecoder.requiredStringList(
          host.hosts, 'host names');
      }
    }
    return wire;
  }

  private static object(value: Uint8Array): Object {
    if (value.length === 0 ||
      value.length > MAXIMUM_PLATFORM_CONFIG_BYTES) {
      throw new Error('invalid platform configuration size');
    }
    let text: string;
    try {
      text = util.TextDecoder
        .create('utf-8', {
          fatal: true,
          ignoreBOM: true
        })
        .decodeToString(value);
    } catch (error) {
      throw new Error('invalid platform configuration encoding');
    }
    let decoded: Object;
    try {
      decoded = JSON.parse(text) as Object;
    } catch (error) {
      throw new Error('invalid platform configuration JSON');
    }
    if (decoded === null || Array.isArray(decoded) ||
      typeof decoded !== 'object') {
      throw new Error('platform configuration is not an object');
    }
    return decoded;
  }

  private static optionalStringList(
    value: Array<string> | undefined,
    label: string
  ): void {
    if (value === undefined) {
      return;
    }
    PlatformVpnConfigDecoder.requiredStringList(value, label);
  }

  private static requiredStringList(
    value: Array<string>,
    label: string
  ): void {
    if (!Array.isArray(value) ||
      value.length > MAXIMUM_CONFIG_LIST_ITEMS) {
      throw new Error('invalid ' + label);
    }
    for (let index: number = 0; index < value.length; index += 1) {
      if (typeof value[index] !== 'string') {
        throw new Error('invalid ' + label);
      }
    }
  }
}

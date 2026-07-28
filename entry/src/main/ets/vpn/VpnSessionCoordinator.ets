import { vpnExtension } from '@kit.NetworkKit';
import { VpnRoutePlan } from './VpnRoutePlanner';

const INVALID_FD: number = -1;
const MINIMUM_VPN_MTU: number = 576;
const MAXIMUM_VPN_MTU: number = 1500;

export enum VpnSessionStatus {
  Stopped = 'Stopped',
  Starting = 'Starting',
  Running = 'Running',
  Reconfiguring = 'Reconfiguring',
  Stopping = 'Stopping',
  FailedClosed = 'FailedClosed'
}

export enum VpnSessionResultCode {
  Applied = 'Applied',
  NoChange = 'NoChange',
  RejectedStaleGeneration = 'RejectedStaleGeneration',
  InvalidPlan = 'InvalidPlan',
  InvalidSocket = 'InvalidSocket',
  InvalidState = 'InvalidState',
  ExplicitDisconnectRequired = 'ExplicitDisconnectRequired',
  AtomicDefaultRouteReplacementRequired =
    'AtomicDefaultRouteReplacementRequired',
  LiveReconfigureUnsupported = 'LiveReconfigureUnsupported',
  ProviderFailure = 'ProviderFailure',
  EngineFailure = 'EngineFailure',
  CleanupFailure = 'CleanupFailure'
}

export class VpnSessionResult {
  readonly accepted: boolean;
  readonly code: VpnSessionResultCode;
  readonly detail: string;

  constructor(
    accepted: boolean,
    code: VpnSessionResultCode,
    detail: string
  ) {
    this.accepted = accepted;
    this.code = code;
    this.detail = detail;
  }

  static applied(detail: string): VpnSessionResult {
    return new VpnSessionResult(
      true,
      VpnSessionResultCode.Applied,
      detail);
  }

  static noChange(detail: string): VpnSessionResult {
    return new VpnSessionResult(
      true,
      VpnSessionResultCode.NoChange,
      detail);
  }

  static rejected(
    code: VpnSessionResultCode,
    detail: string
  ): VpnSessionResult {
    return new VpnSessionResult(false, code, detail);
  }
}

export class VpnSessionSnapshot {
  readonly status: VpnSessionStatus;
  readonly generation: number;
  readonly tunFd: number;
  readonly engineTunAttached: boolean;
  readonly defaultRouteActive: boolean;
  readonly failClosed: boolean;
  readonly detail: string;

  constructor(
    status: VpnSessionStatus,
    generation: number,
    tunFd: number,
    engineTunAttached: boolean,
    defaultRouteActive: boolean,
    failClosed: boolean,
    detail: string
  ) {
    this.status = status;
    this.generation = generation;
    this.tunFd = tunFd;
    this.engineTunAttached = engineTunAttached;
    this.defaultRouteActive = defaultRouteActive;
    this.failClosed = failClosed;
    this.detail = detail;
  }
}

/**
 * The adapter owns the original descriptor returned by create. The
 * coordinator never closes that descriptor directly; it destroys the owning
 * connection only after the engine has detached its duplicate.
 */
export interface VpnConnectionAdapter {
  create(config: vpnExtension.VpnConfig): Promise<number>;
  protect(socketFd: number): Promise<void>;
  destroy(): Promise<void>;
}

export interface VpnConnectionProvider {
  createConnection(): VpnConnectionAdapter;
}

/**
 * attachTun must duplicate the supplied descriptor before its promise
 * resolves. detachTun must close that duplicate before its promise resolves.
 */
export interface EngineTunAdapter {
  attachTun(
    generation: number,
    tunFd: number,
    mtu: number
  ): Promise<void>;
  detachTun(generation: number): Promise<void>;
}

/**
 * API 21 exposes no documented in-place VpnConfig update. A production
 * implementation may inject this capability only if it can prepare a second
 * tunnel without activating it. commitAfterOldTunDetached must switch routing
 * atomically and retire the old VpnConnection; if it rejects, the old
 * connection must remain active. abortAfterReplacementTunDetached owns cleanup
 * of the prepared connection. The coordinator does not infer this capability
 * from create/destroy. No system adapter is supplied here, and ordinary API 21
 * create/destroy is never presented as leak-free live replacement.
 */
export interface PreparedAtomicVpnReplacement {
  readonly connection: VpnConnectionAdapter;
  readonly tunFd: number;
  commitAfterOldTunDetached(): Promise<void>;
  abortAfterReplacementTunDetached(): Promise<void>;
}

export interface AtomicVpnReplacementProvider {
  prepareReplacement(
    current: VpnConnectionAdapter,
    config: vpnExtension.VpnConfig
  ): Promise<PreparedAtomicVpnReplacement>;
}

export class VpnSessionCoordinator {
  private readonly provider: VpnConnectionProvider;
  private readonly engine: EngineTunAdapter;
  private readonly atomicProvider: AtomicVpnReplacementProvider | undefined;
  private operationTail: Promise<void> = Promise.resolve();
  private status: VpnSessionStatus = VpnSessionStatus.Stopped;
  private activeGeneration: number = 0;
  private highestGeneration: number = 0;
  private connection: VpnConnectionAdapter | undefined = undefined;
  private tunFd: number = INVALID_FD;
  private engineTunAttached: boolean = false;
  private engineDetachRequired: boolean = false;
  private pendingReplacement: PreparedAtomicVpnReplacement | undefined =
    undefined;
  private currentPlan: VpnRoutePlan | undefined = undefined;
  private currentPlanFingerprint: string = '';
  private detail: string = 'VPN session is stopped';

  constructor(
    provider: VpnConnectionProvider,
    engine: EngineTunAdapter,
    atomicProvider?: AtomicVpnReplacementProvider
  ) {
    this.provider = provider;
    this.engine = engine;
    this.atomicProvider = atomicProvider;
  }

  snapshot(): VpnSessionSnapshot {
    return new VpnSessionSnapshot(
      this.status,
      this.activeGeneration,
      this.tunFd,
      this.engineTunAttached,
      this.currentPlan?.defaultRouteActive ?? false,
      this.status === VpnSessionStatus.FailedClosed ||
        this.status === VpnSessionStatus.Starting ||
        this.status === VpnSessionStatus.Reconfiguring ||
        this.status === VpnSessionStatus.Stopping,
      this.detail);
  }

  start(
    generation: number,
    plan: VpnRoutePlan
  ): Promise<VpnSessionResult> {
    return this.serialize(async (): Promise<VpnSessionResult> => {
      return this.startInternal(generation, plan);
    });
  }

  reconfigure(
    generation: number,
    plan: VpnRoutePlan
  ): Promise<VpnSessionResult> {
    return this.serialize(async (): Promise<VpnSessionResult> => {
      return this.reconfigureInternal(generation, plan);
    });
  }

  protectOuterSocket(
    generation: number,
    socketFd: number
  ): Promise<VpnSessionResult> {
    return this.serialize(async (): Promise<VpnSessionResult> => {
      return this.protectOuterSocketInternal(generation, socketFd);
    });
  }

  disconnect(generation: number): Promise<VpnSessionResult> {
    return this.serialize(async (): Promise<VpnSessionResult> => {
      return this.disconnectInternal(generation);
    });
  }

  private async startInternal(
    generation: number,
    plan: VpnRoutePlan
  ): Promise<VpnSessionResult> {
    const generationError: VpnSessionResult | undefined =
      this.validateNewGeneration(generation);
    if (generationError !== undefined) {
      return generationError;
    }

    let fingerprint: string = '';
    try {
      fingerprint = VpnSessionCoordinator.validateActivePlan(plan);
    } catch (error) {
      if (this.status === VpnSessionStatus.Stopped) {
        this.enterFailedClosed(
          generation,
          'VPN route plan validation failed');
      } else {
        await this.failClosedByDetaching(
          generation,
          'VPN route plan validation failed');
      }
      return VpnSessionResult.rejected(
        VpnSessionResultCode.InvalidPlan,
        'VPN route plan validation failed');
    }

    if (this.status === VpnSessionStatus.Running &&
      generation === this.activeGeneration &&
      fingerprint === this.currentPlanFingerprint) {
      return VpnSessionResult.noChange('VPN session is already running');
    }
    if (this.status !== VpnSessionStatus.Stopped) {
      return VpnSessionResult.rejected(
        VpnSessionResultCode.InvalidState,
        'Disconnect the current VPN session before starting another one');
    }

    this.highestGeneration = Math.max(this.highestGeneration, generation);
    this.activeGeneration = generation;
    this.status = VpnSessionStatus.Starting;
    this.detail = 'Creating the VPN tunnel fail closed';
    this.currentPlan = plan;
    this.currentPlanFingerprint = fingerprint;

    const config: vpnExtension.VpnConfig =
      plan.config as vpnExtension.VpnConfig;
    let activeConnection: VpnConnectionAdapter;
    try {
      activeConnection = this.provider.createConnection();
      this.connection = activeConnection;
    } catch (error) {
      this.enterFailedClosed(
        generation,
        'VPN provider failed to allocate a connection');
      return VpnSessionResult.rejected(
        VpnSessionResultCode.ProviderFailure,
        this.detail);
    }

    try {
      const createdFd: number = await activeConnection.create(config);
      if (!VpnSessionCoordinator.isValidFd(createdFd)) {
        throw new Error('VPN provider returned an invalid TUN descriptor');
      }
      this.tunFd = createdFd;
    } catch (error) {
      const destroyed: boolean =
        await this.destroyConnectionWithoutAttachedEngine(activeConnection);
      this.enterFailedClosed(
        generation,
        destroyed ?
          'VPN provider failed to create a tunnel' :
          'VPN provider failed and cleanup is incomplete');
      return VpnSessionResult.rejected(
        destroyed ?
          VpnSessionResultCode.ProviderFailure :
          VpnSessionResultCode.CleanupFailure,
        this.detail);
    }

    this.engineDetachRequired = true;
    try {
      await this.engine.attachTun(
        generation,
        this.tunFd,
        config.mtu as number);
      this.engineTunAttached = true;
    } catch (error) {
      const detached: boolean = await this.detachEngineDuplicate(generation);
      let destroyed: boolean = false;
      if (detached) {
        destroyed =
          await this.destroyConnectionWithoutAttachedEngine(activeConnection);
      }
      this.enterFailedClosed(
        generation,
        detached && destroyed ?
          'Engine failed to attach the VPN tunnel' :
          'Engine attach failed and cleanup is incomplete');
      return VpnSessionResult.rejected(
        detached && destroyed ?
          VpnSessionResultCode.EngineFailure :
          VpnSessionResultCode.CleanupFailure,
        this.detail);
    }

    this.status = VpnSessionStatus.Running;
    this.detail = 'VPN tunnel is attached to the engine';
    return VpnSessionResult.applied(this.detail);
  }

  private async reconfigureInternal(
    generation: number,
    plan: VpnRoutePlan
  ): Promise<VpnSessionResult> {
    const generationError: VpnSessionResult | undefined =
      this.validateActiveGeneration(generation);
    if (generationError !== undefined) {
      return generationError;
    }
    if (this.status !== VpnSessionStatus.Running) {
      return VpnSessionResult.rejected(
        VpnSessionResultCode.InvalidState,
        'VPN reconfiguration requires a running session');
    }
    if (!plan.active) {
      return VpnSessionResult.rejected(
        VpnSessionResultCode.ExplicitDisconnectRequired,
        'An inactive route plan requires explicit VPN disconnect');
    }

    let fingerprint: string = '';
    try {
      fingerprint = VpnSessionCoordinator.validateActivePlan(plan);
    } catch (error) {
      await this.failClosedByDetaching(
        generation,
        'VPN reconfiguration plan validation failed');
      return VpnSessionResult.rejected(
        VpnSessionResultCode.InvalidPlan,
        this.detail);
    }
    if (fingerprint === this.currentPlanFingerprint) {
      return VpnSessionResult.noChange(
        'VPN route plan is already installed');
    }

    if (this.atomicProvider === undefined) {
      const defaultRouteWasActive: boolean =
        this.currentPlan?.defaultRouteActive ?? false;
      const detached: boolean = await this.failClosedByDetaching(
        generation,
        defaultRouteWasActive ?
          'Live default-route replacement requires an atomic provider' :
          'Live VPN replacement is unsupported by the provider');
      return VpnSessionResult.rejected(
        !detached ?
          VpnSessionResultCode.CleanupFailure :
          (defaultRouteWasActive ?
            VpnSessionResultCode.AtomicDefaultRouteReplacementRequired :
            VpnSessionResultCode.LiveReconfigureUnsupported),
        this.detail);
    }

    return this.replaceAtomically(generation, plan, fingerprint);
  }

  private async replaceAtomically(
    generation: number,
    plan: VpnRoutePlan,
    fingerprint: string
  ): Promise<VpnSessionResult> {
    const atomicProvider: AtomicVpnReplacementProvider =
      this.atomicProvider as AtomicVpnReplacementProvider;
    const oldConnection: VpnConnectionAdapter =
      this.connection as VpnConnectionAdapter;
    const oldTunFd: number = this.tunFd;
    const config: vpnExtension.VpnConfig =
      plan.config as vpnExtension.VpnConfig;
    this.status = VpnSessionStatus.Reconfiguring;
    this.detail = 'Preparing an atomic VPN route replacement';

    const oldDetached: boolean =
      await this.detachEngineDuplicate(generation);
    if (!oldDetached) {
      this.enterFailedClosed(
        generation,
        'Old engine TUN descriptor could not be detached');
      return VpnSessionResult.rejected(
        VpnSessionResultCode.CleanupFailure,
        this.detail);
    }

    let replacement: PreparedAtomicVpnReplacement | undefined = undefined;
    try {
      replacement = await atomicProvider.prepareReplacement(
        oldConnection,
        config);
    } catch (error) {
      this.enterFailedClosed(
        generation,
        'Atomic VPN replacement preparation failed');
      return VpnSessionResult.rejected(
        VpnSessionResultCode.ProviderFailure,
        this.detail);
    }
    this.pendingReplacement = replacement;
    if (replacement === undefined ||
      !VpnSessionCoordinator.isValidFd(replacement.tunFd) ||
      replacement.tunFd === oldTunFd) {
      if (replacement !== undefined) {
        await this.abortReplacement(replacement, generation, false);
      }
      this.enterFailedClosed(
        generation,
        'Atomic VPN provider returned an invalid replacement');
      return VpnSessionResult.rejected(
        VpnSessionResultCode.ProviderFailure,
        this.detail);
    }

    this.engineDetachRequired = true;
    try {
      await this.engine.attachTun(
        generation,
        replacement.tunFd,
        config.mtu as number);
      this.engineTunAttached = true;
    } catch (error) {
      await this.abortReplacement(replacement, generation, true);
      this.connection = oldConnection;
      this.tunFd = oldTunFd;
      this.enterFailedClosed(
        generation,
        'Replacement TUN attach failed; the old route remains installed');
      return VpnSessionResult.rejected(
        VpnSessionResultCode.EngineFailure,
        this.detail);
    }

    try {
      await replacement.commitAfterOldTunDetached();
    } catch (error) {
      await this.abortReplacement(replacement, generation, true);
      this.connection = oldConnection;
      this.tunFd = oldTunFd;
      this.enterFailedClosed(
        generation,
        'Atomic VPN route commit failed; the old route remains installed');
      return VpnSessionResult.rejected(
        VpnSessionResultCode.ProviderFailure,
        this.detail);
    }

    this.pendingReplacement = undefined;
    this.connection = replacement.connection;
    this.tunFd = replacement.tunFd;
    this.currentPlan = plan;
    this.currentPlanFingerprint = fingerprint;
    this.status = VpnSessionStatus.Running;
    this.detail = 'VPN route plan was replaced atomically';
    return VpnSessionResult.applied(this.detail);
  }

  private async protectOuterSocketInternal(
    generation: number,
    socketFd: number
  ): Promise<VpnSessionResult> {
    const generationError: VpnSessionResult | undefined =
      this.validateActiveGeneration(generation);
    if (generationError !== undefined) {
      return generationError;
    }
    if (this.status !== VpnSessionStatus.Running ||
      this.connection === undefined ||
      !this.engineTunAttached) {
      return VpnSessionResult.rejected(
        VpnSessionResultCode.InvalidState,
        'Socket protection requires a running attached VPN session');
    }
    if (!VpnSessionCoordinator.isValidFd(socketFd) ||
      socketFd === this.tunFd) {
      return VpnSessionResult.rejected(
        VpnSessionResultCode.InvalidSocket,
        'Only an outer network socket may be protected');
    }

    try {
      await this.connection.protect(socketFd);
      return VpnSessionResult.applied('Outer socket bypass is protected');
    } catch (error) {
      const detached: boolean = await this.failClosedByDetaching(
        generation,
        'Outer socket protection failed');
      return VpnSessionResult.rejected(
        detached ?
          VpnSessionResultCode.ProviderFailure :
          VpnSessionResultCode.CleanupFailure,
        this.detail);
    }
  }

  private async disconnectInternal(
    generation: number
  ): Promise<VpnSessionResult> {
    if (this.status === VpnSessionStatus.Stopped) {
      if (!VpnSessionCoordinator.isValidGeneration(generation) ||
        generation < this.highestGeneration) {
        return this.staleGeneration();
      }
      this.highestGeneration = Math.max(this.highestGeneration, generation);
      return VpnSessionResult.noChange('VPN session is already stopped');
    }
    const generationError: VpnSessionResult | undefined =
      this.validateActiveGeneration(generation);
    if (generationError !== undefined) {
      return generationError;
    }

    this.status = VpnSessionStatus.Stopping;
    this.detail = 'Detaching the engine before VPN teardown';
    const detached: boolean =
      await this.detachEngineDuplicate(generation);
    if (!detached) {
      this.enterFailedClosed(
        generation,
        'Engine TUN descriptor could not be detached before teardown');
      return VpnSessionResult.rejected(
        VpnSessionResultCode.CleanupFailure,
        this.detail);
    }

    const pending: PreparedAtomicVpnReplacement | undefined =
      this.pendingReplacement;
    if (pending !== undefined) {
      const aborted: boolean =
        await this.abortReplacement(pending, generation, false);
      if (!aborted) {
        this.enterFailedClosed(
          generation,
          'Prepared VPN replacement cleanup failed');
        return VpnSessionResult.rejected(
          VpnSessionResultCode.CleanupFailure,
          this.detail);
      }
    }

    const activeConnection: VpnConnectionAdapter | undefined =
      this.connection;
    if (activeConnection !== undefined) {
      try {
        await activeConnection.destroy();
      } catch (error) {
        this.enterFailedClosed(
          generation,
          'VPN connection destroy failed after engine detach');
        return VpnSessionResult.rejected(
          VpnSessionResultCode.CleanupFailure,
          this.detail);
      }
    }

    this.clearStoppedState();
    return VpnSessionResult.applied('VPN session is disconnected');
  }

  private async failClosedByDetaching(
    generation: number,
    detail: string
  ): Promise<boolean> {
    this.enterFailedClosed(generation, detail);
    return this.detachEngineDuplicate(generation);
  }

  private async detachEngineDuplicate(generation: number): Promise<boolean> {
    if (!this.engineDetachRequired) {
      this.engineTunAttached = false;
      return true;
    }
    try {
      await this.engine.detachTun(generation);
      this.engineDetachRequired = false;
      this.engineTunAttached = false;
      return true;
    } catch (error) {
      return false;
    }
  }

  private async abortReplacement(
    replacement: PreparedAtomicVpnReplacement,
    generation: number,
    engineAttachAttempted: boolean
  ): Promise<boolean> {
    let detached: boolean = true;
    if (engineAttachAttempted) {
      detached = await this.detachEngineDuplicate(generation);
    }
    if (!detached) {
      return false;
    }
    try {
      await replacement.abortAfterReplacementTunDetached();
      if (this.pendingReplacement === replacement) {
        this.pendingReplacement = undefined;
      }
      return true;
    } catch (error) {
      return false;
    }
  }

  private async destroyConnectionWithoutAttachedEngine(
    activeConnection: VpnConnectionAdapter
  ): Promise<boolean> {
    try {
      await activeConnection.destroy();
      if (this.connection === activeConnection) {
        this.connection = undefined;
        this.tunFd = INVALID_FD;
        this.currentPlan = undefined;
        this.currentPlanFingerprint = '';
      }
      return true;
    } catch (error) {
      return false;
    }
  }

  private enterFailedClosed(generation: number, detail: string): void {
    this.activeGeneration = generation;
    this.highestGeneration = Math.max(this.highestGeneration, generation);
    this.status = VpnSessionStatus.FailedClosed;
    this.detail = detail;
  }

  private clearStoppedState(): void {
    this.status = VpnSessionStatus.Stopped;
    this.activeGeneration = 0;
    this.connection = undefined;
    this.tunFd = INVALID_FD;
    this.engineTunAttached = false;
    this.engineDetachRequired = false;
    this.pendingReplacement = undefined;
    this.currentPlan = undefined;
    this.currentPlanFingerprint = '';
    this.detail = 'VPN session is stopped';
  }

  private validateNewGeneration(
    generation: number
  ): VpnSessionResult | undefined {
    if (!VpnSessionCoordinator.isValidGeneration(generation) ||
      generation < this.highestGeneration) {
      return this.staleGeneration();
    }
    if (this.status !== VpnSessionStatus.Stopped &&
      generation !== this.activeGeneration) {
      return this.staleGeneration();
    }
    return undefined;
  }

  private validateActiveGeneration(
    generation: number
  ): VpnSessionResult | undefined {
    if (!VpnSessionCoordinator.isValidGeneration(generation) ||
      generation !== this.activeGeneration) {
      return this.staleGeneration();
    }
    return undefined;
  }

  private staleGeneration(): VpnSessionResult {
    return VpnSessionResult.rejected(
      VpnSessionResultCode.RejectedStaleGeneration,
      'VPN request generation is stale');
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

  private static validateActivePlan(plan: VpnRoutePlan): string {
    if (!plan.active || plan.config === undefined) {
      throw new Error('an active VPN route plan is required');
    }
    const config: vpnExtension.VpnConfig = plan.config;
    if (config.addresses.length === 0 ||
      config.isIPv4Accepted !== true ||
      config.isIPv6Accepted !== false ||
      config.mtu === undefined ||
      !Number.isInteger(config.mtu) ||
      config.mtu < MINIMUM_VPN_MTU ||
      config.mtu > MAXIMUM_VPN_MTU) {
      throw new Error('VPN route plan has unsafe tunnel properties');
    }

    const routes: Array<vpnExtension.RouteInfo> = config.routes ?? [];
    let actualDefaultRoute: boolean = false;
    for (let index: number = 0; index < routes.length; index += 1) {
      const route: vpnExtension.RouteInfo = routes[index];
      if (route.isDefaultRoute && route.isExcludedRoute !== true &&
        route.destination.address.family === 1 &&
        route.destination.address.address === '0.0.0.0' &&
        route.destination.prefixLength === 0) {
        actualDefaultRoute = true;
      }
    }
    if (actualDefaultRoute !== plan.defaultRouteActive) {
      throw new Error('VPN default-route metadata does not match its config');
    }
    return VpnSessionCoordinator.fingerprint(plan);
  }

  private static fingerprint(plan: VpnRoutePlan): string {
    const config: vpnExtension.VpnConfig =
      plan.config as vpnExtension.VpnConfig;
    const values: Array<string> = [];
    values.push('default=' + plan.defaultRouteActive.toString());
    values.push('ipv6=' + plan.ipv6Suppressed.toString());
    values.push('splitDns=' + plan.splitDnsDegraded.toString());
    values.push('hosts=' + plan.hostsUnsupported.toString());
    values.push('mtu=' + (config.mtu as number).toString());
    values.push('v4=' + (config.isIPv4Accepted ?? false).toString());
    values.push('v6=' + (config.isIPv6Accepted ?? false).toString());
    values.push('internal=' + (config.isInternal ?? false).toString());
    values.push('blocking=' + (config.isBlocking ?? false).toString());

    for (let index: number = 0; index < config.addresses.length; index += 1) {
      const address: vpnExtension.LinkAddress = config.addresses[index];
      values.push(
        'address=' +
        (address.address.family ?? 0).toString() + ':' +
        address.address.address + '/' +
        address.prefixLength.toString());
    }
    const routes: Array<vpnExtension.RouteInfo> = config.routes ?? [];
    for (let index: number = 0; index < routes.length; index += 1) {
      const route: vpnExtension.RouteInfo = routes[index];
      values.push(
        'route=' +
        (route.destination.address.family ?? 0).toString() + ':' +
        route.destination.address.address + '/' +
        route.destination.prefixLength.toString() + ':' +
        route.isDefaultRoute.toString() + ':' +
        (route.isExcludedRoute ?? false).toString());
    }
    const dnsAddresses: Array<string> = config.dnsAddresses ?? [];
    for (let index: number = 0; index < dnsAddresses.length; index += 1) {
      values.push('dns=' + dnsAddresses[index]);
    }
    const searchDomains: Array<string> = config.searchDomains ?? [];
    for (let index: number = 0; index < searchDomains.length; index += 1) {
      values.push('search=' + searchDomains[index]);
    }
    return values.join('|');
  }

  private static isValidGeneration(generation: number): boolean {
    return Number.isSafeInteger(generation) && generation > 0;
  }

  private static isValidFd(fd: number): boolean {
    return Number.isSafeInteger(fd) && fd >= 0;
  }
}

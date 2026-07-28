import {
  ErrorOrigin,
  StructuredError
} from './StructuredError';

export enum EngineState {
  Stopped = 'Stopped',
  Starting = 'Starting',
  WaitingForPlatform = 'WaitingForPlatform',
  Idle = 'Idle',
  Running = 'Running',
  Stopping = 'Stopping',
  Degraded = 'Degraded',
  Error = 'Error'
}

export enum AuthenticationState {
  SignedOut = 'SignedOut',
  SignedIn = 'SignedIn',
  PreparingBackend = 'PreparingBackend',
  WaitingForAuthURL = 'WaitingForAuthURL',
  OpeningBrowser = 'OpeningBrowser',
  WaitingForAuthorization = 'WaitingForAuthorization',
  WaitingForDeviceApproval = 'WaitingForDeviceApproval',
  Connecting = 'Connecting',
  Running = 'Running',
  ReauthenticationRequired = 'ReauthenticationRequired',
  LoggingOut = 'LoggingOut',
  Cancelled = 'Cancelled',
  Error = 'Error'
}

export enum VpnConnectionState {
  Stopped = 'Stopped',
  RequestingAuthorization = 'RequestingAuthorization',
  Starting = 'Starting',
  Reconfiguring = 'Reconfiguring',
  Running = 'Running',
  Stopping = 'Stopping',
  DegradedFailClosed = 'DegradedFailClosed',
  ErrorFailClosed = 'ErrorFailClosed'
}

export enum TailnetState {
  Unavailable = 'Unavailable',
  Loading = 'Loading',
  Ready = 'Ready',
  Stale = 'Stale',
  Degraded = 'Degraded',
  Error = 'Error'
}

export enum NetworkState {
  Offline = 'Offline',
  Available = 'Available',
  Transitioning = 'Transitioning',
  Degraded = 'Degraded',
  Error = 'Error'
}

export enum ExitNodeState {
  Disabled = 'Disabled',
  Selecting = 'Selecting',
  Active = 'Active',
  DegradedFailClosed = 'DegradedFailClosed',
  ErrorFailClosed = 'ErrorFailClosed'
}

export enum HealthState {
  Healthy = 'Healthy',
  Warning = 'Warning',
  Degraded = 'Degraded',
  Error = 'Error'
}

export enum DiagnosticsState {
  Idle = 'Idle',
  Collecting = 'Collecting',
  Ready = 'Ready',
  Degraded = 'Degraded',
  Error = 'Error'
}

export class AsyncOperationContext {
  readonly engineGeneration: number;
  readonly vpnGeneration: number;
  readonly requestId: string;
  readonly cancelled: boolean;
  readonly timestampMs: number;
  readonly errorOrigin: ErrorOrigin;

  constructor(engineGeneration: number, vpnGeneration: number, requestId: string,
    cancelled: boolean, timestampMs: number, errorOrigin: ErrorOrigin) {
    this.engineGeneration = engineGeneration;
    this.vpnGeneration = vpnGeneration;
    this.requestId = requestId;
    this.cancelled = cancelled;
    this.timestampMs = timestampMs;
    this.errorOrigin = errorOrigin;
  }

  cancelledAt(timestampMs: number, errorOrigin: ErrorOrigin): AsyncOperationContext {
    return new AsyncOperationContext(
      this.engineGeneration,
      this.vpnGeneration,
      this.requestId,
      true,
      timestampMs,
      errorOrigin);
  }
}

export class EngineStateSnapshot {
  readonly state: EngineState;
  readonly generation: number;
  readonly platformReady: boolean;
  readonly detail: string;
  readonly error: StructuredError | undefined;

  constructor(state: EngineState, generation: number, platformReady: boolean,
    detail: string, error: StructuredError | undefined) {
    this.state = state;
    this.generation = generation;
    this.platformReady = platformReady;
    this.detail = detail;
    this.error = error;
  }
}

export class AuthenticationStateSnapshot {
  readonly state: AuthenticationState;
  readonly selectedProfileId: string;
  readonly accountDisplayName: string;
  readonly tailnetName: string;
  readonly authUrlAvailable: boolean;
  readonly detail: string;
  readonly error: StructuredError | undefined;

  constructor(state: AuthenticationState, selectedProfileId: string,
    accountDisplayName: string, tailnetName: string, authUrlAvailable: boolean,
    detail: string, error: StructuredError | undefined) {
    this.state = state;
    this.selectedProfileId = selectedProfileId;
    this.accountDisplayName = accountDisplayName;
    this.tailnetName = tailnetName;
    this.authUrlAvailable = authUrlAvailable;
    this.detail = detail;
    this.error = error;
  }
}

export class VpnStateSnapshot {
  readonly state: VpnConnectionState;
  readonly generation: number;
  readonly authorizationGranted: boolean;
  readonly tunAttached: boolean;
  readonly socketProtectionReady: boolean;
  readonly failClosed: boolean;
  readonly detail: string;
  readonly error: StructuredError | undefined;

  constructor(state: VpnConnectionState, generation: number,
    authorizationGranted: boolean, tunAttached: boolean,
    socketProtectionReady: boolean, failClosed: boolean, detail: string,
    error: StructuredError | undefined) {
    this.state = state;
    this.generation = generation;
    this.authorizationGranted = authorizationGranted;
    this.tunAttached = tunAttached;
    this.socketProtectionReady = socketProtectionReady;
    this.failClosed = failClosed;
    this.detail = detail;
    this.error = error;
  }
}

export class PeerStateSnapshot {
  readonly stableNodeId: string;
  readonly displayName: string;
  readonly dnsName: string;
  readonly online: boolean;
  readonly active: boolean;
  readonly currentEndpoint: string;
  readonly relayRegion: string;
  readonly lastSeen: string;
  readonly keyExpiry: string;
  readonly exitNodeCapable: boolean;
  private readonly addressItems: string[];

  constructor(stableNodeId: string, displayName: string, dnsName: string,
    online: boolean, active: boolean, currentEndpoint: string,
    relayRegion: string, lastSeen: string, keyExpiry: string,
    exitNodeCapable: boolean, addresses: string[]) {
    this.stableNodeId = stableNodeId;
    this.displayName = displayName;
    this.dnsName = dnsName;
    this.online = online;
    this.active = active;
    this.currentEndpoint = currentEndpoint;
    this.relayRegion = relayRegion;
    this.lastSeen = lastSeen;
    this.keyExpiry = keyExpiry;
    this.exitNodeCapable = exitNodeCapable;
    this.addressItems = addresses.slice();
  }

  get addresses(): string[] {
    return this.addressItems.slice();
  }
}

export class TailnetStateSnapshot {
  readonly state: TailnetState;
  readonly tailnetName: string;
  readonly localDeviceName: string;
  readonly magicDnsEnabled: boolean;
  readonly detail: string;
  readonly error: StructuredError | undefined;
  private readonly addressItems: string[];
  private readonly peerItems: PeerStateSnapshot[];

  constructor(state: TailnetState, tailnetName: string, localDeviceName: string,
    localAddresses: string[], magicDnsEnabled: boolean, peers: PeerStateSnapshot[],
    detail: string, error: StructuredError | undefined) {
    this.state = state;
    this.tailnetName = tailnetName;
    this.localDeviceName = localDeviceName;
    this.addressItems = localAddresses.slice();
    this.magicDnsEnabled = magicDnsEnabled;
    this.peerItems = peers.slice();
    this.detail = detail;
    this.error = error;
  }

  get localAddresses(): string[] {
    return this.addressItems.slice();
  }

  get peers(): PeerStateSnapshot[] {
    return this.peerItems.slice();
  }
}

export class NetworkStateSnapshot {
  readonly state: NetworkState;
  readonly defaultNetworkType: string;
  readonly ipv4Available: boolean;
  readonly ipv6Available: boolean;
  readonly metered: boolean;
  readonly captivePortal: boolean;
  readonly detail: string;
  readonly error: StructuredError | undefined;

  constructor(state: NetworkState, defaultNetworkType: string,
    ipv4Available: boolean, ipv6Available: boolean, metered: boolean,
    captivePortal: boolean, detail: string, error: StructuredError | undefined) {
    this.state = state;
    this.defaultNetworkType = defaultNetworkType;
    this.ipv4Available = ipv4Available;
    this.ipv6Available = ipv6Available;
    this.metered = metered;
    this.captivePortal = captivePortal;
    this.detail = detail;
    this.error = error;
  }
}

export class ExitNodeCandidateSnapshot {
  readonly stableNodeId: string;
  readonly displayName: string;
  readonly dnsName: string;
  readonly online: boolean;
  readonly keyValid: boolean;
  readonly suggested: boolean;
  private readonly addressItems: string[];

  constructor(stableNodeId: string, displayName: string, dnsName: string,
    online: boolean, keyValid: boolean, suggested: boolean, addresses: string[]) {
    this.stableNodeId = stableNodeId;
    this.displayName = displayName;
    this.dnsName = dnsName;
    this.online = online;
    this.keyValid = keyValid;
    this.suggested = suggested;
    this.addressItems = addresses.slice();
  }

  get addresses(): string[] {
    return this.addressItems.slice();
  }
}

export class ExitNodeStateSnapshot {
  readonly state: ExitNodeState;
  readonly selectedNodeId: string;
  readonly allowLanAccess: boolean;
  readonly defaultRouteApplied: boolean;
  readonly dataPlaneHealthy: boolean;
  readonly detail: string;
  readonly error: StructuredError | undefined;
  private readonly candidateItems: ExitNodeCandidateSnapshot[];

  constructor(state: ExitNodeState, selectedNodeId: string,
    allowLanAccess: boolean, defaultRouteApplied: boolean,
    dataPlaneHealthy: boolean, candidates: ExitNodeCandidateSnapshot[],
    detail: string, error: StructuredError | undefined) {
    this.state = state;
    this.selectedNodeId = selectedNodeId;
    this.allowLanAccess = allowLanAccess;
    this.defaultRouteApplied = defaultRouteApplied;
    this.dataPlaneHealthy = dataPlaneHealthy;
    this.candidateItems = candidates.slice();
    this.detail = detail;
    this.error = error;
  }

  get candidates(): ExitNodeCandidateSnapshot[] {
    return this.candidateItems.slice();
  }
}

export class HealthStateSnapshot {
  readonly state: HealthState;
  readonly detail: string;
  readonly error: StructuredError | undefined;
  private readonly warningItems: string[];

  constructor(state: HealthState, warnings: string[], detail: string,
    error: StructuredError | undefined) {
    this.state = state;
    this.warningItems = warnings.slice();
    this.detail = detail;
    this.error = error;
  }

  get warnings(): string[] {
    return this.warningItems.slice();
  }
}

export class DiagnosticsStateSnapshot {
  readonly state: DiagnosticsState;
  readonly buildMode: string;
  readonly sourceHash: string;
  readonly patchHash: string;
  readonly eventQueueDepth: number;
  readonly droppedEventCount: number;
  readonly lastEventId: string;
  readonly detail: string;
  readonly error: StructuredError | undefined;

  constructor(state: DiagnosticsState, buildMode: string, sourceHash: string,
    patchHash: string, eventQueueDepth: number, droppedEventCount: number,
    lastEventId: string, detail: string, error: StructuredError | undefined) {
    this.state = state;
    this.buildMode = buildMode;
    this.sourceHash = sourceHash;
    this.patchHash = patchHash;
    this.eventQueueDepth = eventQueueDepth;
    this.droppedEventCount = droppedEventCount;
    this.lastEventId = lastEventId;
    this.detail = detail;
    this.error = error;
  }
}

export class ApplicationStateSnapshot {
  readonly revision: number;
  readonly updatedAtMs: number;
  readonly engineGeneration: number;
  readonly vpnGeneration: number;
  readonly engine: EngineStateSnapshot;
  readonly authentication: AuthenticationStateSnapshot;
  readonly vpn: VpnStateSnapshot;
  readonly tailnet: TailnetStateSnapshot;
  readonly network: NetworkStateSnapshot;
  readonly exitNode: ExitNodeStateSnapshot;
  readonly health: HealthStateSnapshot;
  readonly diagnostics: DiagnosticsStateSnapshot;
  private readonly operationItems: AsyncOperationContext[];

  constructor(revision: number, updatedAtMs: number, engineGeneration: number,
    vpnGeneration: number, engine: EngineStateSnapshot,
    authentication: AuthenticationStateSnapshot, vpn: VpnStateSnapshot,
    tailnet: TailnetStateSnapshot, network: NetworkStateSnapshot,
    exitNode: ExitNodeStateSnapshot, health: HealthStateSnapshot,
    diagnostics: DiagnosticsStateSnapshot, operations: AsyncOperationContext[]) {
    this.revision = revision;
    this.updatedAtMs = updatedAtMs;
    this.engineGeneration = engineGeneration;
    this.vpnGeneration = vpnGeneration;
    this.engine = engine;
    this.authentication = authentication;
    this.vpn = vpn;
    this.tailnet = tailnet;
    this.network = network;
    this.exitNode = exitNode;
    this.health = health;
    this.diagnostics = diagnostics;
    this.operationItems = operations.slice();
  }

  get operations(): AsyncOperationContext[] {
    return this.operationItems.slice();
  }
}

export class ApplicationStatePatch {
  readonly engine: EngineStateSnapshot | undefined;
  readonly authentication: AuthenticationStateSnapshot | undefined;
  readonly vpn: VpnStateSnapshot | undefined;
  readonly tailnet: TailnetStateSnapshot | undefined;
  readonly network: NetworkStateSnapshot | undefined;
  readonly exitNode: ExitNodeStateSnapshot | undefined;
  readonly health: HealthStateSnapshot | undefined;
  readonly diagnostics: DiagnosticsStateSnapshot | undefined;

  constructor(engine: EngineStateSnapshot | undefined,
    authentication: AuthenticationStateSnapshot | undefined,
    vpn: VpnStateSnapshot | undefined, tailnet: TailnetStateSnapshot | undefined,
    network: NetworkStateSnapshot | undefined,
    exitNode: ExitNodeStateSnapshot | undefined,
    health: HealthStateSnapshot | undefined,
    diagnostics: DiagnosticsStateSnapshot | undefined) {
    this.engine = engine;
    this.authentication = authentication;
    this.vpn = vpn;
    this.tailnet = tailnet;
    this.network = network;
    this.exitNode = exitNode;
    this.health = health;
    this.diagnostics = diagnostics;
  }

  static engineOnly(engine: EngineStateSnapshot): ApplicationStatePatch {
    return new ApplicationStatePatch(
      engine, undefined, undefined, undefined, undefined, undefined, undefined, undefined);
  }

  static authenticationOnly(
    authentication: AuthenticationStateSnapshot): ApplicationStatePatch {
    return new ApplicationStatePatch(
      undefined, authentication, undefined, undefined, undefined, undefined, undefined, undefined);
  }

  static vpnOnly(vpn: VpnStateSnapshot): ApplicationStatePatch {
    return new ApplicationStatePatch(
      undefined, undefined, vpn, undefined, undefined, undefined, undefined, undefined);
  }

  static tailnetOnly(tailnet: TailnetStateSnapshot): ApplicationStatePatch {
    return new ApplicationStatePatch(
      undefined, undefined, undefined, tailnet, undefined, undefined, undefined, undefined);
  }

  static networkOnly(network: NetworkStateSnapshot): ApplicationStatePatch {
    return new ApplicationStatePatch(
      undefined, undefined, undefined, undefined, network, undefined, undefined, undefined);
  }

  static exitNodeOnly(exitNode: ExitNodeStateSnapshot): ApplicationStatePatch {
    return new ApplicationStatePatch(
      undefined, undefined, undefined, undefined, undefined, exitNode, undefined, undefined);
  }

  static healthOnly(health: HealthStateSnapshot): ApplicationStatePatch {
    return new ApplicationStatePatch(
      undefined, undefined, undefined, undefined, undefined, undefined, health, undefined);
  }

  static diagnosticsOnly(
    diagnostics: DiagnosticsStateSnapshot): ApplicationStatePatch {
    return new ApplicationStatePatch(
      undefined, undefined, undefined, undefined, undefined, undefined, undefined, diagnostics);
  }
}

export enum StateUpdateStatus {
  Applied = 'Applied',
  RejectedStaleEngineGeneration = 'RejectedStaleEngineGeneration',
  RejectedStaleVpnGeneration = 'RejectedStaleVpnGeneration',
  RejectedCancelled = 'RejectedCancelled',
  RejectedUnknownRequest = 'RejectedUnknownRequest',
  RejectedStaleTimestamp = 'RejectedStaleTimestamp'
}

export class StateUpdateResult {
  readonly accepted: boolean;
  readonly status: StateUpdateStatus;
  readonly snapshot: ApplicationStateSnapshot;

  constructor(accepted: boolean, status: StateUpdateStatus,
    snapshot: ApplicationStateSnapshot) {
    this.accepted = accepted;
    this.status = status;
    this.snapshot = snapshot;
  }
}

export class ApplicationStateStore {
  private current: ApplicationStateSnapshot;
  private operations: AsyncOperationContext[] = [];
  private lastEngineEventTimestampMs: number = 0;
  private lastVpnEventTimestampMs: number = 0;

  constructor(initialTimestampMs: number) {
    const engine: EngineStateSnapshot = new EngineStateSnapshot(
      EngineState.Stopped, 0, false, 'Engine is stopped', undefined);
    const authentication: AuthenticationStateSnapshot =
      new AuthenticationStateSnapshot(
        AuthenticationState.SignedOut, '', '', '', false, 'Signed out', undefined);
    const vpn: VpnStateSnapshot = new VpnStateSnapshot(
      VpnConnectionState.Stopped, 0, false, false, false, false,
      'VPN is stopped', undefined);
    const tailnet: TailnetStateSnapshot = new TailnetStateSnapshot(
      TailnetState.Unavailable, '', '', [], false, [], 'Tailnet is unavailable', undefined);
    const network: NetworkStateSnapshot = new NetworkStateSnapshot(
      NetworkState.Offline, '', false, false, false, false, 'No network', undefined);
    const exitNode: ExitNodeStateSnapshot = new ExitNodeStateSnapshot(
      ExitNodeState.Disabled, '', false, false, false, [], 'Exit Node is disabled', undefined);
    const health: HealthStateSnapshot = new HealthStateSnapshot(
      HealthState.Healthy, [], 'No health warnings', undefined);
    const diagnostics: DiagnosticsStateSnapshot = new DiagnosticsStateSnapshot(
      DiagnosticsState.Idle, '', '', '', 0, 0, '', 'Diagnostics are idle', undefined);
    this.current = new ApplicationStateSnapshot(
      0, initialTimestampMs, 0, 0, engine, authentication, vpn, tailnet,
      network, exitNode, health, diagnostics, []);
  }

  snapshot(): ApplicationStateSnapshot {
    return this.current;
  }

  beginEngineLifecycle(requestId: string, timestampMs: number,
    errorOrigin: ErrorOrigin): AsyncOperationContext {
    const engineGeneration: number = this.current.engineGeneration + 1;
    const vpnGeneration: number = this.current.vpnGeneration + 1;
    const operation: AsyncOperationContext = new AsyncOperationContext(
      engineGeneration, vpnGeneration, requestId, false, timestampMs, errorOrigin);
    this.operations = [];
    this.operations.push(operation);
    this.lastEngineEventTimestampMs = 0;
    this.lastVpnEventTimestampMs = 0;
    const engine: EngineStateSnapshot = new EngineStateSnapshot(
      EngineState.Starting, engineGeneration, false, 'Engine is starting', undefined);
    const vpn: VpnStateSnapshot = new VpnStateSnapshot(
      VpnConnectionState.Stopped, vpnGeneration, false, false, false, false,
      'VPN is stopped for the new engine generation', undefined);
    const exitNode: ExitNodeStateSnapshot =
      this.failClosedExitNode(vpn, this.current.exitNode);
    this.current = new ApplicationStateSnapshot(
      this.current.revision + 1,
      this.latestTimestamp(timestampMs),
      engineGeneration,
      vpnGeneration,
      engine,
      this.current.authentication,
      vpn,
      this.current.tailnet,
      this.current.network,
      exitNode,
      this.current.health,
      this.current.diagnostics,
      this.operations);
    return operation;
  }

  beginVpnLifecycle(requestId: string, timestampMs: number,
    errorOrigin: ErrorOrigin): AsyncOperationContext {
    const vpnGeneration: number = this.current.vpnGeneration + 1;
    const operation: AsyncOperationContext = new AsyncOperationContext(
      this.current.engineGeneration, vpnGeneration, requestId, false,
      timestampMs, errorOrigin);
    this.operations = [];
    this.operations.push(operation);
    this.lastVpnEventTimestampMs = 0;
    const vpn: VpnStateSnapshot = new VpnStateSnapshot(
      VpnConnectionState.Starting, vpnGeneration, false, false, false, true,
      'VPN is starting fail closed', undefined);
    const exitNode: ExitNodeStateSnapshot =
      this.failClosedExitNode(vpn, this.current.exitNode);
    this.current = new ApplicationStateSnapshot(
      this.current.revision + 1,
      this.latestTimestamp(timestampMs),
      this.current.engineGeneration,
      vpnGeneration,
      this.current.engine,
      this.current.authentication,
      vpn,
      this.current.tailnet,
      this.current.network,
      exitNode,
      this.current.health,
      this.current.diagnostics,
      this.operations);
    return operation;
  }

  beginOperation(requestId: string, timestampMs: number,
    errorOrigin: ErrorOrigin): AsyncOperationContext {
    const operation: AsyncOperationContext = new AsyncOperationContext(
      this.current.engineGeneration,
      this.current.vpnGeneration,
      requestId,
      false,
      timestampMs,
      errorOrigin);
    this.operations.push(operation);
    this.replaceOperations(timestampMs);
    return operation;
  }

  cancelOperation(operation: AsyncOperationContext, timestampMs: number,
    errorOrigin: ErrorOrigin): StateUpdateResult {
    const validation: StateUpdateStatus = this.validateOperation(operation, timestampMs);
    if (validation !== StateUpdateStatus.Applied) {
      return new StateUpdateResult(false, validation, this.current);
    }
    const cancelled: AsyncOperationContext =
      operation.cancelledAt(timestampMs, errorOrigin);
    const replacement: AsyncOperationContext[] = [];
    for (let index: number = 0; index < this.operations.length; index += 1) {
      const existing: AsyncOperationContext = this.operations[index];
      if (this.sameOperation(existing, operation)) {
        replacement.push(cancelled);
      } else {
        replacement.push(existing);
      }
    }
    this.operations = replacement;
    this.replaceOperations(timestampMs);
    return new StateUpdateResult(true, StateUpdateStatus.Applied, this.current);
  }

  applyOperationProgress(operation: AsyncOperationContext,
    patch: ApplicationStatePatch, timestampMs: number): StateUpdateResult {
    const validation: StateUpdateStatus = this.validateOperation(operation, timestampMs);
    if (validation !== StateUpdateStatus.Applied) {
      return new StateUpdateResult(false, validation, this.current);
    }
    return this.applyPatch(patch, timestampMs);
  }

  completeOperation(operation: AsyncOperationContext,
    patch: ApplicationStatePatch, timestampMs: number): StateUpdateResult {
    const validation: StateUpdateStatus = this.validateOperation(operation, timestampMs);
    if (validation !== StateUpdateStatus.Applied) {
      return new StateUpdateResult(false, validation, this.current);
    }
    const remaining: AsyncOperationContext[] = [];
    for (let index: number = 0; index < this.operations.length; index += 1) {
      const existing: AsyncOperationContext = this.operations[index];
      if (!this.sameOperation(existing, operation)) {
        remaining.push(existing);
      }
    }
    this.operations = remaining;
    return this.applyPatch(patch, timestampMs);
  }

  applyEngineEvent(event: AsyncOperationContext,
    patch: ApplicationStatePatch): StateUpdateResult {
    if (event.cancelled) {
      return new StateUpdateResult(
        false, StateUpdateStatus.RejectedCancelled, this.current);
    }
    if (event.engineGeneration !== this.current.engineGeneration) {
      return new StateUpdateResult(
        false, StateUpdateStatus.RejectedStaleEngineGeneration, this.current);
    }
    if (event.timestampMs < this.lastEngineEventTimestampMs) {
      return new StateUpdateResult(
        false, StateUpdateStatus.RejectedStaleTimestamp, this.current);
    }
    if (patch.vpn !== undefined &&
      event.vpnGeneration !== this.current.vpnGeneration) {
      return new StateUpdateResult(
        false, StateUpdateStatus.RejectedStaleVpnGeneration, this.current);
    }
    const result: StateUpdateResult = this.applyPatch(patch, event.timestampMs);
    if (result.accepted) {
      this.lastEngineEventTimestampMs = event.timestampMs;
    }
    return result;
  }

  applyVpnEvent(event: AsyncOperationContext,
    patch: ApplicationStatePatch): StateUpdateResult {
    if (event.cancelled) {
      return new StateUpdateResult(
        false, StateUpdateStatus.RejectedCancelled, this.current);
    }
    if (event.engineGeneration !== this.current.engineGeneration) {
      return new StateUpdateResult(
        false, StateUpdateStatus.RejectedStaleEngineGeneration, this.current);
    }
    if (event.vpnGeneration !== this.current.vpnGeneration) {
      return new StateUpdateResult(
        false, StateUpdateStatus.RejectedStaleVpnGeneration, this.current);
    }
    if (event.timestampMs < this.lastVpnEventTimestampMs) {
      return new StateUpdateResult(
        false, StateUpdateStatus.RejectedStaleTimestamp, this.current);
    }
    const result: StateUpdateResult = this.applyPatch(patch, event.timestampMs);
    if (result.accepted) {
      this.lastVpnEventTimestampMs = event.timestampMs;
    }
    return result;
  }

  private validateOperation(operation: AsyncOperationContext,
    timestampMs: number): StateUpdateStatus {
    if (operation.engineGeneration !== this.current.engineGeneration) {
      return StateUpdateStatus.RejectedStaleEngineGeneration;
    }
    if (operation.vpnGeneration !== this.current.vpnGeneration) {
      return StateUpdateStatus.RejectedStaleVpnGeneration;
    }
    let matching: AsyncOperationContext | undefined = undefined;
    for (let index: number = 0; index < this.operations.length; index += 1) {
      const existing: AsyncOperationContext = this.operations[index];
      if (this.sameOperation(existing, operation)) {
        matching = existing;
        break;
      }
    }
    if (matching === undefined) {
      return StateUpdateStatus.RejectedUnknownRequest;
    }
    if (operation.cancelled || matching.cancelled) {
      return StateUpdateStatus.RejectedCancelled;
    }
    if (timestampMs < matching.timestampMs) {
      return StateUpdateStatus.RejectedStaleTimestamp;
    }
    return StateUpdateStatus.Applied;
  }

  private applyPatch(patch: ApplicationStatePatch,
    timestampMs: number): StateUpdateResult {
    if (patch.engine !== undefined &&
      patch.engine.generation !== this.current.engineGeneration) {
      return new StateUpdateResult(
        false, StateUpdateStatus.RejectedStaleEngineGeneration, this.current);
    }
    if (patch.vpn !== undefined &&
      patch.vpn.generation !== this.current.vpnGeneration) {
      return new StateUpdateResult(
        false, StateUpdateStatus.RejectedStaleVpnGeneration, this.current);
    }

    let engine: EngineStateSnapshot = this.current.engine;
    let authentication: AuthenticationStateSnapshot = this.current.authentication;
    let vpn: VpnStateSnapshot = this.current.vpn;
    let tailnet: TailnetStateSnapshot = this.current.tailnet;
    let network: NetworkStateSnapshot = this.current.network;
    let exitNode: ExitNodeStateSnapshot = this.current.exitNode;
    let health: HealthStateSnapshot = this.current.health;
    let diagnostics: DiagnosticsStateSnapshot = this.current.diagnostics;

    if (patch.engine !== undefined) {
      engine = patch.engine;
    }
    if (patch.authentication !== undefined) {
      authentication = patch.authentication;
    }
    if (patch.vpn !== undefined) {
      vpn = patch.vpn;
    }
    if (patch.tailnet !== undefined) {
      tailnet = patch.tailnet;
    }
    if (patch.network !== undefined) {
      network = patch.network;
    }
    if (patch.exitNode !== undefined) {
      exitNode = patch.exitNode;
    }
    if (patch.health !== undefined) {
      health = patch.health;
    }
    if (patch.diagnostics !== undefined) {
      diagnostics = patch.diagnostics;
    }

    vpn = this.failClosedVpn(engine, vpn);
    exitNode = this.failClosedExitNode(vpn, exitNode);

    this.current = new ApplicationStateSnapshot(
      this.current.revision + 1,
      this.latestTimestamp(timestampMs),
      this.current.engineGeneration,
      this.current.vpnGeneration,
      engine,
      authentication,
      vpn,
      tailnet,
      network,
      exitNode,
      health,
      diagnostics,
      this.operations);
    return new StateUpdateResult(true, StateUpdateStatus.Applied, this.current);
  }

  private failClosedVpn(engine: EngineStateSnapshot,
    vpn: VpnStateSnapshot): VpnStateSnapshot {
    if (vpn.state === VpnConnectionState.Running &&
      (!vpn.authorizationGranted || !vpn.tunAttached ||
        !vpn.socketProtectionReady || vpn.failClosed)) {
      return new VpnStateSnapshot(
        VpnConnectionState.ErrorFailClosed,
        vpn.generation,
        vpn.authorizationGranted,
        vpn.tunAttached,
        vpn.socketProtectionReady,
        true,
        'VPN prerequisites are incomplete; packet forwarding is stopped',
        vpn.error);
    }
    if (vpn.state === VpnConnectionState.Running &&
      (engine.state !== EngineState.Running || !engine.platformReady)) {
      return new VpnStateSnapshot(
        VpnConnectionState.DegradedFailClosed,
        vpn.generation,
        vpn.authorizationGranted,
        vpn.tunAttached,
        vpn.socketProtectionReady,
        true,
        'Engine is not ready; VPN packet forwarding is stopped',
        engine.error);
    }
    if (engine.state === EngineState.Error &&
      vpn.state !== VpnConnectionState.Stopped &&
      vpn.state !== VpnConnectionState.Stopping) {
      return new VpnStateSnapshot(
        VpnConnectionState.ErrorFailClosed,
        vpn.generation,
        vpn.authorizationGranted,
        vpn.tunAttached,
        vpn.socketProtectionReady,
        true,
        'Engine error stopped VPN packet forwarding',
        engine.error);
    }
    if (engine.state === EngineState.Degraded &&
      vpn.state !== VpnConnectionState.Stopped &&
      vpn.state !== VpnConnectionState.Stopping) {
      return new VpnStateSnapshot(
        VpnConnectionState.DegradedFailClosed,
        vpn.generation,
        vpn.authorizationGranted,
        vpn.tunAttached,
        vpn.socketProtectionReady,
        true,
        'Engine health is degraded; packet forwarding is stopped',
        engine.error);
    }
    return vpn;
  }

  private failClosedExitNode(vpn: VpnStateSnapshot,
    exitNode: ExitNodeStateSnapshot): ExitNodeStateSnapshot {
    if ((vpn.state === VpnConnectionState.DegradedFailClosed ||
      vpn.state === VpnConnectionState.ErrorFailClosed) &&
      exitNode.state !== ExitNodeState.Disabled) {
      return new ExitNodeStateSnapshot(
        vpn.state === VpnConnectionState.ErrorFailClosed ?
          ExitNodeState.ErrorFailClosed : ExitNodeState.DegradedFailClosed,
        exitNode.selectedNodeId,
        exitNode.allowLanAccess,
        exitNode.defaultRouteApplied,
        false,
        exitNode.candidates,
        'VPN protection is unavailable; Exit Node routing is blocked',
        vpn.error);
    }
    if (exitNode.state === ExitNodeState.Active &&
      (exitNode.selectedNodeId.length === 0 ||
        !exitNode.defaultRouteApplied ||
        !exitNode.dataPlaneHealthy ||
        vpn.state !== VpnConnectionState.Running ||
        !vpn.socketProtectionReady ||
        vpn.failClosed)) {
      return new ExitNodeStateSnapshot(
        ExitNodeState.DegradedFailClosed,
        exitNode.selectedNodeId,
        exitNode.allowLanAccess,
        exitNode.defaultRouteApplied,
        false,
        exitNode.candidates,
        'Exit Node prerequisites are incomplete; Internet routing is blocked',
        exitNode.error);
    }
    return exitNode;
  }

  private sameOperation(left: AsyncOperationContext,
    right: AsyncOperationContext): boolean {
    return left.engineGeneration === right.engineGeneration &&
      left.vpnGeneration === right.vpnGeneration &&
      left.requestId === right.requestId;
  }

  private replaceOperations(timestampMs: number): void {
    this.current = new ApplicationStateSnapshot(
      this.current.revision + 1,
      this.latestTimestamp(timestampMs),
      this.current.engineGeneration,
      this.current.vpnGeneration,
      this.current.engine,
      this.current.authentication,
      this.current.vpn,
      this.current.tailnet,
      this.current.network,
      this.current.exitNode,
      this.current.health,
      this.current.diagnostics,
      this.operations);
  }

  private latestTimestamp(timestampMs: number): number {
    if (timestampMs < this.current.updatedAtMs) {
      return this.current.updatedAtMs;
    }
    return timestampMs;
  }
}

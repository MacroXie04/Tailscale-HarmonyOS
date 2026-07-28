import { util } from '@kit.ArkTS';
import {
  TailscaleLoginProfileView,
  TailscaleNetworkProfileView,
  TailscaleUserProfileView
} from '../backend/LocalApiModels';
import {
  PlatformVpnFailureCode,
  PlatformVpnPhase,
  PlatformVpnSnapshot
} from '../integration/PlatformVpnBroker';
import {
  ProductionApplicationSnapshot,
  ProductionCoordinatorResult,
  ProductionCoordinatorResultCode,
  ProductionLifecyclePhase
} from '../integration/TailscaleApplicationCoordinator';
import {
  NetworkSnapshot,
  PhysicalBearer
} from '../network/HarmonyNetworkMonitor';
import {
  ApplicationStateSnapshot,
  AsyncOperationContext,
  AuthenticationState,
  AuthenticationStateSnapshot,
  DiagnosticsState,
  DiagnosticsStateSnapshot,
  EngineState,
  EngineStateSnapshot,
  ExitNodeCandidateSnapshot,
  ExitNodeState,
  ExitNodeStateSnapshot,
  HealthState,
  HealthStateSnapshot,
  NetworkState,
  NetworkStateSnapshot,
  PeerStateSnapshot,
  TailnetState,
  TailnetStateSnapshot,
  VpnConnectionState,
  VpnStateSnapshot
} from '../state/ApplicationState';
import {
  ErrorCategory,
  ErrorOrigin,
  StructuredError,
  StructuredErrorCatalogue
} from '../state/StructuredError';

export const PRODUCTION_IPC_SCHEMA_VERSION: number = 1;
export const PRODUCTION_IPC_MAX_EVENT_BYTES: number = 48 * 1024;
const MAX_SNAPSHOT_BYTES: number = 32 * 1024;
const MAX_PROFILES_BYTES: number = 24 * 1024;
const MAX_REQUEST_ID_LENGTH: number = 96;
const MAX_SHORT_TEXT_LENGTH: number = 256;
const MAX_DETAIL_LENGTH: number = 1024;
const MAX_URL_LENGTH: number = 4096;
const MAX_PROFILE_COUNT: number = 32;
const MAX_PEER_COUNT: number = 24;
const MAX_EXIT_NODE_COUNT: number = 16;
const MAX_ADDRESS_COUNT: number = 8;
const MAX_NETWORK_ADDRESS_COUNT: number = 32;
const MAX_WARNING_COUNT: number = 24;
const MAX_OPERATION_COUNT: number = 16;

export enum ProductionIpcCommandAction {
  RequestSnapshot = 'RequestSnapshot',
  SignIn = 'SignIn',
  ReopenAuthenticationUrl = 'ReopenAuthenticationUrl',
  CancelInteractiveLogin = 'CancelInteractiveLogin',
  DisconnectTailnet = 'DisconnectTailnet',
  ConnectTailnet = 'ConnectTailnet',
  Logout = 'Logout',
  ListProfiles = 'ListProfiles',
  SwitchProfile = 'SwitchProfile',
  SelectExitNode = 'SelectExitNode',
  DisableExitNode = 'DisableExitNode',
  SetExitNodeLanAccess = 'SetExitNodeLanAccess',
  RefreshOperationalState = 'RefreshOperationalState',
  StopExtension = 'StopExtension',
  SetForeground = 'SetForeground',
  ResetSecureState = 'ResetSecureState'
}

export enum ProductionIpcStateKind {
  HostReady = 'HostReady',
  Snapshot = 'Snapshot',
  CommandResult = 'CommandResult',
  HostStopping = 'HostStopping'
}

export class ProductionIpcCommand {
  readonly requestId: string;
  readonly action: ProductionIpcCommandAction;
  readonly sentAtMs: number;
  readonly controlUrl: string;
  readonly profileId: string;
  readonly stableNodeId: string;
  readonly allowLanAccess: boolean;
  readonly foreground: boolean;

  constructor(
    requestId: string,
    action: ProductionIpcCommandAction,
    sentAtMs: number,
    controlUrl: string = '',
    profileId: string = '',
    stableNodeId: string = '',
    allowLanAccess: boolean = false,
    foreground: boolean = false
  ) {
    this.requestId = requestId;
    this.action = action;
    this.sentAtMs = sentAtMs;
    this.controlUrl = controlUrl;
    this.profileId = profileId;
    this.stableNodeId = stableNodeId;
    this.allowLanAccess = allowLanAccess;
    this.foreground = foreground;
  }
}

export class ProductionIpcStateMessage {
  readonly kind: ProductionIpcStateKind;
  readonly hostId: string;
  readonly requestId: string;
  readonly sequence: number;
  readonly sentAtMs: number;
  readonly result: ProductionCoordinatorResult | undefined;
  readonly snapshot: ProductionApplicationSnapshot | undefined;
  private readonly profileItems: TailscaleLoginProfileView[];
  readonly profilesIncluded: boolean;
  readonly truncated: boolean;

  constructor(
    kind: ProductionIpcStateKind,
    hostId: string,
    requestId: string,
    sequence: number,
    sentAtMs: number,
    result: ProductionCoordinatorResult | undefined,
    snapshot: ProductionApplicationSnapshot | undefined,
    profiles: TailscaleLoginProfileView[],
    profilesIncluded: boolean,
    truncated: boolean
  ) {
    this.kind = kind;
    this.hostId = hostId;
    this.requestId = requestId;
    this.sequence = sequence;
    this.sentAtMs = sentAtMs;
    this.result = result;
    this.snapshot = snapshot;
    this.profileItems = profiles.slice();
    this.profilesIncluded = profilesIncluded;
    this.truncated = truncated;
  }

  get profiles(): TailscaleLoginProfileView[] {
    return this.profileItems.slice();
  }
}

export class ProductionIpcAuthRequest {
  readonly requestId: string;
  readonly sentAtMs: number;
  readonly url: string;
  readonly allowDebugLocalHttp: boolean;

  constructor(
    requestId: string,
    sentAtMs: number,
    url: string,
    allowDebugLocalHttp: boolean
  ) {
    this.requestId = requestId;
    this.sentAtMs = sentAtMs;
    this.url = url;
    this.allowDebugLocalHttp = allowDebugLocalHttp;
  }
}

export class ProductionIpcAuthResult {
  readonly requestId: string;
  readonly sentAtMs: number;
  readonly accepted: boolean;
  readonly detail: string;

  constructor(
    requestId: string,
    sentAtMs: number,
    accepted: boolean,
    detail: string
  ) {
    this.requestId = requestId;
    this.sentAtMs = sentAtMs;
    this.accepted = accepted;
    this.detail = detail;
  }
}

interface StructuredErrorWire {
  category: string;
  origin: string;
  occurredAtMs: number;
}

interface EngineWire {
  state: string;
  generation: number;
  platformReady: boolean;
  detail: string;
  error?: StructuredErrorWire;
}

interface AuthenticationWire {
  state: string;
  selectedProfileId: string;
  accountDisplayName: string;
  tailnetName: string;
  authUrlAvailable: boolean;
  detail: string;
  error?: StructuredErrorWire;
}

interface VpnStateWire {
  state: string;
  generation: number;
  authorizationGranted: boolean;
  tunAttached: boolean;
  socketProtectionReady: boolean;
  failClosed: boolean;
  detail: string;
  error?: StructuredErrorWire;
}

interface PeerWire {
  stableNodeId: string;
  displayName: string;
  dnsName: string;
  online: boolean;
  active: boolean;
  currentEndpoint: string;
  relayRegion: string;
  lastSeen: string;
  keyExpiry: string;
  exitNodeCapable: boolean;
  addresses: string[];
}

interface TailnetWire {
  state: string;
  tailnetName: string;
  localDeviceName: string;
  localAddresses: string[];
  magicDnsEnabled: boolean;
  peers: PeerWire[];
  detail: string;
  error?: StructuredErrorWire;
}

interface NetworkStateWire {
  state: string;
  defaultNetworkType: string;
  ipv4Available: boolean;
  ipv6Available: boolean;
  metered: boolean;
  captivePortal: boolean;
  detail: string;
  error?: StructuredErrorWire;
}

interface ExitNodeCandidateWire {
  stableNodeId: string;
  displayName: string;
  dnsName: string;
  online: boolean;
  keyValid: boolean;
  suggested: boolean;
  addresses: string[];
}

interface ExitNodeWire {
  state: string;
  selectedNodeId: string;
  allowLanAccess: boolean;
  defaultRouteApplied: boolean;
  dataPlaneHealthy: boolean;
  candidates: ExitNodeCandidateWire[];
  detail: string;
  error?: StructuredErrorWire;
}

interface HealthWire {
  state: string;
  warnings: string[];
  detail: string;
  error?: StructuredErrorWire;
}

interface DiagnosticsWire {
  state: string;
  buildMode: string;
  sourceHash: string;
  patchHash: string;
  eventQueueDepth: number;
  droppedEventCount: number;
  lastEventId: string;
  detail: string;
  error?: StructuredErrorWire;
}

interface OperationWire {
  engineGeneration: number;
  vpnGeneration: number;
  requestId: string;
  cancelled: boolean;
  timestampMs: number;
  errorOrigin: string;
}

interface ApplicationWire {
  revision: number;
  updatedAtMs: number;
  engineGeneration: number;
  vpnGeneration: number;
  engine: EngineWire;
  authentication: AuthenticationWire;
  vpn: VpnStateWire;
  tailnet: TailnetWire;
  network: NetworkStateWire;
  exitNode: ExitNodeWire;
  health: HealthWire;
  diagnostics: DiagnosticsWire;
  operations: OperationWire[];
}

interface PhysicalNetworkWire {
  revision: number;
  available: boolean;
  netId: number;
  bearer: string;
  interfaceName: string;
  addresses: string[];
  directlyConnectedRoutes: string[];
  dnsServers: string[];
  metered: boolean;
  captivePortal: boolean;
  validated: boolean;
  ipv4Available: boolean;
  ipv6Available: boolean;
}

interface PlatformVpnWire {
  phase: string;
  generation: number;
  engineTunAttached: boolean;
  defaultRouteActive: boolean;
  socketProtectionReady: boolean;
  liveReplacementSupported: boolean;
  physicalIpv6Available: boolean;
  failureCode: string;
  detail: string;
}

interface ProductionSnapshotWire {
  revision: number;
  lifecycle: string;
  engineGeneration: number;
  foreground: boolean;
  platformReady: boolean;
  notificationWatchActive: boolean;
  loginGenerationBound: boolean;
  platformRequestsInFlight: number;
  nativeEventCount: number;
  staleEventCount: number;
  networkPropagationMode: string;
  latestPhysicalNetwork: PhysicalNetworkWire;
  vpn: PlatformVpnWire;
  application: ApplicationWire;
  lastResultCode: string;
  detail: string;
}

interface SnapshotEnvelopeWire {
  schema: number;
  kind: string;
  truncated: boolean;
  snapshot: ProductionSnapshotWire;
}

interface NetworkProfileWire {
  magicDnsName: string;
  domainName: string;
  displayName: string;
}

interface UserProfileWire {
  userId: string;
  loginName: string;
  displayName: string;
}

interface LoginProfileWire {
  id: string;
  name: string;
  networkProfile: NetworkProfileWire;
  userProfile: UserProfileWire;
  nodeId: string;
  controlUrl: string;
}

interface ProfilesEnvelopeWire {
  schema: number;
  kind: string;
  truncated: boolean;
  profiles: LoginProfileWire[];
}

interface CommandWire {
  schema: number;
  kind: string;
  requestId: string;
  action: string;
  sentAtMs: number;
  controlUrl: string;
  profileId: string;
  stableNodeId: string;
  allowLanAccess: boolean;
  foreground: boolean;
}

interface ResultWire {
  accepted: boolean;
  code: string;
  detail: string;
}

interface StateMessageWire {
  schema: number;
  kind: string;
  hostId: string;
  requestId: string;
  sequence: number;
  sentAtMs: number;
  result?: ResultWire;
  snapshotData?: string;
  profilesData?: string;
  profilesIncluded: boolean;
  truncated: boolean;
}

interface AuthRequestWire {
  schema: number;
  kind: string;
  requestId: string;
  sentAtMs: number;
  url: string;
  allowDebugLocalHttp: boolean;
}

interface AuthResultWire {
  schema: number;
  kind: string;
  requestId: string;
  sentAtMs: number;
  accepted: boolean;
  detail: string;
}

class SnapshotEncodingLimits {
  readonly peerCount: number;
  readonly exitNodeCount: number;
  readonly addressCount: number;
  readonly warningCount: number;
  readonly operationCount: number;

  constructor(
    peerCount: number,
    exitNodeCount: number,
    addressCount: number,
    warningCount: number,
    operationCount: number
  ) {
    this.peerCount = peerCount;
    this.exitNodeCount = exitNodeCount;
    this.addressCount = addressCount;
    this.warningCount = warningCount;
    this.operationCount = operationCount;
  }
}

/**
 * Strict JSON codec for the cross-process bridge.
 *
 * File descriptors and detailed StructuredError diagnostics never cross the
 * process boundary. Peer/profile collections and strings are bounded before
 * encoding, and decoded values are rebuilt as concrete snapshot/model classes
 * rather than structural JSON objects.
 */
export class ProductionIpcCodec {
  static encodeSnapshot(snapshot: ProductionApplicationSnapshot): string {
    const full: SnapshotEncodingLimits = new SnapshotEncodingLimits(
      MAX_PEER_COUNT,
      MAX_EXIT_NODE_COUNT,
      MAX_ADDRESS_COUNT,
      MAX_WARNING_COUNT,
      MAX_OPERATION_COUNT);
    let encoded: string =
      ProductionIpcCodec.encodeSnapshotWithLimits(snapshot, full, false);
    if (ProductionIpcCodec.byteLength(encoded) <= MAX_SNAPSHOT_BYTES) {
      return encoded;
    }

    const reduced: SnapshotEncodingLimits = new SnapshotEncodingLimits(
      8,
      8,
      4,
      12,
      4);
    encoded =
      ProductionIpcCodec.encodeSnapshotWithLimits(snapshot, reduced, true);
    if (ProductionIpcCodec.byteLength(encoded) <= MAX_SNAPSHOT_BYTES) {
      return encoded;
    }

    const minimal: SnapshotEncodingLimits = new SnapshotEncodingLimits(
      0,
      0,
      2,
      4,
      0);
    encoded =
      ProductionIpcCodec.encodeSnapshotWithLimits(snapshot, minimal, true);
    ProductionIpcCodec.requireBounded(
      encoded,
      MAX_SNAPSHOT_BYTES,
      'Snapshot exceeds the cross-process payload limit');
    return encoded;
  }

  static decodeSnapshot(encoded: string): ProductionApplicationSnapshot {
    ProductionIpcCodec.requireBounded(
      encoded,
      MAX_SNAPSHOT_BYTES,
      'Snapshot payload is oversized');
    const envelope: SnapshotEnvelopeWire =
      JSON.parse(encoded) as SnapshotEnvelopeWire;
    if (envelope === null ||
      envelope.schema !== PRODUCTION_IPC_SCHEMA_VERSION ||
      envelope.kind !== 'ProductionSnapshot' ||
      envelope.snapshot === undefined ||
      envelope.snapshot === null) {
      throw new Error('Snapshot payload schema is invalid');
    }
    return ProductionIpcCodec.snapshotFromWire(envelope.snapshot);
  }

  static encodeProfiles(profiles: TailscaleLoginProfileView[]): string {
    let limit: number = Math.min(profiles.length, MAX_PROFILE_COUNT);
    let truncated: boolean = profiles.length > limit;
    let encoded: string =
      ProductionIpcCodec.encodeProfilesWithLimit(
        profiles,
        limit,
        truncated);
    if (ProductionIpcCodec.byteLength(encoded) <= MAX_PROFILES_BYTES) {
      return encoded;
    }
    limit = Math.min(profiles.length, 12);
    truncated = profiles.length > limit;
    encoded = ProductionIpcCodec.encodeProfilesWithLimit(
      profiles,
      limit,
      truncated);
    if (ProductionIpcCodec.byteLength(encoded) <= MAX_PROFILES_BYTES) {
      return encoded;
    }
    encoded = ProductionIpcCodec.encodeProfilesWithLimit(
      profiles,
      Math.min(profiles.length, 4),
      profiles.length > 4);
    ProductionIpcCodec.requireBounded(
      encoded,
      MAX_PROFILES_BYTES,
      'Profile payload exceeds the cross-process limit');
    return encoded;
  }

  static decodeProfiles(encoded: string): TailscaleLoginProfileView[] {
    ProductionIpcCodec.requireBounded(
      encoded,
      MAX_PROFILES_BYTES,
      'Profile payload is oversized');
    const envelope: ProfilesEnvelopeWire =
      JSON.parse(encoded) as ProfilesEnvelopeWire;
    if (envelope === null ||
      envelope.schema !== PRODUCTION_IPC_SCHEMA_VERSION ||
      envelope.kind !== 'LoginProfiles' ||
      !Array.isArray(envelope.profiles) ||
      envelope.profiles.length > MAX_PROFILE_COUNT) {
      throw new Error('Profile payload schema is invalid');
    }
    const profiles: TailscaleLoginProfileView[] = [];
    for (let index: number = 0;
      index < envelope.profiles.length;
      index += 1) {
      const wire: LoginProfileWire = envelope.profiles[index];
      profiles.push(new TailscaleLoginProfileView(
        ProductionIpcCodec.text(wire.id, MAX_SHORT_TEXT_LENGTH),
        ProductionIpcCodec.text(wire.name, MAX_SHORT_TEXT_LENGTH),
        new TailscaleNetworkProfileView(
          ProductionIpcCodec.text(
            wire.networkProfile.magicDnsName,
            MAX_SHORT_TEXT_LENGTH),
          ProductionIpcCodec.text(
            wire.networkProfile.domainName,
            MAX_SHORT_TEXT_LENGTH),
          ProductionIpcCodec.text(
            wire.networkProfile.displayName,
            MAX_SHORT_TEXT_LENGTH)),
        new TailscaleUserProfileView(
          ProductionIpcCodec.text(
            wire.userProfile.userId,
            MAX_SHORT_TEXT_LENGTH),
          ProductionIpcCodec.text(
            wire.userProfile.loginName,
            MAX_SHORT_TEXT_LENGTH),
          ProductionIpcCodec.text(
            wire.userProfile.displayName,
            MAX_SHORT_TEXT_LENGTH)),
        ProductionIpcCodec.text(wire.nodeId, MAX_SHORT_TEXT_LENGTH),
        ProductionIpcCodec.text(wire.controlUrl, MAX_URL_LENGTH)));
    }
    return profiles;
  }

  static encodeCommand(command: ProductionIpcCommand): string {
    ProductionIpcCodec.requireRequestId(command.requestId);
    const wire: CommandWire = {
      schema: PRODUCTION_IPC_SCHEMA_VERSION,
      kind: 'Command',
      requestId: command.requestId,
      action: command.action,
      sentAtMs: ProductionIpcCodec.safeInteger(command.sentAtMs, 0),
      controlUrl:
        ProductionIpcCodec.text(command.controlUrl, MAX_URL_LENGTH),
      profileId:
        ProductionIpcCodec.text(command.profileId, MAX_SHORT_TEXT_LENGTH),
      stableNodeId:
        ProductionIpcCodec.text(
          command.stableNodeId,
          MAX_SHORT_TEXT_LENGTH),
      allowLanAccess: command.allowLanAccess,
      foreground: command.foreground
    };
    const encoded: string = JSON.stringify(wire);
    ProductionIpcCodec.requireEventBound(encoded);
    return encoded;
  }

  static decodeCommand(encoded: string): ProductionIpcCommand {
    ProductionIpcCodec.requireEventBound(encoded);
    const wire: CommandWire = JSON.parse(encoded) as CommandWire;
    if (wire === null ||
      wire.schema !== PRODUCTION_IPC_SCHEMA_VERSION ||
      wire.kind !== 'Command') {
      throw new Error('Command payload schema is invalid');
    }
    ProductionIpcCodec.requireRequestId(wire.requestId);
    return new ProductionIpcCommand(
      wire.requestId,
      ProductionIpcCodec.commandAction(wire.action),
      ProductionIpcCodec.safeInteger(wire.sentAtMs, 0),
      ProductionIpcCodec.text(wire.controlUrl, MAX_URL_LENGTH),
      ProductionIpcCodec.text(wire.profileId, MAX_SHORT_TEXT_LENGTH),
      ProductionIpcCodec.text(wire.stableNodeId, MAX_SHORT_TEXT_LENGTH),
      wire.allowLanAccess === true,
      wire.foreground === true);
  }

  static encodeStateMessage(message: ProductionIpcStateMessage): string {
    ProductionIpcCodec.requireRequestId(message.hostId);
    if (message.requestId.length > 0) {
      ProductionIpcCodec.requireRequestId(message.requestId);
    }
    let resultWire: ResultWire | undefined = undefined;
    if (message.result !== undefined) {
      resultWire = {
        accepted: message.result.accepted,
        code: message.result.code,
        detail:
          ProductionIpcCodec.safeDetail(message.result.detail)
      };
    }
    let snapshotData: string | undefined = undefined;
    let snapshotTruncated: boolean = false;
    if (message.snapshot !== undefined) {
      snapshotData = ProductionIpcCodec.encodeSnapshot(message.snapshot);
      snapshotTruncated =
        ProductionIpcCodec.snapshotEnvelopeTruncated(snapshotData);
    }
    let profilesData: string | undefined = undefined;
    let profilesTruncated: boolean = false;
    if (message.profilesIncluded) {
      profilesData = ProductionIpcCodec.encodeProfiles(message.profiles);
      profilesTruncated =
        ProductionIpcCodec.profilesEnvelopeTruncated(profilesData);
    }
    const wire: StateMessageWire = {
      schema: PRODUCTION_IPC_SCHEMA_VERSION,
      kind: message.kind,
      hostId: message.hostId,
      requestId: message.requestId,
      sequence: ProductionIpcCodec.safeInteger(message.sequence, 0),
      sentAtMs: ProductionIpcCodec.safeInteger(message.sentAtMs, 0),
      result: resultWire,
      snapshotData: snapshotData,
      profilesData: profilesData,
      profilesIncluded: message.profilesIncluded,
      truncated:
        message.truncated ||
        snapshotTruncated ||
        profilesTruncated
    };
    let encoded: string = JSON.stringify(wire);
    if (ProductionIpcCodec.byteLength(encoded) >
      PRODUCTION_IPC_MAX_EVENT_BYTES &&
      wire.snapshotData !== undefined &&
      wire.profilesData !== undefined) {
      // Profile results can legitimately include both a 32 KiB snapshot and
      // a 24 KiB profile list. Preserve the command-specific profile payload
      // and explicitly report that the incidental snapshot was omitted.
      wire.snapshotData = undefined;
      wire.truncated = true;
      encoded = JSON.stringify(wire);
    }
    ProductionIpcCodec.requireEventBound(encoded);
    return encoded;
  }

  static decodeStateMessage(encoded: string): ProductionIpcStateMessage {
    ProductionIpcCodec.requireEventBound(encoded);
    const wire: StateMessageWire =
      JSON.parse(encoded) as StateMessageWire;
    if (wire === null ||
      wire.schema !== PRODUCTION_IPC_SCHEMA_VERSION) {
      throw new Error('State payload schema is invalid');
    }
    const kind: ProductionIpcStateKind =
      ProductionIpcCodec.stateKind(wire.kind);
    ProductionIpcCodec.requireRequestId(wire.hostId);
    if (wire.requestId.length > 0) {
      ProductionIpcCodec.requireRequestId(wire.requestId);
    }
    let result: ProductionCoordinatorResult | undefined = undefined;
    if (wire.result !== undefined) {
      result = new ProductionCoordinatorResult(
        wire.result.accepted === true,
        ProductionIpcCodec.resultCode(wire.result.code),
        ProductionIpcCodec.safeDetail(wire.result.detail));
    }
    let snapshot: ProductionApplicationSnapshot | undefined = undefined;
    if (wire.snapshotData !== undefined) {
      snapshot = ProductionIpcCodec.decodeSnapshot(wire.snapshotData);
    }
    let profiles: TailscaleLoginProfileView[] = [];
    if (wire.profilesIncluded) {
      if (wire.profilesData === undefined) {
        throw new Error('Profile result omitted its payload');
      }
      profiles = ProductionIpcCodec.decodeProfiles(wire.profilesData);
    }
    return new ProductionIpcStateMessage(
      kind,
      wire.hostId,
      wire.requestId,
      ProductionIpcCodec.safeInteger(wire.sequence, 0),
      ProductionIpcCodec.safeInteger(wire.sentAtMs, 0),
      result,
      snapshot,
      profiles,
      wire.profilesIncluded === true,
      wire.truncated === true);
  }

  static encodeAuthRequest(request: ProductionIpcAuthRequest): string {
    ProductionIpcCodec.requireRequestId(request.requestId);
    ProductionIpcCodec.requireAuthUrl(
      request.url,
      request.allowDebugLocalHttp);
    const wire: AuthRequestWire = {
      schema: PRODUCTION_IPC_SCHEMA_VERSION,
      kind: 'AuthRequest',
      requestId: request.requestId,
      sentAtMs: ProductionIpcCodec.safeInteger(request.sentAtMs, 0),
      url: request.url,
      allowDebugLocalHttp: request.allowDebugLocalHttp
    };
    const encoded: string = JSON.stringify(wire);
    ProductionIpcCodec.requireEventBound(encoded);
    return encoded;
  }

  static decodeAuthRequest(encoded: string): ProductionIpcAuthRequest {
    ProductionIpcCodec.requireEventBound(encoded);
    const wire: AuthRequestWire =
      JSON.parse(encoded) as AuthRequestWire;
    if (wire === null ||
      wire.schema !== PRODUCTION_IPC_SCHEMA_VERSION ||
      wire.kind !== 'AuthRequest') {
      throw new Error('Authentication request schema is invalid');
    }
    ProductionIpcCodec.requireRequestId(wire.requestId);
    ProductionIpcCodec.requireAuthUrl(
      wire.url,
      wire.allowDebugLocalHttp === true);
    return new ProductionIpcAuthRequest(
      wire.requestId,
      ProductionIpcCodec.safeInteger(wire.sentAtMs, 0),
      wire.url,
      wire.allowDebugLocalHttp === true);
  }

  static encodeAuthResult(result: ProductionIpcAuthResult): string {
    ProductionIpcCodec.requireRequestId(result.requestId);
    const wire: AuthResultWire = {
      schema: PRODUCTION_IPC_SCHEMA_VERSION,
      kind: 'AuthResult',
      requestId: result.requestId,
      sentAtMs: ProductionIpcCodec.safeInteger(result.sentAtMs, 0),
      accepted: result.accepted,
      detail: ProductionIpcCodec.safeDetail(result.detail)
    };
    const encoded: string = JSON.stringify(wire);
    ProductionIpcCodec.requireEventBound(encoded);
    return encoded;
  }

  static decodeAuthResult(encoded: string): ProductionIpcAuthResult {
    ProductionIpcCodec.requireEventBound(encoded);
    const wire: AuthResultWire =
      JSON.parse(encoded) as AuthResultWire;
    if (wire === null ||
      wire.schema !== PRODUCTION_IPC_SCHEMA_VERSION ||
      wire.kind !== 'AuthResult') {
      throw new Error('Authentication result schema is invalid');
    }
    ProductionIpcCodec.requireRequestId(wire.requestId);
    return new ProductionIpcAuthResult(
      wire.requestId,
      ProductionIpcCodec.safeInteger(wire.sentAtMs, 0),
      wire.accepted === true,
      ProductionIpcCodec.safeDetail(wire.detail));
  }

  static requireRequestId(value: string): void {
    if (typeof value !== 'string' ||
      value.length < 16 ||
      value.length > MAX_REQUEST_ID_LENGTH ||
      !/^[A-Za-z0-9._:-]+$/.test(value)) {
      throw new Error('Cross-process request ID is invalid');
    }
  }

  static byteLength(value: string): number {
    return new util.TextEncoder().encodeInto(value).length;
  }

  private static encodeSnapshotWithLimits(
    snapshot: ProductionApplicationSnapshot,
    limits: SnapshotEncodingLimits,
    forceTruncated: boolean
  ): string {
    const peersTruncated: boolean =
      snapshot.application.tailnet.peers.length > limits.peerCount;
    const exitsTruncated: boolean =
      snapshot.application.exitNode.candidates.length >
        limits.exitNodeCount;
    const warningsTruncated: boolean =
      snapshot.application.health.warnings.length > limits.warningCount;
    const operationsTruncated: boolean =
      snapshot.application.operations.length > limits.operationCount;
    const envelope: SnapshotEnvelopeWire = {
      schema: PRODUCTION_IPC_SCHEMA_VERSION,
      kind: 'ProductionSnapshot',
      truncated: forceTruncated ||
        peersTruncated ||
        exitsTruncated ||
        warningsTruncated ||
        operationsTruncated,
      snapshot:
        ProductionIpcCodec.snapshotToWire(snapshot, limits)
    };
    return JSON.stringify(envelope);
  }

  private static snapshotEnvelopeTruncated(encoded: string): boolean {
    const envelope: SnapshotEnvelopeWire =
      JSON.parse(encoded) as SnapshotEnvelopeWire;
    return envelope.truncated === true;
  }

  private static profilesEnvelopeTruncated(encoded: string): boolean {
    const envelope: ProfilesEnvelopeWire =
      JSON.parse(encoded) as ProfilesEnvelopeWire;
    return envelope.truncated === true;
  }

  private static snapshotToWire(
    snapshot: ProductionApplicationSnapshot,
    limits: SnapshotEncodingLimits
  ): ProductionSnapshotWire {
    return {
      revision: ProductionIpcCodec.safeInteger(snapshot.revision, 0),
      lifecycle: snapshot.lifecycle,
      engineGeneration:
        ProductionIpcCodec.safeInteger(snapshot.engineGeneration, 0),
      foreground: snapshot.foreground,
      platformReady: snapshot.platformReady,
      notificationWatchActive: snapshot.notificationWatchActive,
      loginGenerationBound: snapshot.loginGenerationBound,
      platformRequestsInFlight:
        ProductionIpcCodec.safeInteger(
          snapshot.platformRequestsInFlight,
          0),
      nativeEventCount:
        ProductionIpcCodec.safeInteger(snapshot.nativeEventCount, 0),
      staleEventCount:
        ProductionIpcCodec.safeInteger(snapshot.staleEventCount, 0),
      networkPropagationMode: snapshot.networkPropagationMode,
      latestPhysicalNetwork:
        ProductionIpcCodec.physicalNetworkToWire(
          snapshot.latestPhysicalNetwork,
          limits.addressCount),
      vpn: ProductionIpcCodec.platformVpnToWire(snapshot.vpn),
      application:
        ProductionIpcCodec.applicationToWire(
          snapshot.application,
          limits),
      lastResultCode: snapshot.lastResultCode,
      detail: ProductionIpcCodec.safeDetail(snapshot.detail)
    };
  }

  private static physicalNetworkToWire(
    snapshot: NetworkSnapshot,
    addressLimit: number
  ): PhysicalNetworkWire {
    return {
      revision: ProductionIpcCodec.safeInteger(snapshot.revision, 0),
      available: snapshot.available,
      netId: ProductionIpcCodec.safeInteger(snapshot.netId, 0),
      bearer: snapshot.bearer,
      interfaceName:
        ProductionIpcCodec.text(
          snapshot.interfaceName,
          MAX_SHORT_TEXT_LENGTH),
      addresses:
        ProductionIpcCodec.stringArray(
          snapshot.addresses,
          Math.min(MAX_NETWORK_ADDRESS_COUNT, addressLimit * 4),
          MAX_SHORT_TEXT_LENGTH),
      directlyConnectedRoutes:
        ProductionIpcCodec.stringArray(
          snapshot.directlyConnectedRoutes,
          Math.min(MAX_NETWORK_ADDRESS_COUNT, addressLimit * 4),
          MAX_SHORT_TEXT_LENGTH),
      dnsServers:
        ProductionIpcCodec.stringArray(
          snapshot.dnsServers,
          Math.min(MAX_NETWORK_ADDRESS_COUNT, addressLimit * 4),
          MAX_SHORT_TEXT_LENGTH),
      metered: snapshot.metered,
      captivePortal: snapshot.captivePortal,
      validated: snapshot.validated,
      ipv4Available: snapshot.ipv4Available,
      ipv6Available: snapshot.ipv6Available
    };
  }

  private static platformVpnToWire(
    snapshot: PlatformVpnSnapshot
  ): PlatformVpnWire {
    return {
      phase: snapshot.phase,
      generation:
        ProductionIpcCodec.safeInteger(snapshot.generation, 0),
      engineTunAttached: snapshot.engineTunAttached,
      defaultRouteActive: snapshot.defaultRouteActive,
      socketProtectionReady: snapshot.socketProtectionReady,
      liveReplacementSupported: snapshot.liveReplacementSupported,
      physicalIpv6Available: snapshot.physicalIpv6Available,
      failureCode: snapshot.failureCode,
      detail: ProductionIpcCodec.safeDetail(snapshot.detail)
    };
  }

  private static applicationToWire(
    snapshot: ApplicationStateSnapshot,
    limits: SnapshotEncodingLimits
  ): ApplicationWire {
    const peers: PeerWire[] = [];
    const peerValues: PeerStateSnapshot[] = snapshot.tailnet.peers;
    const peerCount: number =
      Math.min(peerValues.length, limits.peerCount);
    for (let index: number = 0; index < peerCount; index += 1) {
      const peer: PeerStateSnapshot = peerValues[index];
      peers.push({
        stableNodeId:
          ProductionIpcCodec.text(
            peer.stableNodeId,
            MAX_SHORT_TEXT_LENGTH),
        displayName:
          ProductionIpcCodec.text(
            peer.displayName,
            MAX_SHORT_TEXT_LENGTH),
        dnsName:
          ProductionIpcCodec.text(peer.dnsName, MAX_SHORT_TEXT_LENGTH),
        online: peer.online,
        active: peer.active,
        currentEndpoint:
          ProductionIpcCodec.text(
            peer.currentEndpoint,
            MAX_SHORT_TEXT_LENGTH),
        relayRegion:
          ProductionIpcCodec.text(
            peer.relayRegion,
            MAX_SHORT_TEXT_LENGTH),
        lastSeen:
          ProductionIpcCodec.text(peer.lastSeen, MAX_SHORT_TEXT_LENGTH),
        keyExpiry:
          ProductionIpcCodec.text(peer.keyExpiry, MAX_SHORT_TEXT_LENGTH),
        exitNodeCapable: peer.exitNodeCapable,
        addresses:
          ProductionIpcCodec.stringArray(
            peer.addresses,
            limits.addressCount,
            MAX_SHORT_TEXT_LENGTH)
      });
    }

    const candidates: ExitNodeCandidateWire[] = [];
    const candidateValues: ExitNodeCandidateSnapshot[] =
      snapshot.exitNode.candidates;
    const candidateCount: number =
      Math.min(candidateValues.length, limits.exitNodeCount);
    for (let index: number = 0; index < candidateCount; index += 1) {
      const candidate: ExitNodeCandidateSnapshot =
        candidateValues[index];
      candidates.push({
        stableNodeId:
          ProductionIpcCodec.text(
            candidate.stableNodeId,
            MAX_SHORT_TEXT_LENGTH),
        displayName:
          ProductionIpcCodec.text(
            candidate.displayName,
            MAX_SHORT_TEXT_LENGTH),
        dnsName:
          ProductionIpcCodec.text(
            candidate.dnsName,
            MAX_SHORT_TEXT_LENGTH),
        online: candidate.online,
        keyValid: candidate.keyValid,
        suggested: candidate.suggested,
        addresses:
          ProductionIpcCodec.stringArray(
            candidate.addresses,
            limits.addressCount,
            MAX_SHORT_TEXT_LENGTH)
      });
    }

    const operations: OperationWire[] = [];
    const operationValues: AsyncOperationContext[] = snapshot.operations;
    const operationCount: number =
      Math.min(operationValues.length, limits.operationCount);
    for (let index: number = 0; index < operationCount; index += 1) {
      const operation: AsyncOperationContext = operationValues[index];
      operations.push({
        engineGeneration:
          ProductionIpcCodec.safeInteger(
            operation.engineGeneration,
            0),
        vpnGeneration:
          ProductionIpcCodec.safeInteger(operation.vpnGeneration, 0),
        requestId:
          ProductionIpcCodec.text(
            operation.requestId,
            MAX_REQUEST_ID_LENGTH),
        cancelled: operation.cancelled,
        timestampMs:
          ProductionIpcCodec.safeInteger(operation.timestampMs, 0),
        errorOrigin: operation.errorOrigin
      });
    }

    return {
      revision: ProductionIpcCodec.safeInteger(snapshot.revision, 0),
      updatedAtMs:
        ProductionIpcCodec.safeInteger(snapshot.updatedAtMs, 0),
      engineGeneration:
        ProductionIpcCodec.safeInteger(snapshot.engineGeneration, 0),
      vpnGeneration:
        ProductionIpcCodec.safeInteger(snapshot.vpnGeneration, 0),
      engine: {
        state: snapshot.engine.state,
        generation:
          ProductionIpcCodec.safeInteger(snapshot.engine.generation, 0),
        platformReady: snapshot.engine.platformReady,
        detail: ProductionIpcCodec.safeDetail(snapshot.engine.detail),
        error: ProductionIpcCodec.errorToWire(snapshot.engine.error)
      },
      authentication: {
        state: snapshot.authentication.state,
        selectedProfileId:
          ProductionIpcCodec.text(
            snapshot.authentication.selectedProfileId,
            MAX_SHORT_TEXT_LENGTH),
        accountDisplayName:
          ProductionIpcCodec.text(
            snapshot.authentication.accountDisplayName,
            MAX_SHORT_TEXT_LENGTH),
        tailnetName:
          ProductionIpcCodec.text(
            snapshot.authentication.tailnetName,
            MAX_SHORT_TEXT_LENGTH),
        authUrlAvailable: snapshot.authentication.authUrlAvailable,
        detail:
          ProductionIpcCodec.safeDetail(
            snapshot.authentication.detail),
        error:
          ProductionIpcCodec.errorToWire(
            snapshot.authentication.error)
      },
      vpn: {
        state: snapshot.vpn.state,
        generation:
          ProductionIpcCodec.safeInteger(snapshot.vpn.generation, 0),
        authorizationGranted: snapshot.vpn.authorizationGranted,
        tunAttached: snapshot.vpn.tunAttached,
        socketProtectionReady: snapshot.vpn.socketProtectionReady,
        failClosed: snapshot.vpn.failClosed,
        detail: ProductionIpcCodec.safeDetail(snapshot.vpn.detail),
        error: ProductionIpcCodec.errorToWire(snapshot.vpn.error)
      },
      tailnet: {
        state: snapshot.tailnet.state,
        tailnetName:
          ProductionIpcCodec.text(
            snapshot.tailnet.tailnetName,
            MAX_SHORT_TEXT_LENGTH),
        localDeviceName:
          ProductionIpcCodec.text(
            snapshot.tailnet.localDeviceName,
            MAX_SHORT_TEXT_LENGTH),
        localAddresses:
          ProductionIpcCodec.stringArray(
            snapshot.tailnet.localAddresses,
            MAX_NETWORK_ADDRESS_COUNT,
            MAX_SHORT_TEXT_LENGTH),
        magicDnsEnabled: snapshot.tailnet.magicDnsEnabled,
        peers: peers,
        detail:
          ProductionIpcCodec.safeDetail(snapshot.tailnet.detail),
        error: ProductionIpcCodec.errorToWire(snapshot.tailnet.error)
      },
      network: {
        state: snapshot.network.state,
        defaultNetworkType:
          ProductionIpcCodec.text(
            snapshot.network.defaultNetworkType,
            MAX_SHORT_TEXT_LENGTH),
        ipv4Available: snapshot.network.ipv4Available,
        ipv6Available: snapshot.network.ipv6Available,
        metered: snapshot.network.metered,
        captivePortal: snapshot.network.captivePortal,
        detail:
          ProductionIpcCodec.safeDetail(snapshot.network.detail),
        error: ProductionIpcCodec.errorToWire(snapshot.network.error)
      },
      exitNode: {
        state: snapshot.exitNode.state,
        selectedNodeId:
          ProductionIpcCodec.text(
            snapshot.exitNode.selectedNodeId,
            MAX_SHORT_TEXT_LENGTH),
        allowLanAccess: snapshot.exitNode.allowLanAccess,
        defaultRouteApplied: snapshot.exitNode.defaultRouteApplied,
        dataPlaneHealthy: snapshot.exitNode.dataPlaneHealthy,
        candidates: candidates,
        detail:
          ProductionIpcCodec.safeDetail(snapshot.exitNode.detail),
        error:
          ProductionIpcCodec.errorToWire(snapshot.exitNode.error)
      },
      health: {
        state: snapshot.health.state,
        warnings:
          ProductionIpcCodec.safeDetailArray(
            snapshot.health.warnings,
            limits.warningCount),
        detail: ProductionIpcCodec.safeDetail(snapshot.health.detail),
        error: ProductionIpcCodec.errorToWire(snapshot.health.error)
      },
      diagnostics: {
        state: snapshot.diagnostics.state,
        buildMode:
          ProductionIpcCodec.text(
            snapshot.diagnostics.buildMode,
            MAX_SHORT_TEXT_LENGTH),
        sourceHash:
          ProductionIpcCodec.text(
            snapshot.diagnostics.sourceHash,
            MAX_SHORT_TEXT_LENGTH),
        patchHash:
          ProductionIpcCodec.text(
            snapshot.diagnostics.patchHash,
            MAX_SHORT_TEXT_LENGTH),
        eventQueueDepth:
          ProductionIpcCodec.safeInteger(
            snapshot.diagnostics.eventQueueDepth,
            0),
        droppedEventCount:
          ProductionIpcCodec.safeInteger(
            snapshot.diagnostics.droppedEventCount,
            0),
        lastEventId:
          ProductionIpcCodec.text(
            snapshot.diagnostics.lastEventId,
            MAX_REQUEST_ID_LENGTH),
        detail:
          ProductionIpcCodec.safeDetail(snapshot.diagnostics.detail),
        error:
          ProductionIpcCodec.errorToWire(snapshot.diagnostics.error)
      },
      operations: operations
    };
  }

  private static snapshotFromWire(
    wire: ProductionSnapshotWire
  ): ProductionApplicationSnapshot {
    return new ProductionApplicationSnapshot(
      ProductionIpcCodec.safeInteger(wire.revision, 0),
      ProductionIpcCodec.lifecycle(wire.lifecycle),
      ProductionIpcCodec.safeInteger(wire.engineGeneration, 0),
      wire.foreground === true,
      wire.platformReady === true,
      wire.notificationWatchActive === true,
      wire.loginGenerationBound === true,
      ProductionIpcCodec.safeInteger(
        wire.platformRequestsInFlight,
        0),
      ProductionIpcCodec.safeInteger(wire.nativeEventCount, 0),
      ProductionIpcCodec.safeInteger(wire.staleEventCount, 0),
      ProductionIpcCodec.physicalNetworkFromWire(
        wire.latestPhysicalNetwork),
      ProductionIpcCodec.platformVpnFromWire(wire.vpn),
      ProductionIpcCodec.applicationFromWire(wire.application),
      ProductionIpcCodec.resultCode(wire.lastResultCode),
      ProductionIpcCodec.safeDetail(wire.detail));
  }

  private static physicalNetworkFromWire(
    wire: PhysicalNetworkWire
  ): NetworkSnapshot {
    return new NetworkSnapshot(
      ProductionIpcCodec.safeInteger(wire.revision, 0),
      wire.available === true,
      ProductionIpcCodec.safeInteger(wire.netId, 0),
      ProductionIpcCodec.bearer(wire.bearer),
      ProductionIpcCodec.text(
        wire.interfaceName,
        MAX_SHORT_TEXT_LENGTH),
      ProductionIpcCodec.decodeStringArray(
        wire.addresses,
        MAX_NETWORK_ADDRESS_COUNT,
        MAX_SHORT_TEXT_LENGTH),
      ProductionIpcCodec.decodeStringArray(
        wire.directlyConnectedRoutes,
        MAX_NETWORK_ADDRESS_COUNT,
        MAX_SHORT_TEXT_LENGTH),
      ProductionIpcCodec.decodeStringArray(
        wire.dnsServers,
        MAX_NETWORK_ADDRESS_COUNT,
        MAX_SHORT_TEXT_LENGTH),
      wire.metered === true,
      wire.captivePortal === true,
      wire.validated === true,
      wire.ipv4Available === true,
      wire.ipv6Available === true);
  }

  private static platformVpnFromWire(
    wire: PlatformVpnWire
  ): PlatformVpnSnapshot {
    return new PlatformVpnSnapshot(
      ProductionIpcCodec.platformPhase(wire.phase),
      ProductionIpcCodec.safeInteger(wire.generation, 0),
      -1,
      wire.engineTunAttached === true,
      wire.defaultRouteActive === true,
      wire.socketProtectionReady === true,
      wire.liveReplacementSupported === true,
      wire.physicalIpv6Available === true,
      ProductionIpcCodec.platformFailure(wire.failureCode),
      ProductionIpcCodec.safeDetail(wire.detail));
  }

  private static applicationFromWire(
    wire: ApplicationWire
  ): ApplicationStateSnapshot {
    const peers: PeerStateSnapshot[] = [];
    if (!Array.isArray(wire.tailnet.peers) ||
      wire.tailnet.peers.length > MAX_PEER_COUNT) {
      throw new Error('Peer snapshot collection is invalid');
    }
    for (let index: number = 0;
      index < wire.tailnet.peers.length;
      index += 1) {
      const peer: PeerWire = wire.tailnet.peers[index];
      peers.push(new PeerStateSnapshot(
        ProductionIpcCodec.text(
          peer.stableNodeId,
          MAX_SHORT_TEXT_LENGTH),
        ProductionIpcCodec.text(
          peer.displayName,
          MAX_SHORT_TEXT_LENGTH),
        ProductionIpcCodec.text(peer.dnsName, MAX_SHORT_TEXT_LENGTH),
        peer.online === true,
        peer.active === true,
        ProductionIpcCodec.text(
          peer.currentEndpoint,
          MAX_SHORT_TEXT_LENGTH),
        ProductionIpcCodec.text(
          peer.relayRegion,
          MAX_SHORT_TEXT_LENGTH),
        ProductionIpcCodec.text(peer.lastSeen, MAX_SHORT_TEXT_LENGTH),
        ProductionIpcCodec.text(peer.keyExpiry, MAX_SHORT_TEXT_LENGTH),
        peer.exitNodeCapable === true,
        ProductionIpcCodec.decodeStringArray(
          peer.addresses,
          MAX_ADDRESS_COUNT,
          MAX_SHORT_TEXT_LENGTH)));
    }

    const candidates: ExitNodeCandidateSnapshot[] = [];
    if (!Array.isArray(wire.exitNode.candidates) ||
      wire.exitNode.candidates.length > MAX_EXIT_NODE_COUNT) {
      throw new Error('Exit Node snapshot collection is invalid');
    }
    for (let index: number = 0;
      index < wire.exitNode.candidates.length;
      index += 1) {
      const candidate: ExitNodeCandidateWire =
        wire.exitNode.candidates[index];
      candidates.push(new ExitNodeCandidateSnapshot(
        ProductionIpcCodec.text(
          candidate.stableNodeId,
          MAX_SHORT_TEXT_LENGTH),
        ProductionIpcCodec.text(
          candidate.displayName,
          MAX_SHORT_TEXT_LENGTH),
        ProductionIpcCodec.text(
          candidate.dnsName,
          MAX_SHORT_TEXT_LENGTH),
        candidate.online === true,
        candidate.keyValid === true,
        candidate.suggested === true,
        ProductionIpcCodec.decodeStringArray(
          candidate.addresses,
          MAX_ADDRESS_COUNT,
          MAX_SHORT_TEXT_LENGTH)));
    }

    const operations: AsyncOperationContext[] = [];
    if (!Array.isArray(wire.operations) ||
      wire.operations.length > MAX_OPERATION_COUNT) {
      throw new Error('Operation snapshot collection is invalid');
    }
    for (let index: number = 0;
      index < wire.operations.length;
      index += 1) {
      const operation: OperationWire = wire.operations[index];
      operations.push(new AsyncOperationContext(
        ProductionIpcCodec.safeInteger(
          operation.engineGeneration,
          0),
        ProductionIpcCodec.safeInteger(
          operation.vpnGeneration,
          0),
        ProductionIpcCodec.text(
          operation.requestId,
          MAX_REQUEST_ID_LENGTH),
        operation.cancelled === true,
        ProductionIpcCodec.safeInteger(operation.timestampMs, 0),
        ProductionIpcCodec.errorOrigin(operation.errorOrigin)));
    }

    return new ApplicationStateSnapshot(
      ProductionIpcCodec.safeInteger(wire.revision, 0),
      ProductionIpcCodec.safeInteger(wire.updatedAtMs, 0),
      ProductionIpcCodec.safeInteger(wire.engineGeneration, 0),
      ProductionIpcCodec.safeInteger(wire.vpnGeneration, 0),
      new EngineStateSnapshot(
        ProductionIpcCodec.engineState(wire.engine.state),
        ProductionIpcCodec.safeInteger(wire.engine.generation, 0),
        wire.engine.platformReady === true,
        ProductionIpcCodec.safeDetail(wire.engine.detail),
        ProductionIpcCodec.errorFromWire(wire.engine.error)),
      new AuthenticationStateSnapshot(
        ProductionIpcCodec.authenticationState(
          wire.authentication.state),
        ProductionIpcCodec.text(
          wire.authentication.selectedProfileId,
          MAX_SHORT_TEXT_LENGTH),
        ProductionIpcCodec.text(
          wire.authentication.accountDisplayName,
          MAX_SHORT_TEXT_LENGTH),
        ProductionIpcCodec.text(
          wire.authentication.tailnetName,
          MAX_SHORT_TEXT_LENGTH),
        wire.authentication.authUrlAvailable === true,
        ProductionIpcCodec.safeDetail(wire.authentication.detail),
        ProductionIpcCodec.errorFromWire(
          wire.authentication.error)),
      new VpnStateSnapshot(
        ProductionIpcCodec.vpnState(wire.vpn.state),
        ProductionIpcCodec.safeInteger(wire.vpn.generation, 0),
        wire.vpn.authorizationGranted === true,
        wire.vpn.tunAttached === true,
        wire.vpn.socketProtectionReady === true,
        wire.vpn.failClosed === true,
        ProductionIpcCodec.safeDetail(wire.vpn.detail),
        ProductionIpcCodec.errorFromWire(wire.vpn.error)),
      new TailnetStateSnapshot(
        ProductionIpcCodec.tailnetState(wire.tailnet.state),
        ProductionIpcCodec.text(
          wire.tailnet.tailnetName,
          MAX_SHORT_TEXT_LENGTH),
        ProductionIpcCodec.text(
          wire.tailnet.localDeviceName,
          MAX_SHORT_TEXT_LENGTH),
        ProductionIpcCodec.decodeStringArray(
          wire.tailnet.localAddresses,
          MAX_NETWORK_ADDRESS_COUNT,
          MAX_SHORT_TEXT_LENGTH),
        wire.tailnet.magicDnsEnabled === true,
        peers,
        ProductionIpcCodec.safeDetail(wire.tailnet.detail),
        ProductionIpcCodec.errorFromWire(wire.tailnet.error)),
      new NetworkStateSnapshot(
        ProductionIpcCodec.networkState(wire.network.state),
        ProductionIpcCodec.text(
          wire.network.defaultNetworkType,
          MAX_SHORT_TEXT_LENGTH),
        wire.network.ipv4Available === true,
        wire.network.ipv6Available === true,
        wire.network.metered === true,
        wire.network.captivePortal === true,
        ProductionIpcCodec.safeDetail(wire.network.detail),
        ProductionIpcCodec.errorFromWire(wire.network.error)),
      new ExitNodeStateSnapshot(
        ProductionIpcCodec.exitNodeState(wire.exitNode.state),
        ProductionIpcCodec.text(
          wire.exitNode.selectedNodeId,
          MAX_SHORT_TEXT_LENGTH),
        wire.exitNode.allowLanAccess === true,
        wire.exitNode.defaultRouteApplied === true,
        wire.exitNode.dataPlaneHealthy === true,
        candidates,
        ProductionIpcCodec.safeDetail(wire.exitNode.detail),
        ProductionIpcCodec.errorFromWire(wire.exitNode.error)),
      new HealthStateSnapshot(
        ProductionIpcCodec.healthState(wire.health.state),
        ProductionIpcCodec.decodeStringArray(
          wire.health.warnings,
          MAX_WARNING_COUNT,
          MAX_DETAIL_LENGTH),
        ProductionIpcCodec.safeDetail(wire.health.detail),
        ProductionIpcCodec.errorFromWire(wire.health.error)),
      new DiagnosticsStateSnapshot(
        ProductionIpcCodec.diagnosticsState(
          wire.diagnostics.state),
        ProductionIpcCodec.text(
          wire.diagnostics.buildMode,
          MAX_SHORT_TEXT_LENGTH),
        ProductionIpcCodec.text(
          wire.diagnostics.sourceHash,
          MAX_SHORT_TEXT_LENGTH),
        ProductionIpcCodec.text(
          wire.diagnostics.patchHash,
          MAX_SHORT_TEXT_LENGTH),
        ProductionIpcCodec.safeInteger(
          wire.diagnostics.eventQueueDepth,
          0),
        ProductionIpcCodec.safeInteger(
          wire.diagnostics.droppedEventCount,
          0),
        ProductionIpcCodec.text(
          wire.diagnostics.lastEventId,
          MAX_REQUEST_ID_LENGTH),
        ProductionIpcCodec.safeDetail(wire.diagnostics.detail),
        ProductionIpcCodec.errorFromWire(wire.diagnostics.error)),
      operations);
  }

  private static encodeProfilesWithLimit(
    profiles: TailscaleLoginProfileView[],
    limit: number,
    truncated: boolean
  ): string {
    const values: LoginProfileWire[] = [];
    const count: number = Math.min(profiles.length, limit);
    for (let index: number = 0; index < count; index += 1) {
      const profile: TailscaleLoginProfileView = profiles[index];
      values.push({
        id: ProductionIpcCodec.text(
          profile.id,
          MAX_SHORT_TEXT_LENGTH),
        name: ProductionIpcCodec.text(
          profile.name,
          MAX_SHORT_TEXT_LENGTH),
        networkProfile: {
          magicDnsName:
            ProductionIpcCodec.text(
              profile.networkProfile.magicDnsName,
              MAX_SHORT_TEXT_LENGTH),
          domainName:
            ProductionIpcCodec.text(
              profile.networkProfile.domainName,
              MAX_SHORT_TEXT_LENGTH),
          displayName:
            ProductionIpcCodec.text(
              profile.networkProfile.displayName,
              MAX_SHORT_TEXT_LENGTH)
        },
        userProfile: {
          userId:
            ProductionIpcCodec.text(
              profile.userProfile.userId,
              MAX_SHORT_TEXT_LENGTH),
          loginName:
            ProductionIpcCodec.text(
              profile.userProfile.loginName,
              MAX_SHORT_TEXT_LENGTH),
          displayName:
            ProductionIpcCodec.text(
              profile.userProfile.displayName,
              MAX_SHORT_TEXT_LENGTH)
        },
        nodeId:
          ProductionIpcCodec.text(
            profile.nodeId,
            MAX_SHORT_TEXT_LENGTH),
        controlUrl:
          ProductionIpcCodec.text(profile.controlUrl, MAX_URL_LENGTH)
      });
    }
    const envelope: ProfilesEnvelopeWire = {
      schema: PRODUCTION_IPC_SCHEMA_VERSION,
      kind: 'LoginProfiles',
      truncated: truncated,
      profiles: values
    };
    return JSON.stringify(envelope);
  }

  private static errorToWire(
    error: StructuredError | undefined
  ): StructuredErrorWire | undefined {
    if (error === undefined) {
      return undefined;
    }
    return {
      category: error.category,
      origin: error.origin,
      occurredAtMs:
        ProductionIpcCodec.safeInteger(error.occurredAtMs, 0)
    };
  }

  private static errorFromWire(
    wire: StructuredErrorWire | undefined
  ): StructuredError | undefined {
    if (wire === undefined) {
      return undefined;
    }
    return StructuredErrorCatalogue.create(
      ProductionIpcCodec.errorCategory(wire.category),
      'Detailed diagnostic redacted at the process boundary',
      '',
      ProductionIpcCodec.errorOrigin(wire.origin),
      ProductionIpcCodec.safeInteger(wire.occurredAtMs, 0));
  }

  private static stringArray(
    values: string[],
    limit: number,
    maximumLength: number
  ): string[] {
    const result: string[] = [];
    const count: number = Math.min(values.length, Math.max(0, limit));
    for (let index: number = 0; index < count; index += 1) {
      result.push(
        ProductionIpcCodec.text(values[index], maximumLength));
    }
    return result;
  }

  private static decodeStringArray(
    values: string[],
    limit: number,
    maximumLength: number
  ): string[] {
    if (!Array.isArray(values) || values.length > limit) {
      throw new Error('Cross-process string collection is invalid');
    }
    return ProductionIpcCodec.stringArray(
      values,
      limit,
      maximumLength);
  }

  private static safeDetail(value: string): string {
    return ProductionIpcCodec.text(value, MAX_DETAIL_LENGTH)
      .replace(/https?:\/\/[^\s"'<>]+/gi, '[REDACTED_URL]')
      .replace(
        /\b(tskey|nodekey|machinekey|privkey)[-:=/][A-Za-z0-9+/_=-]+/gi,
        '[REDACTED_KEY]');
  }

  private static safeDetailArray(
    values: string[],
    limit: number
  ): string[] {
    const result: string[] = [];
    const count: number = Math.min(values.length, Math.max(0, limit));
    for (let index: number = 0; index < count; index += 1) {
      result.push(ProductionIpcCodec.safeDetail(values[index]));
    }
    return result;
  }

  private static text(value: string, maximumLength: number): string {
    if (typeof value !== 'string') {
      throw new Error('Cross-process text field is invalid');
    }
    let output: string = value.replace(/\u0000/g, '');
    if (output.length > maximumLength) {
      output = output.substring(0, maximumLength);
    }
    return output;
  }

  private static safeInteger(value: number, fallback: number): number {
    return Number.isSafeInteger(value) && value >= 0 ? value : fallback;
  }

  private static requireEventBound(encoded: string): void {
    ProductionIpcCodec.requireBounded(
      encoded,
      PRODUCTION_IPC_MAX_EVENT_BYTES,
      'Cross-process event payload is oversized');
  }

  private static requireBounded(
    encoded: string,
    maximumBytes: number,
    detail: string
  ): void {
    if (typeof encoded !== 'string' ||
      encoded.length === 0 ||
      ProductionIpcCodec.byteLength(encoded) > maximumBytes) {
      throw new Error(detail);
    }
  }

  private static requireAuthUrl(
    value: string,
    allowDebugLocalHttp: boolean
  ): void {
    if (typeof value !== 'string' ||
      value.length === 0 ||
      value.length > MAX_URL_LENGTH ||
      /[\u0000-\u0020\u007f]/.test(value)) {
      throw new Error('Authentication URL is invalid');
    }
    if (value.startsWith('https://')) {
      return;
    }
    if (allowDebugLocalHttp &&
      (value.startsWith('http://localhost/') ||
        value.startsWith('http://localhost:') ||
        value.startsWith('http://127.0.0.1/') ||
        value.startsWith('http://127.0.0.1:') ||
        value.startsWith('http://[::1]/') ||
        value.startsWith('http://[::1]:'))) {
      return;
    }
    throw new Error('Authentication URL scheme is not permitted');
  }

  private static commandAction(
    value: string
  ): ProductionIpcCommandAction {
    switch (value) {
      case ProductionIpcCommandAction.RequestSnapshot:
        return ProductionIpcCommandAction.RequestSnapshot;
      case ProductionIpcCommandAction.SignIn:
        return ProductionIpcCommandAction.SignIn;
      case ProductionIpcCommandAction.ReopenAuthenticationUrl:
        return ProductionIpcCommandAction.ReopenAuthenticationUrl;
      case ProductionIpcCommandAction.CancelInteractiveLogin:
        return ProductionIpcCommandAction.CancelInteractiveLogin;
      case ProductionIpcCommandAction.DisconnectTailnet:
        return ProductionIpcCommandAction.DisconnectTailnet;
      case ProductionIpcCommandAction.ConnectTailnet:
        return ProductionIpcCommandAction.ConnectTailnet;
      case ProductionIpcCommandAction.Logout:
        return ProductionIpcCommandAction.Logout;
      case ProductionIpcCommandAction.ListProfiles:
        return ProductionIpcCommandAction.ListProfiles;
      case ProductionIpcCommandAction.SwitchProfile:
        return ProductionIpcCommandAction.SwitchProfile;
      case ProductionIpcCommandAction.SelectExitNode:
        return ProductionIpcCommandAction.SelectExitNode;
      case ProductionIpcCommandAction.DisableExitNode:
        return ProductionIpcCommandAction.DisableExitNode;
      case ProductionIpcCommandAction.SetExitNodeLanAccess:
        return ProductionIpcCommandAction.SetExitNodeLanAccess;
      case ProductionIpcCommandAction.RefreshOperationalState:
        return ProductionIpcCommandAction.RefreshOperationalState;
      case ProductionIpcCommandAction.StopExtension:
        return ProductionIpcCommandAction.StopExtension;
      case ProductionIpcCommandAction.SetForeground:
        return ProductionIpcCommandAction.SetForeground;
      case ProductionIpcCommandAction.ResetSecureState:
        return ProductionIpcCommandAction.ResetSecureState;
      default:
        throw new Error('Cross-process command action is invalid');
    }
  }

  private static stateKind(value: string): ProductionIpcStateKind {
    switch (value) {
      case ProductionIpcStateKind.HostReady:
        return ProductionIpcStateKind.HostReady;
      case ProductionIpcStateKind.Snapshot:
        return ProductionIpcStateKind.Snapshot;
      case ProductionIpcStateKind.CommandResult:
        return ProductionIpcStateKind.CommandResult;
      case ProductionIpcStateKind.HostStopping:
        return ProductionIpcStateKind.HostStopping;
      default:
        throw new Error('Cross-process state kind is invalid');
    }
  }

  private static lifecycle(value: string): ProductionLifecyclePhase {
    switch (value) {
      case ProductionLifecyclePhase.New:
        return ProductionLifecyclePhase.New;
      case ProductionLifecyclePhase.PrimingPlatform:
        return ProductionLifecyclePhase.PrimingPlatform;
      case ProductionLifecyclePhase.CreatedPlatformNotReady:
        return ProductionLifecyclePhase.CreatedPlatformNotReady;
      case ProductionLifecyclePhase.StartingEngine:
        return ProductionLifecyclePhase.StartingEngine;
      case ProductionLifecyclePhase.Ready:
        return ProductionLifecyclePhase.Ready;
      case ProductionLifecyclePhase.Stopping:
        return ProductionLifecyclePhase.Stopping;
      case ProductionLifecyclePhase.Stopped:
        return ProductionLifecyclePhase.Stopped;
      case ProductionLifecyclePhase.FailedClosed:
        return ProductionLifecyclePhase.FailedClosed;
      default:
        return ProductionLifecyclePhase.FailedClosed;
    }
  }

  private static resultCode(
    value: string
  ): ProductionCoordinatorResultCode {
    switch (value) {
      case ProductionCoordinatorResultCode.Applied:
        return ProductionCoordinatorResultCode.Applied;
      case ProductionCoordinatorResultCode.NoChange:
        return ProductionCoordinatorResultCode.NoChange;
      case ProductionCoordinatorResultCode.InvalidState:
        return ProductionCoordinatorResultCode.InvalidState;
      case ProductionCoordinatorResultCode.InvalidStateDirectory:
        return ProductionCoordinatorResultCode.InvalidStateDirectory;
      case ProductionCoordinatorResultCode.HandlerRegistrationFailed:
        return ProductionCoordinatorResultCode.HandlerRegistrationFailed;
      case ProductionCoordinatorResultCode.SecureStoreUnavailable:
        return ProductionCoordinatorResultCode.SecureStoreUnavailable;
      case ProductionCoordinatorResultCode.ProtectionUnavailable:
        return ProductionCoordinatorResultCode.ProtectionUnavailable;
      case ProductionCoordinatorResultCode.EngineCreateFailed:
        return ProductionCoordinatorResultCode.EngineCreateFailed;
      case ProductionCoordinatorResultCode.PlatformReadinessFailed:
        return ProductionCoordinatorResultCode.PlatformReadinessFailed;
      case ProductionCoordinatorResultCode.EngineStartFailed:
        return ProductionCoordinatorResultCode.EngineStartFailed;
      case ProductionCoordinatorResultCode.NotificationWatchFailed:
        return ProductionCoordinatorResultCode.NotificationWatchFailed;
      case ProductionCoordinatorResultCode.NetworkMonitorFailed:
        return ProductionCoordinatorResultCode.NetworkMonitorFailed;
      case ProductionCoordinatorResultCode.GenerationMismatch:
        return ProductionCoordinatorResultCode.GenerationMismatch;
      case ProductionCoordinatorResultCode.LoginFailed:
        return ProductionCoordinatorResultCode.LoginFailed;
      case ProductionCoordinatorResultCode.ProfileFailed:
        return ProductionCoordinatorResultCode.ProfileFailed;
      case ProductionCoordinatorResultCode.ExitNodeFailed:
        return ProductionCoordinatorResultCode.ExitNodeFailed;
      case ProductionCoordinatorResultCode.StatusRefreshFailed:
        return ProductionCoordinatorResultCode.StatusRefreshFailed;
      case ProductionCoordinatorResultCode.DisconnectFailed:
        return ProductionCoordinatorResultCode.DisconnectFailed;
      case ProductionCoordinatorResultCode.ConnectFailed:
        return ProductionCoordinatorResultCode.ConnectFailed;
      case ProductionCoordinatorResultCode.CleanupFailed:
        return ProductionCoordinatorResultCode.CleanupFailed;
      default:
        return ProductionCoordinatorResultCode.InvalidState;
    }
  }

  private static platformPhase(value: string): PlatformVpnPhase {
    switch (value) {
      case PlatformVpnPhase.Unprepared:
        return PlatformVpnPhase.Unprepared;
      case PlatformVpnPhase.ProtectionReady:
        return PlatformVpnPhase.ProtectionReady;
      case PlatformVpnPhase.AwaitingTunAttach:
        return PlatformVpnPhase.AwaitingTunAttach;
      case PlatformVpnPhase.Running:
        return PlatformVpnPhase.Running;
      case PlatformVpnPhase.AwaitingAtomicReplacement:
        return PlatformVpnPhase.AwaitingAtomicReplacement;
      case PlatformVpnPhase.DisconnectPending:
        return PlatformVpnPhase.DisconnectPending;
      case PlatformVpnPhase.FailedClosed:
        return PlatformVpnPhase.FailedClosed;
      case PlatformVpnPhase.Released:
        return PlatformVpnPhase.Released;
      default:
        return PlatformVpnPhase.FailedClosed;
    }
  }

  private static platformFailure(
    value: string
  ): PlatformVpnFailureCode {
    switch (value) {
      case PlatformVpnFailureCode.None:
        return PlatformVpnFailureCode.None;
      case PlatformVpnFailureCode.InvalidGeneration:
        return PlatformVpnFailureCode.InvalidGeneration;
      case PlatformVpnFailureCode.InvalidConfiguration:
        return PlatformVpnFailureCode.InvalidConfiguration;
      case PlatformVpnFailureCode.ProtectionUnavailable:
        return PlatformVpnFailureCode.ProtectionUnavailable;
      case PlatformVpnFailureCode.ProtectionFailed:
        return PlatformVpnFailureCode.ProtectionFailed;
      case PlatformVpnFailureCode.ProviderFailure:
        return PlatformVpnFailureCode.ProviderFailure;
      case PlatformVpnFailureCode.EngineAttachFailed:
        return PlatformVpnFailureCode.EngineAttachFailed;
      case PlatformVpnFailureCode.EngineDetachFailed:
        return PlatformVpnFailureCode.EngineDetachFailed;
      case PlatformVpnFailureCode.AtomicReplacementRequired:
        return PlatformVpnFailureCode.AtomicReplacementRequired;
      case PlatformVpnFailureCode.AtomicReplacementFailed:
        return PlatformVpnFailureCode.AtomicReplacementFailed;
      case PlatformVpnFailureCode.Ipv6LeakRisk:
        return PlatformVpnFailureCode.Ipv6LeakRisk;
      case PlatformVpnFailureCode.PlatformRequestExpired:
        return PlatformVpnFailureCode.PlatformRequestExpired;
      case PlatformVpnFailureCode.CleanupFailed:
        return PlatformVpnFailureCode.CleanupFailed;
      default:
        return PlatformVpnFailureCode.CleanupFailed;
    }
  }

  private static bearer(value: string): PhysicalBearer {
    switch (value) {
      case PhysicalBearer.None:
        return PhysicalBearer.None;
      case PhysicalBearer.Cellular:
        return PhysicalBearer.Cellular;
      case PhysicalBearer.WiFi:
        return PhysicalBearer.WiFi;
      case PhysicalBearer.Ethernet:
        return PhysicalBearer.Ethernet;
      default:
        return PhysicalBearer.Other;
    }
  }

  private static engineState(value: string): EngineState {
    switch (value) {
      case EngineState.Stopped:
        return EngineState.Stopped;
      case EngineState.Starting:
        return EngineState.Starting;
      case EngineState.WaitingForPlatform:
        return EngineState.WaitingForPlatform;
      case EngineState.Idle:
        return EngineState.Idle;
      case EngineState.Running:
        return EngineState.Running;
      case EngineState.Stopping:
        return EngineState.Stopping;
      case EngineState.Degraded:
        return EngineState.Degraded;
      default:
        return EngineState.Error;
    }
  }

  private static authenticationState(
    value: string
  ): AuthenticationState {
    switch (value) {
      case AuthenticationState.SignedOut:
        return AuthenticationState.SignedOut;
      case AuthenticationState.SignedIn:
        return AuthenticationState.SignedIn;
      case AuthenticationState.PreparingBackend:
        return AuthenticationState.PreparingBackend;
      case AuthenticationState.WaitingForAuthURL:
        return AuthenticationState.WaitingForAuthURL;
      case AuthenticationState.OpeningBrowser:
        return AuthenticationState.OpeningBrowser;
      case AuthenticationState.WaitingForAuthorization:
        return AuthenticationState.WaitingForAuthorization;
      case AuthenticationState.WaitingForDeviceApproval:
        return AuthenticationState.WaitingForDeviceApproval;
      case AuthenticationState.Connecting:
        return AuthenticationState.Connecting;
      case AuthenticationState.Running:
        return AuthenticationState.Running;
      case AuthenticationState.ReauthenticationRequired:
        return AuthenticationState.ReauthenticationRequired;
      case AuthenticationState.LoggingOut:
        return AuthenticationState.LoggingOut;
      case AuthenticationState.Cancelled:
        return AuthenticationState.Cancelled;
      default:
        return AuthenticationState.Error;
    }
  }

  private static vpnState(value: string): VpnConnectionState {
    switch (value) {
      case VpnConnectionState.Stopped:
        return VpnConnectionState.Stopped;
      case VpnConnectionState.RequestingAuthorization:
        return VpnConnectionState.RequestingAuthorization;
      case VpnConnectionState.Starting:
        return VpnConnectionState.Starting;
      case VpnConnectionState.Reconfiguring:
        return VpnConnectionState.Reconfiguring;
      case VpnConnectionState.Running:
        return VpnConnectionState.Running;
      case VpnConnectionState.Stopping:
        return VpnConnectionState.Stopping;
      case VpnConnectionState.DegradedFailClosed:
        return VpnConnectionState.DegradedFailClosed;
      default:
        return VpnConnectionState.ErrorFailClosed;
    }
  }

  private static tailnetState(value: string): TailnetState {
    switch (value) {
      case TailnetState.Unavailable:
        return TailnetState.Unavailable;
      case TailnetState.Loading:
        return TailnetState.Loading;
      case TailnetState.Ready:
        return TailnetState.Ready;
      case TailnetState.Stale:
        return TailnetState.Stale;
      case TailnetState.Degraded:
        return TailnetState.Degraded;
      default:
        return TailnetState.Error;
    }
  }

  private static networkState(value: string): NetworkState {
    switch (value) {
      case NetworkState.Offline:
        return NetworkState.Offline;
      case NetworkState.Available:
        return NetworkState.Available;
      case NetworkState.Transitioning:
        return NetworkState.Transitioning;
      case NetworkState.Degraded:
        return NetworkState.Degraded;
      default:
        return NetworkState.Error;
    }
  }

  private static exitNodeState(value: string): ExitNodeState {
    switch (value) {
      case ExitNodeState.Disabled:
        return ExitNodeState.Disabled;
      case ExitNodeState.Selecting:
        return ExitNodeState.Selecting;
      case ExitNodeState.Active:
        return ExitNodeState.Active;
      case ExitNodeState.DegradedFailClosed:
        return ExitNodeState.DegradedFailClosed;
      default:
        return ExitNodeState.ErrorFailClosed;
    }
  }

  private static healthState(value: string): HealthState {
    switch (value) {
      case HealthState.Healthy:
        return HealthState.Healthy;
      case HealthState.Warning:
        return HealthState.Warning;
      case HealthState.Degraded:
        return HealthState.Degraded;
      default:
        return HealthState.Error;
    }
  }

  private static diagnosticsState(value: string): DiagnosticsState {
    switch (value) {
      case DiagnosticsState.Idle:
        return DiagnosticsState.Idle;
      case DiagnosticsState.Collecting:
        return DiagnosticsState.Collecting;
      case DiagnosticsState.Ready:
        return DiagnosticsState.Ready;
      case DiagnosticsState.Degraded:
        return DiagnosticsState.Degraded;
      default:
        return DiagnosticsState.Error;
    }
  }

  private static errorCategory(value: string): ErrorCategory {
    switch (value) {
      case ErrorCategory.Toolchain:
        return ErrorCategory.Toolchain;
      case ErrorCategory.LibraryLoad:
        return ErrorCategory.LibraryLoad;
      case ErrorCategory.Runtime:
        return ErrorCategory.Runtime;
      case ErrorCategory.EngineInitialization:
        return ErrorCategory.EngineInitialization;
      case ErrorCategory.StateStore:
        return ErrorCategory.StateStore;
      case ErrorCategory.HUKS:
        return ErrorCategory.HUKS;
      case ErrorCategory.Authentication:
        return ErrorCategory.Authentication;
      case ErrorCategory.Browser:
        return ErrorCategory.Browser;
      case ErrorCategory.ControlPlane:
        return ErrorCategory.ControlPlane;
      case ErrorCategory.VpnAuthorization:
        return ErrorCategory.VpnAuthorization;
      case ErrorCategory.VpnConfiguration:
        return ErrorCategory.VpnConfiguration;
      case ErrorCategory.Tun:
        return ErrorCategory.Tun;
      case ErrorCategory.SocketProtection:
        return ErrorCategory.SocketProtection;
      case ErrorCategory.NetworkMonitor:
        return ErrorCategory.NetworkMonitor;
      case ErrorCategory.DNS:
        return ErrorCategory.DNS;
      case ErrorCategory.PeerConnectivity:
        return ErrorCategory.PeerConnectivity;
      case ErrorCategory.ExitNode:
        return ErrorCategory.ExitNode;
      case ErrorCategory.Lifecycle:
        return ErrorCategory.Lifecycle;
      default:
        return ErrorCategory.UnsupportedPlatform;
    }
  }

  private static errorOrigin(value: string): ErrorOrigin {
    switch (value) {
      case ErrorOrigin.None:
        return ErrorOrigin.None;
      case ErrorOrigin.ArkTS:
        return ErrorOrigin.ArkTS;
      case ErrorOrigin.Native:
        return ErrorOrigin.Native;
      case ErrorOrigin.GoRuntime:
        return ErrorOrigin.GoRuntime;
      case ErrorOrigin.Platform:
        return ErrorOrigin.Platform;
      case ErrorOrigin.ControlPlane:
        return ErrorOrigin.ControlPlane;
      case ErrorOrigin.StateStore:
        return ErrorOrigin.StateStore;
      case ErrorOrigin.User:
        return ErrorOrigin.User;
      default:
        return ErrorOrigin.Unknown;
    }
  }
}

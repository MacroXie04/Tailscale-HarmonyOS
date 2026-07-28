import {
  LocalApiCodec,
  LocalApiError
} from './LocalApiTransport';

const DEFAULT_CONTROL_URL: string = 'https://controlplane.tailscale.com';
const MAX_MODEL_STRING_LENGTH: number = 4096;
const MAX_PROFILE_ID_LENGTH: number = 128;
const MAX_STATUS_ADDRESSES: number = 64;
const MAX_STATUS_PEERS: number = 10000;
const MAX_HEALTH_WARNINGS: number = 256;

export enum TailscaleBackendState {
  NoState = 'NoState',
  InUseOtherUser = 'InUseOtherUser',
  NeedsLogin = 'NeedsLogin',
  NeedsMachineAuth = 'NeedsMachineAuth',
  Stopped = 'Stopped',
  Starting = 'Starting',
  Running = 'Running'
}

export class TailscalePeerView {
  readonly stableNodeId: string;
  readonly hostName: string;
  readonly dnsName: string;
  readonly online: boolean;
  readonly active: boolean;
  readonly expired: boolean;
  readonly keyExpiry: string;
  readonly currentEndpoint: string;
  readonly relayRegion: string;
  readonly lastSeen: string;
  readonly exitNode: boolean;
  readonly exitNodeOption: boolean;
  private readonly addressItems: string[];

  constructor(stableNodeId: string, hostName: string, dnsName: string,
    online: boolean, active: boolean, expired: boolean, keyExpiry: string,
    currentEndpoint: string, relayRegion: string, lastSeen: string,
    exitNode: boolean, exitNodeOption: boolean, addresses: string[]) {
    this.stableNodeId = stableNodeId;
    this.hostName = hostName;
    this.dnsName = dnsName;
    this.online = online;
    this.active = active;
    this.expired = expired;
    this.keyExpiry = keyExpiry;
    this.currentEndpoint = currentEndpoint;
    this.relayRegion = relayRegion;
    this.lastSeen = lastSeen;
    this.exitNode = exitNode;
    this.exitNodeOption = exitNodeOption;
    this.addressItems = addresses.slice();
  }

  get addresses(): string[] {
    return this.addressItems.slice();
  }

  get displayName(): string {
    if (this.hostName.length > 0) {
      return this.hostName;
    }
    if (this.dnsName.endsWith('.')) {
      return this.dnsName.substring(0, this.dnsName.length - 1);
    }
    return this.dnsName;
  }
}

export class TailscaleTailnetView {
  readonly name: string;
  readonly magicDnsSuffix: string;
  readonly magicDnsEnabled: boolean;

  constructor(name: string, magicDnsSuffix: string,
    magicDnsEnabled: boolean) {
    this.name = name;
    this.magicDnsSuffix = magicDnsSuffix;
    this.magicDnsEnabled = magicDnsEnabled;
  }
}

export class TailscaleExitNodeCandidateView {
  readonly stableNodeId: string;
  readonly displayName: string;
  readonly dnsName: string;
  readonly online: boolean;
  readonly keyValid: boolean;
  readonly selected: boolean;
  readonly suggested: boolean;
  private readonly addressItems: string[];

  constructor(stableNodeId: string, displayName: string, dnsName: string,
    online: boolean, keyValid: boolean, selected: boolean,
    suggested: boolean, addresses: string[]) {
    this.stableNodeId = stableNodeId;
    this.displayName = displayName;
    this.dnsName = dnsName;
    this.online = online;
    this.keyValid = keyValid;
    this.selected = selected;
    this.suggested = suggested;
    this.addressItems = addresses.slice();
  }

  get addresses(): string[] {
    return this.addressItems.slice();
  }
}

export class TailscaleStatusView {
  readonly backendState: TailscaleBackendState;
  readonly haveNodeKey: boolean;
  readonly authUrl: string;
  readonly self: TailscalePeerView | undefined;
  readonly tailnet: TailscaleTailnetView | undefined;
  readonly selectedExitNodeId: string;
  private readonly localAddressItems: string[];
  private readonly peerItems: TailscalePeerView[];
  private readonly healthItems: string[];
  private readonly exitNodeItems: TailscaleExitNodeCandidateView[];

  constructor(backendState: TailscaleBackendState, haveNodeKey: boolean,
    authUrl: string, localAddresses: string[],
    self: TailscalePeerView | undefined, peers: TailscalePeerView[],
    health: string[], tailnet: TailscaleTailnetView | undefined,
    selectedExitNodeId: string,
    exitNodes: TailscaleExitNodeCandidateView[]) {
    this.backendState = backendState;
    this.haveNodeKey = haveNodeKey;
    this.authUrl = authUrl;
    this.localAddressItems = localAddresses.slice();
    this.self = self;
    this.peerItems = peers.slice();
    this.healthItems = health.slice();
    this.tailnet = tailnet;
    this.selectedExitNodeId = selectedExitNodeId;
    this.exitNodeItems = exitNodes.slice();
  }

  get localAddresses(): string[] {
    return this.localAddressItems.slice();
  }

  get peers(): TailscalePeerView[] {
    return this.peerItems.slice();
  }

  get health(): string[] {
    return this.healthItems.slice();
  }

  get exitNodes(): TailscaleExitNodeCandidateView[] {
    return this.exitNodeItems.slice();
  }

  get keyExpired(): boolean {
    return (this.self !== undefined && this.self.expired) ||
      (this.backendState === TailscaleBackendState.NeedsLogin &&
        this.haveNodeKey);
  }
}

export class TailscalePrefsView {
  readonly controlUrl: string;
  readonly wantRunning: boolean;
  readonly loggedOut: boolean;
  readonly corpDns: boolean;
  readonly exitNodeId: string;
  readonly exitNodeAllowLanAccess: boolean;

  constructor(controlUrl: string, wantRunning: boolean, loggedOut: boolean,
    corpDns: boolean, exitNodeId: string,
    exitNodeAllowLanAccess: boolean) {
    this.controlUrl =
      controlUrl.length === 0 ? DEFAULT_CONTROL_URL : controlUrl;
    this.wantRunning = wantRunning;
    this.loggedOut = loggedOut;
    this.corpDns = corpDns;
    this.exitNodeId = exitNodeId;
    this.exitNodeAllowLanAccess = exitNodeAllowLanAccess;
  }

  get usesCustomControlServer(): boolean {
    return this.controlUrl !== DEFAULT_CONTROL_URL;
  }
}

export class TailscaleUserProfileView {
  readonly userId: string;
  readonly loginName: string;
  readonly displayName: string;

  constructor(userId: string, loginName: string, displayName: string) {
    this.userId = userId;
    this.loginName = loginName;
    this.displayName = displayName;
  }

  get accountDisplayName(): string {
    if (this.displayName.length > 0) {
      return this.displayName;
    }
    return this.loginName;
  }
}

export class TailscaleNetworkProfileView {
  readonly magicDnsName: string;
  readonly domainName: string;
  readonly displayName: string;

  constructor(magicDnsName: string, domainName: string,
    displayName: string) {
    this.magicDnsName = magicDnsName;
    this.domainName = domainName;
    this.displayName = displayName;
  }

  get tailnetDisplayName(): string {
    if (this.displayName.length > 0) {
      return this.displayName;
    }
    return this.domainName;
  }
}

export class TailscaleLoginProfileView {
  readonly id: string;
  readonly name: string;
  readonly networkProfile: TailscaleNetworkProfileView;
  readonly userProfile: TailscaleUserProfileView;
  readonly nodeId: string;
  readonly controlUrl: string;

  constructor(id: string, name: string,
    networkProfile: TailscaleNetworkProfileView,
    userProfile: TailscaleUserProfileView, nodeId: string,
    controlUrl: string) {
    this.id = id;
    this.name = name;
    this.networkProfile = networkProfile;
    this.userProfile = userProfile;
    this.nodeId = nodeId;
    this.controlUrl = controlUrl;
  }

  get accountDisplayName(): string {
    const account: string = this.userProfile.accountDisplayName;
    return account.length > 0 ? account : this.name;
  }
}

export class TailscaleProfileStatusView {
  readonly current: TailscaleLoginProfileView;
  private readonly profileItems: TailscaleLoginProfileView[];

  constructor(current: TailscaleLoginProfileView,
    profiles: TailscaleLoginProfileView[]) {
    this.current = current;
    this.profileItems = profiles.slice();
  }

  get profiles(): TailscaleLoginProfileView[] {
    return this.profileItems.slice();
  }
}

interface PeerStatusWire {
  ID?: string;
  HostName?: string;
  DNSName?: string;
  Online?: boolean;
  Active?: boolean;
  Expired?: boolean;
  KeyExpiry?: string;
  CurAddr?: string;
  Relay?: string;
  LastSeen?: string;
  ExitNode?: boolean;
  ExitNodeOption?: boolean;
  TailscaleIPs?: string[];
}

interface TailnetStatusWire {
  Name?: string;
  MagicDNSSuffix?: string;
  MagicDNSEnabled?: boolean;
}

interface ExitNodeStatusWire {
  ID?: string;
  Online?: boolean;
  TailscaleIPs?: string[];
}

interface StatusWire {
  BackendState?: string;
  HaveNodeKey?: boolean;
  AuthURL?: string;
  TailscaleIPs?: string[];
  Self?: PeerStatusWire | null;
  Health?: string[];
  CurrentTailnet?: TailnetStatusWire | null;
  ExitNodeStatus?: ExitNodeStatusWire | null;
  Peer?: Record<string, PeerStatusWire>;
}

interface PrefsWire {
  ControlURL?: string;
  WantRunning?: boolean;
  LoggedOut?: boolean;
  CorpDNS?: boolean;
  ExitNodeID?: string;
  ExitNodeAllowLANAccess?: boolean;
}

interface UserProfileWire {
  ID?: number;
  LoginName?: string;
  DisplayName?: string;
}

interface NetworkProfileWire {
  MagicDNSName?: string;
  DomainName?: string;
  DisplayName?: string;
}

interface LoginProfileWire {
  ID?: string;
  Name?: string;
  NetworkProfile?: NetworkProfileWire;
  UserProfile?: UserProfileWire;
  NodeID?: string;
  ControlURL?: string;
}

export class LocalApiModelDecoder {
  static status(value: Uint8Array, occurredAtMs: number): TailscaleStatusView {
    const wire: StatusWire =
      LocalApiCodec.parseJsonObject(value, occurredAtMs) as StatusWire;
    const stateText: string =
      LocalApiModelDecoder.requiredString(
        wire.BackendState, 'BackendState', occurredAtMs, 64);
    const backendState: TailscaleBackendState =
      LocalApiModelDecoder.backendState(stateText, occurredAtMs);
    const haveNodeKey: boolean =
      LocalApiModelDecoder.optionalBoolean(
        wire.HaveNodeKey, 'HaveNodeKey', occurredAtMs, false);
    const authUrl: string =
      LocalApiModelDecoder.optionalString(
        wire.AuthURL, 'AuthURL', occurredAtMs);
    const localAddresses: string[] =
      LocalApiModelDecoder.stringArray(
        wire.TailscaleIPs, 'TailscaleIPs', occurredAtMs,
        MAX_STATUS_ADDRESSES);
    let self: TailscalePeerView | undefined = undefined;
    if (wire.Self !== undefined && wire.Self !== null) {
      self = LocalApiModelDecoder.peer(wire.Self, occurredAtMs);
    }

    const peers: TailscalePeerView[] = [];
    const peerMap: Record<string, PeerStatusWire> | undefined = wire.Peer;
    if (peerMap !== undefined) {
      if (peerMap === null || Array.isArray(peerMap) ||
        typeof peerMap !== 'object') {
        throw LocalApiCodec.malformed(
          'LocalAPI status contained a malformed peer map', occurredAtMs);
      }
      const keys: string[] = Object.keys(peerMap);
      if (keys.length > MAX_STATUS_PEERS) {
        throw LocalApiCodec.malformed(
          'LocalAPI status contained too many peers', occurredAtMs);
      }
      for (let index: number = 0; index < keys.length; index++) {
        const peerWire: PeerStatusWire = peerMap[keys[index]];
        if (peerWire === null || typeof peerWire !== 'object') {
          throw LocalApiCodec.malformed(
            'LocalAPI status contained a malformed peer', occurredAtMs);
        }
        peers.push(LocalApiModelDecoder.peer(peerWire, occurredAtMs));
      }
    }

    const health: string[] =
      LocalApiModelDecoder.stringArray(
        wire.Health, 'Health', occurredAtMs, MAX_HEALTH_WARNINGS);
    let tailnet: TailscaleTailnetView | undefined = undefined;
    if (wire.CurrentTailnet !== undefined && wire.CurrentTailnet !== null) {
      if (Array.isArray(wire.CurrentTailnet) ||
        typeof wire.CurrentTailnet !== 'object') {
        throw LocalApiCodec.malformed(
          'LocalAPI status contained a malformed tailnet',
          occurredAtMs);
      }
      const tailnetWire: TailnetStatusWire = wire.CurrentTailnet;
      tailnet = new TailscaleTailnetView(
        LocalApiModelDecoder.optionalString(
          tailnetWire.Name, 'CurrentTailnet.Name', occurredAtMs),
        LocalApiModelDecoder.optionalString(
          tailnetWire.MagicDNSSuffix,
          'CurrentTailnet.MagicDNSSuffix', occurredAtMs),
        LocalApiModelDecoder.optionalBoolean(
          tailnetWire.MagicDNSEnabled,
          'CurrentTailnet.MagicDNSEnabled', occurredAtMs, false));
    }
    let selectedExitNodeId: string = '';
    if (wire.ExitNodeStatus !== undefined && wire.ExitNodeStatus !== null) {
      if (Array.isArray(wire.ExitNodeStatus) ||
        typeof wire.ExitNodeStatus !== 'object') {
        throw LocalApiCodec.malformed(
          'LocalAPI status contained a malformed exit-node status',
          occurredAtMs);
      }
      selectedExitNodeId = LocalApiModelDecoder.optionalString(
        wire.ExitNodeStatus.ID, 'ExitNodeStatus.ID', occurredAtMs);
    }
    const candidates: TailscaleExitNodeCandidateView[] = [];
    for (let index: number = 0; index < peers.length; index++) {
      const peer: TailscalePeerView = peers[index];
      if (peer.exitNodeOption) {
        candidates.push(new TailscaleExitNodeCandidateView(
          peer.stableNodeId,
          peer.displayName,
          peer.dnsName,
          peer.online,
          !peer.expired,
          peer.exitNode || peer.stableNodeId === selectedExitNodeId,
          false,
          peer.addresses));
      }
    }
    return new TailscaleStatusView(
      backendState,
      haveNodeKey,
      authUrl,
      localAddresses,
      self,
      peers,
      health,
      tailnet,
      selectedExitNodeId,
      candidates);
  }

  static prefs(value: Uint8Array, occurredAtMs: number): TailscalePrefsView {
    const wire: PrefsWire =
      LocalApiCodec.parseJsonObject(value, occurredAtMs) as PrefsWire;
    return new TailscalePrefsView(
      LocalApiModelDecoder.optionalString(
        wire.ControlURL, 'ControlURL', occurredAtMs),
      LocalApiModelDecoder.optionalBoolean(
        wire.WantRunning, 'WantRunning', occurredAtMs, false),
      LocalApiModelDecoder.optionalBoolean(
        wire.LoggedOut, 'LoggedOut', occurredAtMs, false),
      LocalApiModelDecoder.optionalBoolean(
        wire.CorpDNS, 'CorpDNS', occurredAtMs, false),
      LocalApiModelDecoder.optionalString(
        wire.ExitNodeID, 'ExitNodeID', occurredAtMs),
      LocalApiModelDecoder.optionalBoolean(
        wire.ExitNodeAllowLANAccess,
        'ExitNodeAllowLANAccess', occurredAtMs, false));
  }

  static profile(value: Uint8Array,
    occurredAtMs: number): TailscaleLoginProfileView {
    const wire: LoginProfileWire =
      LocalApiCodec.parseJsonObject(value, occurredAtMs) as LoginProfileWire;
    return LocalApiModelDecoder.profileWire(wire, occurredAtMs);
  }

  static profiles(value: Uint8Array,
    occurredAtMs: number): TailscaleLoginProfileView[] {
    const values: Object[] =
      LocalApiCodec.parseJsonArray(value, occurredAtMs);
    if (values.length > 256) {
      throw LocalApiCodec.malformed(
        'LocalAPI returned too many login profiles', occurredAtMs);
    }
    const profiles: TailscaleLoginProfileView[] = [];
    for (let index: number = 0; index < values.length; index++) {
      const wire: LoginProfileWire = values[index] as LoginProfileWire;
      if (wire === null || typeof wire !== 'object') {
        throw LocalApiCodec.malformed(
          'LocalAPI returned a malformed login profile', occurredAtMs);
      }
      profiles.push(LocalApiModelDecoder.profileWire(wire, occurredAtMs));
    }
    return profiles;
  }

  private static profileWire(wire: LoginProfileWire,
    occurredAtMs: number): TailscaleLoginProfileView {
    const id: string = LocalApiModelDecoder.optionalString(
      wire.ID, 'ID', occurredAtMs, MAX_PROFILE_ID_LENGTH);
    let networkWire: NetworkProfileWire = {};
    if (wire.NetworkProfile !== undefined) {
      if (wire.NetworkProfile === null ||
        Array.isArray(wire.NetworkProfile) ||
        typeof wire.NetworkProfile !== 'object') {
        throw LocalApiCodec.malformed(
          'LocalAPI profile contained malformed network metadata',
          occurredAtMs);
      }
      networkWire = wire.NetworkProfile;
    }
    let userWire: UserProfileWire = {};
    if (wire.UserProfile !== undefined) {
      if (wire.UserProfile === null ||
        Array.isArray(wire.UserProfile) ||
        typeof wire.UserProfile !== 'object') {
        throw LocalApiCodec.malformed(
          'LocalAPI profile contained malformed user metadata',
          occurredAtMs);
      }
      userWire = wire.UserProfile;
    }
    let userId: string = '';
    if (userWire.ID !== undefined) {
      if (typeof userWire.ID !== 'number' ||
        !Number.isSafeInteger(userWire.ID) || userWire.ID < 0) {
        throw LocalApiCodec.malformed(
          'LocalAPI profile contained an invalid user ID', occurredAtMs);
      }
      userId = userWire.ID.toString();
    }
    return new TailscaleLoginProfileView(
      id,
      LocalApiModelDecoder.optionalString(
        wire.Name, 'Name', occurredAtMs),
      new TailscaleNetworkProfileView(
        LocalApiModelDecoder.optionalString(
          networkWire.MagicDNSName,
          'NetworkProfile.MagicDNSName', occurredAtMs),
        LocalApiModelDecoder.optionalString(
          networkWire.DomainName,
          'NetworkProfile.DomainName', occurredAtMs),
        LocalApiModelDecoder.optionalString(
          networkWire.DisplayName,
          'NetworkProfile.DisplayName', occurredAtMs)),
      new TailscaleUserProfileView(
        userId,
        LocalApiModelDecoder.optionalString(
          userWire.LoginName, 'UserProfile.LoginName', occurredAtMs),
        LocalApiModelDecoder.optionalString(
          userWire.DisplayName, 'UserProfile.DisplayName', occurredAtMs)),
      LocalApiModelDecoder.optionalString(
        wire.NodeID, 'NodeID', occurredAtMs),
      LocalApiModelDecoder.optionalString(
        wire.ControlURL, 'ControlURL', occurredAtMs));
  }

  private static peer(wire: PeerStatusWire,
    occurredAtMs: number): TailscalePeerView {
    return new TailscalePeerView(
      LocalApiModelDecoder.optionalString(
        wire.ID, 'Peer.ID', occurredAtMs),
      LocalApiModelDecoder.optionalString(
        wire.HostName, 'Peer.HostName', occurredAtMs),
      LocalApiModelDecoder.optionalString(
        wire.DNSName, 'Peer.DNSName', occurredAtMs),
      LocalApiModelDecoder.optionalBoolean(
        wire.Online, 'Peer.Online', occurredAtMs, false),
      LocalApiModelDecoder.optionalBoolean(
        wire.Active, 'Peer.Active', occurredAtMs, false),
      LocalApiModelDecoder.optionalBoolean(
        wire.Expired, 'Peer.Expired', occurredAtMs, false),
      LocalApiModelDecoder.optionalString(
        wire.KeyExpiry, 'Peer.KeyExpiry', occurredAtMs),
      LocalApiModelDecoder.optionalString(
        wire.CurAddr, 'Peer.CurAddr', occurredAtMs),
      LocalApiModelDecoder.optionalString(
        wire.Relay, 'Peer.Relay', occurredAtMs),
      LocalApiModelDecoder.optionalString(
        wire.LastSeen, 'Peer.LastSeen', occurredAtMs),
      LocalApiModelDecoder.optionalBoolean(
        wire.ExitNode, 'Peer.ExitNode', occurredAtMs, false),
      LocalApiModelDecoder.optionalBoolean(
        wire.ExitNodeOption, 'Peer.ExitNodeOption', occurredAtMs, false),
      LocalApiModelDecoder.stringArray(
        wire.TailscaleIPs, 'Peer.TailscaleIPs', occurredAtMs,
        MAX_STATUS_ADDRESSES));
  }

  private static backendState(value: string,
    occurredAtMs: number): TailscaleBackendState {
    switch (value) {
      case TailscaleBackendState.NoState:
        return TailscaleBackendState.NoState;
      case TailscaleBackendState.InUseOtherUser:
        return TailscaleBackendState.InUseOtherUser;
      case TailscaleBackendState.NeedsLogin:
        return TailscaleBackendState.NeedsLogin;
      case TailscaleBackendState.NeedsMachineAuth:
        return TailscaleBackendState.NeedsMachineAuth;
      case TailscaleBackendState.Stopped:
        return TailscaleBackendState.Stopped;
      case TailscaleBackendState.Starting:
        return TailscaleBackendState.Starting;
      case TailscaleBackendState.Running:
        return TailscaleBackendState.Running;
      default:
        throw LocalApiCodec.malformed(
          'LocalAPI status contained an unknown backend state',
          occurredAtMs);
    }
  }

  private static requiredString(value: string | undefined, field: string,
    occurredAtMs: number, maximumLength: number =
      MAX_MODEL_STRING_LENGTH): string {
    if (value === undefined || typeof value !== 'string' ||
      value.length === 0 || value.length > maximumLength ||
      value.includes('\u0000')) {
      throw LocalApiCodec.malformed(
        'LocalAPI response contained an invalid ' + field,
        occurredAtMs);
    }
    return value;
  }

  private static optionalString(value: string | undefined, field: string,
    occurredAtMs: number, maximumLength: number =
      MAX_MODEL_STRING_LENGTH): string {
    if (value === undefined) {
      return '';
    }
    if (typeof value !== 'string' || value.length > maximumLength ||
      value.includes('\u0000')) {
      throw LocalApiCodec.malformed(
        'LocalAPI response contained an invalid ' + field,
        occurredAtMs);
    }
    return value;
  }

  private static optionalBoolean(value: boolean | undefined, field: string,
    occurredAtMs: number, defaultValue: boolean): boolean {
    if (value === undefined) {
      return defaultValue;
    }
    if (typeof value !== 'boolean') {
      throw LocalApiCodec.malformed(
        'LocalAPI response contained an invalid ' + field,
        occurredAtMs);
    }
    return value;
  }

  private static stringArray(value: string[] | undefined, field: string,
    occurredAtMs: number, maximumItems: number): string[] {
    if (value === undefined) {
      return [];
    }
    if (!Array.isArray(value) || value.length > maximumItems) {
      throw LocalApiCodec.malformed(
        'LocalAPI response contained an invalid ' + field,
        occurredAtMs);
    }
    const result: string[] = [];
    for (let index: number = 0; index < value.length; index++) {
      const item: string = value[index];
      if (typeof item !== 'string' ||
        item.length > MAX_MODEL_STRING_LENGTH ||
        item.includes('\u0000')) {
        throw LocalApiCodec.malformed(
          'LocalAPI response contained an invalid ' + field + ' item',
          occurredAtMs);
      }
      result.push(item);
    }
    return result;
  }
}

export function isLocalApiError(error: Error): boolean {
  return error instanceof LocalApiError;
}

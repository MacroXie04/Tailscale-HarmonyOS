import {
  NetworkSnapshot,
  PhysicalBearer
} from '../network/HarmonyNetworkMonitor';

const MAXIMUM_EXIT_NODE_CANDIDATES: number = 512;
const MAXIMUM_NODE_ADDRESSES: number = 16;
const MAXIMUM_TEXT_LENGTH: number = 256;
const MAXIMUM_NODE_ID_LENGTH: number = 128;
const MAXIMUM_LAN_EXCLUSIONS: number = 32;

export interface ExitNodeSource {
  stableNodeId: string;
  displayName: string;
  dnsName: string;
  online: boolean;
  keyValid: boolean;
  exitNodeCapable: boolean;
  suggested: boolean;
  addresses: Array<string>;
  location?: string;
  healthWarning?: string;
}

export class ExitNodeCandidate {
  readonly stableNodeId: string;
  readonly displayName: string;
  readonly dnsName: string;
  readonly online: boolean;
  readonly keyValid: boolean;
  readonly suggested: boolean;
  readonly location: string;
  readonly healthWarning: string;
  private readonly addressValues: Array<string>;

  constructor(
    stableNodeId: string,
    displayName: string,
    dnsName: string,
    online: boolean,
    keyValid: boolean,
    suggested: boolean,
    addresses: Array<string>,
    location: string,
    healthWarning: string
  ) {
    this.stableNodeId = stableNodeId;
    this.displayName = displayName;
    this.dnsName = dnsName;
    this.online = online;
    this.keyValid = keyValid;
    this.suggested = suggested;
    this.addressValues = addresses.slice();
    this.location = location;
    this.healthWarning = healthWarning;
  }

  get addresses(): Array<string> {
    return this.addressValues.slice();
  }

  isSelectable(): boolean {
    return this.online && this.keyValid;
  }
}

export class ExitNodeCandidateSet {
  private readonly candidateValues: Array<ExitNodeCandidate>;

  private constructor(candidates: Array<ExitNodeCandidate>) {
    this.candidateValues = candidates.slice();
  }

  static fromSources(sources: Array<ExitNodeSource>): ExitNodeCandidateSet {
    if (sources.length > MAXIMUM_EXIT_NODE_CANDIDATES) {
      throw new Error('Exit Node candidate limit exceeded');
    }
    const candidates: Array<ExitNodeCandidate> = [];
    const stableIds: Array<string> = [];
    for (let index: number = 0; index < sources.length; index += 1) {
      const source: ExitNodeSource = sources[index];
      if (!source.exitNodeCapable) {
        continue;
      }
      const stableNodeId: string =
        ExitNodeCandidateSet.validateStableNodeId(source.stableNodeId);
      if (stableIds.indexOf(stableNodeId) >= 0) {
        throw new Error('duplicate Exit Node stable ID');
      }
      stableIds.push(stableNodeId);
      const addresses: Array<string> =
        ExitNodeCandidateSet.validateAddresses(source.addresses);
      if (addresses.length === 0) {
        continue;
      }
      candidates.push(new ExitNodeCandidate(
        stableNodeId,
        ExitNodeCandidateSet.safeText(source.displayName, 'Unnamed Exit Node'),
        ExitNodeCandidateSet.safeText(source.dnsName, ''),
        source.online,
        source.keyValid,
        source.suggested,
        addresses,
        ExitNodeCandidateSet.safeText(source.location ?? '', ''),
        ExitNodeCandidateSet.safeText(source.healthWarning ?? '', '')
      ));
    }
    candidates.sort((
      left: ExitNodeCandidate,
      right: ExitNodeCandidate
    ): number => {
      if (left.suggested !== right.suggested) {
        return left.suggested ? -1 : 1;
      }
      const nameOrder: number =
        left.displayName.toLowerCase().localeCompare(
          right.displayName.toLowerCase());
      if (nameOrder !== 0) {
        return nameOrder;
      }
      return left.stableNodeId.localeCompare(right.stableNodeId);
    });
    return new ExitNodeCandidateSet(candidates);
  }

  get candidates(): Array<ExitNodeCandidate> {
    return this.candidateValues.slice();
  }

  find(stableNodeId: string): ExitNodeCandidate | undefined {
    for (let index: number = 0;
      index < this.candidateValues.length; index += 1) {
      const candidate: ExitNodeCandidate = this.candidateValues[index];
      if (candidate.stableNodeId === stableNodeId) {
        return candidate;
      }
    }
    return undefined;
  }

  selectionPatch(
    stableNodeId: string,
    allowLanAccess: boolean
  ): ExitNodePreferencePatch {
    const candidate: ExitNodeCandidate | undefined = this.find(stableNodeId);
    if (candidate === undefined) {
      throw new Error('Exit Node selection does not match a stable node ID');
    }
    if (!candidate.isSelectable()) {
      throw new Error('Exit Node is offline or its key is invalid');
    }
    return new ExitNodePreferencePatch(stableNodeId, allowLanAccess);
  }

  static deselectionPatch(): ExitNodePreferencePatch {
    return new ExitNodePreferencePatch('', false);
  }

  private static validateStableNodeId(value: string): string {
    if (value.length === 0 || value.length > MAXIMUM_NODE_ID_LENGTH ||
      !/^[!-~]+$/.test(value)) {
      throw new Error('invalid Exit Node stable ID');
    }
    return value;
  }

  private static validateAddresses(values: Array<string>): Array<string> {
    if (values.length > MAXIMUM_NODE_ADDRESSES) {
      throw new Error('Exit Node address limit exceeded');
    }
    const result: Array<string> = [];
    for (let index: number = 0; index < values.length; index += 1) {
      const value: string = values[index];
      if (!ExitNodeCandidateSet.isIPAddress(value)) {
        throw new Error('invalid Exit Node address');
      }
      if (result.indexOf(value) < 0) {
        result.push(value);
      }
    }
    return result;
  }

  private static isIPAddress(value: string): boolean {
    if (value.length === 0 || value.length > 64 ||
      value.indexOf('/') >= 0 || /\s/.test(value)) {
      return false;
    }
    if (value.indexOf(':') >= 0) {
      return ExitNodeCandidateSet.isIPv6Address(value);
    }
    const parts: Array<string> = value.split('.');
    if (parts.length !== 4) {
      return false;
    }
    for (let index: number = 0; index < parts.length; index += 1) {
      const part: string = parts[index];
      if (!/^[0-9]+$/.test(part) ||
        (part.length > 1 && part.startsWith('0'))) {
        return false;
      }
      const component: number = Number.parseInt(part, 10);
      if (component < 0 || component > 255) {
        return false;
      }
    }
    return true;
  }

  private static isIPv6Address(value: string): boolean {
    if (value.length < 2 || value.length > 45 ||
      value.indexOf('%') >= 0 || value.indexOf('.') >= 0 ||
      !/^[0-9a-fA-F:]+$/.test(value)) {
      return false;
    }
    const firstCompression: number = value.indexOf('::');
    if (firstCompression >= 0 &&
      firstCompression !== value.lastIndexOf('::')) {
      return false;
    }
    const compressed: boolean = firstCompression >= 0;
    const halves: Array<string> =
      compressed ? value.split('::') : [value];
    if (halves.length > 2) {
      return false;
    }
    let groups: number = 0;
    for (let halfIndex: number = 0;
      halfIndex < halves.length; halfIndex += 1) {
      if (halves[halfIndex].length === 0) {
        continue;
      }
      const values: Array<string> = halves[halfIndex].split(':');
      for (let groupIndex: number = 0;
        groupIndex < values.length; groupIndex += 1) {
        if (values[groupIndex].length < 1 ||
          values[groupIndex].length > 4 ||
          !/^[0-9a-fA-F]+$/.test(values[groupIndex])) {
          return false;
        }
      }
      groups += values.length;
    }
    return compressed ? groups < 8 : groups === 8;
  }

  private static safeText(value: string, fallback: string): string {
    const trimmed: string = value.trim();
    if (trimmed.length === 0) {
      return fallback;
    }
    if (trimmed.length > MAXIMUM_TEXT_LENGTH ||
      /[\u0000-\u001f\u007f]/.test(trimmed)) {
      throw new Error('invalid Exit Node display metadata');
    }
    return trimmed;
  }
}

export class ExitNodePreferencePatch {
  readonly ExitNodeID: string;
  readonly ExitNodeIDSet: boolean;
  readonly ExitNodeAllowLANAccess: boolean;
  readonly ExitNodeAllowLANAccessSet: boolean;

  constructor(stableNodeId: string, allowLanAccess: boolean) {
    this.ExitNodeID = stableNodeId;
    this.ExitNodeIDSet = true;
    this.ExitNodeAllowLANAccess = allowLanAccess;
    this.ExitNodeAllowLANAccessSet = true;
  }
}

export enum ExitNodeActivationState {
  Disabled = 'Disabled',
  Selecting = 'Selecting',
  Active = 'Active',
  DegradedFailClosed = 'DegradedFailClosed',
  ErrorFailClosed = 'ErrorFailClosed'
}

export enum ExitNodeRecoveryAction {
  None = 'None',
  DisableExitNode = 'DisableExitNode',
  Disconnect = 'Disconnect'
}

export class ExitNodeActivationEvidence {
  readonly requestedNodeId: string;
  readonly preferenceNodeId: string;
  readonly vpnRunning: boolean;
  readonly defaultRouteApplied: boolean;
  readonly socketProtectionReady: boolean;
  readonly peerPathHealthy: boolean;
  readonly dataPlaneHealthy: boolean;
  readonly configurationSettled: boolean;
  readonly publicEgressVerified: boolean;

  constructor(
    requestedNodeId: string,
    preferenceNodeId: string,
    vpnRunning: boolean,
    defaultRouteApplied: boolean,
    socketProtectionReady: boolean,
    peerPathHealthy: boolean,
    dataPlaneHealthy: boolean,
    configurationSettled: boolean,
    publicEgressVerified: boolean
  ) {
    this.requestedNodeId = requestedNodeId;
    this.preferenceNodeId = preferenceNodeId;
    this.vpnRunning = vpnRunning;
    this.defaultRouteApplied = defaultRouteApplied;
    this.socketProtectionReady = socketProtectionReady;
    this.peerPathHealthy = peerPathHealthy;
    this.dataPlaneHealthy = dataPlaneHealthy;
    this.configurationSettled = configurationSettled;
    this.publicEgressVerified = publicEgressVerified;
  }
}

export class ExitNodeActivation {
  readonly state: ExitNodeActivationState;
  readonly selectedNodeId: string;
  readonly publicEgressVerified: boolean;
  readonly detail: string;
  readonly recoveryAction: ExitNodeRecoveryAction;

  constructor(
    state: ExitNodeActivationState,
    selectedNodeId: string,
    publicEgressVerified: boolean,
    detail: string,
    recoveryAction: ExitNodeRecoveryAction
  ) {
    this.state = state;
    this.selectedNodeId = selectedNodeId;
    this.publicEgressVerified = publicEgressVerified;
    this.detail = detail;
    this.recoveryAction = recoveryAction;
  }
}

export class ExitNodeActivationPolicy {
  static evaluate(
    candidates: ExitNodeCandidateSet,
    evidence: ExitNodeActivationEvidence
  ): ExitNodeActivation {
    if (evidence.requestedNodeId.length === 0) {
      if (evidence.preferenceNodeId.length > 0 ||
        evidence.defaultRouteApplied) {
        if (!evidence.configurationSettled) {
          return new ExitNodeActivation(
            ExitNodeActivationState.Selecting,
            '',
            false,
            'Waiting for protected Exit Node routes to be removed',
            ExitNodeRecoveryAction.None);
        }
        return ExitNodeActivationPolicy.failed(
          ExitNodeActivationState.ErrorFailClosed,
          '',
          'Exit Node disablement has not cleared backend and route state');
      }
      return new ExitNodeActivation(
        ExitNodeActivationState.Disabled,
        '',
        false,
        'Exit Node is disabled',
        ExitNodeRecoveryAction.None);
    }

    const candidate: ExitNodeCandidate | undefined =
      candidates.find(evidence.requestedNodeId);
    if (candidate === undefined) {
      return ExitNodeActivationPolicy.failed(
        ExitNodeActivationState.DegradedFailClosed,
        evidence.requestedNodeId,
        'Selected Exit Node is no longer advertised');
    }
    if (!candidate.online || !candidate.keyValid) {
      return ExitNodeActivationPolicy.failed(
        ExitNodeActivationState.DegradedFailClosed,
        evidence.requestedNodeId,
        'Selected Exit Node is unavailable or has an invalid key');
    }
    if (evidence.preferenceNodeId !== evidence.requestedNodeId) {
      if (!evidence.configurationSettled) {
        return new ExitNodeActivation(
          ExitNodeActivationState.Selecting,
          evidence.requestedNodeId,
          false,
          'Waiting for the backend to confirm the Exit Node preference',
          ExitNodeRecoveryAction.None);
      }
      return ExitNodeActivationPolicy.failed(
        ExitNodeActivationState.ErrorFailClosed,
        evidence.requestedNodeId,
        'Backend did not confirm the selected Exit Node');
    }

    const complete: boolean = evidence.vpnRunning &&
      evidence.defaultRouteApplied &&
      evidence.socketProtectionReady &&
      evidence.peerPathHealthy &&
      evidence.dataPlaneHealthy;
    if (!complete) {
      if (!evidence.configurationSettled &&
        !evidence.defaultRouteApplied) {
        return new ExitNodeActivation(
          ExitNodeActivationState.Selecting,
          evidence.requestedNodeId,
          false,
          'Waiting for protected default-route data plane',
          ExitNodeRecoveryAction.None);
      }
      return ExitNodeActivationPolicy.failed(
        ExitNodeActivationState.DegradedFailClosed,
        evidence.requestedNodeId,
        'Exit Node preference is saved but protected routing is not healthy');
    }
    return new ExitNodeActivation(
      ExitNodeActivationState.Active,
      evidence.requestedNodeId,
      evidence.publicEgressVerified,
      evidence.publicEgressVerified ?
        'Exit Node routing and public egress are verified' :
        'Exit Node routing is active; public egress is not yet verified',
      ExitNodeRecoveryAction.None);
  }

  private static failed(
    state: ExitNodeActivationState,
    selectedNodeId: string,
    detail: string
  ): ExitNodeActivation {
    return new ExitNodeActivation(
      state,
      selectedNodeId,
      false,
      detail,
      ExitNodeRecoveryAction.DisableExitNode);
  }
}

export class PhysicalLanRoutePlan {
  private readonly routeValues: Array<string>;
  readonly ipv6Suppressed: boolean;

  constructor(routes: Array<string>, ipv6Suppressed: boolean) {
    this.routeValues = routes.slice();
    this.ipv6Suppressed = ipv6Suppressed;
  }

  get excludedRoutes(): Array<string> {
    return this.routeValues.slice();
  }
}

export class PhysicalLanRoutePolicy {
  static fromNetwork(snapshot: NetworkSnapshot): PhysicalLanRoutePlan {
    if (!snapshot.available || !snapshot.validated ||
      snapshot.bearer === PhysicalBearer.None ||
      snapshot.bearer === PhysicalBearer.Cellular) {
      return new PhysicalLanRoutePlan([], snapshot.ipv6Available);
    }
    const physicalAddresses: Array<number> = [];
    const addresses: Array<string> = snapshot.addresses;
    for (let index: number = 0; index < addresses.length; index += 1) {
      const parsed: IPv4Prefix | undefined =
        PhysicalLanRoutePolicy.parseIPv4Prefix(addresses[index]);
      if (parsed !== undefined) {
        physicalAddresses.push(parsed.address);
      }
    }

    const result: Array<string> = [];
    let ipv6Suppressed: boolean = snapshot.ipv6Available;
    const routes: Array<string> = snapshot.directlyConnectedRoutes;
    for (let index: number = 0; index < routes.length; index += 1) {
      if (routes[index].indexOf(':') >= 0) {
        ipv6Suppressed = true;
        continue;
      }
      const parsed: IPv4Prefix | undefined =
        PhysicalLanRoutePolicy.parseIPv4Prefix(routes[index]);
      if (parsed === undefined ||
        parsed.prefixLength < 8 || parsed.prefixLength > 31 ||
        PhysicalLanRoutePolicy.isReservedOrTailnet(parsed) ||
        !PhysicalLanRoutePolicy.containsAny(parsed, physicalAddresses)) {
        continue;
      }
      const canonical: string =
        PhysicalLanRoutePolicy.formatIPv4(parsed.network) + '/' +
        parsed.prefixLength.toString();
      if (result.indexOf(canonical) < 0) {
        result.push(canonical);
      }
    }
    result.sort();
    if (result.length > MAXIMUM_LAN_EXCLUSIONS) {
      throw new Error('physical LAN route limit exceeded');
    }
    return new PhysicalLanRoutePlan(result, ipv6Suppressed);
  }

  private static containsAny(
    prefix: IPv4Prefix,
    addresses: Array<number>
  ): boolean {
    for (let index: number = 0; index < addresses.length; index += 1) {
      if ((addresses[index] & prefix.mask) === prefix.network) {
        return true;
      }
    }
    return false;
  }

  private static isReservedOrTailnet(prefix: IPv4Prefix): boolean {
    const first: number = (prefix.network >>> 24) & 255;
    if (first === 0 || first === 127 || first >= 224) {
      return true;
    }
    const tailscaleNetwork: number =
      PhysicalLanRoutePolicy.ipv4Number(100, 64, 0, 0);
    const tailscaleMask: number =
      PhysicalLanRoutePolicy.maskForPrefix(10);
    return (prefix.network & tailscaleMask) === tailscaleNetwork ||
      (tailscaleNetwork & prefix.mask) === prefix.network;
  }

  private static parseIPv4Prefix(value: string): IPv4Prefix | undefined {
    const slash: number = value.indexOf('/');
    if (slash <= 0 || slash !== value.lastIndexOf('/') ||
      slash === value.length - 1) {
      return undefined;
    }
    const prefixText: string = value.substring(slash + 1);
    if (!/^[0-9]+$/.test(prefixText)) {
      return undefined;
    }
    const prefixLength: number = Number.parseInt(prefixText, 10);
    if (prefixLength < 0 || prefixLength > 32) {
      return undefined;
    }
    const parts: Array<string> = value.substring(0, slash).split('.');
    if (parts.length !== 4) {
      return undefined;
    }
    const components: Array<number> = [];
    for (let index: number = 0; index < parts.length; index += 1) {
      if (!/^[0-9]+$/.test(parts[index]) ||
        (parts[index].length > 1 && parts[index].startsWith('0'))) {
        return undefined;
      }
      const component: number = Number.parseInt(parts[index], 10);
      if (component < 0 || component > 255) {
        return undefined;
      }
      components.push(component);
    }
    const address: number = PhysicalLanRoutePolicy.ipv4Number(
      components[0], components[1], components[2], components[3]);
    const mask: number =
      PhysicalLanRoutePolicy.maskForPrefix(prefixLength);
    return new IPv4Prefix(
      address,
      address & mask,
      mask,
      prefixLength);
  }

  private static maskForPrefix(prefixLength: number): number {
    if (prefixLength === 0) {
      return 0;
    }
    return (0xffffffff << (32 - prefixLength)) >>> 0;
  }

  private static ipv4Number(
    first: number,
    second: number,
    third: number,
    fourth: number
  ): number {
    return (((first << 24) >>> 0) |
      (second << 16) |
      (third << 8) |
      fourth) >>> 0;
  }

  private static formatIPv4(value: number): string {
    return [
      ((value >>> 24) & 255).toString(),
      ((value >>> 16) & 255).toString(),
      ((value >>> 8) & 255).toString(),
      (value & 255).toString()
    ].join('.');
  }
}

class IPv4Prefix {
  readonly address: number;
  readonly network: number;
  readonly mask: number;
  readonly prefixLength: number;

  constructor(
    address: number,
    network: number,
    mask: number,
    prefixLength: number
  ) {
    this.address = address;
    this.network = network;
    this.mask = mask;
    this.prefixLength = prefixLength;
  }
}

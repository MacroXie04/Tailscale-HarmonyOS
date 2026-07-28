import { vpnExtension } from '@kit.NetworkKit';

const ROUTER_SCHEMA_VERSION: number = 1;
const DNS_SCHEMA_VERSION: number = 1;
const MINIMUM_VPN_MTU: number = 576;
const MAXIMUM_VPN_MTU: number = 1500;
const DEFAULT_VPN_MTU: number = 1280;
const MAXIMUM_VPN_ADDRESSES: number = 64;
const MAXIMUM_VPN_ROUTES: number = 1024;
const MAXIMUM_DNS_SERVERS: number = 16;
const MAXIMUM_SEARCH_DOMAINS: number = 32;

export interface RouterConfigPayload {
  schema: number;
  active: boolean;
  localAddrs?: Array<string>;
  routes?: Array<string>;
  localRoutes?: Array<string>;
  subnetRoutes?: Array<string>;
  mtu?: number;
}

export interface DnsHostPayload {
  address: string;
  hosts: Array<string>;
}

export interface DnsConfigPayload {
  schema: number;
  active: boolean;
  hosts?: Array<DnsHostPayload>;
  nameservers?: Array<string>;
  searchDomains?: Array<string>;
  matchDomains?: Array<string>;
}

class ParsedPrefix {
  readonly family: number;
  readonly address: string;
  readonly networkAddress: string;
  readonly prefixLength: number;

  constructor(
    family: number,
    address: string,
    networkAddress: string,
    prefixLength: number
  ) {
    this.family = family;
    this.address = address;
    this.networkAddress = networkAddress;
    this.prefixLength = prefixLength;
  }

  key(): string {
    return this.networkAddress + '/' + this.prefixLength.toString();
  }
}

export class VpnRoutePlan {
  readonly active: boolean;
  readonly config?: vpnExtension.VpnConfig;
  readonly defaultRouteActive: boolean;
  readonly ipv6Suppressed: boolean;
  readonly splitDnsDegraded: boolean;
  readonly hostsUnsupported: boolean;

  constructor(
    active: boolean,
    config: vpnExtension.VpnConfig | undefined,
    defaultRouteActive: boolean,
    ipv6Suppressed: boolean,
    splitDnsDegraded: boolean,
    hostsUnsupported: boolean
  ) {
    this.active = active;
    this.config = config;
    this.defaultRouteActive = defaultRouteActive;
    this.ipv6Suppressed = ipv6Suppressed;
    this.splitDnsDegraded = splitDnsDegraded;
    this.hostsUnsupported = hostsUnsupported;
  }
}

export class VpnRoutePlanner {
  static plan(
    router: RouterConfigPayload,
    dns: DnsConfigPayload
  ): VpnRoutePlan {
    VpnRoutePlanner.validateEnvelope(router, dns);
    if (!router.active) {
      if (dns.active) {
        throw new Error('DNS cannot remain active after the VPN router is disabled');
      }
      return new VpnRoutePlan(false, undefined, false, false, false, false);
    }

    const localAddresses: Array<string> = router.localAddrs ?? [];
    const includedRoutes: Array<string> = router.routes ?? [];
    const excludedRoutes: Array<string> = router.localRoutes ?? [];
    // SubnetRoutes describes routes advertised by this device and must never
    // be installed as client routes.
    VpnRoutePlanner.validatePrefixList(router.subnetRoutes ?? [], 'subnet route');

    const addresses: Array<vpnExtension.LinkAddress> = [];
    const addressKeys: Array<string> = [];
    let ipv6Suppressed: boolean = false;
    for (let index: number = 0; index < localAddresses.length; index += 1) {
      const parsed: ParsedPrefix =
        VpnRoutePlanner.parsePrefix(localAddresses[index], 'local address');
      if (parsed.family === 2) {
        ipv6Suppressed = true;
        continue;
      }
      const key: string = parsed.address + '/' + parsed.prefixLength.toString();
      if (addressKeys.indexOf(key) >= 0) {
        continue;
      }
      addressKeys.push(key);
      addresses.push({
        address: {
          address: parsed.address,
          family: 1
        },
        prefixLength: parsed.prefixLength
      });
    }
    if (addresses.length === 0) {
      throw new Error('an active VPN requires at least one valid IPv4 local address');
    }
    if (addresses.length > MAXIMUM_VPN_ADDRESSES) {
      throw new Error('VPN local-address limit exceeded');
    }

    const routes: Array<vpnExtension.RouteInfo> = [];
    const includedKeys: Array<string> = [];
    const excludedKeys: Array<string> = [];
    let defaultRouteActive: boolean = false;

    for (let index: number = 0; index < includedRoutes.length; index += 1) {
      const parsed: ParsedPrefix =
        VpnRoutePlanner.parsePrefix(includedRoutes[index], 'included route');
      if (parsed.family === 2) {
        ipv6Suppressed = true;
        continue;
      }
      const key: string = parsed.key();
      if (includedKeys.indexOf(key) >= 0) {
        continue;
      }
      includedKeys.push(key);
      defaultRouteActive = defaultRouteActive ||
        (parsed.networkAddress === '0.0.0.0' && parsed.prefixLength === 0);
      routes.push(VpnRoutePlanner.toRoute(parsed, false));
    }

    for (let index: number = 0; index < excludedRoutes.length; index += 1) {
      const parsed: ParsedPrefix =
        VpnRoutePlanner.parsePrefix(excludedRoutes[index], 'excluded route');
      if (parsed.family === 2) {
        ipv6Suppressed = true;
        continue;
      }
      const key: string = parsed.key();
      if (parsed.networkAddress === '0.0.0.0' && parsed.prefixLength === 0) {
        throw new Error('excluding the IPv4 default route would bypass VPN policy');
      }
      if (includedKeys.indexOf(key) >= 0) {
        throw new Error('a route cannot be both included and excluded: ' + key);
      }
      if (excludedKeys.indexOf(key) >= 0) {
        continue;
      }
      excludedKeys.push(key);
      routes.push(VpnRoutePlanner.toRoute(parsed, true));
    }
    if (routes.length > MAXIMUM_VPN_ROUTES) {
      throw new Error('VPN route limit exceeded');
    }

    const mtu: number = router.mtu === undefined || router.mtu === 0 ?
      DEFAULT_VPN_MTU : router.mtu;
    if (!Number.isInteger(mtu) || mtu < MINIMUM_VPN_MTU || mtu > MAXIMUM_VPN_MTU) {
      throw new Error('VPN MTU must be an integer from 576 through 1500');
    }

    const nameservers: Array<string> = [];
    const sourceNameservers: Array<string> = dns.nameservers ?? [];
    for (let index: number = 0; index < sourceNameservers.length; index += 1) {
      const address: string = sourceNameservers[index];
      if (VpnRoutePlanner.isValidIPv4Address(address)) {
        if (nameservers.indexOf(address) < 0) {
          nameservers.push(address);
        }
      } else if (VpnRoutePlanner.isValidIPv6Address(address)) {
        ipv6Suppressed = true;
      } else {
        throw new Error('invalid DNS server address');
      }
    }
    if (nameservers.length > MAXIMUM_DNS_SERVERS) {
      throw new Error('VPN DNS-server limit exceeded');
    }
    if (dns.active && sourceNameservers.length > 0 && nameservers.length === 0) {
      throw new Error('active DNS has no IPv4 server while IPv6 capture is disabled');
    }

    const searchDomains: Array<string> = [];
    const sourceSearchDomains: Array<string> = dns.searchDomains ?? [];
    for (let index: number = 0; index < sourceSearchDomains.length; index += 1) {
      const normalized: string =
        VpnRoutePlanner.normalizeDomain(sourceSearchDomains[index]);
      if (searchDomains.indexOf(normalized) < 0) {
        searchDomains.push(normalized);
      }
    }
    if (searchDomains.length > MAXIMUM_SEARCH_DOMAINS) {
      throw new Error('VPN search-domain limit exceeded');
    }

    const matchDomains: Array<string> = dns.matchDomains ?? [];
    for (let index: number = 0; index < matchDomains.length; index += 1) {
      VpnRoutePlanner.normalizeDomain(matchDomains[index]);
    }
    const splitDnsDegraded: boolean = matchDomains.length > 0;
    const hostsUnsupported: boolean = (dns.hosts ?? []).length > 0;

    const config: vpnExtension.VpnConfig = {
      addresses: addresses,
      routes: routes,
      mtu: mtu,
      isIPv4Accepted: true,
      // IPv6 capture remains deliberately disabled until the full IPv6 data
      // path and leak policy are target verified.
      isIPv6Accepted: false,
      isInternal: false,
      isBlocking: false
    };
    if (dns.active && nameservers.length > 0) {
      config.dnsAddresses = nameservers;
    }
    if (dns.active && searchDomains.length > 0) {
      config.searchDomains = searchDomains;
    }

    return new VpnRoutePlan(
      true,
      config,
      defaultRouteActive,
      ipv6Suppressed,
      splitDnsDegraded,
      hostsUnsupported
    );
  }

  private static validateEnvelope(
    router: RouterConfigPayload,
    dns: DnsConfigPayload
  ): void {
    if (router.schema !== ROUTER_SCHEMA_VERSION) {
      throw new Error('unsupported router configuration schema');
    }
    if (dns.schema !== DNS_SCHEMA_VERSION) {
      throw new Error('unsupported DNS configuration schema');
    }
  }

  private static validatePrefixList(prefixes: Array<string>, label: string): void {
    for (let index: number = 0; index < prefixes.length; index += 1) {
      VpnRoutePlanner.parsePrefix(prefixes[index], label);
    }
  }

  private static parsePrefix(value: string, label: string): ParsedPrefix {
    if (value.length === 0 || value.length > 96 ||
      value.indexOf(' ') >= 0 || value.indexOf('\t') >= 0 ||
      value.indexOf('\r') >= 0 || value.indexOf('\n') >= 0) {
      throw new Error('invalid ' + label);
    }
    const slash: number = value.indexOf('/');
    if (slash <= 0 || slash !== value.lastIndexOf('/') ||
      slash === value.length - 1) {
      throw new Error('invalid ' + label);
    }
    const address: string = value.substring(0, slash);
    const prefixText: string = value.substring(slash + 1);
    if (!/^[0-9]+$/.test(prefixText)) {
      throw new Error('invalid ' + label + ' prefix length');
    }
    const prefixLength: number = Number.parseInt(prefixText, 10);
    if (VpnRoutePlanner.isValidIPv4Address(address)) {
      if (prefixLength < 0 || prefixLength > 32) {
        throw new Error('invalid IPv4 ' + label + ' prefix length');
      }
      return new ParsedPrefix(
        1,
        address,
        VpnRoutePlanner.ipv4NetworkAddress(address, prefixLength),
        prefixLength
      );
    }
    if (VpnRoutePlanner.isValidIPv6Address(address)) {
      if (prefixLength < 0 || prefixLength > 128) {
        throw new Error('invalid IPv6 ' + label + ' prefix length');
      }
      return new ParsedPrefix(2, address, address, prefixLength);
    }
    throw new Error('invalid ' + label + ' address');
  }

  private static isValidIPv4Address(address: string): boolean {
    const parts: Array<string> = address.split('.');
    if (parts.length !== 4) {
      return false;
    }
    for (let index: number = 0; index < parts.length; index += 1) {
      const part: string = parts[index];
      if (!/^[0-9]+$/.test(part) ||
        (part.length > 1 && part.startsWith('0'))) {
        return false;
      }
      const value: number = Number.parseInt(part, 10);
      if (value < 0 || value > 255) {
        return false;
      }
    }
    return true;
  }

  private static isValidIPv6Address(address: string): boolean {
    if (address.length < 2 || address.length > 45 ||
      address.indexOf('%') >= 0 || address.indexOf('.') >= 0 ||
      !/^[0-9a-fA-F:]+$/.test(address)) {
      return false;
    }
    const firstCompression: number = address.indexOf('::');
    if (firstCompression >= 0 &&
      firstCompression !== address.lastIndexOf('::')) {
      return false;
    }
    const compressed: boolean = firstCompression >= 0;
    const halves: Array<string> = compressed ? address.split('::') : [address];
    if (halves.length > 2) {
      return false;
    }
    let groups: number = 0;
    for (let halfIndex: number = 0; halfIndex < halves.length; halfIndex += 1) {
      if (halves[halfIndex].length === 0) {
        continue;
      }
      const values: Array<string> = halves[halfIndex].split(':');
      for (let groupIndex: number = 0; groupIndex < values.length; groupIndex += 1) {
        if (values[groupIndex].length < 1 || values[groupIndex].length > 4 ||
          !/^[0-9a-fA-F]+$/.test(values[groupIndex])) {
          return false;
        }
      }
      groups += values.length;
    }
    return compressed ? groups < 8 : groups === 8;
  }

  private static ipv4NetworkAddress(
    address: string,
    prefixLength: number
  ): string {
    const parts: Array<string> = address.split('.');
    let value: number = 0;
    for (let index: number = 0; index < parts.length; index += 1) {
      value = (value * 256) + Number.parseInt(parts[index], 10);
    }
    const blockSize: number = Math.pow(2, 32 - prefixLength);
    let network: number = Math.floor(value / blockSize) * blockSize;
    const octets: Array<string> = [];
    const divisors: Array<number> = [16777216, 65536, 256, 1];
    for (let index: number = 0; index < divisors.length; index += 1) {
      const octet: number = Math.floor(network / divisors[index]);
      octets.push(octet.toString());
      network -= octet * divisors[index];
    }
    return octets.join('.');
  }

  private static toRoute(
    prefix: ParsedPrefix,
    excluded: boolean
  ): vpnExtension.RouteInfo {
    const route: vpnExtension.RouteInfo = {
      interface: 'tailscale-tun',
      destination: {
        address: {
          address: prefix.networkAddress,
          family: 1
        },
        prefixLength: prefix.prefixLength
      },
      gateway: {
        address: '0.0.0.0',
        family: 1
      },
      hasGateway: false,
      isDefaultRoute:
        prefix.networkAddress === '0.0.0.0' && prefix.prefixLength === 0
    };
    if (excluded) {
      route.isExcludedRoute = true;
    }
    return route;
  }

  private static normalizeDomain(domain: string): string {
    if (domain.length === 0 || domain.length > 253 ||
      domain.indexOf(' ') >= 0 || domain.indexOf('\t') >= 0 ||
      domain.indexOf('\r') >= 0 || domain.indexOf('\n') >= 0) {
      throw new Error('invalid DNS search or match domain');
    }
    if (domain === '.') {
      return domain;
    }
    const withoutRootDot: string =
      domain.endsWith('.') ? domain.substring(0, domain.length - 1) : domain;
    const labels: Array<string> = withoutRootDot.split('.');
    for (let index: number = 0; index < labels.length; index += 1) {
      const label: string = labels[index];
      if (label.length === 0 || label.length > 63 ||
        !/^[A-Za-z0-9-]+$/.test(label) ||
        label.startsWith('-') || label.endsWith('-')) {
        throw new Error('invalid DNS search or match domain');
      }
    }
    return withoutRootDot.toLowerCase();
  }
}

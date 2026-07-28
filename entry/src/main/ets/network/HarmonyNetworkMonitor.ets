import { BusinessError } from '@kit.BasicServicesKit';
import { connection } from '@kit.NetworkKit';

export enum PhysicalBearer {
  None = 'None',
  Cellular = 'Cellular',
  WiFi = 'WiFi',
  Ethernet = 'Ethernet',
  Other = 'Other'
}

export class NetworkSnapshot {
  readonly revision: number;
  readonly available: boolean;
  readonly netId: number;
  readonly bearer: PhysicalBearer;
  readonly interfaceName: string;
  private readonly addressValues: Array<string>;
  private readonly directlyConnectedRouteValues: Array<string>;
  private readonly dnsServerValues: Array<string>;
  readonly metered: boolean;
  readonly captivePortal: boolean;
  readonly validated: boolean;
  readonly ipv4Available: boolean;
  readonly ipv6Available: boolean;

  constructor(
    revision: number,
    available: boolean,
    netId: number,
    bearer: PhysicalBearer,
    interfaceName: string,
    addresses: Array<string>,
    directlyConnectedRoutes: Array<string>,
    dnsServers: Array<string>,
    metered: boolean,
    captivePortal: boolean,
    validated: boolean,
    ipv4Available: boolean,
    ipv6Available: boolean
  ) {
    this.revision = revision;
    this.available = available;
    this.netId = netId;
    this.bearer = bearer;
    this.interfaceName = interfaceName;
    this.addressValues = addresses.slice();
    this.directlyConnectedRouteValues = directlyConnectedRoutes.slice();
    this.dnsServerValues = dnsServers.slice();
    this.metered = metered;
    this.captivePortal = captivePortal;
    this.validated = validated;
    this.ipv4Available = ipv4Available;
    this.ipv6Available = ipv6Available;
  }

  get addresses(): Array<string> {
    return this.addressValues.slice();
  }

  get dnsServers(): Array<string> {
    return this.dnsServerValues.slice();
  }

  get directlyConnectedRoutes(): Array<string> {
    return this.directlyConnectedRouteValues.slice();
  }

  static offline(revision: number = 0): NetworkSnapshot {
    return new NetworkSnapshot(
      revision,
      false,
      0,
      PhysicalBearer.None,
      '',
      [],
      [],
      [],
      false,
      false,
      false,
      false,
      false
    );
  }

  withRevision(revision: number): NetworkSnapshot {
    return new NetworkSnapshot(
      revision,
      this.available,
      this.netId,
      this.bearer,
      this.interfaceName,
      this.addressValues,
      this.directlyConnectedRouteValues,
      this.dnsServerValues,
      this.metered,
      this.captivePortal,
      this.validated,
      this.ipv4Available,
      this.ipv6Available
    );
  }

  fingerprint(): string {
    return [
      this.available ? '1' : '0',
      this.netId.toString(),
      this.bearer,
      this.interfaceName,
      this.addressValues.join(','),
      this.directlyConnectedRouteValues.join(','),
      this.dnsServerValues.join(','),
      this.metered ? '1' : '0',
      this.captivePortal ? '1' : '0',
      this.validated ? '1' : '0',
      this.ipv4Available ? '1' : '0',
      this.ipv6Available ? '1' : '0'
    ].join('|');
  }
}

export interface NetworkChangeSink {
  networkChanged(snapshot: NetworkSnapshot): void;
}

export class NetworkSnapshotCoalescer {
  private lastFingerprint: string = '';
  private revision: number = 0;

  accept(snapshot: NetworkSnapshot): NetworkSnapshot | undefined {
    const fingerprint: string = snapshot.fingerprint();
    if (fingerprint === this.lastFingerprint) {
      return undefined;
    }
    this.lastFingerprint = fingerprint;
    this.revision += 1;
    return snapshot.withRevision(this.revision);
  }

  reset(): void {
    this.lastFingerprint = '';
    this.revision = 0;
  }
}

export class NetworkSnapshotFactory {
  static fromPlatform(
    handle: connection.NetHandle,
    capabilities: connection.NetCapabilities,
    properties: connection.ConnectionProperties
  ): NetworkSnapshot {
    if (!NetworkSnapshotFactory.isPhysicalInternetNetwork(capabilities)) {
      throw new Error('network is not a physical Internet bearer');
    }
    const addresses: Array<string> = [];
    let ipv4Available: boolean = false;
    let ipv6Available: boolean = false;
    for (let index: number = 0; index < properties.linkAddresses.length; index += 1) {
      const link: connection.LinkAddress = properties.linkAddresses[index];
      const address: string = link.address.address;
      if (address.length === 0) {
        continue;
      }
      const family: number = link.address.family ??
        (address.indexOf(':') >= 0 ? 2 : 1);
      ipv4Available = ipv4Available || family === 1;
      ipv6Available = ipv6Available || family === 2;
      const normalized: string = address + '/' + link.prefixLength.toString();
      if (addresses.indexOf(normalized) < 0) {
        addresses.push(normalized);
      }
    }
    addresses.sort();

    const directlyConnectedRoutes: Array<string> = [];
    for (let index: number = 0; index < properties.routes.length; index += 1) {
      const route: connection.RouteInfo = properties.routes[index];
      const address: string = route.destination.address.address;
      const prefixLength: number = route.destination.prefixLength;
      const family: number = route.destination.address.family ??
        (address.indexOf(':') >= 0 ? 2 : 1);
      if (route.interface !== properties.interfaceName ||
        route.isDefaultRoute || route.isExcludedRoute === true ||
        route.hasGateway || address.length === 0 ||
        (family === 1 && prefixLength === 0) ||
        (family === 2 && prefixLength === 0)) {
        continue;
      }
      const normalized: string =
        address + '/' + prefixLength.toString();
      if (directlyConnectedRoutes.indexOf(normalized) < 0) {
        directlyConnectedRoutes.push(normalized);
      }
    }
    directlyConnectedRoutes.sort();

    const dnsServers: Array<string> = [];
    for (let index: number = 0; index < properties.dnses.length; index += 1) {
      const address: string = properties.dnses[index].address;
      if (address.length > 0 && dnsServers.indexOf(address) < 0) {
        dnsServers.push(address);
      }
    }
    dnsServers.sort();

    const networkCaps: Array<connection.NetCap> = capabilities.networkCap ?? [];
    return new NetworkSnapshot(
      0,
      true,
      handle.netId,
      NetworkSnapshotFactory.bearer(capabilities.bearerTypes),
      properties.interfaceName,
      addresses,
      directlyConnectedRoutes,
      dnsServers,
      networkCaps.indexOf(connection.NetCap.NET_CAPABILITY_NOT_METERED) < 0,
      networkCaps.indexOf(connection.NetCap.NET_CAPABILITY_PORTAL) >= 0,
      networkCaps.indexOf(connection.NetCap.NET_CAPABILITY_VALIDATED) >= 0,
      ipv4Available,
      ipv6Available
    );
  }

  static isPhysicalInternetNetwork(
    capabilities: connection.NetCapabilities
  ): boolean {
    const caps: Array<connection.NetCap> = capabilities.networkCap ?? [];
    if (caps.indexOf(connection.NetCap.NET_CAPABILITY_INTERNET) < 0 ||
      caps.indexOf(connection.NetCap.NET_CAPABILITY_NOT_VPN) < 0) {
      return false;
    }
    return capabilities.bearerTypes.indexOf(connection.NetBearType.BEARER_VPN) < 0;
  }

  private static bearer(
    bearers: Array<connection.NetBearType>
  ): PhysicalBearer {
    if (bearers.indexOf(connection.NetBearType.BEARER_WIFI) >= 0) {
      return PhysicalBearer.WiFi;
    }
    if (bearers.indexOf(connection.NetBearType.BEARER_ETHERNET) >= 0) {
      return PhysicalBearer.Ethernet;
    }
    if (bearers.indexOf(connection.NetBearType.BEARER_CELLULAR) >= 0) {
      return PhysicalBearer.Cellular;
    }
    return PhysicalBearer.Other;
  }
}

export interface PhysicalNetworkEventSource {
  onAvailable(handler: (handle: connection.NetHandle) => void): void;
  onCapabilities(
    handler: (info: connection.NetCapabilityInfo) => void
  ): void;
  onProperties(
    handler: (info: connection.NetConnectionPropertyInfo) => void
  ): void;
  onLost(handler: (handle: connection.NetHandle) => void): void;
  onUnavailable(handler: () => void): void;
  register(): Promise<void>;
  unregister(): Promise<void>;
}

export interface PhysicalNetworkPlatform {
  createEventSource(): PhysicalNetworkEventSource;
  getDefaultNet(): Promise<connection.NetHandle>;
  getAllNets(): Promise<Array<connection.NetHandle>>;
  getNetCapabilities(
    handle: connection.NetHandle
  ): Promise<connection.NetCapabilities>;
  getConnectionProperties(
    handle: connection.NetHandle
  ): Promise<connection.ConnectionProperties>;
}

class HarmonyPhysicalNetworkEventSource
implements PhysicalNetworkEventSource {
  private readonly monitor: connection.NetConnection =
    connection.createNetConnection();

  onAvailable(handler: (handle: connection.NetHandle) => void): void {
    this.monitor.on('netAvailable', handler);
  }

  onCapabilities(
    handler: (info: connection.NetCapabilityInfo) => void
  ): void {
    this.monitor.on('netCapabilitiesChange', handler);
  }

  onProperties(
    handler: (info: connection.NetConnectionPropertyInfo) => void
  ): void {
    this.monitor.on('netConnectionPropertiesChange', handler);
  }

  onLost(handler: (handle: connection.NetHandle) => void): void {
    this.monitor.on('netLost', handler);
  }

  onUnavailable(handler: () => void): void {
    this.monitor.on('netUnavailable', handler);
  }

  register(): Promise<void> {
    return new Promise<void>(
      (resolve: () => void, reject: (reason?: Error) => void): void => {
        this.monitor.register((error: BusinessError): void => {
          if (error !== undefined && error.code !== 0) {
            reject(new Error('network monitor registration failed'));
            return;
          }
          resolve();
        });
      });
  }

  unregister(): Promise<void> {
    return new Promise<void>(
      (resolve: () => void, reject: (reason?: Error) => void): void => {
        this.monitor.unregister((error: BusinessError): void => {
          if (error !== undefined && error.code !== 0) {
            reject(new Error('network monitor unregistration failed'));
            return;
          }
          resolve();
        });
      });
  }
}

class HarmonyPhysicalNetworkPlatform
implements PhysicalNetworkPlatform {
  createEventSource(): PhysicalNetworkEventSource {
    return new HarmonyPhysicalNetworkEventSource();
  }

  getDefaultNet(): Promise<connection.NetHandle> {
    return connection.getDefaultNet();
  }

  getAllNets(): Promise<Array<connection.NetHandle>> {
    return connection.getAllNets();
  }

  getNetCapabilities(
    handle: connection.NetHandle
  ): Promise<connection.NetCapabilities> {
    return connection.getNetCapabilities(handle);
  }

  getConnectionProperties(
    handle: connection.NetHandle
  ): Promise<connection.ConnectionProperties> {
    return connection.getConnectionProperties(handle);
  }
}

export class HarmonyNetworkMonitor {
  private readonly sink: NetworkChangeSink;
  private readonly platform: PhysicalNetworkPlatform;
  private readonly coalescer: NetworkSnapshotCoalescer =
    new NetworkSnapshotCoalescer();
  private eventSource?: PhysicalNetworkEventSource;
  private generation: number = 0;
  private refreshSerial: number = 0;
  private selectedNetId: number = 0;
  private registered: boolean = false;

  private readonly availableHandler = (handle: connection.NetHandle): void => {
    this.rediscover();
  };

  private readonly capabilitiesHandler =
    (info: connection.NetCapabilityInfo): void => {
      if (info.netHandle.netId === this.selectedNetId ||
        NetworkSnapshotFactory.isPhysicalInternetNetwork(info.netCap)) {
        this.rediscover();
      }
    };

  private readonly propertiesHandler =
    (info: connection.NetConnectionPropertyInfo): void => {
      if (info.netHandle.netId === this.selectedNetId) {
        this.refresh(info.netHandle);
      }
    };

  private readonly lostHandler = (handle: connection.NetHandle): void => {
    if (handle.netId !== this.selectedNetId) {
      return;
    }
    this.selectedNetId = 0;
    this.discoverPhysicalNetwork(this.generation);
  };

  private readonly unavailableHandler = (): void => {
    this.selectedNetId = 0;
    this.refreshSerial += 1;
    this.emit(NetworkSnapshot.offline());
  };

  constructor(
    sink: NetworkChangeSink,
    platform: PhysicalNetworkPlatform =
      new HarmonyPhysicalNetworkPlatform()
  ) {
    this.sink = sink;
    this.platform = platform;
  }

  async start(): Promise<void> {
    if (this.registered) {
      return;
    }
    this.generation += 1;
    const generation: number = this.generation;
    this.coalescer.reset();
    const monitor: PhysicalNetworkEventSource =
      this.platform.createEventSource();
    this.eventSource = monitor;
    monitor.onAvailable((handle: connection.NetHandle): void => {
      if (this.isCurrentEventSource(generation, monitor)) {
        this.availableHandler(handle);
      }
    });
    monitor.onCapabilities((info: connection.NetCapabilityInfo): void => {
      if (this.isCurrentEventSource(generation, monitor)) {
        this.capabilitiesHandler(info);
      }
    });
    monitor.onProperties(
      (info: connection.NetConnectionPropertyInfo): void => {
        if (this.isCurrentEventSource(generation, monitor)) {
          this.propertiesHandler(info);
        }
      });
    monitor.onLost((handle: connection.NetHandle): void => {
      if (this.isCurrentEventSource(generation, monitor)) {
        this.lostHandler(handle);
      }
    });
    monitor.onUnavailable((): void => {
      if (this.isCurrentEventSource(generation, monitor)) {
        this.unavailableHandler();
      }
    });
    try {
      await monitor.register();
    } catch (error) {
      if (this.eventSource === monitor) {
        this.eventSource = undefined;
      }
      throw new Error('network monitor registration failed');
    }
    if (!this.isCurrentEventSource(generation, monitor)) {
      await monitor.unregister();
      return;
    }
    this.registered = true;
    await this.discoverPhysicalNetwork(generation);
  }

  async stop(): Promise<void> {
    this.generation += 1;
    this.refreshSerial += 1;
    this.selectedNetId = 0;
    const monitor: PhysicalNetworkEventSource | undefined = this.eventSource;
    this.eventSource = undefined;
    const wasRegistered: boolean = this.registered;
    this.registered = false;
    if (monitor !== undefined && wasRegistered) {
      await monitor.unregister();
    }
  }

  isRunning(): boolean {
    return this.registered;
  }

  private isCurrentEventSource(
    generation: number,
    source: PhysicalNetworkEventSource
  ): boolean {
    return generation === this.generation &&
      source === this.eventSource;
  }

  private async discoverPhysicalNetwork(generation: number): Promise<void> {
    if (generation !== this.generation) {
      return;
    }
    this.refreshSerial += 1;
    const serial: number = this.refreshSerial;
    try {
      const defaultHandle: connection.NetHandle =
        await this.platform.getDefaultNet();
      if (defaultHandle.netId !== 0 &&
        await this.refreshCandidate(
          defaultHandle,
          generation,
          serial)) {
        return;
      }
      const handles: Array<connection.NetHandle> =
        await this.platform.getAllNets();
      handles.sort((left: connection.NetHandle, right: connection.NetHandle): number => {
        return left.netId - right.netId;
      });
      for (let index: number = 0; index < handles.length; index += 1) {
        if (await this.refreshCandidate(
          handles[index],
          generation,
          serial)) {
          return;
        }
      }
      if (generation === this.generation &&
        serial === this.refreshSerial) {
        this.emit(NetworkSnapshot.offline());
      }
    } catch (error) {
      if (generation === this.generation &&
        serial === this.refreshSerial) {
        this.emit(NetworkSnapshot.offline());
      }
    }
  }

  private refresh(handle: connection.NetHandle): void {
    const generation: number = this.generation;
    this.refreshCandidate(handle, generation);
  }

  private rediscover(): void {
    this.discoverPhysicalNetwork(this.generation);
  }

  private async refreshCandidate(
    handle: connection.NetHandle,
    generation: number,
    discoverySerial?: number
  ): Promise<boolean> {
    const serial: number =
      discoverySerial ?? this.refreshSerial + 1;
    if (discoverySerial === undefined) {
      this.refreshSerial = serial;
    }
    if (generation !== this.generation ||
      serial !== this.refreshSerial ||
      handle.netId === 0) {
      return false;
    }
    try {
      const capabilities: connection.NetCapabilities =
        await this.platform.getNetCapabilities(handle);
      if (!NetworkSnapshotFactory.isPhysicalInternetNetwork(capabilities)) {
        return false;
      }
      const properties: connection.ConnectionProperties =
        await this.platform.getConnectionProperties(handle);
      if (generation !== this.generation || serial !== this.refreshSerial) {
        return false;
      }
      this.selectedNetId = handle.netId;
      this.emit(NetworkSnapshotFactory.fromPlatform(
        handle, capabilities, properties));
      return true;
    } catch (error) {
      return false;
    }
  }

  private emit(snapshot: NetworkSnapshot): void {
    const changed: NetworkSnapshot | undefined = this.coalescer.accept(snapshot);
    if (changed !== undefined) {
      try {
        this.sink.networkChanged(changed);
      } catch (error) {
        // A consumer failure must not escape an OS network callback.
      }
    }
  }

}

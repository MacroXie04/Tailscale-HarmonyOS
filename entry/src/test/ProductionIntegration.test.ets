import { vpnExtension } from '@kit.NetworkKit';
import { describe, expect, it } from '@ohos/hypium';
import { AuthBrowserLauncher, LinkOpener } from '../main/ets/auth/AuthBrowserLauncher';
import { LocalApiClock } from '../main/ets/backend/LocalApiClient';
import {
  EngineEvent,
  EngineEventHandler,
  EnginePhysicalNetworkSnapshot,
  EngineResultCode,
  PlatformRequest,
  PlatformRequestHandler
} from '../main/ets/native/NativeEngineBridge';
import {
  NetworkChangeSink,
  NetworkSnapshot,
  PhysicalBearer
} from '../main/ets/network/HarmonyNetworkMonitor';
import {
  SecureStore,
  SecureStoreError,
  SecureStoreErrorCode
} from '../main/ets/security/SecureStore';
import {
  EngineLocalApiResponse,
  ProductionEngineBridge,
  ProductionNetworkMonitor,
  ProductionNetworkMonitorFactory,
  RebindableNativeHandlerRegistry
} from '../main/ets/integration/ProductionAdapters';
import {
  HarmonyProductionFactory
} from '../main/ets/integration/HarmonyProductionFactory';
import {
  PlatformVpnBroker,
  PlatformVpnFailureCode,
  PlatformVpnFlushResult,
  PlatformVpnPhase,
  SecureStorePlatformReply,
  SecureStorePlatformService
} from '../main/ets/integration/PlatformVpnBroker';
import {
  ProductionCoordinatorRole,
  ProductionCoordinatorResult,
  ProductionLifecyclePhase,
  TailscaleApplicationCoordinator
} from '../main/ets/integration/TailscaleApplicationCoordinator';
import {
  AuthenticationState,
  EngineState
} from '../main/ets/state/ApplicationState';
import {
  VpnConnectionAdapter,
  VpnConnectionProvider
} from '../main/ets/vpn/VpnSessionCoordinator';

class FixedClock implements LocalApiClock {
  nowMs(): number {
    return 1000;
  }
}

class RecordingLinkOpener implements LinkOpener {
  readonly events: Array<string>;

  constructor(events: Array<string>) {
    this.events = events;
  }

  async openLink(link: string): Promise<void> {
    this.events.push('browser:open');
  }
}

class RecordingConnection implements VpnConnectionAdapter {
  readonly events: Array<string>;
  readonly fd: number;
  private readonly behavior: RecordingConnectionBehavior;

  constructor(
    events: Array<string>,
    fd: number,
    behavior: RecordingConnectionBehavior
  ) {
    this.events = events;
    this.fd = fd;
    this.behavior = behavior;
  }

  async create(config: vpnExtension.VpnConfig): Promise<number> {
    this.events.push('vpn:create');
    const gate: Promise<void> | undefined =
      this.behavior.createGate;
    if (gate !== undefined) {
      await gate;
    }
    return this.fd;
  }

  async protect(socketFd: number): Promise<void> {
    this.events.push('vpn:protect:' + socketFd.toString());
    if (this.behavior.failProtect) {
      throw new Error('synthetic protect failure');
    }
  }

  async destroy(): Promise<void> {
    this.events.push('vpn:destroy');
    if (this.behavior.failDestroyAttempts > 0) {
      this.behavior.failDestroyAttempts -= 1;
      throw new Error('synthetic destroy failure');
    }
  }
}

class RecordingConnectionBehavior {
  failAllocate: boolean = false;
  failProtect: boolean = false;
  failDestroyAttempts: number = 0;
  createGate: Promise<void> | undefined = undefined;
}

class RecordingConnectionProvider implements VpnConnectionProvider {
  readonly events: Array<string>;
  readonly behavior: RecordingConnectionBehavior;
  private nextFd: number = 41;

  constructor(
    events: Array<string>,
    behavior: RecordingConnectionBehavior =
      new RecordingConnectionBehavior()
  ) {
    this.events = events;
    this.behavior = behavior;
  }

  createConnection(): VpnConnectionAdapter {
    this.events.push('vpn:allocate');
    if (this.behavior.failAllocate) {
      throw new Error('synthetic VPN provider failure');
    }
    const connection: RecordingConnection =
      new RecordingConnection(
        this.events,
        this.nextFd,
        this.behavior);
    this.nextFd += 1;
    return connection;
  }
}

class InMemorySecureStore implements SecureStore {
  private value: Uint8Array | undefined = undefined;
  failWrites: boolean = false;

  isAvailable(): boolean {
    return true;
  }

  async listKeys(): Promise<string[]> {
    return this.value === undefined ? [] : ['state'];
  }

  async readState(key: string): Promise<Uint8Array> {
    if (this.value === undefined) {
      throw new SecureStoreError(
        SecureStoreErrorCode.Missing,
        'missing');
    }
    return InMemorySecureStore.copy(this.value);
  }

  async writeState(key: string, value: Uint8Array): Promise<void> {
    if (this.failWrites) {
      throw new SecureStoreError(
        SecureStoreErrorCode.HuksUnavailable,
        'synthetic secure store failure');
    }
    this.value = InMemorySecureStore.copy(value);
  }

  async deleteState(key: string): Promise<void> {
    this.value = undefined;
  }

  async atomicReplace(
    key: string,
    expectedValue: Uint8Array,
    replacement: Uint8Array
  ): Promise<void> {
    this.value = InMemorySecureStore.copy(replacement);
  }

  async resetState(key: string): Promise<void> {
    this.value = undefined;
  }

  set(key: string, value: Uint8Array): Promise<void> {
    return this.writeState(key, value);
  }

  get(key: string): Promise<Uint8Array> {
    return this.readState(key);
  }

  remove(key: string): Promise<void> {
    return this.deleteState(key);
  }

  private static copy(value: Uint8Array): Uint8Array {
    const copied: Uint8Array = new Uint8Array(value.length);
    copied.set(value);
    return copied;
  }
}

class PlatformReply {
  readonly code: number;
  readonly value: Uint8Array;

  constructor(code: number, value: Uint8Array) {
    this.code = code;
    this.value = value;
  }
}

interface WantRunningWire {
  WantRunning?: boolean;
  WantRunningSet?: boolean;
}

class RecordingEngine implements ProductionEngineBridge {
  readonly events: Array<string>;
  private eventHandler: EngineEventHandler | undefined = undefined;
  private platformHandler: PlatformRequestHandler | undefined = undefined;
  private pendingId: string = '';
  private pendingType: string = '';
  private pendingResolver:
    ((reply: PlatformReply) => void) | undefined = undefined;
  private nextRequest: number = 1;
  private nextGeneration: number = 1;
  emitInitialPlatformRequests: boolean = false;
  rejectAttachAfterAdoption: boolean = false;
  expirePlatformCompletions: boolean = false;
  latestPhysicalNetwork:
    EnginePhysicalNetworkSnapshot | undefined = undefined;
  networkChangeGate: Promise<void> | undefined = undefined;

  constructor(events: Array<string>) {
    this.events = events;
  }

  async create(stateDirectory: string): Promise<number> {
    this.events.push('engine:create');
    const generation: number = this.nextGeneration;
    this.nextGeneration += 1;
    return generation;
  }

  async start(generation: number): Promise<void> {
    this.events.push('engine:start');
    if (!this.emitInitialPlatformRequests) {
      return;
    }
    const protect: PlatformReply =
      await this.dispatch({
        id: '',
        generation: generation,
        type: 'protectSocket',
        socketFd: 17,
        key: '',
        value: new Uint8Array(0),
        routerConfig: new Uint8Array(0),
        dnsConfig: new Uint8Array(0)
      });
    if (protect.code !== EngineResultCode.Ok) {
      throw new Error('synthetic protect rejection');
    }
    const reconfigure: PlatformReply =
      await this.dispatch({
        id: '',
        generation: generation,
        type: 'vpnReconfigure',
        socketFd: -1,
        key: '',
        value: new Uint8Array(0),
        routerConfig: RecordingEngine.utf8(JSON.stringify({
          schema: 1,
          active: true,
          localAddrs: ['100.64.1.2/32'],
          routes: ['100.64.0.0/10'],
          mtu: 1280
        })),
        dnsConfig: RecordingEngine.utf8(JSON.stringify({
          schema: 1,
          active: true,
          nameservers: ['100.100.100.100']
        }))
      });
    if (reconfigure.code !== EngineResultCode.Ok) {
      throw new Error('synthetic reconfigure rejection');
    }
  }

  async requestActiveReconfigure(generation: number): Promise<number> {
    const reply: PlatformReply =
      await this.dispatch({
        id: '',
        generation: generation,
        type: 'vpnReconfigure',
        socketFd: -1,
        key: '',
        value: new Uint8Array(0),
        routerConfig: RecordingEngine.utf8(JSON.stringify({
          schema: 1,
          active: true,
          localAddrs: ['100.64.1.2/32'],
          routes: ['0.0.0.0/0'],
          mtu: 1280
        })),
        dnsConfig: RecordingEngine.utf8(JSON.stringify({
          schema: 1,
          active: true,
          nameservers: ['100.100.100.100']
        }))
      });
    return reply.code;
  }

  async requestProtectedSocket(
    generation: number,
    socketFd: number
  ): Promise<number> {
    const reply: PlatformReply =
      await this.dispatch({
        id: '',
        generation: generation,
        type: 'protectSocket',
        socketFd: socketFd,
        key: '',
        value: new Uint8Array(0),
        routerConfig: new Uint8Array(0),
        dnsConfig: new Uint8Array(0)
      });
    return reply.code;
  }

  async requestSecureStoreSet(
    generation: number,
    key: string,
    value: Uint8Array
  ): Promise<number> {
    const reply: PlatformReply =
      await this.dispatch({
        id: '',
        generation: generation,
        type: 'secureStoreSet',
        socketFd: -1,
        key: key,
        value: value,
        routerConfig: new Uint8Array(0),
        dnsConfig: new Uint8Array(0)
      });
    return reply.code;
  }

  async setPlatformReady(
    generation: number,
    ready: boolean
  ): Promise<void> {
    this.events.push('engine:ready:' + ready.toString());
  }

  async attachTun(
    generation: number,
    tunFd: number,
    mtu: number
  ): Promise<void> {
    this.events.push('engine:attach:' + tunFd.toString());
    if (this.rejectAttachAfterAdoption) {
      throw new Error('synthetic attach completion rejection');
    }
  }

  async detachTun(generation: number): Promise<void> {
    this.events.push('engine:detach');
  }

  async localApi(
    generation: number,
    method: string,
    path: string,
    body: Uint8Array,
    timeoutMs: number
  ): Promise<EngineLocalApiResponse> {
    this.events.push('engine:localapi');
    return {
      statusCode: 204,
      contentType: '',
      body: new Uint8Array(0)
    };
  }

  async watchNotifications(
    generation: number,
    enabled: boolean
  ): Promise<void> {
    this.events.push('engine:watch:' + enabled.toString());
  }

  async networkChanged(
    generation: number,
    snapshot: EnginePhysicalNetworkSnapshot
  ): Promise<void> {
    this.events.push('engine:network:begin');
    this.latestPhysicalNetwork = {
      available: snapshot.available,
      defaultRouteInterface: snapshot.defaultRouteInterface,
      dnsServers: snapshot.dnsServers.slice()
    };
    const gate: Promise<void> | undefined = this.networkChangeGate;
    if (gate !== undefined) {
      await gate;
    }
    this.events.push('engine:network:end');
  }

  async stop(generation: number): Promise<void> {
    this.events.push('engine:stop');
  }

  async destroy(generation: number): Promise<void> {
    this.events.push('engine:destroy');
  }

  registerEventHandler(handler: EngineEventHandler): void {
    this.events.push('handler:event');
    this.eventHandler = handler;
  }

  emitEvent(event: EngineEvent): void {
    const handler: EngineEventHandler | undefined =
      this.eventHandler;
    if (handler === undefined) {
      throw new Error('event handler missing');
    }
    handler(event);
  }

  registerPlatformRequestHandler(
    handler: PlatformRequestHandler
  ): void {
    this.events.push('handler:platform');
    this.platformHandler = handler;
  }

  completePlatformRequest(
    id: string,
    resultCode: number,
    value?: Uint8Array
  ): boolean {
    if (id !== this.pendingId ||
      this.pendingResolver === undefined) {
      return false;
    }
    const resolver: (reply: PlatformReply) => void =
      this.pendingResolver;
    const pendingType: string = this.pendingType;
    this.pendingResolver = undefined;
    this.pendingId = '';
    this.pendingType = '';
    if (this.expirePlatformCompletions &&
      pendingType === 'vpnReconfigure') {
      this.events.push('platform:expired');
      resolver(new PlatformReply(
        EngineResultCode.Timeout,
        new Uint8Array(0)));
      return false;
    }
    this.events.push('platform:complete:' + resultCode.toString());
    resolver(new PlatformReply(
      resultCode,
      value ?? new Uint8Array(0)));
    return true;
  }

  private dispatch(request: PlatformRequest): Promise<PlatformReply> {
    const handler: PlatformRequestHandler | undefined =
      this.platformHandler;
    if (handler === undefined) {
      return Promise.reject(new Error('handler missing'));
    }
    const requestId: string =
      'request-' + this.nextRequest.toString();
    this.nextRequest += 1;
    const dispatched: PlatformRequest = {
      id: requestId,
      generation: request.generation,
      type: request.type,
      socketFd: request.socketFd,
      key: request.key,
      value: request.value,
      routerConfig: request.routerConfig,
      dnsConfig: request.dnsConfig
    };
    return new Promise<PlatformReply>(
      (resolve: (reply: PlatformReply) => void): void => {
        this.pendingId = requestId;
        this.pendingType = request.type;
        this.pendingResolver = resolve;
        handler(dispatched);
      });
  }

  private static utf8(value: string): Uint8Array {
    return new TextEncoder().encode(value);
  }
}

class ProfileAwareRecordingEngine extends RecordingEngine {
  readonly localApiRequests: string[] = [];
  failWantRunningPause: boolean = false;
  private wantRunningValue: boolean = true;

  async localApi(
    generation: number,
    method: string,
    path: string,
    body: Uint8Array,
    timeoutMs: number
  ): Promise<EngineLocalApiResponse> {
    this.events.push('engine:localapi');
    this.localApiRequests.push(method + ':' + path);
    if (path === '/localapi/v0/start') {
      return {
        statusCode: 204,
        contentType: '',
        body: new Uint8Array(0)
      };
    }
    if (path === '/localapi/v0/status') {
      return ProfileAwareRecordingEngine.jsonResponse(
        '{"BackendState":"' +
          (this.wantRunningValue ? 'Running' : 'Stopped') +
          '","HaveNodeKey":true,' +
          '"TailscaleIPs":["100.64.0.1"],"Health":[],"Peer":{}}');
    }
    if (path === '/localapi/v0/prefs') {
      if (method === 'PATCH' && body.length > 0) {
        const masked: WantRunningWire = JSON.parse(
          new TextDecoder().decode(body));
        if (masked.WantRunningSet === true) {
          const requestedWantRunning: boolean =
            masked.WantRunning === true;
          if (!requestedWantRunning &&
            this.failWantRunningPause) {
            throw new Error(
              'synthetic WantRunning pause persistence failure');
          }
          this.wantRunningValue = requestedWantRunning;
          if (this.wantRunningValue) {
            await this.requestActiveReconfigure(generation);
          }
        }
      }
      return ProfileAwareRecordingEngine.jsonResponse(
        '{"ControlURL":"https://controlplane.tailscale.com",' +
          '"WantRunning":' + this.wantRunningValue.toString() +
          ',"LoggedOut":false,"CorpDNS":true,' +
          '"ExitNodeID":"","ExitNodeAllowLANAccess":false}');
    }
    if (path === '/localapi/v0/profiles/current') {
      return ProfileAwareRecordingEngine.jsonResponse(
        ProfileAwareRecordingEngine.profileJson('a001', 'Alice'));
    }
    if (path === '/localapi/v0/profiles/') {
      return ProfileAwareRecordingEngine.jsonResponse(
        '[' +
          ProfileAwareRecordingEngine.profileJson('a001', 'Alice') +
          ',' +
          ProfileAwareRecordingEngine.profileJson('b002', 'Bob') +
          ']');
    }
    return {
      statusCode: 204,
      contentType: '',
      body: new Uint8Array(0)
    };
  }

  private static jsonResponse(value: string): EngineLocalApiResponse {
    return {
      statusCode: 200,
      contentType: 'application/json; charset=utf-8',
      body: new TextEncoder().encode(value)
    };
  }

  private static profileJson(id: string, name: string): string {
    return '{"ID":"' + id + '","Name":"' + name + '",' +
      '"NetworkProfile":{"DomainName":"example.ts.net"},' +
      '"UserProfile":{"ID":1,"LoginName":"' +
      name.toLowerCase() + '@example.com"},' +
      '"NodeID":"node-' + id + '",' +
      '"ControlURL":"https://controlplane.tailscale.com"}';
  }
}

class RecordingNetworkMonitor implements ProductionNetworkMonitor {
  private readonly events: Array<string>;
  private readonly sink: NetworkChangeSink;
  private running: boolean = false;

  constructor(events: Array<string>, sink: NetworkChangeSink) {
    this.events = events;
    this.sink = sink;
  }

  async start(): Promise<void> {
    this.events.push('network:start');
    this.running = true;
    this.sink.networkChanged(NetworkSnapshot.offline(1));
  }

  async stop(): Promise<void> {
    this.events.push('network:stop');
    this.running = false;
  }

  isRunning(): boolean {
    return this.running;
  }
}

class RecordingNetworkFactory implements ProductionNetworkMonitorFactory {
  private readonly events: Array<string>;

  constructor(events: Array<string>) {
    this.events = events;
  }

  create(sink: NetworkChangeSink): ProductionNetworkMonitor {
    return new RecordingNetworkMonitor(this.events, sink);
  }
}

function text(value: string): Uint8Array {
  return new TextEncoder().encode(value);
}

function activeRouter(routes: Array<string>): Uint8Array {
  return text(JSON.stringify({
    schema: 1,
    active: true,
    localAddrs: ['100.64.1.2/32'],
    routes: routes,
    mtu: 1280
  }));
}

function activeDns(): Uint8Array {
  return text(JSON.stringify({
    schema: 1,
    active: true,
    nameservers: ['100.100.100.100']
  }));
}

function countEvent(events: Array<string>, expected: string): number {
  let count: number = 0;
  for (let index: number = 0; index < events.length; index += 1) {
    if (events[index] === expected) {
      count += 1;
    }
  }
  return count;
}

export default function productionIntegrationTest(): void {
  describe('ProductionIntegration', () => {
    it('exposesTheVpnExtensionProductionFactory', 0, () => {
      expect(HarmonyProductionFactory !== undefined).assertTrue();
    });

    it('rebindsProcessHandlersAfterThePreviousOwnerStops',
      0, () => {
        const registry: RebindableNativeHandlerRegistry =
          new RebindableNativeHandlerRegistry();
        const firstOwner: number = registry.allocateOwner();
        const secondOwner: number = registry.allocateOwner();
        let eventRegistrations: number = 0;
        let platformRegistrations: number = 0;
        let eventForwarder: EngineEventHandler | undefined = undefined;
        let platformForwarder:
          PlatformRequestHandler | undefined = undefined;
        const deliveries: Array<string> = [];

        registry.bindEventHandler(
          firstOwner,
          (): void => {
            deliveries.push('event:first');
          },
          (forwarder: EngineEventHandler): void => {
            eventRegistrations += 1;
            eventForwarder = forwarder;
          });
        registry.bindPlatformHandler(
          firstOwner,
          (): void => {
            deliveries.push('platform:first');
          },
          (forwarder: PlatformRequestHandler): void => {
            platformRegistrations += 1;
            platformForwarder = forwarder;
          });
        registry.beginCreate(firstOwner);
        let activeRebindRejected: boolean = false;
        try {
          registry.bindEventHandler(
            secondOwner,
            (): void => {
            },
            (): void => {
            });
        } catch (error) {
          activeRebindRejected = true;
        }
        expect(activeRebindRejected).assertTrue();

        const activeEventForwarder: EngineEventHandler | undefined =
          eventForwarder;
        const activePlatformForwarder:
          PlatformRequestHandler | undefined = platformForwarder;
        if (activeEventForwarder === undefined ||
          activePlatformForwarder === undefined) {
          throw new Error('synthetic native forwarders were not registered');
        }
        const event: EngineEvent = {
          generation: 2,
          type: 'stateChanged',
          logLevel: 0,
          message: '',
          payload: new Uint8Array(0)
        };
        const request: PlatformRequest = {
          id: 'forwarded',
          generation: 2,
          type: 'protectSocket',
          socketFd: 1,
          key: '',
          value: new Uint8Array(0),
          routerConfig: new Uint8Array(0),
          dnsConfig: new Uint8Array(0)
        };

        registry.releaseOwner(firstOwner);
        activeEventForwarder(event);
        activePlatformForwarder(request);
        expect(deliveries.length).assertEqual(0);

        registry.bindEventHandler(
          secondOwner,
          (): void => {
            deliveries.push('event:second');
          },
          (): void => {
            eventRegistrations += 1;
          });
        registry.bindPlatformHandler(
          secondOwner,
          (): void => {
            deliveries.push('platform:second');
          },
          (): void => {
            platformRegistrations += 1;
          });
        registry.beginCreate(secondOwner);
        activeEventForwarder(event);
        activePlatformForwarder(request);
        expect(eventRegistrations).assertEqual(1);
        expect(platformRegistrations).assertEqual(1);
        expect(deliveries[0]).assertEqual('event:second');
        expect(deliveries[1]).assertEqual('platform:second');
      });

    it('primesProtectionAndDefersTunAttachUntilEngineStartReturns',
      0, async () => {
        const events: Array<string> = [];
        const engine: RecordingEngine = new RecordingEngine(events);
        engine.emitInitialPlatformRequests = true;
        const broker: PlatformVpnBroker =
          new PlatformVpnBroker(
            new RecordingConnectionProvider(events),
            engine);
        const coordinator: TailscaleApplicationCoordinator =
          new TailscaleApplicationCoordinator(
            engine,
            broker,
            new SecureStorePlatformService(
              new InMemorySecureStore()),
            new RecordingNetworkFactory(events),
            new AuthBrowserLauncher(
              new RecordingLinkOpener(events)),
            new FixedClock());

        expect((await coordinator.initialize('/private/state')).accepted)
          .assertTrue();
        expect(coordinator.snapshot().lifecycle)
          .assertEqual(ProductionLifecyclePhase.Ready);
        expect(events.indexOf('handler:event'))
          .assertLess(events.indexOf('engine:create'));
        expect(events.indexOf('handler:platform'))
          .assertLess(events.indexOf('engine:create'));
        expect(events.indexOf('vpn:allocate'))
          .assertLess(events.indexOf('engine:create'));
        expect(events.indexOf('engine:ready:true'))
          .assertLess(events.indexOf('engine:start'));
        expect(events.indexOf('vpn:protect:17'))
          .assertLess(events.indexOf('vpn:create'));
        expect(events.indexOf('platform:complete:0'))
          .assertLess(events.indexOf('engine:attach:41'));
        expect(events.indexOf('engine:attach:41'))
          .assertLess(events.indexOf('engine:watch:true'));
        expect(events.indexOf('engine:watch:true'))
          .assertLess(events.indexOf('network:start'));
      });

    it('doesNotClaimVpnAuthorizationWhenProviderFailsBeforeTun',
      0, async () => {
        const events: Array<string> = [];
        const behavior: RecordingConnectionBehavior =
          new RecordingConnectionBehavior();
        behavior.failAllocate = true;
        const engine: RecordingEngine = new RecordingEngine(events);
        const coordinator: TailscaleApplicationCoordinator =
          new TailscaleApplicationCoordinator(
            engine,
            new PlatformVpnBroker(
              new RecordingConnectionProvider(events, behavior),
              engine),
            new SecureStorePlatformService(
              new InMemorySecureStore()),
            new RecordingNetworkFactory(events),
            new AuthBrowserLauncher(
              new RecordingLinkOpener(events)),
            new FixedClock());

        expect((await coordinator.initialize('/private/state')).accepted)
          .assertFalse();
        expect(coordinator.snapshot().lifecycle)
          .assertEqual(ProductionLifecyclePhase.FailedClosed);
        expect(coordinator.snapshot().vpn.tunFd).assertEqual(-1);
        expect(coordinator.snapshot().application.vpn.authorizationGranted)
          .assertFalse();
      });

    it('rejectsApi21ProfileMutationBeforeLocalApiActivation',
      0, async () => {
        const events: Array<string> = [];
        const engine: ProfileAwareRecordingEngine =
          new ProfileAwareRecordingEngine(events);
        engine.emitInitialPlatformRequests = true;
        const coordinator: TailscaleApplicationCoordinator =
          new TailscaleApplicationCoordinator(
            engine,
            new PlatformVpnBroker(
              new RecordingConnectionProvider(events),
              engine),
            new SecureStorePlatformService(
              new InMemorySecureStore()),
            new RecordingNetworkFactory(events),
            new AuthBrowserLauncher(
              new RecordingLinkOpener(events)),
            new FixedClock());

        expect((await coordinator.initialize('/private/state')).accepted)
          .assertTrue();
        expect((await coordinator.recoverSavedProfile()).accepted)
          .assertTrue();
        const switched: ProductionCoordinatorResult =
          await coordinator.switchProfile('b002');

        expect(switched.accepted).assertFalse();
        expect(switched.detail).assertContain('disconnect');
        expect(engine.localApiRequests.includes(
          'POST:/localapi/v0/profiles/b002')).assertFalse();
        expect((await coordinator.stop()).accepted).assertTrue();
        expect(coordinator.snapshot().application.engine.state)
          .assertEqual(EngineState.Stopped);
      });

    it('reconnectsAfterAnExplicitApi21Disconnect',
      0, async () => {
        const events: Array<string> = [];
        const engine: ProfileAwareRecordingEngine =
          new ProfileAwareRecordingEngine(events);
        engine.emitInitialPlatformRequests = true;
        const broker: PlatformVpnBroker =
          new PlatformVpnBroker(
            new RecordingConnectionProvider(events),
            engine);
        const coordinator: TailscaleApplicationCoordinator =
          new TailscaleApplicationCoordinator(
            engine,
            broker,
            new SecureStorePlatformService(
              new InMemorySecureStore()),
            new RecordingNetworkFactory(events),
            new AuthBrowserLauncher(
              new RecordingLinkOpener(events)),
            new FixedClock());

        expect((await coordinator.initialize('/private/state')).accepted)
          .assertTrue();
        expect((await coordinator.recoverSavedProfile()).accepted)
          .assertTrue();
        expect((await coordinator.disconnectTailnet()).accepted)
          .assertTrue();
        expect(broker.snapshot().phase)
          .assertEqual(PlatformVpnPhase.ProtectionReady);
        expect(coordinator.snapshot().application.authentication.state)
          .assertEqual(AuthenticationState.SignedIn);

        expect((await coordinator.connectTailnet()).accepted)
          .assertTrue();
        expect(broker.snapshot().phase)
          .assertEqual(PlatformVpnPhase.Running);
        expect(coordinator.snapshot().application.authentication.state)
          .assertEqual(AuthenticationState.Running);
        await coordinator.stop();
      });

    it('failsClosedVpnRoleWhenReauthPauseCannotBePersisted',
      0, async () => {
        const events: Array<string> = [];
        const engine: ProfileAwareRecordingEngine =
          new ProfileAwareRecordingEngine(events);
        engine.emitInitialPlatformRequests = true;
        const coordinator: TailscaleApplicationCoordinator =
          new TailscaleApplicationCoordinator(
            engine,
            new PlatformVpnBroker(
              new RecordingConnectionProvider(events),
              engine),
            new SecureStorePlatformService(
              new InMemorySecureStore()),
            new RecordingNetworkFactory(events),
            new AuthBrowserLauncher(
              new RecordingLinkOpener(events)),
            new FixedClock());

        expect((await coordinator.initialize('/private/state')).accepted)
          .assertTrue();
        expect((await coordinator.recoverSavedProfile()).accepted)
          .assertTrue();
        coordinator.setForeground(true);
        engine.failWantRunningPause = true;
        events.splice(0, events.length);

        engine.emitEvent({
          generation: coordinator.snapshot().engineGeneration,
          type: 'stateChanged',
          logLevel: 0,
          message: '',
          payload: text(
            '{"schema":1,"generation":1,"type":"BrowseToURL",' +
              '"url":"https://login.tailscale.com/a/reauth"}')
        });
        await new Promise<void>((resolve: () => void): void => {
          setTimeout(resolve, 0);
        });

        expect(coordinator.snapshot().application.authentication.state)
          .assertEqual(AuthenticationState.Error);
        expect(coordinator.snapshot().lifecycle)
          .assertEqual(ProductionLifecyclePhase.FailedClosed);
        expect(coordinator.snapshot().application.vpn.failClosed)
          .assertTrue();
        expect(events.indexOf('browser:open')).assertEqual(-1);
        expect(events.indexOf('engine:stop') >= 0).assertTrue();
        expect(events.indexOf('engine:destroy') >= 0).assertTrue();
        expect(events.indexOf('vpn:destroy')).assertEqual(-1);

        engine.failWantRunningPause = false;
        expect((await coordinator.stop()).accepted).assertTrue();
      });

    it('keepsAuthenticationRoleInErrorWhenReauthPauseCannotPersist',
      0, async () => {
        const events: Array<string> = [];
        const engine: ProfileAwareRecordingEngine =
          new ProfileAwareRecordingEngine(events);
        const coordinator: TailscaleApplicationCoordinator =
          new TailscaleApplicationCoordinator(
            engine,
            new PlatformVpnBroker(
              new RecordingConnectionProvider(events),
              engine),
            new SecureStorePlatformService(
              new InMemorySecureStore()),
            new RecordingNetworkFactory(events),
            new AuthBrowserLauncher(
              new RecordingLinkOpener(events)),
            new FixedClock(),
            undefined,
            ProductionCoordinatorRole.Authentication);

        expect((await coordinator.initialize('/private/state')).accepted)
          .assertTrue();
        expect((await coordinator.recoverSavedProfile()).accepted)
          .assertTrue();
        coordinator.setForeground(true);
        engine.failWantRunningPause = true;
        events.splice(0, events.length);

        engine.emitEvent({
          generation: coordinator.snapshot().engineGeneration,
          type: 'stateChanged',
          logLevel: 0,
          message: '',
          payload: text(
            '{"schema":1,"generation":1,"type":"BrowseToURL",' +
              '"url":"https://login.tailscale.com/a/reauth"}')
        });
        await new Promise<void>((resolve: () => void): void => {
          setTimeout(resolve, 0);
        });

        expect(coordinator.snapshot().application.authentication.state)
          .assertEqual(AuthenticationState.Error);
        expect(coordinator.snapshot().lifecycle)
          .assertEqual(ProductionLifecyclePhase.Ready);
        expect(events.indexOf('browser:open')).assertEqual(-1);
        expect(events.indexOf('engine:stop')).assertEqual(-1);
        expect(events.indexOf('engine:destroy')).assertEqual(-1);

        engine.failWantRunningPause = false;
        expect((await coordinator.stop()).accepted).assertTrue();
      });

    it('releasesAuthenticationEngineBeforeVpnHandoff',
      0, async () => {
        const events: Array<string> = [];
        const engine: ProfileAwareRecordingEngine =
          new ProfileAwareRecordingEngine(events);
        const coordinator: TailscaleApplicationCoordinator =
          new TailscaleApplicationCoordinator(
            engine,
            new PlatformVpnBroker(
              new RecordingConnectionProvider(events),
              engine),
            new SecureStorePlatformService(
              new InMemorySecureStore()),
            new RecordingNetworkFactory(events),
            new AuthBrowserLauncher(
              new RecordingLinkOpener(events)),
            new FixedClock(),
            undefined,
            ProductionCoordinatorRole.Authentication);

        expect((await coordinator.initialize('/private/state')).accepted)
          .assertTrue();
        expect((await coordinator.recoverSavedProfile()).accepted)
          .assertTrue();
        expect(coordinator.snapshot().application.authentication.state)
          .assertEqual(AuthenticationState.SignedIn);
        expect(coordinator.snapshot().application.vpn.authorizationGranted)
          .assertFalse();
        expect(coordinator.snapshot().application.vpn.socketProtectionReady)
          .assertFalse();
        expect(events.includes('vpn:create')).assertFalse();
        expect((await coordinator.connectTailnet()).accepted)
          .assertFalse();

        const handoff: ProductionCoordinatorResult =
          await coordinator.prepareVpnHandoff();
        expect(handoff.accepted).assertTrue();
        expect(coordinator.snapshot().lifecycle)
          .assertEqual(ProductionLifecyclePhase.Stopped);
        expect(events.indexOf('engine:watch:false'))
          .assertLess(events.indexOf('engine:ready:false'));
        expect(events.indexOf('engine:ready:false'))
          .assertLess(events.indexOf('engine:stop'));
        expect(events.indexOf('engine:stop'))
          .assertLess(events.indexOf('engine:destroy'));
      });

    it('flushesAVpnReconfigureFromABackgroundGoCallback',
      0, async () => {
        const events: Array<string> = [];
        const engine: RecordingEngine = new RecordingEngine(events);
        const coordinator: TailscaleApplicationCoordinator =
          new TailscaleApplicationCoordinator(
            engine,
            new PlatformVpnBroker(
              new RecordingConnectionProvider(events),
              engine),
            new SecureStorePlatformService(
              new InMemorySecureStore()),
            new RecordingNetworkFactory(events),
            new AuthBrowserLauncher(
              new RecordingLinkOpener(events)),
            new FixedClock());
        expect((await coordinator.initialize('/private/state')).accepted)
          .assertTrue();
        events.splice(0, events.length);

        expect(await engine.requestActiveReconfigure(1))
          .assertEqual(EngineResultCode.Ok);
        await new Promise<void>((resolve: () => void): void => {
          setTimeout(resolve, 0);
        });

        expect(events.indexOf('vpn:create') >= 0).assertTrue();
        expect(events.indexOf('engine:attach:41') >= 0).assertTrue();
        expect(coordinator.snapshot().vpn.engineTunAttached).assertTrue();
        await coordinator.stop();
      });

    it('tearsDownAfterALateSocketProtectionFailure',
      0, async () => {
        const events: Array<string> = [];
        const behavior: RecordingConnectionBehavior =
          new RecordingConnectionBehavior();
        const engine: RecordingEngine = new RecordingEngine(events);
        engine.emitInitialPlatformRequests = true;
        const coordinator: TailscaleApplicationCoordinator =
          new TailscaleApplicationCoordinator(
            engine,
            new PlatformVpnBroker(
              new RecordingConnectionProvider(events, behavior),
              engine),
            new SecureStorePlatformService(
              new InMemorySecureStore()),
            new RecordingNetworkFactory(events),
            new AuthBrowserLauncher(
              new RecordingLinkOpener(events)),
            new FixedClock());
        expect((await coordinator.initialize('/private/state')).accepted)
          .assertTrue();
        events.splice(0, events.length);
        behavior.failProtect = true;

        expect(await engine.requestProtectedSocket(1, 99))
          .assertEqual(EngineResultCode.SystemError);
        await new Promise<void>((resolve: () => void): void => {
          setTimeout(resolve, 0);
        });

        expect(coordinator.snapshot().lifecycle)
          .assertEqual(ProductionLifecyclePhase.FailedClosed);
        expect(events.indexOf('engine:ready:false') >= 0).assertTrue();
        expect(events.indexOf('engine:stop') >= 0).assertTrue();
        expect(events.indexOf('engine:destroy') >= 0).assertTrue();
        expect(events.indexOf('vpn:destroy')).assertEqual(-1);
        expect((await coordinator.stop()).accepted).assertTrue();
      });

    it('tearsDownAfterALateSecureStateFailure',
      0, async () => {
        const events: Array<string> = [];
        const store: InMemorySecureStore = new InMemorySecureStore();
        const engine: RecordingEngine = new RecordingEngine(events);
        engine.emitInitialPlatformRequests = true;
        const coordinator: TailscaleApplicationCoordinator =
          new TailscaleApplicationCoordinator(
            engine,
            new PlatformVpnBroker(
              new RecordingConnectionProvider(events),
              engine),
            new SecureStorePlatformService(store),
            new RecordingNetworkFactory(events),
            new AuthBrowserLauncher(
              new RecordingLinkOpener(events)),
            new FixedClock());
        expect((await coordinator.initialize('/private/state')).accepted)
          .assertTrue();
        events.splice(0, events.length);
        store.failWrites = true;

        expect(await engine.requestSecureStoreSet(
          1,
          'state',
          text('identity')))
          .assertEqual(EngineResultCode.SecureStoreError);
        await new Promise<void>((resolve: () => void): void => {
          setTimeout(resolve, 0);
        });

        expect(coordinator.snapshot().lifecycle)
          .assertEqual(ProductionLifecyclePhase.FailedClosed);
        expect(events.indexOf('engine:ready:false') >= 0).assertTrue();
        expect(events.indexOf('engine:stop') >= 0).assertTrue();
        expect(events.indexOf('engine:destroy') >= 0).assertTrue();
        expect(events.indexOf('vpn:destroy')).assertEqual(-1);
        expect((await coordinator.stop()).accepted).assertTrue();
      });

    it('waitsForInitialPhysicalDnsPropagationBeforeReadyAndLogin',
      0, async () => {
        const events: Array<string> = [];
        const engine: RecordingEngine = new RecordingEngine(events);
        let releaseNetworkChange: (() => void) | undefined = undefined;
        engine.networkChangeGate =
          new Promise<void>((resolve: () => void): void => {
            releaseNetworkChange = resolve;
          });
        const coordinator: TailscaleApplicationCoordinator =
          new TailscaleApplicationCoordinator(
            engine,
            new PlatformVpnBroker(
              new RecordingConnectionProvider(events),
              engine),
            new SecureStorePlatformService(
              new InMemorySecureStore()),
            new RecordingNetworkFactory(events),
            new AuthBrowserLauncher(
              new RecordingLinkOpener(events)),
            new FixedClock());
        let initializationSettled: boolean = false;
        const initialization: Promise<ProductionCoordinatorResult> =
          coordinator.initialize('/private/state');
        initialization.then((): void => {
          initializationSettled = true;
        });
        await new Promise<void>((resolve: () => void): void => {
          setTimeout(resolve, 0);
        });

        expect(events.indexOf('engine:network:begin') >= 0).assertTrue();
        expect(events.indexOf('engine:network:end')).assertEqual(-1);
        expect(initializationSettled).assertFalse();
        expect(coordinator.snapshot().lifecycle)
          .assertEqual(ProductionLifecyclePhase.StartingEngine);
        const release: (() => void) | undefined = releaseNetworkChange;
        if (release === undefined) {
          throw new Error('initial network propagation gate was not installed');
        }
        release();

        expect((await initialization).accepted).assertTrue();
        expect(coordinator.snapshot().lifecycle)
          .assertEqual(ProductionLifecyclePhase.Ready);
        engine.networkChangeGate = undefined;
        await coordinator.startFirstLogin();
        expect(events.indexOf('engine:network:end'))
          .assertLess(events.indexOf('engine:localapi'));
        await coordinator.stop();
      });

    it('failsClosedWhenVpnCreationFinishesAfterTheNativeDeadline',
      0, async () => {
        const events: Array<string> = [];
        const engine: RecordingEngine = new RecordingEngine(events);
        engine.emitInitialPlatformRequests = true;
        engine.expirePlatformCompletions = true;
        const coordinator: TailscaleApplicationCoordinator =
          new TailscaleApplicationCoordinator(
            engine,
            new PlatformVpnBroker(
              new RecordingConnectionProvider(events),
              engine),
            new SecureStorePlatformService(
              new InMemorySecureStore()),
            new RecordingNetworkFactory(events),
            new AuthBrowserLauncher(
              new RecordingLinkOpener(events)),
            new FixedClock());

        expect((await coordinator.initialize('/private/state')).accepted)
          .assertFalse();
        await new Promise<void>((resolve: () => void): void => {
          setTimeout(resolve, 0);
        });
        expect(coordinator.snapshot().lifecycle)
          .assertEqual(ProductionLifecyclePhase.FailedClosed);
        expect(coordinator.snapshot().vpn.failureCode)
          .assertEqual(PlatformVpnFailureCode.PlatformRequestExpired);
        expect(events.indexOf('engine:attach:41')).assertEqual(-1);
        expect(events.indexOf('engine:ready:false') >= 0).assertTrue();
        expect(events.indexOf('engine:destroy') >= 0).assertTrue();
        expect(events.indexOf('vpn:destroy')).assertEqual(-1);

        expect((await coordinator.stop()).accepted).assertTrue();
        expect(events.indexOf('vpn:destroy') >= 0).assertTrue();
      });

    it('letsConcurrentStopOwnCleanupAfterALateVpnExpiry',
      0, async () => {
        const events: Array<string> = [];
        const behavior: RecordingConnectionBehavior =
          new RecordingConnectionBehavior();
        const engine: RecordingEngine = new RecordingEngine(events);
        const coordinator: TailscaleApplicationCoordinator =
          new TailscaleApplicationCoordinator(
            engine,
            new PlatformVpnBroker(
              new RecordingConnectionProvider(events, behavior),
              engine),
            new SecureStorePlatformService(
              new InMemorySecureStore()),
            new RecordingNetworkFactory(events),
            new AuthBrowserLauncher(
              new RecordingLinkOpener(events)),
            new FixedClock());
        await coordinator.initialize('/private/state');
        engine.expirePlatformCompletions = true;
        let releaseCreate: (() => void) | undefined = undefined;
        behavior.createGate =
          new Promise<void>((resolve: () => void): void => {
            releaseCreate = resolve;
          });

        const request: Promise<number> =
          engine.requestActiveReconfigure(1);
        await Promise.resolve();
        expect(events.indexOf('vpn:create') >= 0).assertTrue();
        const stopped: Promise<ProductionCoordinatorResult> =
          coordinator.stop();
        await new Promise<void>((resolve: () => void): void => {
          setTimeout(resolve, 0);
        });
        expect(coordinator.snapshot().lifecycle)
          .assertEqual(ProductionLifecyclePhase.Stopping);
        const release: (() => void) | undefined = releaseCreate;
        if (release === undefined) {
          throw new Error('synthetic VPN create gate was not installed');
        }
        release();

        expect(await request).assertEqual(EngineResultCode.Timeout);
        expect((await stopped).accepted).assertTrue();
        await new Promise<void>((resolve: () => void): void => {
          setTimeout(resolve, 0);
        });
        expect(coordinator.snapshot().lifecycle)
          .assertEqual(ProductionLifecyclePhase.Stopped);
        expect(countEvent(events, 'vpn:destroy')).assertEqual(1);
        expect(countEvent(events, 'engine:destroy')).assertEqual(1);
      });

    it('forwardsPhysicalInterfaceAndDnsSnapshotToTheEngine',
      0, async () => {
        const events: Array<string> = [];
        const engine: RecordingEngine = new RecordingEngine(events);
        const coordinator: TailscaleApplicationCoordinator =
          new TailscaleApplicationCoordinator(
            engine,
            new PlatformVpnBroker(
              new RecordingConnectionProvider(events),
              engine),
            new SecureStorePlatformService(
              new InMemorySecureStore()),
            new RecordingNetworkFactory(events),
            new AuthBrowserLauncher(
              new RecordingLinkOpener(events)),
            new FixedClock());
        await coordinator.initialize('/private/state');

        coordinator.networkChanged(new NetworkSnapshot(
          1,
          true,
          44,
          PhysicalBearer.WiFi,
          'wlan0',
          ['192.0.2.10/24'],
          ['192.0.2.0/24'],
          ['192.0.2.53', '192.0.2.54'],
          false,
          false,
          true,
          true,
          false));
        await new Promise<void>((resolve: () => void): void => {
          setTimeout(resolve, 0);
        });

        const physical: EnginePhysicalNetworkSnapshot | undefined =
          engine.latestPhysicalNetwork;
        if (physical === undefined) {
          throw new Error('physical network snapshot was not forwarded');
        }
        expect(physical.available).assertTrue();
        expect(physical.defaultRouteInterface).assertEqual('wlan0');
        expect(physical.dnsServers.length).assertEqual(2);
        expect(physical.dnsServers[0]).assertEqual('192.0.2.53');
        await coordinator.stop();
      });

    it('rejectsApi21LiveReplacementAndFlushesFailClosed',
      0, async () => {
        const events: Array<string> = [];
        const engine: RecordingEngine = new RecordingEngine(events);
        const broker: PlatformVpnBroker =
          new PlatformVpnBroker(
            new RecordingConnectionProvider(events),
            engine);

        expect((await broker.primeProtectionContext()).accepted)
          .assertTrue();
        expect(broker.bindGeneration(5).accepted).assertTrue();
        expect(await broker.reconfigure(
          5,
          activeRouter(['100.64.0.0/10']),
          activeDns())).assertEqual(EngineResultCode.Ok);
        expect(events.indexOf('vpn:create') >= 0).assertTrue();
        expect(events.indexOf('engine:attach:41')).assertEqual(-1);

        expect((await broker.flushAfterNativeOperation(5)).accepted)
          .assertTrue();
        expect(events.indexOf('engine:attach:41') >= 0).assertTrue();
        expect(await broker.reconfigure(
          5,
          activeRouter(['0.0.0.0/0']),
          activeDns())).assertEqual(EngineResultCode.NotSupported);
        const failed: PlatformVpnFlushResult =
          await broker.flushAfterNativeOperation(5);
        expect(failed.accepted).assertFalse();
        expect(failed.failureCode)
          .assertEqual(
            PlatformVpnFailureCode.AtomicReplacementRequired);
        expect(events.indexOf('engine:detach') >= 0).assertTrue();
        expect(events.indexOf('vpn:destroy')).assertEqual(-1);

        const disconnected: PlatformVpnFlushResult =
          await broker.disconnectExplicitly(5);
        expect(disconnected.accepted).assertTrue();
        expect(events.indexOf('vpn:destroy'))
          .assertGreater(events.indexOf('engine:detach'));
      });

    it('failsClosedWhenPhysicalIpv6CanBypassAnIpv4ExitRoute',
      0, async () => {
        const events: Array<string> = [];
        const engine: RecordingEngine = new RecordingEngine(events);
        const broker: PlatformVpnBroker =
          new PlatformVpnBroker(
            new RecordingConnectionProvider(events),
            engine);
        await broker.primeProtectionContext();
        broker.bindGeneration(10);
        await broker.observePhysicalNetwork(10, true, false);
        await broker.reconfigure(
          10,
          activeRouter(['0.0.0.0/0']),
          activeDns());
        expect((await broker.flushAfterNativeOperation(10)).accepted)
          .assertTrue();
        expect(broker.snapshot().defaultRouteActive).assertTrue();

        const unsafePhysicalNetwork: PlatformVpnFlushResult =
          await broker.observePhysicalNetwork(10, true, true);
        expect(unsafePhysicalNetwork.accepted).assertFalse();
        expect(unsafePhysicalNetwork.failureCode)
          .assertEqual(PlatformVpnFailureCode.Ipv6LeakRisk);
        expect(broker.snapshot().physicalIpv6Available).assertTrue();
        // The safety-facing state must not claim a complete default route.
        expect(broker.snapshot().defaultRouteActive).assertFalse();

        const failed: PlatformVpnFlushResult =
          await broker.flushAfterNativeOperation(10);
        expect(failed.accepted).assertFalse();
        expect(failed.failureCode)
          .assertEqual(PlatformVpnFailureCode.Ipv6LeakRisk);
        expect(events.indexOf('engine:detach') >= 0).assertTrue();
        expect(events.indexOf('vpn:destroy')).assertEqual(-1);
        expect((await broker.releaseAfterEngineDetached(10)).accepted)
          .assertTrue();
      });

    it('retainsVpnCaptureWhenSocketProtectionFails',
      0, async () => {
        const events: Array<string> = [];
        const behavior: RecordingConnectionBehavior =
          new RecordingConnectionBehavior();
        const engine: RecordingEngine = new RecordingEngine(events);
        const broker: PlatformVpnBroker =
          new PlatformVpnBroker(
            new RecordingConnectionProvider(events, behavior),
            engine);
        await broker.primeProtectionContext();
        broker.bindGeneration(6);
        await broker.reconfigure(
          6,
          activeRouter(['0.0.0.0/0']),
          activeDns());
        await broker.flushAfterNativeOperation(6);
        behavior.failProtect = true;

        expect(await broker.protectSocket(6, 99))
          .assertEqual(EngineResultCode.SystemError);
        const failed: PlatformVpnFlushResult =
          await broker.flushAfterNativeOperation(6);
        expect(failed.accepted).assertFalse();
        expect(events.indexOf('engine:detach') >= 0).assertTrue();
        expect(events.indexOf('vpn:destroy')).assertEqual(-1);

        behavior.failProtect = false;
        expect((await broker.disconnectExplicitly(6)).accepted)
          .assertTrue();
        expect(events.indexOf('vpn:destroy') >= 0).assertTrue();
      });

    it('detachesAfterAnUncertainInitialAttachBeforeVpnDestruction',
      0, async () => {
        const events: Array<string> = [];
        const engine: RecordingEngine = new RecordingEngine(events);
        engine.rejectAttachAfterAdoption = true;
        const broker: PlatformVpnBroker =
          new PlatformVpnBroker(
            new RecordingConnectionProvider(events),
            engine);
        await broker.primeProtectionContext();
        broker.bindGeneration(7);
        await broker.reconfigure(
          7,
          activeRouter(['0.0.0.0/0']),
          activeDns());

        const failed: PlatformVpnFlushResult =
          await broker.flushAfterNativeOperation(7);
        expect(failed.accepted).assertFalse();
        expect(events.indexOf('engine:attach:41'))
          .assertLess(events.indexOf('engine:detach'));
        expect(events.indexOf('vpn:destroy')).assertEqual(-1);

        engine.rejectAttachAfterAdoption = false;
        expect((await broker.disconnectExplicitly(7)).accepted)
          .assertTrue();
        expect(events.indexOf('engine:detach'))
          .assertLess(events.indexOf('vpn:destroy'));
      });

    it('rollsBackAReconfigureWhoseNativeReplyExpired',
      0, async () => {
        const events: Array<string> = [];
        const engine: RecordingEngine = new RecordingEngine(events);
        const broker: PlatformVpnBroker =
          new PlatformVpnBroker(
            new RecordingConnectionProvider(events),
            engine);
        await broker.primeProtectionContext();
        broker.bindGeneration(9);
        expect(await broker.reconfigure(
          9,
          activeRouter(['0.0.0.0/0']),
          activeDns(),
          'expired-request')).assertEqual(EngineResultCode.Ok);
        broker.platformRequestCompletion(
          9,
          'expired-request',
          false);

        const failed: PlatformVpnFlushResult =
          await broker.flushAfterNativeOperation(9);
        expect(failed.accepted).assertFalse();
        expect(failed.failureCode)
          .assertEqual(PlatformVpnFailureCode.PlatformRequestExpired);
        expect(events.indexOf('engine:attach:41')).assertEqual(-1);
        expect(events.indexOf('vpn:destroy')).assertEqual(-1);
        expect((await broker.releaseAfterEngineDetached(9)).accepted)
          .assertTrue();
        expect(events.indexOf('vpn:destroy') >= 0).assertTrue();
      });

    it('coalescesRouterAndDnsCallbacksBeforeTheDeferredTunAttach',
      0, async () => {
        const events: Array<string> = [];
        const engine: RecordingEngine = new RecordingEngine(events);
        const broker: PlatformVpnBroker =
          new PlatformVpnBroker(
            new RecordingConnectionProvider(events),
            engine);
        await broker.primeProtectionContext();
        broker.bindGeneration(8);

        expect(await broker.reconfigure(
          8,
          activeRouter(['100.64.0.0/10']),
          text(JSON.stringify({
            schema: 1,
            active: false
          })))).assertEqual(EngineResultCode.Ok);
        expect(await broker.reconfigure(
          8,
          activeRouter(['100.64.0.0/10']),
          activeDns())).assertEqual(EngineResultCode.Ok);
        expect(events.indexOf('engine:attach:41')).assertEqual(-1);

        const flushed: PlatformVpnFlushResult =
          await broker.flushAfterNativeOperation(8);
        expect(flushed.accepted).assertTrue();
        expect(events.indexOf('vpn:destroy') >= 0).assertTrue();
        expect(events.indexOf('engine:attach:42') >= 0).assertTrue();
      });

    it('mapsMissingSecureStateWithoutCreatingAReplacementIdentity',
      0, async () => {
        const service: SecureStorePlatformService =
          new SecureStorePlatformService(
            new InMemorySecureStore());
        const reply: SecureStorePlatformReply =
          await service.get('state');

        expect(reply.resultCode)
          .assertEqual(EngineResultCode.InvalidState);
        expect(reply.value.length).assertEqual(0);
      });

    it('tearsDownInFailClosedDescriptorOwnershipOrder',
      0, async () => {
        const events: Array<string> = [];
        const engine: RecordingEngine = new RecordingEngine(events);
        engine.emitInitialPlatformRequests = true;
        const coordinator: TailscaleApplicationCoordinator =
          new TailscaleApplicationCoordinator(
            engine,
            new PlatformVpnBroker(
              new RecordingConnectionProvider(events),
              engine),
            new SecureStorePlatformService(
              new InMemorySecureStore()),
            new RecordingNetworkFactory(events),
            new AuthBrowserLauncher(
              new RecordingLinkOpener(events)),
            new FixedClock());
        await coordinator.initialize('/private/state');
        events.splice(0, events.length);

        expect((await coordinator.stop()).accepted).assertTrue();
        expect(events.indexOf('network:stop'))
          .assertLess(events.indexOf('engine:watch:false'));
        expect(events.indexOf('engine:watch:false'))
          .assertLess(events.indexOf('engine:ready:false'));
        expect(events.indexOf('engine:ready:false'))
          .assertLess(events.indexOf('vpn:destroy'));
        expect(events.indexOf('vpn:destroy'))
          .assertLess(events.indexOf('engine:stop'));
        expect(events.indexOf('engine:stop'))
          .assertLess(events.indexOf('engine:destroy'));
      });

    it('retriesVpnReleaseWithoutDestroyingTheEngineTwice',
      0, async () => {
        const events: Array<string> = [];
        const behavior: RecordingConnectionBehavior =
          new RecordingConnectionBehavior();
        behavior.failDestroyAttempts = 3;
        const engine: RecordingEngine = new RecordingEngine(events);
        engine.emitInitialPlatformRequests = true;
        const coordinator: TailscaleApplicationCoordinator =
          new TailscaleApplicationCoordinator(
            engine,
            new PlatformVpnBroker(
              new RecordingConnectionProvider(events, behavior),
              engine),
            new SecureStorePlatformService(
              new InMemorySecureStore()),
            new RecordingNetworkFactory(events),
            new AuthBrowserLauncher(
              new RecordingLinkOpener(events)),
            new FixedClock());
        await coordinator.initialize('/private/state');
        events.splice(0, events.length);

        expect((await coordinator.stop()).accepted).assertFalse();
        expect(coordinator.snapshot().engineGeneration).assertEqual(1);
        expect(countEvent(events, 'engine:destroy')).assertEqual(1);

        expect((await coordinator.stop()).accepted).assertTrue();
        expect(countEvent(events, 'engine:destroy')).assertEqual(1);
        expect(coordinator.snapshot().engineGeneration).assertEqual(0);
      });

    it('supportsASecondNativeGenerationAfterACompleteStop',
      0, async () => {
        const events: Array<string> = [];
        const engine: RecordingEngine = new RecordingEngine(events);
        const coordinator: TailscaleApplicationCoordinator =
          new TailscaleApplicationCoordinator(
            engine,
            new PlatformVpnBroker(
              new RecordingConnectionProvider(events),
              engine),
            new SecureStorePlatformService(
              new InMemorySecureStore()),
            new RecordingNetworkFactory(events),
            new AuthBrowserLauncher(
              new RecordingLinkOpener(events)),
            new FixedClock());

        expect((await coordinator.initialize('/private/state')).accepted)
          .assertTrue();
        expect((await coordinator.stop()).accepted).assertTrue();
        expect((await coordinator.initialize('/private/state')).accepted)
          .assertTrue();
        expect(coordinator.snapshot().engineGeneration).assertEqual(2);
      });
  });
}

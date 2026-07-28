import { vpnExtension } from '@kit.NetworkKit';
import { describe, expect, it } from '@ohos/hypium';
import {
  AtomicVpnReplacementProvider,
  EngineTunAdapter,
  PreparedAtomicVpnReplacement,
  VpnConnectionAdapter,
  VpnConnectionProvider,
  VpnSessionCoordinator,
  VpnSessionResult,
  VpnSessionResultCode,
  VpnSessionStatus
} from '../main/ets/vpn/VpnSessionCoordinator';
import {
  DnsConfigPayload,
  RouterConfigPayload,
  VpnRoutePlan,
  VpnRoutePlanner
} from '../main/ets/vpn/VpnRoutePlanner';

class RecordingConnection implements VpnConnectionAdapter {
  readonly fd: number;
  readonly events: Array<string>;
  failCreate: boolean = false;
  failProtect: boolean = false;
  failDestroy: boolean = false;

  constructor(fd: number, events: Array<string>) {
    this.fd = fd;
    this.events = events;
  }

  async create(config: vpnExtension.VpnConfig): Promise<number> {
    this.events.push('connection:create:' + this.fd.toString());
    if (this.failCreate) {
      throw new Error('synthetic create failure');
    }
    return this.fd;
  }

  async protect(socketFd: number): Promise<void> {
    this.events.push('connection:protect:' + socketFd.toString());
    if (this.failProtect) {
      throw new Error('synthetic protect failure');
    }
  }

  async destroy(): Promise<void> {
    this.events.push('connection:destroy:' + this.fd.toString());
    if (this.failDestroy) {
      throw new Error('synthetic destroy failure');
    }
  }
}

class RecordingConnectionProvider implements VpnConnectionProvider {
  readonly connection: RecordingConnection;

  constructor(connection: RecordingConnection) {
    this.connection = connection;
  }

  createConnection(): VpnConnectionAdapter {
    return this.connection;
  }
}

class RecordingEngine implements EngineTunAdapter {
  readonly events: Array<string>;
  failNextAttach: boolean = false;
  failNextDetach: boolean = false;

  constructor(events: Array<string>) {
    this.events = events;
  }

  async attachTun(
    generation: number,
    tunFd: number,
    mtu: number
  ): Promise<void> {
    this.events.push('engine:attach:' + tunFd.toString());
    if (this.failNextAttach) {
      this.failNextAttach = false;
      throw new Error('synthetic attach failure');
    }
  }

  async detachTun(generation: number): Promise<void> {
    this.events.push('engine:detach');
    if (this.failNextDetach) {
      this.failNextDetach = false;
      throw new Error('synthetic detach failure');
    }
  }
}

class RecordingPreparedReplacement implements PreparedAtomicVpnReplacement {
  readonly connection: RecordingConnection;
  readonly tunFd: number;
  private readonly oldConnection: VpnConnectionAdapter;
  private readonly events: Array<string>;

  constructor(
    connection: RecordingConnection,
    oldConnection: VpnConnectionAdapter,
    events: Array<string>
  ) {
    this.connection = connection;
    this.tunFd = connection.fd;
    this.oldConnection = oldConnection;
    this.events = events;
  }

  async commitAfterOldTunDetached(): Promise<void> {
    this.events.push('atomic:commit:' + this.tunFd.toString());
    await this.oldConnection.destroy();
  }

  async abortAfterReplacementTunDetached(): Promise<void> {
    this.events.push('atomic:abort:' + this.tunFd.toString());
    await this.connection.destroy();
  }
}

class RecordingAtomicProvider implements AtomicVpnReplacementProvider {
  private nextFd: number;
  readonly events: Array<string>;

  constructor(firstReplacementFd: number, events: Array<string>) {
    this.nextFd = firstReplacementFd;
    this.events = events;
  }

  async prepareReplacement(
    current: VpnConnectionAdapter,
    config: vpnExtension.VpnConfig
  ): Promise<PreparedAtomicVpnReplacement> {
    const fd: number = this.nextFd;
    this.nextFd += 1;
    this.events.push('atomic:prepare:' + fd.toString());
    // The atomic provider, not VpnConnection.create, prepares the inactive
    // replacement and returns its original descriptor.
    const replacement: RecordingConnection =
      new RecordingConnection(fd, this.events);
    return new RecordingPreparedReplacement(
      replacement,
      current,
      this.events);
  }
}

function activePlan(
  routes: Array<string>,
  nameservers: Array<string> = []
): VpnRoutePlan {
  const router: RouterConfigPayload = {
    schema: 1,
    active: true,
    localAddrs: ['100.64.10.20/32'],
    routes: routes,
    mtu: 1280
  };
  const dns: DnsConfigPayload = {
    schema: 1,
    active: nameservers.length > 0,
    nameservers: nameservers
  };
  return VpnRoutePlanner.plan(router, dns);
}

function inactivePlan(): VpnRoutePlan {
  return VpnRoutePlanner.plan(
    { schema: 1, active: false },
    { schema: 1, active: false });
}

export default function vpnSessionCoordinatorTest(): void {
  describe('VpnSessionCoordinator', () => {
    it('ownsTheProviderTunAndDetachesTheEngineBeforeDestroy', 0, async () => {
      const events: Array<string> = [];
      const connection: RecordingConnection =
        new RecordingConnection(10, events);
      const coordinator: VpnSessionCoordinator =
        new VpnSessionCoordinator(
          new RecordingConnectionProvider(connection),
          new RecordingEngine(events));
      const plan: VpnRoutePlan = activePlan(['100.64.0.0/10']);

      expect((await coordinator.start(7, plan)).accepted).assertTrue();
      const repeated: VpnSessionResult = await coordinator.start(7, plan);
      expect(repeated.code).assertEqual(VpnSessionResultCode.NoChange);
      expect(events.length).assertEqual(2);

      expect((await coordinator.disconnect(7)).accepted).assertTrue();
      expect(events[0]).assertEqual('connection:create:10');
      expect(events[1]).assertEqual('engine:attach:10');
      expect(events[2]).assertEqual('engine:detach');
      expect(events[3]).assertEqual('connection:destroy:10');
      expect(coordinator.snapshot().status)
        .assertEqual(VpnSessionStatus.Stopped);
      expect((await coordinator.disconnect(7)).code)
        .assertEqual(VpnSessionResultCode.NoChange);
    });

    it('protectsOnlyCurrentGenerationOuterSockets', 0, async () => {
      const events: Array<string> = [];
      const connection: RecordingConnection =
        new RecordingConnection(20, events);
      const coordinator: VpnSessionCoordinator =
        new VpnSessionCoordinator(
          new RecordingConnectionProvider(connection),
          new RecordingEngine(events));
      await coordinator.start(3, activePlan(['100.64.0.0/10']));

      expect((await coordinator.protectOuterSocket(2, 40)).code)
        .assertEqual(VpnSessionResultCode.RejectedStaleGeneration);
      expect((await coordinator.protectOuterSocket(3, 20)).code)
        .assertEqual(VpnSessionResultCode.InvalidSocket);
      expect((await coordinator.protectOuterSocket(3, 40)).accepted)
        .assertTrue();
      expect(events[2]).assertEqual('connection:protect:40');
    });

    it('serializesAtomicReconfiguresAndRejectsStaleOnes', 0, async () => {
      const events: Array<string> = [];
      const connection: RecordingConnection =
        new RecordingConnection(30, events);
      const coordinator: VpnSessionCoordinator =
        new VpnSessionCoordinator(
          new RecordingConnectionProvider(connection),
          new RecordingEngine(events),
          new RecordingAtomicProvider(31, events));
      await coordinator.start(9, activePlan(['100.64.0.0/10']));
      events.splice(0, events.length);

      const first: Promise<VpnSessionResult> =
        coordinator.reconfigure(
          9,
          activePlan(['100.64.0.0/10'], ['100.100.100.100']));
      const second: Promise<VpnSessionResult> =
        coordinator.reconfigure(
          9,
          activePlan(['100.64.0.0/10', '10.0.0.0/8']));
      const stale: Promise<VpnSessionResult> =
        coordinator.reconfigure(
          8,
          activePlan(['100.64.0.0/10', '172.16.0.0/12']));
      const results: Array<VpnSessionResult> =
        await Promise.all([first, second, stale]);

      expect(results[0].accepted).assertTrue();
      expect(results[1].accepted).assertTrue();
      expect(results[2].code)
        .assertEqual(VpnSessionResultCode.RejectedStaleGeneration);
      expect(events[0]).assertEqual('engine:detach');
      expect(events[1]).assertEqual('atomic:prepare:31');
      expect(events[2]).assertEqual('engine:attach:31');
      expect(events[3]).assertEqual('atomic:commit:31');
      expect(events[4]).assertEqual('connection:destroy:30');
      expect(events[5]).assertEqual('engine:detach');
      expect(events[6]).assertEqual('atomic:prepare:32');
      expect(events[7]).assertEqual('engine:attach:32');
      expect(events[8]).assertEqual('atomic:commit:32');
      expect(events[9]).assertEqual('connection:destroy:31');
      expect(coordinator.snapshot().tunFd).assertEqual(32);
    });

    it('refusesUnsafeLiveDefaultRouteReplacementFailClosed', 0, async () => {
      const events: Array<string> = [];
      const connection: RecordingConnection =
        new RecordingConnection(50, events);
      const coordinator: VpnSessionCoordinator =
        new VpnSessionCoordinator(
          new RecordingConnectionProvider(connection),
          new RecordingEngine(events));
      await coordinator.start(12, activePlan(['0.0.0.0/0']));
      events.splice(0, events.length);

      expect((await coordinator.reconfigure(12, inactivePlan())).code)
        .assertEqual(VpnSessionResultCode.ExplicitDisconnectRequired);
      const replacement: VpnSessionResult =
        await coordinator.reconfigure(
          12,
          activePlan(['0.0.0.0/0'], ['100.100.100.100']));
      expect(replacement.code).assertEqual(
        VpnSessionResultCode.AtomicDefaultRouteReplacementRequired);
      expect(coordinator.snapshot().status)
        .assertEqual(VpnSessionStatus.FailedClosed);
      expect(coordinator.snapshot().defaultRouteActive).assertTrue();
      expect(coordinator.snapshot().engineTunAttached).assertFalse();
      expect(events.length).assertEqual(1);
      expect(events[0]).assertEqual('engine:detach');

      expect((await coordinator.disconnect(12)).accepted).assertTrue();
      expect(events[1]).assertEqual('connection:destroy:50');
    });

    it('rollsBackAttachFailureWithoutDestroyingBeforeDetach', 0, async () => {
      const events: Array<string> = [];
      const connection: RecordingConnection =
        new RecordingConnection(60, events);
      const engine: RecordingEngine = new RecordingEngine(events);
      engine.failNextAttach = true;
      const coordinator: VpnSessionCoordinator =
        new VpnSessionCoordinator(
          new RecordingConnectionProvider(connection),
          engine);

      const result: VpnSessionResult =
        await coordinator.start(4, activePlan(['100.64.0.0/10']));
      expect(result.code).assertEqual(VpnSessionResultCode.EngineFailure);
      expect(coordinator.snapshot().status)
        .assertEqual(VpnSessionStatus.FailedClosed);
      expect(events[0]).assertEqual('connection:create:60');
      expect(events[1]).assertEqual('engine:attach:60');
      expect(events[2]).assertEqual('engine:detach');
      expect(events[3]).assertEqual('connection:destroy:60');
    });
  });
}

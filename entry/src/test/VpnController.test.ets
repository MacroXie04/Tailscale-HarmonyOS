import { Want } from '@kit.AbilityKit';
import { beforeEach, describe, expect, it } from '@ohos/hypium';
import {
  VpnController,
  VpnExtensionClient
} from '../main/ets/vpn/VpnController';
import {
  VpnRuntime,
  VpnState,
  VpnStopDelegate
} from '../main/ets/vpn/VpnState';

class RecordingClient implements VpnExtensionClient {
  startCount: number = 0;
  stopCount: number = 0;
  lastStartWant: Want | undefined = undefined;
  readonly events: Array<string>;
  failStart: boolean = false;

  constructor(events: Array<string>) {
    this.events = events;
  }

  async start(want: Want): Promise<void> {
    this.startCount += 1;
    this.lastStartWant = want;
    this.events.push('start-extension');
    if (this.failStart) {
      throw new Error('authorization denied token=secret');
    }
  }

  async stop(want: Want): Promise<void> {
    this.stopCount += 1;
    this.events.push('stop-extension');
  }
}

class RecordingStopDelegate implements VpnStopDelegate {
  readonly events: Array<string>;

  constructor(events: Array<string>) {
    this.events = events;
  }

  async stopTunnel(): Promise<void> {
    this.events.push('stop-tunnel');
  }
}

export default function controllerTest(): void {
  describe('VpnController', () => {
    beforeEach(() => {
      VpnRuntime.resetForTest();
    });

    it('rejectsRepeatedStart', 0, async () => {
      const events: Array<string> = [];
      const client: RecordingClient = new RecordingClient(events);
      const controller: VpnController = new VpnController(client);
      expect(await controller.start()).assertTrue();
      expect(await controller.start()).assertFalse();
      expect(client.startCount).assertEqual(1);
      expect(client.lastStartWant?.parameters?.['p2Diagnostic'])
        .assertEqual(true);
    });

    it('stopsWorkerBeforeExtension', 0, async () => {
      const events: Array<string> = [];
      const client: RecordingClient = new RecordingClient(events);
      const delegate: RecordingStopDelegate = new RecordingStopDelegate(events);
      const controller: VpnController = new VpnController(client);

      VpnRuntime.transition(VpnState.StartingExtension, 'restore');
      VpnRuntime.transition(VpnState.CreatingTunnel, 'create');
      VpnRuntime.transition(VpnState.Running, 'run');
      VpnRuntime.registerStopDelegate(delegate);

      expect(await controller.stop()).assertTrue();
      expect(events[0]).assertEqual('stop-tunnel');
      expect(events[1]).assertEqual('stop-extension');
      expect(VpnRuntime.snapshot().state).assertEqual(VpnState.Idle);
    });

    it('makesStopWithoutStartIdempotent', 0, async () => {
      const events: Array<string> = [];
      const client: RecordingClient = new RecordingClient(events);
      const controller: VpnController = new VpnController(client);
      expect(await controller.stop()).assertTrue();
      expect(client.stopCount).assertEqual(0);
    });

    it('failsClosedWhenAuthorizationIsDenied', 0, async () => {
      const events: Array<string> = [];
      const client: RecordingClient = new RecordingClient(events);
      client.failStart = true;
      const controller: VpnController = new VpnController(client);
      expect(await controller.start()).assertFalse();
      expect(VpnRuntime.snapshot().state).assertEqual(VpnState.Error);
      expect(VpnRuntime.snapshot().lastError.includes('secret')).assertFalse();
    });
  });
}

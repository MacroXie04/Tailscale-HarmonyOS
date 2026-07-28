import {
  GoProbeStats,
  GoRuntimeInfo,
  NativeTunBridge
} from '../native/NativeTunBridge';
import { Logger } from '../utils/Logger';
import { VpnController } from '../vpn/VpnController';
import { VpnState, VpnStateSnapshot } from '../vpn/VpnState';

export const P2_DEFAULT_LIFECYCLE_CYCLES: number = 25;
export const P2_HARNESS_REQUEST_KEY: string = 'p2DeviceHarnessRequested';
export const P2_HARNESS_CYCLES_KEY: string = 'p2DeviceHarnessCycles';

const STATE_POLL_INTERVAL_MS: number = 250;
const FIRST_START_TIMEOUT_MS: number = 180000;
const REPEAT_START_TIMEOUT_MS: number = 30000;
const STOP_TIMEOUT_MS: number = 30000;
const TUN_TRAFFIC_TIMEOUT_MS: number = 60000;
const BACKGROUND_FOREGROUND_WINDOW_MS: number = 30000;
// The host performs several HDC round trips after each stop marker. Keep the
// app idle long enough for those descriptor/thread/RSS samples to describe the
// stopped process rather than racing the next extension start.
const RESOURCE_SAMPLE_WINDOW_MS: number = 5000;

export interface P2HarnessProgress {
  readonly running: boolean;
  readonly cycle: number;
  readonly totalCycles: number;
  readonly detail: string;
}

export type P2HarnessProgressCallback = (progress: P2HarnessProgress) => void;

/**
 * A target-only P2 continuation harness.
 *
 * The first cycle waits for one real IPv4 packet on the isolated TUN route and
 * leaves a bounded window for the host harness to perform five Home/foreground
 * transitions. Remaining create/destroy cycles run without UI interaction.
 */
export class P2DeviceHarness {
  private readonly controller: VpnController;
  private readonly onProgress: P2HarnessProgressCallback;

  constructor(
    controller: VpnController,
    onProgress: P2HarnessProgressCallback
  ) {
    this.controller = controller;
    this.onProgress = onProgress;
  }

  async run(requestedCycles: number = P2_DEFAULT_LIFECYCLE_CYCLES): Promise<void> {
    const cycles: number = this.validateCycles(requestedCycles);
    this.verifyRuntimeIdentity();
    Logger.info('P2_HARNESS_BEGIN cycles=' + cycles.toString());
    this.report(true, 0, cycles, 'Starting target runtime and TUN verification');

    try {
      for (let cycle: number = 1; cycle <= cycles; cycle += 1) {
        this.report(true, cycle, cycles,
          'Creating isolated VPN cycle ' + cycle.toString());
        const started: boolean = await this.controller.start();
        if (!started) {
          throw new Error('VPN controller rejected P2 cycle ' + cycle.toString());
        }
        await this.waitForState(
          VpnState.Running,
          cycle === 1 ? FIRST_START_TIMEOUT_MS : REPEAT_START_TIMEOUT_MS,
          'start P2 VPN cycle ' + cycle.toString());
        this.verifyRunningStress(cycle);

        if (cycle === 1) {
          Logger.info('P2_TUN_TRAFFIC_READY destination=198.18.0.2');
          this.report(true, cycle, cycles,
            'Waiting for host-generated traffic to 198.18.0.2');
          await this.waitForTunPacket();
          Logger.info(
            'P2_BACKGROUND_WINDOW_BEGIN duration_ms=' +
            BACKGROUND_FOREGROUND_WINDOW_MS.toString());
          this.report(true, cycle, cycles,
            'Host may run five background/foreground transitions');
          await this.delay(BACKGROUND_FOREGROUND_WINDOW_MS);
          Logger.info('P2_BACKGROUND_WINDOW_END');
        }

        this.report(true, cycle, cycles,
          'Destroying isolated VPN cycle ' + cycle.toString());
        const stopped: boolean = await this.controller.stop();
        if (!stopped) {
          throw new Error('VPN controller could not stop P2 cycle ' + cycle.toString());
        }
        await this.waitForState(
          VpnState.Idle,
          STOP_TIMEOUT_MS,
          'stop P2 VPN cycle ' + cycle.toString());
        Logger.info(
          'P2_CYCLE_PASS cycle=' + cycle.toString() +
          ' total=' + cycles.toString());
        this.report(true, cycle, cycles,
          'Cycle complete; host resource-sampling window is open');
        await this.delay(RESOURCE_SAMPLE_WINDOW_MS);
      }

      Logger.info('P2_LIFECYCLE_PASS cycles=' + cycles.toString());
      this.report(false, cycles, cycles,
        'P2 lifecycle harness completed; host evidence verification remains required');
    } catch (error) {
      const failure: Error = error as Error;
      Logger.error('P2_HARNESS_FAIL ' + failure.message);
      await this.cleanupAfterFailure();
      this.report(false, 0, cycles, 'P2 harness failed: ' + failure.message);
      throw failure;
    }
  }

  private verifyRuntimeIdentity(): void {
    const runtime: GoRuntimeInfo = NativeTunBridge.getGoRuntimeInfo();
    if (runtime.mode !== 'GoProbe' ||
      !runtime.available ||
      !runtime.sharedLibraryLoaded ||
      !runtime.goVersion.startsWith('go1.26.5') ||
      runtime.targetOS !== 'openharmony' ||
      runtime.targetArchitecture !== 'arm64' ||
      runtime.runtimeIndicator !== 'runtime.IsOpenharmony=true' ||
      runtime.abiVersion <= 0 ||
      !this.isGitCommit(runtime.buildCommit) ||
      !this.isSha256(runtime.patchManifestHash)) {
      throw new Error('GoProbe runtime identity did not satisfy the P2 target gate');
    }
    Logger.info(
      'P2_RUNTIME_IDENTITY_PASS version=' + runtime.goVersion +
      ' target=' + runtime.targetOS + '/' + runtime.targetArchitecture +
      ' indicator=' + runtime.runtimeIndicator);
  }

  private verifyRunningStress(cycle: number): void {
    const stats: GoProbeStats = NativeTunBridge.getGoProbeStats();
    if (!stats.running ||
      stats.calls < 10002 ||
      stats.goroutinesStarted < 1002 ||
      stats.goroutinesStopped < 1000 ||
      stats.goroutinesStarted - stats.goroutinesStopped > 2 ||
      stats.gcCycles < 100 ||
      stats.lastErrorCode !== 0) {
      throw new Error(
        'GoProbe runtime stress counters did not satisfy P2 cycle ' +
        cycle.toString());
    }
    Logger.info(
      'P2_RUNTIME_STRESS_PASS cycle=' + cycle.toString() +
      ' calls=' + stats.calls.toString() +
      ' goroutines_started=' + stats.goroutinesStarted.toString() +
      ' goroutines_stopped=' + stats.goroutinesStopped.toString() +
      ' gc_cycles=' + stats.gcCycles.toString());
  }

  private async waitForTunPacket(): Promise<void> {
    const deadline: number = Date.now() + TUN_TRAFFIC_TIMEOUT_MS;
    while (Date.now() < deadline) {
      const stats: GoProbeStats = NativeTunBridge.getGoProbeStats();
      if (stats.lastErrorCode !== 0 || !stats.running) {
        throw new Error('GoProbe failed while waiting for a real TUN packet');
      }
      if (stats.packetsRead > 0) {
        if (stats.ipv4Packets <= 0 || stats.bytesRead <= 0) {
          throw new Error('GoProbe received a packet without valid IPv4 TUN evidence');
        }
        Logger.info(
          'P2_TUN_READ_PASS packets=' + stats.packetsRead.toString() +
          ' bytes=' + stats.bytesRead.toString() +
          ' ipv4=' + stats.ipv4Packets.toString());
        return;
      }
      await this.delay(STATE_POLL_INTERVAL_MS);
    }
    throw new Error('Timed out waiting for traffic on the isolated P2 TUN route');
  }

  private async waitForState(
    expected: VpnState,
    timeoutMs: number,
    operation: string
  ): Promise<void> {
    const deadline: number = Date.now() + timeoutMs;
    while (Date.now() < deadline) {
      const snapshot: VpnStateSnapshot = this.controller.snapshot();
      if (snapshot.state === expected) {
        return;
      }
      if (snapshot.state === VpnState.Error) {
        throw new Error(operation + ' failed: ' + snapshot.lastError);
      }
      await this.delay(STATE_POLL_INTERVAL_MS);
    }
    throw new Error('Timed out waiting to ' + operation);
  }

  private async cleanupAfterFailure(): Promise<void> {
    if (!this.controller.canStop()) {
      return;
    }
    try {
      await this.controller.stop();
    } catch (error) {
      const cleanupError: Error = error as Error;
      Logger.error('P2_HARNESS_CLEANUP_FAIL ' + cleanupError.message);
    }
  }

  private validateCycles(cycles: number): number {
    if (!Number.isInteger(cycles) || cycles < 1 || cycles > 100) {
      throw new Error('P2 lifecycle cycles must be an integer from 1 through 100');
    }
    return cycles;
  }

  private isSha256(value: string): boolean {
    return /^[0-9a-f]{64}$/.test(value);
  }

  private isGitCommit(value: string): boolean {
    return /^[0-9a-f]{40}$/.test(value);
  }

  private report(
    running: boolean,
    cycle: number,
    totalCycles: number,
    detail: string
  ): void {
    this.onProgress({
      running: running,
      cycle: cycle,
      totalCycles: totalCycles,
      detail: detail
    });
  }

  private delay(milliseconds: number): Promise<void> {
    return new Promise<void>((resolve: () => void) => {
      setTimeout(resolve, milliseconds);
    });
  }
}

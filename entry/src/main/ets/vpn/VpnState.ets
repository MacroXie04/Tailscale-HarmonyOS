import { Logger } from '../utils/Logger';
import { OperationResult } from '../utils/Result';

export enum VpnState {
  Idle = 'Idle',
  RequestingAuthorization = 'RequestingAuthorization',
  StartingExtension = 'StartingExtension',
  CreatingTunnel = 'CreatingTunnel',
  Running = 'Running',
  Stopping = 'Stopping',
  Error = 'Error'
}

export class VpnStateSnapshot {
  readonly state: VpnState;
  readonly detail: string;
  readonly lastError: string;
  readonly tunFd: number;
  readonly revision: number;

  constructor(state: VpnState, detail: string, lastError: string, tunFd: number, revision: number) {
    this.state = state;
    this.detail = detail;
    this.lastError = lastError;
    this.tunFd = tunFd;
    this.revision = revision;
  }
}

export interface VpnStopDelegate {
  stopTunnel(): Promise<void>;
}

export class VpnStateMachine {
  private currentState: VpnState = VpnState.Idle;
  private detail: string = 'Test tunnel is stopped';
  private lastError: string = '';
  private tunFd: number = -1;
  private revision: number = 0;

  transition(next: VpnState, detail: string): OperationResult {
    if (next === this.currentState) {
      this.detail = detail;
      this.revision += 1;
      return OperationResult.success();
    }

    if (!this.canTransition(this.currentState, next)) {
      return OperationResult.failure(
        'Invalid VPN state transition: ' + this.currentState + ' -> ' + next);
    }

    Logger.info('VPN state ' + this.currentState + ' -> ' + next + ': ' + detail);
    this.currentState = next;
    this.detail = detail;
    if (next === VpnState.RequestingAuthorization) {
      this.lastError = '';
    }
    if (next === VpnState.Error) {
      this.lastError = detail;
    }
    this.revision += 1;
    return OperationResult.success();
  }

  setTunFd(tunFd: number): void {
    this.tunFd = tunFd;
    this.revision += 1;
  }

  snapshot(): VpnStateSnapshot {
    return new VpnStateSnapshot(
      this.currentState,
      this.detail,
      this.lastError,
      this.tunFd,
      this.revision);
  }

  resetForTest(): void {
    this.currentState = VpnState.Idle;
    this.detail = 'Test tunnel is stopped';
    this.lastError = '';
    this.tunFd = -1;
    this.revision += 1;
  }

  private canTransition(from: VpnState, to: VpnState): boolean {
    switch (from) {
      case VpnState.Idle:
        return to === VpnState.RequestingAuthorization || to === VpnState.StartingExtension;
      case VpnState.RequestingAuthorization:
        return to === VpnState.StartingExtension || to === VpnState.CreatingTunnel ||
          to === VpnState.Stopping || to === VpnState.Error;
      case VpnState.StartingExtension:
        return to === VpnState.CreatingTunnel || to === VpnState.Stopping || to === VpnState.Error;
      case VpnState.CreatingTunnel:
        return to === VpnState.Running || to === VpnState.Stopping || to === VpnState.Error;
      case VpnState.Running:
        return to === VpnState.Stopping || to === VpnState.Error;
      case VpnState.Stopping:
        return to === VpnState.Idle || to === VpnState.Error;
      case VpnState.Error:
        return to === VpnState.Idle || to === VpnState.RequestingAuthorization ||
          to === VpnState.Stopping;
      default:
        return false;
    }
  }
}

export class VpnRuntime {
  private static readonly machine: VpnStateMachine = new VpnStateMachine();
  private static stopDelegate: VpnStopDelegate | undefined = undefined;

  static transition(next: VpnState, detail: string): OperationResult {
    const result: OperationResult = VpnRuntime.machine.transition(next, detail);
    if (!result.ok) {
      Logger.warn(result.message);
    }
    return result;
  }

  static snapshot(): VpnStateSnapshot {
    return VpnRuntime.machine.snapshot();
  }

  static setTunFd(tunFd: number): void {
    VpnRuntime.machine.setTunFd(tunFd);
  }

  static registerStopDelegate(delegate: VpnStopDelegate): void {
    VpnRuntime.stopDelegate = delegate;
  }

  static unregisterStopDelegate(delegate: VpnStopDelegate): void {
    if (VpnRuntime.stopDelegate === delegate) {
      VpnRuntime.stopDelegate = undefined;
    }
  }

  static async stopTunnelBeforeExtension(): Promise<void> {
    if (VpnRuntime.stopDelegate !== undefined) {
      await VpnRuntime.stopDelegate.stopTunnel();
    }
  }

  static resetForTest(): void {
    VpnRuntime.stopDelegate = undefined;
    VpnRuntime.machine.resetForTest();
  }
}

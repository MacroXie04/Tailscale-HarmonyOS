import {
  ProductionIpcStateKind,
  ProductionIpcStateMessage
} from './ProductionIpcCodec';

/**
 * Process-local epoch ownership for asynchronous extension startup.
 * cancel() invalidates a startup even when it has not published global host
 * or coordinator references yet.
 */
export class ProductionExtensionEpochGate {
  private value: number = 0;

  begin(): number {
    this.value += 1;
    return this.value;
  }

  cancel(): void {
    this.value += 1;
  }

  isCurrent(epoch: number): boolean {
    return epoch === this.value;
  }
}

/**
 * UI-process host identity gate. A first observation, or a replacement host,
 * requires replaying UI-owned foreground state into the extension.
 */
export class ProductionHostObservationGate {
  private hostId: string = '';

  observe(message: ProductionIpcStateMessage): boolean {
    if (message.kind === ProductionIpcStateKind.HostStopping) {
      if (message.hostId === this.hostId) {
        this.hostId = '';
      }
      return false;
    }
    if (message.hostId === this.hostId) {
      return false;
    }
    this.hostId = message.hostId;
    return true;
  }

  reset(): void {
    this.hostId = '';
  }
}

export class ProductionHostStopObservation {
  readonly accepted: boolean;
  readonly epoch: number;
  readonly recoverNow: boolean;

  constructor(
    accepted: boolean,
    epoch: number,
    recoverNow: boolean
  ) {
    this.accepted = accepted;
    this.epoch = epoch;
    this.recoverNow = recoverNow;
  }
}

/**
 * UI-process ownership evidence for VPN extension start/host lifecycles.
 *
 * Host IDs are unique per ProductionIpcExtensionHost. A local start receives a
 * monotonic epoch before the system request. HostReady binds that host ID to the
 * epoch. Cleanup, quarantine, and deferred recovery can then be consumed only
 * by that exact lifecycle; a late event from host A cannot release host B.
 */
export class ProductionHostLifecycleGate {
  private nextEpochValue: number = 0;
  private currentEpochValue: number = 0;
  private currentHostIdValue: string = '';
  private retiredHostIdsValue: string[] = [];
  private startPendingValue: boolean = false;
  private cleanupConfirmedEpochValue: number = 0;
  private quarantineEpochValue: number = 0;
  private deferredRecoveryEpochValue: number = 0;

  beginStart(): number {
    if (this.quarantineEpochValue !== 0 ||
      this.currentHostIdValue.length > 0 ||
      this.startPendingValue) {
      return 0;
    }
    this.nextEpochValue += 1;
    this.currentEpochValue = this.nextEpochValue;
    this.startPendingValue = true;
    this.cleanupConfirmedEpochValue = 0;
    this.deferredRecoveryEpochValue = 0;
    return this.currentEpochValue;
  }

  currentEpoch(): number {
    return this.currentEpochValue;
  }

  observeHostActive(hostId: string): number {
    if (hostId.length === 0) {
      return 0;
    }
    if (this.currentHostIdValue === hostId) {
      return this.currentEpochValue;
    }
    if (this.isRetiredHost(hostId)) {
      return 0;
    }
    if (this.currentHostIdValue.length > 0) {
      this.rememberRetiredHost(this.currentHostIdValue);
      this.advanceToHost(hostId);
      return this.currentEpochValue;
    }
    if (this.startPendingValue) {
      this.currentHostIdValue = hostId;
      this.startPendingValue = false;
      return this.currentEpochValue;
    }
    this.advanceToHost(hostId);
    return this.currentEpochValue;
  }

  observeHostStopping(
    hostId: string,
    clean: boolean,
    connectInFlight: boolean,
    recoverySuppressed: boolean,
    uiAttached: boolean
  ): ProductionHostStopObservation {
    const epoch: number = this.matchStoppingHost(hostId);
    if (epoch <= 0) {
      return new ProductionHostStopObservation(false, 0, false);
    }

    this.rememberRetiredHost(hostId);
    this.currentHostIdValue = '';
    this.startPendingValue = false;
    if (!clean) {
      this.cleanupConfirmedEpochValue = 0;
      if (this.quarantineEpochValue === 0) {
        this.quarantineEpochValue = epoch;
      }
      this.deferredRecoveryEpochValue = 0;
      return new ProductionHostStopObservation(true, epoch, false);
    }

    this.cleanupConfirmedEpochValue = epoch;
    if (this.quarantineEpochValue === epoch) {
      this.quarantineEpochValue = 0;
    }
    if (connectInFlight) {
      this.deferredRecoveryEpochValue = epoch;
      return new ProductionHostStopObservation(true, epoch, false);
    }
    return new ProductionHostStopObservation(
      true,
      epoch,
      this.quarantineEpochValue === 0 &&
        !recoverySuppressed &&
        uiAttached);
  }

  observeStartRejected(
    epoch: number,
    connectInFlight: boolean,
    recoverySuppressed: boolean,
    uiAttached: boolean
  ): ProductionHostStopObservation {
    if (epoch <= 0 ||
      epoch !== this.currentEpochValue ||
      !this.startPendingValue ||
      this.currentHostIdValue.length > 0) {
      return new ProductionHostStopObservation(false, 0, false);
    }
    this.startPendingValue = false;
    this.cleanupConfirmedEpochValue = epoch;
    if (this.quarantineEpochValue === epoch) {
      this.quarantineEpochValue = 0;
    }
    if (connectInFlight) {
      this.deferredRecoveryEpochValue = epoch;
      return new ProductionHostStopObservation(true, epoch, false);
    }
    return new ProductionHostStopObservation(
      true,
      epoch,
      this.quarantineEpochValue === 0 &&
        !recoverySuppressed &&
        uiAttached);
  }

  confirmNoExtensionStarted(epoch: number): boolean {
    if (epoch <= 0 ||
      epoch !== this.currentEpochValue ||
      !this.startPendingValue ||
      this.currentHostIdValue.length > 0) {
      return false;
    }
    this.startPendingValue = false;
    this.cleanupConfirmedEpochValue = epoch;
    if (this.quarantineEpochValue === epoch) {
      this.quarantineEpochValue = 0;
    }
    this.deferredRecoveryEpochValue = 0;
    return true;
  }

  confirmExplicitCleanup(epoch: number): boolean {
    if (epoch <= 0 || epoch !== this.currentEpochValue) {
      return false;
    }
    if (this.currentHostIdValue.length > 0) {
      this.rememberRetiredHost(this.currentHostIdValue);
    }
    this.currentHostIdValue = '';
    this.startPendingValue = false;
    this.cleanupConfirmedEpochValue = epoch;
    if (this.quarantineEpochValue === epoch) {
      this.quarantineEpochValue = 0;
    }
    this.deferredRecoveryEpochValue = 0;
    return true;
  }

  quarantine(epoch: number): boolean {
    if (epoch <= 0 ||
      epoch !== this.currentEpochValue ||
      this.cleanupConfirmedEpochValue === epoch ||
      (this.quarantineEpochValue !== 0 &&
        this.quarantineEpochValue !== epoch)) {
      return false;
    }
    this.quarantineEpochValue = epoch;
    this.deferredRecoveryEpochValue = 0;
    return true;
  }

  cleanupConfirmed(epoch: number): boolean {
    return epoch > 0 &&
      this.cleanupConfirmedEpochValue === epoch;
  }

  recoveryQuarantined(): boolean {
    return this.quarantineEpochValue !== 0;
  }

  blocksAuthenticationRecovery(): boolean {
    return this.quarantineEpochValue !== 0 ||
      this.currentHostIdValue.length > 0 ||
      this.startPendingValue;
  }

  finishConnect(
    epoch: number,
    hostObserved: boolean,
    uiAttached: boolean,
    recoverySuppressed: boolean
  ): boolean {
    if (epoch <= 0 ||
      this.deferredRecoveryEpochValue !== epoch) {
      return false;
    }
    this.deferredRecoveryEpochValue = 0;
    return this.cleanupConfirmedEpochValue === epoch &&
      this.quarantineEpochValue === 0 &&
      !hostObserved &&
      uiAttached &&
      !recoverySuppressed;
  }

  private matchStoppingHost(hostId: string): number {
    if (hostId.length === 0) {
      return 0;
    }
    if (this.currentHostIdValue.length > 0) {
      return this.currentHostIdValue === hostId ?
        this.currentEpochValue : 0;
    }
    if (this.startPendingValue) {
      if (this.isRetiredHost(hostId)) {
        return 0;
      }
      this.currentHostIdValue = hostId;
      return this.currentEpochValue;
    }
    if (this.isRetiredHost(hostId)) {
      return 0;
    }
    this.advanceToHost(hostId);
    return this.currentEpochValue;
  }

  private advanceToHost(hostId: string): void {
    this.nextEpochValue += 1;
    this.currentEpochValue = this.nextEpochValue;
    this.currentHostIdValue = hostId;
    this.startPendingValue = false;
    this.cleanupConfirmedEpochValue = 0;
    this.deferredRecoveryEpochValue = 0;
  }

  private isRetiredHost(hostId: string): boolean {
    return this.retiredHostIdsValue.includes(hostId);
  }

  private rememberRetiredHost(hostId: string): void {
    if (hostId.length === 0 || this.isRetiredHost(hostId)) {
      return;
    }
    this.retiredHostIdsValue.push(hostId);
  }
}

/**
 * Serializes extension-process create/destroy work. Destroy can invalidate an
 * epoch synchronously, while a subsequent create still waits for every cleanup
 * promise ahead of it to settle.
 */
export class ProductionExtensionLifecycleGate {
  private tail: Promise<void> = Promise.resolve();

  run<T>(operation: () => Promise<T>): Promise<T> {
    const result: Promise<T> =
      this.tail.then(operation, operation);
    this.tail = result.then(
      (): void => {
      },
      (): void => {
      });
    return result;
  }
}

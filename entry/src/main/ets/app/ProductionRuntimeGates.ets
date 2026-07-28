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

/**
 * Monotonic evidence that a VPN extension host completed lifecycle teardown.
 *
 * Callers capture a checkpoint before starting an operation that may create an
 * extension. A clean HostStopping observed after that checkpoint remains valid
 * even when it arrives before the caller enters its cleanup routine.
 */
export class ProductionHostTeardownGate {
  private stoppingRevisionValue: number = 0;
  private cleanStoppingRevisionValue: number = 0;

  checkpoint(): number {
    return this.stoppingRevisionValue;
  }

  observe(clean: boolean): void {
    this.stoppingRevisionValue += 1;
    if (clean) {
      this.cleanStoppingRevisionValue =
        this.stoppingRevisionValue;
    }
  }

  hasCleanStopAfter(checkpoint: number): boolean {
    return this.cleanStoppingRevisionValue > checkpoint;
  }
}

/**
 * Defers clean HostStopping recovery while a Connect ownership handoff is
 * active, then allows exactly one recovery decision when that handoff ends.
 */
export class ProductionHostStopRecoveryGate {
  private deferredValue: boolean = false;

  observeHostStopping(
    clean: boolean,
    suppressed: boolean,
    connectInFlight: boolean,
    uiAttached: boolean
  ): boolean {
    if (!clean || suppressed || !uiAttached) {
      return false;
    }
    if (connectInFlight) {
      this.deferredValue = true;
      return false;
    }
    return true;
  }

  finishConnect(
    hostObserved: boolean,
    uiAttached: boolean,
    suppressed: boolean
  ): boolean {
    if (!this.deferredValue) {
      return false;
    }
    this.deferredValue = false;
    return !hostObserved && uiAttached && !suppressed;
  }
}

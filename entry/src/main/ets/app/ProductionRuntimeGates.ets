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

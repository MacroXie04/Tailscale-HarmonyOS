import {
  BusinessError,
  commonEventManager
} from '@kit.BasicServicesKit';
import { util } from '@kit.ArkTS';
import {
  TailscaleLoginProfileView
} from '../backend/LocalApiModels';
import {
  ProductionApplicationSnapshot,
  ProductionCoordinatorResult,
  ProductionCoordinatorResultCode
} from '../integration/TailscaleApplicationCoordinator';
import {
  ProductionIpcAuthRequest,
  ProductionIpcAuthResult,
  ProductionIpcCodec,
  ProductionIpcCommand,
  ProductionIpcCommandAction,
  ProductionIpcStateKind,
  ProductionIpcStateMessage
} from './ProductionIpcCodec';

export const PRODUCTION_IPC_BUNDLE_NAME: string =
  'com.macroxie04.tailscaleharmonyos';
export const PRODUCTION_IPC_COMMAND_EVENT: string =
  PRODUCTION_IPC_BUNDLE_NAME + '.ipc.v1.COMMAND';
export const PRODUCTION_IPC_STATE_EVENT: string =
  PRODUCTION_IPC_BUNDLE_NAME + '.ipc.v1.STATE';
export const PRODUCTION_IPC_AUTH_REQUEST_EVENT: string =
  PRODUCTION_IPC_BUNDLE_NAME + '.ipc.v1.AUTH_REQUEST';
export const PRODUCTION_IPC_AUTH_RESULT_EVENT: string =
  PRODUCTION_IPC_BUNDLE_NAME + '.ipc.v1.AUTH_RESULT';

const DEFAULT_COMMAND_TIMEOUT_MS: number = 30 * 1000;
const MAXIMUM_COMMAND_TIMEOUT_MS: number = 10 * 60 * 1000;
const AUTH_REQUEST_TIMEOUT_MS: number = 30 * 1000;
const MAXIMUM_REQUEST_AGE_MS: number = 2 * 60 * 1000;
const MAXIMUM_FUTURE_CLOCK_SKEW_MS: number = 30 * 1000;
const SNAPSHOT_COALESCE_MS: number = 200;
const MAXIMUM_CACHED_RESPONSES: number = 64;

export type ProductionIpcStateListener =
  (message: ProductionIpcStateMessage) => void;

export type ProductionIpcAuthenticationHandler =
  (url: string, allowDebugLocalHttp: boolean) => Promise<void>;

export interface ProductionIpcCommandHandler {
  handleCommand(
    command: ProductionIpcCommand
  ): Promise<ProductionIpcCommandOutcome>;
}

export class ProductionIpcCommandOutcome {
  readonly result: ProductionCoordinatorResult;
  readonly snapshot: ProductionApplicationSnapshot | undefined;
  private readonly profileItems: TailscaleLoginProfileView[];
  readonly profilesIncluded: boolean;
  readonly truncated: boolean;

  constructor(
    result: ProductionCoordinatorResult,
    snapshot: ProductionApplicationSnapshot | undefined = undefined,
    profiles: TailscaleLoginProfileView[] = [],
    profilesIncluded: boolean = false,
    truncated: boolean = false
  ) {
    this.result = result;
    this.snapshot = snapshot;
    this.profileItems = profiles.slice();
    this.profilesIncluded = profilesIncluded;
    this.truncated = truncated;
  }

  get profiles(): TailscaleLoginProfileView[] {
    return this.profileItems.slice();
  }
}

export class ProductionIpcStateAdmission {
  readonly accepted: boolean;
  readonly notifyListener: boolean;
  readonly hostChanged: boolean;

  constructor(
    accepted: boolean,
    notifyListener: boolean,
    hostChanged: boolean
  ) {
    this.accepted = accepted;
    this.notifyListener = notifyListener;
    this.hostChanged = hostChanged;
  }
}

/**
 * Pure ordering gate shared by the UI client and unit tests. A correlated
 * CommandResult remains resolvable even if a concurrently published snapshot
 * with a later sequence arrived first; its stale embedded snapshot is not
 * forwarded to observers.
 */
export class ProductionIpcStateSequenceGate {
  private activeHostId: string = '';
  private retiredHostIds: string[] = [];
  private lastSequence: number = 0;

  accept(
    message: ProductionIpcStateMessage,
    correlatedCommandResult: boolean
  ): ProductionIpcStateAdmission {
    let hostChanged: boolean = false;
    if (message.kind === ProductionIpcStateKind.HostReady) {
      if (this.isRetiredHost(message.hostId)) {
        return new ProductionIpcStateAdmission(false, false, false);
      }
      if (message.hostId !== this.activeHostId) {
        this.retireHost(this.activeHostId);
        this.activeHostId = message.hostId;
        this.lastSequence = 0;
        hostChanged = true;
      }
    } else if (this.activeHostId.length === 0) {
      if (this.retiredHostIds.length > 0) {
        const replacementDiscovery: boolean =
          message.kind === ProductionIpcStateKind.CommandResult &&
          correlatedCommandResult &&
          !this.isRetiredHost(message.hostId);
        if (!replacementDiscovery) {
          return new ProductionIpcStateAdmission(false, false, false);
        }
        this.activeHostId = message.hostId;
        this.lastSequence = 0;
        hostChanged = true;
      } else {
        this.activeHostId = message.hostId;
      }
    } else if (message.hostId !== this.activeHostId) {
      return new ProductionIpcStateAdmission(false, false, false);
    }

    const staleSequence: boolean =
      message.sequence > 0 &&
      message.sequence <= this.lastSequence;
    if (staleSequence && !correlatedCommandResult) {
      return new ProductionIpcStateAdmission(false, false, hostChanged);
    }
    if (!staleSequence && message.sequence > 0) {
      this.lastSequence = message.sequence;
    }
    if (message.kind === ProductionIpcStateKind.HostStopping) {
      this.retireHost(this.activeHostId);
      this.activeHostId = '';
      this.lastSequence = 0;
    }
    return new ProductionIpcStateAdmission(
      true,
      !staleSequence,
      hostChanged);
  }

  private isRetiredHost(hostId: string): boolean {
    for (let index: number = 0;
      index < this.retiredHostIds.length;
      index += 1) {
      if (this.retiredHostIds[index] === hostId) {
        return true;
      }
    }
    return false;
  }

  private retireHost(hostId: string): void {
    if (hostId.length === 0 || this.isRetiredHost(hostId)) {
      return;
    }
    this.retiredHostIds.push(hostId);
  }
}

class PendingStateRequest {
  readonly resolve:
    (message: ProductionIpcStateMessage) => void;
  readonly reject: (error: Error) => void;
  readonly timerId: number;

  constructor(
    resolve: (message: ProductionIpcStateMessage) => void,
    reject: (error: Error) => void,
    timerId: number
  ) {
    this.resolve = resolve;
    this.reject = reject;
    this.timerId = timerId;
  }
}

class PendingAuthRequest {
  readonly resolve: (accepted: boolean) => void;
  readonly timerId: number;

  constructor(
    resolve: (accepted: boolean) => void,
    timerId: number
  ) {
    this.resolve = resolve;
    this.timerId = timerId;
  }
}

/**
 * UI-process side of the production bridge.
 *
 * Call start() before starting VpnExtensionAbility so the initial HostReady
 * event cannot race the subscriber. Command results are request-ID correlated
 * and late replies are ignored after the bounded timeout.
 */
export class ProductionIpcUiClient {
  private subscriber:
    commonEventManager.CommonEventSubscriber | undefined = undefined;
  private started: boolean = false;
  private stateListener: ProductionIpcStateListener | undefined = undefined;
  private authenticationHandler:
    ProductionIpcAuthenticationHandler | undefined = undefined;
  private pending:
    Map<string, PendingStateRequest> =
      new Map<string, PendingStateRequest>();
  private readonly sequenceGate: ProductionIpcStateSequenceGate =
    new ProductionIpcStateSequenceGate();

  async start(): Promise<void> {
    if (this.started) {
      return;
    }
    const subscriber:
      commonEventManager.CommonEventSubscriber =
      await commonEventManager.createSubscriber({
        events: [
          PRODUCTION_IPC_STATE_EVENT,
          PRODUCTION_IPC_AUTH_REQUEST_EVENT
        ],
        publisherBundleName: PRODUCTION_IPC_BUNDLE_NAME
      });
    commonEventManager.subscribe(
      subscriber,
      (
        error: BusinessError,
        data: commonEventManager.CommonEventData
      ): void => {
        this.receive(error, data);
      });
    this.subscriber = subscriber;
    this.started = true;
  }

  async stop(): Promise<void> {
    if (!this.started) {
      return;
    }
    this.started = false;
    const subscriber:
      commonEventManager.CommonEventSubscriber | undefined =
      this.subscriber;
    this.subscriber = undefined;
    this.rejectPending('The production IPC client stopped');
    if (subscriber !== undefined) {
      await ProductionIpcCommonEvents.unsubscribe(subscriber);
    }
  }

  setStateListener(
    listener: ProductionIpcStateListener | undefined
  ): void {
    this.stateListener = listener;
  }

  setAuthenticationHandler(
    handler: ProductionIpcAuthenticationHandler | undefined
  ): void {
    this.authenticationHandler = handler;
  }

  request(
    action: ProductionIpcCommandAction,
    controlUrl: string = '',
    profileId: string = '',
    stableNodeId: string = '',
    allowLanAccess: boolean = false,
    foreground: boolean = false,
    timeoutMs: number = DEFAULT_COMMAND_TIMEOUT_MS
  ): Promise<ProductionIpcStateMessage> {
    if (!this.started) {
      return Promise.reject(
        new Error('The production IPC client is not started'));
    }
    const requestId: string =
      ProductionIpcCommonEvents.requestId('command');
    const command: ProductionIpcCommand =
      new ProductionIpcCommand(
        requestId,
        action,
        Date.now(),
        controlUrl,
        profileId,
        stableNodeId,
        allowLanAccess,
        foreground);
    const boundedTimeout: number =
      ProductionIpcCommonEvents.boundedTimeout(timeoutMs);

    return new Promise<ProductionIpcStateMessage>((
      resolve: (message: ProductionIpcStateMessage) => void,
      reject: (error: Error) => void
    ): void => {
      const timerId: number = setTimeout((): void => {
        const pending: PendingStateRequest | undefined =
          this.pending.get(requestId);
        if (pending === undefined) {
          return;
        }
        this.pending.delete(requestId);
        pending.reject(
          new Error('The VPN extension command timed out'));
      }, boundedTimeout);
      this.pending.set(
        requestId,
        new PendingStateRequest(resolve, reject, timerId));
      const encoded: string =
        ProductionIpcCodec.encodeCommand(command);
      ProductionIpcCommonEvents.publish(
        PRODUCTION_IPC_COMMAND_EVENT,
        encoded).catch((): void => {
        const pending: PendingStateRequest | undefined =
          this.pending.get(requestId);
        if (pending === undefined) {
          return;
        }
        this.pending.delete(requestId);
        clearTimeout(pending.timerId);
        pending.reject(
          new Error('The VPN extension command could not be sent'));
      });
    });
  }

  private receive(
    error: BusinessError,
    data: commonEventManager.CommonEventData
  ): void {
    if (error !== undefined || !this.started ||
      data === undefined ||
      typeof data.data !== 'string') {
      return;
    }
    if (data.event === PRODUCTION_IPC_STATE_EVENT) {
      this.receiveState(data.data);
      return;
    }
    if (data.event === PRODUCTION_IPC_AUTH_REQUEST_EVENT) {
      this.receiveAuthenticationRequest(data.data);
    }
  }

  private receiveState(encoded: string): void {
    let message: ProductionIpcStateMessage;
    try {
      message = ProductionIpcCodec.decodeStateMessage(encoded);
    } catch (error) {
      return;
    }
    if (!ProductionIpcCommonEvents.fresh(message.sentAtMs)) {
      return;
    }
    const correlatedPending: PendingStateRequest | undefined =
      message.kind === ProductionIpcStateKind.CommandResult &&
        message.requestId.length > 0 ?
        this.pending.get(message.requestId) : undefined;
    const admission: ProductionIpcStateAdmission =
      this.sequenceGate.accept(
        message,
        correlatedPending !== undefined);
    if (!admission.accepted) {
      return;
    }
    if (admission.hostChanged) {
      this.rejectPending(
        'The VPN extension restarted before the command completed',
        correlatedPending === undefined ? '' : message.requestId);
    }
    if (message.kind === ProductionIpcStateKind.HostStopping) {
      this.rejectPending(
        'The VPN extension stopped before the command completed');
    }
    if (message.kind === ProductionIpcStateKind.CommandResult &&
      message.requestId.length > 0) {
      const pending: PendingStateRequest | undefined =
        correlatedPending;
      if (pending !== undefined) {
        this.pending.delete(message.requestId);
        clearTimeout(pending.timerId);
        pending.resolve(message);
      }
    }
    const listener: ProductionIpcStateListener | undefined =
      this.stateListener;
    if (listener !== undefined && admission.notifyListener) {
      try {
        listener(message);
      } catch (error) {
      }
    }
  }

  private receiveAuthenticationRequest(encoded: string): void {
    let request: ProductionIpcAuthRequest;
    try {
      request = ProductionIpcCodec.decodeAuthRequest(encoded);
    } catch (error) {
      return;
    }
    if (!ProductionIpcCommonEvents.fresh(request.sentAtMs)) {
      return;
    }
    const handler: ProductionIpcAuthenticationHandler | undefined =
      this.authenticationHandler;
    if (handler === undefined) {
      this.publishAuthenticationResult(
        request.requestId,
        false,
        'No foreground browser handler is available');
      return;
    }
    handler(request.url, request.allowDebugLocalHttp).then(
      (): void => {
        this.publishAuthenticationResult(
          request.requestId,
          true,
          'The system browser accepted the authentication URL');
      },
      (): void => {
        this.publishAuthenticationResult(
          request.requestId,
          false,
          'The system browser rejected the authentication URL');
      });
  }

  private publishAuthenticationResult(
    requestId: string,
    accepted: boolean,
    detail: string
  ): void {
    const result: ProductionIpcAuthResult =
      new ProductionIpcAuthResult(
        requestId,
        Date.now(),
        accepted,
        detail);
    let encoded: string;
    try {
      encoded = ProductionIpcCodec.encodeAuthResult(result);
    } catch (error) {
      return;
    }
    ProductionIpcCommonEvents.publish(
      PRODUCTION_IPC_AUTH_RESULT_EVENT,
      encoded).catch((): void => {
    });
  }

  private rejectPending(
    detail: string,
    retainedRequestId: string = ''
  ): void {
    this.pending.forEach((
      pending: PendingStateRequest,
      requestId: string
    ): void => {
      if (requestId === retainedRequestId) {
        return;
      }
      clearTimeout(pending.timerId);
      pending.reject(new Error(detail));
      this.pending.delete(requestId);
    });
  }
}

/**
 * VpnExtensionAbility-process side of the production bridge.
 *
 * Commands are serialized to preserve coordinator generation ordering.
 * Duplicate request IDs replay a bounded cached response instead of executing
 * a lifecycle mutation twice. High-frequency snapshots are latest-wins
 * coalesced before publishing to stay below CommonEvent frequency limits.
 */
export class ProductionIpcExtensionHost {
  private readonly handler: ProductionIpcCommandHandler;
  private readonly hostId: string =
    ProductionIpcCommonEvents.requestId('host');
  private subscriber:
    commonEventManager.CommonEventSubscriber | undefined = undefined;
  private started: boolean = false;
  private stopping: boolean = false;
  private commandTail: Promise<void> = Promise.resolve();
  private stateTail: Promise<void> = Promise.resolve();
  private stateSequence: number = 0;
  private responseCache: Map<string, string> =
    new Map<string, string>();
  private responseOrder: string[] = [];
  private pendingAuth:
    Map<string, PendingAuthRequest> =
      new Map<string, PendingAuthRequest>();
  private pendingSnapshot:
    ProductionApplicationSnapshot | undefined = undefined;
  private snapshotTimerId: number = -1;
  private snapshotPublishRunning: boolean = false;

  constructor(handler: ProductionIpcCommandHandler) {
    this.handler = handler;
  }

  async start(): Promise<void> {
    if (this.started) {
      return;
    }
    const subscriber:
      commonEventManager.CommonEventSubscriber =
      await commonEventManager.createSubscriber({
        events: [
          PRODUCTION_IPC_COMMAND_EVENT,
          PRODUCTION_IPC_AUTH_RESULT_EVENT
        ],
        publisherBundleName: PRODUCTION_IPC_BUNDLE_NAME
      });
    commonEventManager.subscribe(
      subscriber,
      (
        error: BusinessError,
        data: commonEventManager.CommonEventData
      ): void => {
        this.receive(error, data);
      });
    this.subscriber = subscriber;
    this.started = true;
    this.stopping = false;
  }

  async stop(): Promise<void> {
    if (!this.started) {
      return;
    }
    this.stopping = true;
    this.started = false;
    if (this.snapshotTimerId >= 0) {
      clearTimeout(this.snapshotTimerId);
      this.snapshotTimerId = -1;
    }
    this.pendingSnapshot = undefined;
    this.resolvePendingAuth(false);
    const subscriber:
      commonEventManager.CommonEventSubscriber | undefined =
      this.subscriber;
    this.subscriber = undefined;
    if (subscriber !== undefined) {
      await ProductionIpcCommonEvents.unsubscribe(subscriber);
    }
  }

  publishHostReady(
    snapshot: ProductionApplicationSnapshot | undefined = undefined
  ): Promise<void> {
    return this.publishState(new ProductionIpcStateMessage(
      ProductionIpcStateKind.HostReady,
      this.hostId,
      '',
      this.nextStateSequence(),
      Date.now(),
      undefined,
      snapshot,
      [],
      false,
      false));
  }

  publishHostStopping(
    snapshot: ProductionApplicationSnapshot | undefined = undefined
  ): Promise<void> {
    this.stopping = true;
    return this.publishState(new ProductionIpcStateMessage(
      ProductionIpcStateKind.HostStopping,
      this.hostId,
      '',
      this.nextStateSequence(),
      Date.now(),
      undefined,
      snapshot,
      [],
      false,
      false));
  }

  publishSnapshot(snapshot: ProductionApplicationSnapshot): void {
    if (!this.started || this.stopping) {
      return;
    }
    this.pendingSnapshot = snapshot;
    if (this.snapshotTimerId >= 0 ||
      this.snapshotPublishRunning) {
      return;
    }
    this.snapshotTimerId = setTimeout((): void => {
      this.snapshotTimerId = -1;
      this.flushSnapshot();
    }, SNAPSHOT_COALESCE_MS);
  }

  requestAuthenticationOpen(
    url: string,
    allowDebugLocalHttp: boolean = false
  ): Promise<boolean> {
    if (!this.started || this.stopping) {
      return Promise.resolve(false);
    }
    const requestId: string =
      ProductionIpcCommonEvents.requestId('auth');
    const request: ProductionIpcAuthRequest =
      new ProductionIpcAuthRequest(
        requestId,
        Date.now(),
        url,
        allowDebugLocalHttp);
    let encoded: string;
    try {
      encoded = ProductionIpcCodec.encodeAuthRequest(request);
    } catch (error) {
      return Promise.resolve(false);
    }
    return new Promise<boolean>(
      (resolve: (accepted: boolean) => void): void => {
        const timerId: number = setTimeout((): void => {
          const pending: PendingAuthRequest | undefined =
            this.pendingAuth.get(requestId);
          if (pending === undefined) {
            return;
          }
          this.pendingAuth.delete(requestId);
          pending.resolve(false);
        }, AUTH_REQUEST_TIMEOUT_MS);
        this.pendingAuth.set(
          requestId,
          new PendingAuthRequest(resolve, timerId));
        ProductionIpcCommonEvents.publish(
          PRODUCTION_IPC_AUTH_REQUEST_EVENT,
          encoded).catch((): void => {
          const pending: PendingAuthRequest | undefined =
            this.pendingAuth.get(requestId);
          if (pending === undefined) {
            return;
          }
          this.pendingAuth.delete(requestId);
          clearTimeout(pending.timerId);
          pending.resolve(false);
        });
      });
  }

  private receive(
    error: BusinessError,
    data: commonEventManager.CommonEventData
  ): void {
    if (error !== undefined || !this.started || this.stopping ||
      data === undefined ||
      typeof data.data !== 'string') {
      return;
    }
    if (data.event === PRODUCTION_IPC_COMMAND_EVENT) {
      const encoded: string = data.data;
      this.commandTail = this.commandTail.then(
        async (): Promise<void> => {
          await this.receiveCommand(encoded);
        },
        async (): Promise<void> => {
          await this.receiveCommand(encoded);
        });
      return;
    }
    if (data.event === PRODUCTION_IPC_AUTH_RESULT_EVENT) {
      this.receiveAuthenticationResult(data.data);
    }
  }

  private async receiveCommand(encoded: string): Promise<void> {
    if (!this.started || this.stopping) {
      return;
    }
    let command: ProductionIpcCommand;
    try {
      command = ProductionIpcCodec.decodeCommand(encoded);
    } catch (error) {
      return;
    }
    const cached: string | undefined =
      this.responseCache.get(command.requestId);
    if (cached !== undefined) {
      await this.publishEncodedState(cached);
      return;
    }
    if (!ProductionIpcCommonEvents.fresh(command.sentAtMs)) {
      const stale: ProductionIpcCommandOutcome =
        new ProductionIpcCommandOutcome(
          ProductionCoordinatorResult.rejected(
            ProductionCoordinatorResultCode.InvalidState,
            'The cross-process command expired before execution'));
      await this.publishCommandResult(command.requestId, stale);
      return;
    }

    let outcome: ProductionIpcCommandOutcome;
    try {
      outcome = await this.handler.handleCommand(command);
    } catch (error) {
      outcome = new ProductionIpcCommandOutcome(
        ProductionCoordinatorResult.rejected(
          ProductionCoordinatorResultCode.InvalidState,
          'The VPN extension rejected the cross-process command'));
    }
    if (!this.started || this.stopping) {
      return;
    }
    await this.publishCommandResult(command.requestId, outcome);
  }

  private async publishCommandResult(
    requestId: string,
    outcome: ProductionIpcCommandOutcome
  ): Promise<void> {
    const message: ProductionIpcStateMessage =
      new ProductionIpcStateMessage(
        ProductionIpcStateKind.CommandResult,
        this.hostId,
        requestId,
        this.nextStateSequence(),
        Date.now(),
        outcome.result,
        outcome.snapshot,
        outcome.profiles,
        outcome.profilesIncluded,
        outcome.truncated);
    const encoded: string =
      ProductionIpcCodec.encodeStateMessage(message);
    this.cacheResponse(requestId, encoded);
    await this.publishEncodedState(encoded);
  }

  private flushSnapshot(): void {
    const snapshot: ProductionApplicationSnapshot | undefined =
      this.pendingSnapshot;
    if (!this.started || this.stopping || snapshot === undefined) {
      return;
    }
    this.pendingSnapshot = undefined;
    this.snapshotPublishRunning = true;
    const message: ProductionIpcStateMessage =
      new ProductionIpcStateMessage(
        ProductionIpcStateKind.Snapshot,
        this.hostId,
        '',
        this.nextStateSequence(),
        Date.now(),
        undefined,
        snapshot,
        [],
        false,
        false);
    this.publishState(message).finally((): void => {
      this.snapshotPublishRunning = false;
      if (this.pendingSnapshot !== undefined &&
        this.snapshotTimerId < 0 &&
        this.started &&
        !this.stopping) {
        this.snapshotTimerId = setTimeout((): void => {
          this.snapshotTimerId = -1;
          this.flushSnapshot();
        }, SNAPSHOT_COALESCE_MS);
      }
    });
  }

  private receiveAuthenticationResult(encoded: string): void {
    let result: ProductionIpcAuthResult;
    try {
      result = ProductionIpcCodec.decodeAuthResult(encoded);
    } catch (error) {
      return;
    }
    if (!ProductionIpcCommonEvents.fresh(result.sentAtMs)) {
      return;
    }
    const pending: PendingAuthRequest | undefined =
      this.pendingAuth.get(result.requestId);
    if (pending === undefined) {
      return;
    }
    this.pendingAuth.delete(result.requestId);
    clearTimeout(pending.timerId);
    pending.resolve(result.accepted);
  }

  private publishState(
    message: ProductionIpcStateMessage
  ): Promise<void> {
    if (!this.started) {
      return Promise.reject(
        new Error('The production IPC extension host is not started'));
    }
    const encoded: string =
      ProductionIpcCodec.encodeStateMessage(message);
    return this.publishEncodedState(encoded);
  }

  private publishEncodedState(encoded: string): Promise<void> {
    const operation: Promise<void> = this.stateTail.then(
      (): Promise<void> => {
        return ProductionIpcCommonEvents.publish(
          PRODUCTION_IPC_STATE_EVENT,
          encoded);
      },
      (): Promise<void> => {
        return ProductionIpcCommonEvents.publish(
          PRODUCTION_IPC_STATE_EVENT,
          encoded);
      });
    this.stateTail = operation.then(
      (): void => {
      },
      (): void => {
      });
    return operation;
  }

  private cacheResponse(requestId: string, encoded: string): void {
    if (this.responseCache.has(requestId)) {
      return;
    }
    this.responseCache.set(requestId, encoded);
    this.responseOrder.push(requestId);
    while (this.responseOrder.length > MAXIMUM_CACHED_RESPONSES) {
      const expired: string | undefined = this.responseOrder.shift();
      if (expired !== undefined) {
        this.responseCache.delete(expired);
      }
    }
  }

  private nextStateSequence(): number {
    this.stateSequence += 1;
    if (!Number.isSafeInteger(this.stateSequence) ||
      this.stateSequence <= 0) {
      this.stateSequence = 1;
    }
    return this.stateSequence;
  }

  private resolvePendingAuth(accepted: boolean): void {
    this.pendingAuth.forEach((pending: PendingAuthRequest): void => {
      clearTimeout(pending.timerId);
      pending.resolve(accepted);
    });
    this.pendingAuth.clear();
  }
}

class ProductionIpcCommonEvents {
  static requestId(prefix: string): string {
    const safePrefix: string =
      prefix.replace(/[^A-Za-z0-9._:-]/g, '').substring(0, 16);
    return safePrefix + ':' +
      Date.now().toString() + ':' +
      util.generateRandomUUID(false);
  }

  static fresh(timestampMs: number): boolean {
    if (!Number.isSafeInteger(timestampMs) || timestampMs <= 0) {
      return false;
    }
    const now: number = Date.now();
    return timestampMs >= now - MAXIMUM_REQUEST_AGE_MS &&
      timestampMs <= now + MAXIMUM_FUTURE_CLOCK_SKEW_MS;
  }

  static boundedTimeout(value: number): number {
    if (!Number.isSafeInteger(value) || value <= 0) {
      return DEFAULT_COMMAND_TIMEOUT_MS;
    }
    return Math.min(value, MAXIMUM_COMMAND_TIMEOUT_MS);
  }

  static publish(event: string, encoded: string): Promise<void> {
    return new Promise<void>((
      resolve: () => void,
      reject: (error: Error) => void
    ): void => {
      try {
        commonEventManager.publish(
          event,
          {
            bundleName: PRODUCTION_IPC_BUNDLE_NAME,
            data: encoded,
            isOrdered: false
          },
          (error: BusinessError): void => {
            if (error !== undefined) {
              reject(
                new Error('The bundle-targeted common event failed'));
              return;
            }
            resolve();
          });
      } catch (error) {
        reject(new Error('The common event service is unavailable'));
      }
    });
  }

  static unsubscribe(
    subscriber: commonEventManager.CommonEventSubscriber
  ): Promise<void> {
    return new Promise<void>((
      resolve: () => void
    ): void => {
      try {
        commonEventManager.unsubscribe(
          subscriber,
          (): void => {
            resolve();
          });
      } catch (error) {
        resolve();
      }
    });
  }
}

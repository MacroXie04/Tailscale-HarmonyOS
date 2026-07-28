import {
  LocalApiCodec,
  LocalApiErrorCode
} from './LocalApiTransport';
import {
  ErrorCategory,
  ErrorOrigin
} from '../state/StructuredError';
import { TailscaleBackendState } from './LocalApiModels';

const NOTIFICATION_SCHEMA: number = 1;
const MAX_NOTIFICATION_BYTES: number = 16 * 1024;
const MAX_AUTH_URL_LENGTH: number = 4096;
const MAX_ERROR_MESSAGE_LENGTH: number = 1024;

export enum EngineNotificationType {
  BackendStateChanged = 'BackendStateChanged',
  BrowseToURL = 'BrowseToURL',
  PrefsChanged = 'PrefsChanged',
  NetMapChanged = 'NetMapChanged',
  EngineStatusChanged = 'EngineStatusChanged',
  HealthChanged = 'HealthChanged',
  LoginProfilesChanged = 'LoginProfilesChanged',
  Error = 'Error'
}

export class EngineNotification {
  readonly schema: number;
  readonly generation: number;
  readonly type: EngineNotificationType;
  readonly backendState: TailscaleBackendState | undefined;
  readonly authUrl: string;
  readonly message: string;
  readonly present: boolean;
  readonly valid: boolean;
  readonly loginFinished: boolean;
  readonly rxBytes: number;
  readonly txBytes: number;
  readonly livePeers: number;
  readonly liveDerps: number;

  constructor(generation: number, type: EngineNotificationType,
    backendState: TailscaleBackendState | undefined, authUrl: string,
    message: string, present: boolean, valid: boolean,
    loginFinished: boolean, rxBytes: number, txBytes: number,
    livePeers: number, liveDerps: number) {
    this.schema = NOTIFICATION_SCHEMA;
    this.generation = generation;
    this.type = type;
    this.backendState = backendState;
    this.authUrl = authUrl;
    this.message = message;
    this.present = present;
    this.valid = valid;
    this.loginFinished = loginFinished;
    this.rxBytes = rxBytes;
    this.txBytes = txBytes;
    this.livePeers = livePeers;
    this.liveDerps = liveDerps;
  }
}

interface EngineNotificationWire {
  schema?: number;
  generation?: number;
  type?: string;
  state?: string;
  url?: string;
  message?: string;
  present?: boolean;
  valid?: boolean;
  loginFinished?: boolean;
  rxBytes?: number;
  txBytes?: number;
  livePeers?: number;
  liveDERPs?: number;
}

export class EngineNotificationDecoder {
  static decode(payload: Uint8Array,
    occurredAtMs: number): EngineNotification {
    if (payload.length === 0 || payload.length > MAX_NOTIFICATION_BYTES) {
      throw LocalApiCodec.error(
        LocalApiErrorCode.ResponseLimitExceeded,
        'The engine notification exceeded the supported size.',
        ErrorCategory.Runtime,
        ErrorOrigin.GoRuntime,
        'Engine notification exceeded the schema-1 bound',
        occurredAtMs);
    }
    const wire: EngineNotificationWire =
      LocalApiCodec.parseJsonObject(payload, occurredAtMs) as
        EngineNotificationWire;
    if (wire.schema !== NOTIFICATION_SCHEMA) {
      throw LocalApiCodec.malformed(
        'Engine notification used an unsupported schema', occurredAtMs);
    }
    if (wire.generation === undefined ||
      typeof wire.generation !== 'number' ||
      !Number.isSafeInteger(wire.generation) || wire.generation < 0) {
      throw LocalApiCodec.malformed(
        'Engine notification contained an invalid generation',
        occurredAtMs);
    }
    if (wire.type === undefined || typeof wire.type !== 'string') {
      throw LocalApiCodec.malformed(
        'Engine notification did not contain a type', occurredAtMs);
    }
    const type: EngineNotificationType =
      EngineNotificationDecoder.type(wire.type, occurredAtMs);
    let backendState: TailscaleBackendState | undefined = undefined;
    let authUrl: string = '';
    let message: string = '';
    let present: boolean = false;
    let valid: boolean = false;
    let loginFinished: boolean = false;
    let rxBytes: number = 0;
    let txBytes: number = 0;
    let livePeers: number = 0;
    let liveDerps: number = 0;

    switch (type) {
      case EngineNotificationType.BackendStateChanged:
        backendState =
          EngineNotificationDecoder.backendState(wire.state, occurredAtMs);
        break;
      case EngineNotificationType.BrowseToURL:
        authUrl = EngineNotificationDecoder.boundedString(
          wire.url, 'BrowseToURL.url', MAX_AUTH_URL_LENGTH, occurredAtMs);
        if (authUrl.length === 0) {
          throw LocalApiCodec.malformed(
            'BrowseToURL notification contained an empty URL',
            occurredAtMs);
        }
        break;
      case EngineNotificationType.PrefsChanged:
        valid = EngineNotificationDecoder.requiredBoolean(
          wire.valid, 'PrefsChanged.valid', occurredAtMs);
        break;
      case EngineNotificationType.NetMapChanged:
      case EngineNotificationType.HealthChanged:
        present = EngineNotificationDecoder.requiredBoolean(
          wire.present, type + '.present', occurredAtMs);
        break;
      case EngineNotificationType.EngineStatusChanged:
        rxBytes = EngineNotificationDecoder.nonNegativeInteger(
          wire.rxBytes, 'EngineStatusChanged.rxBytes', occurredAtMs);
        txBytes = EngineNotificationDecoder.nonNegativeInteger(
          wire.txBytes, 'EngineStatusChanged.txBytes', occurredAtMs);
        livePeers = EngineNotificationDecoder.nonNegativeInteger(
          wire.livePeers, 'EngineStatusChanged.livePeers', occurredAtMs);
        liveDerps = EngineNotificationDecoder.nonNegativeInteger(
          wire.liveDERPs, 'EngineStatusChanged.liveDERPs', occurredAtMs);
        break;
      case EngineNotificationType.LoginProfilesChanged:
        loginFinished = EngineNotificationDecoder.requiredBoolean(
          wire.loginFinished,
          'LoginProfilesChanged.loginFinished',
          occurredAtMs);
        break;
      case EngineNotificationType.Error:
        message = EngineNotificationDecoder.boundedString(
          wire.message, 'Error.message',
          MAX_ERROR_MESSAGE_LENGTH, occurredAtMs);
        if (message.length === 0) {
          throw LocalApiCodec.malformed(
            'Error notification contained an empty message',
            occurredAtMs);
        }
        break;
      default:
        throw LocalApiCodec.malformed(
          'Engine notification type was not handled', occurredAtMs);
    }

    return new EngineNotification(
      wire.generation,
      type,
      backendState,
      authUrl,
      message,
      present,
      valid,
      loginFinished,
      rxBytes,
      txBytes,
      livePeers,
      liveDerps);
  }

  private static type(value: string,
    occurredAtMs: number): EngineNotificationType {
    switch (value) {
      case EngineNotificationType.BackendStateChanged:
        return EngineNotificationType.BackendStateChanged;
      case EngineNotificationType.BrowseToURL:
        return EngineNotificationType.BrowseToURL;
      case EngineNotificationType.PrefsChanged:
        return EngineNotificationType.PrefsChanged;
      case EngineNotificationType.NetMapChanged:
        return EngineNotificationType.NetMapChanged;
      case EngineNotificationType.EngineStatusChanged:
        return EngineNotificationType.EngineStatusChanged;
      case EngineNotificationType.HealthChanged:
        return EngineNotificationType.HealthChanged;
      case EngineNotificationType.LoginProfilesChanged:
        return EngineNotificationType.LoginProfilesChanged;
      case EngineNotificationType.Error:
        return EngineNotificationType.Error;
      default:
        throw LocalApiCodec.malformed(
          'Engine notification contained an unknown type',
          occurredAtMs);
    }
  }

  private static backendState(value: string | undefined,
    occurredAtMs: number): TailscaleBackendState {
    switch (value) {
      case TailscaleBackendState.NoState:
        return TailscaleBackendState.NoState;
      case TailscaleBackendState.InUseOtherUser:
        return TailscaleBackendState.InUseOtherUser;
      case TailscaleBackendState.NeedsLogin:
        return TailscaleBackendState.NeedsLogin;
      case TailscaleBackendState.NeedsMachineAuth:
        return TailscaleBackendState.NeedsMachineAuth;
      case TailscaleBackendState.Stopped:
        return TailscaleBackendState.Stopped;
      case TailscaleBackendState.Starting:
        return TailscaleBackendState.Starting;
      case TailscaleBackendState.Running:
        return TailscaleBackendState.Running;
      default:
        throw LocalApiCodec.malformed(
          'BackendStateChanged notification contained an unknown state',
          occurredAtMs);
    }
  }

  private static boundedString(value: string | undefined, field: string,
    maximumLength: number, occurredAtMs: number): string {
    if (value === undefined || typeof value !== 'string' ||
      value.length > maximumLength || value.includes('\u0000')) {
      throw LocalApiCodec.malformed(
        'Engine notification contained an invalid ' + field,
        occurredAtMs);
    }
    return value;
  }

  private static requiredBoolean(value: boolean | undefined, field: string,
    occurredAtMs: number): boolean {
    if (value === undefined || typeof value !== 'boolean') {
      throw LocalApiCodec.malformed(
        'Engine notification contained an invalid ' + field,
        occurredAtMs);
    }
    return value;
  }

  private static nonNegativeInteger(value: number | undefined, field: string,
    occurredAtMs: number): number {
    if (value === undefined || typeof value !== 'number' ||
      !Number.isSafeInteger(value) || value < 0) {
      throw LocalApiCodec.malformed(
        'Engine notification contained an invalid ' + field,
        occurredAtMs);
    }
    return value;
  }
}

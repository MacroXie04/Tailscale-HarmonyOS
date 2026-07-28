import { util } from '@kit.ArkTS';
import {
  ErrorCategory,
  ErrorOrigin,
  StructuredError,
  StructuredErrorCatalogue
} from '../state/StructuredError';

export const LOCAL_API_ABI_VERSION_1_1: number = 0x01001000;
export const LOCAL_API_MAX_METHOD_BYTES: number = 16;
export const LOCAL_API_MAX_PATH_BYTES: number = 2048;
export const LOCAL_API_MAX_BODY_BYTES: number = 1024 * 1024;
export const LOCAL_API_MAX_RESPONSE_BYTES: number = 4 * 1024 * 1024;
export const LOCAL_API_MIN_TIMEOUT_MS: number = 100;
export const LOCAL_API_MAX_TIMEOUT_MS: number = 60000;
export const LOCAL_API_MAX_CONTENT_TYPE_BYTES: number = 95;
export const LOCAL_API_DEFAULT_TIMEOUT_MS: number = 10000;

export enum LocalApiMethod {
  Get = 'GET',
  Head = 'HEAD',
  Post = 'POST',
  Patch = 'PATCH',
  Delete = 'DELETE'
}

// Values are kept identical to engine/abi/tailscale_harmony.h.
export enum LocalApiNativeResult {
  Ok = 0,
  InvalidArgument = 1,
  InvalidState = 2,
  AlreadyRunning = 3,
  NotSupported = 4,
  SystemError = 5,
  OutOfMemory = 6,
  AbiMismatch = 7,
  LimitExceeded = 8,
  Timeout = 9,
  Cancelled = 10,
  PlatformNotReady = 11,
  SecureStoreError = 12
}

export enum LocalApiErrorCode {
  InvalidRequest = 'TSH-LOCALAPI-INVALID-REQUEST-001',
  RequestLimitExceeded = 'TSH-LOCALAPI-REQUEST-LIMIT-001',
  AbiMismatch = 'TSH-LOCALAPI-ABI-MISMATCH-001',
  NativeInvalidState = 'TSH-LOCALAPI-NATIVE-STATE-001',
  NativeNotSupported = 'TSH-LOCALAPI-NATIVE-UNSUPPORTED-001',
  NativeLimitExceeded = 'TSH-LOCALAPI-NATIVE-LIMIT-001',
  NativeTimeout = 'TSH-LOCALAPI-NATIVE-TIMEOUT-001',
  NativeCancelled = 'TSH-LOCALAPI-NATIVE-CANCELLED-001',
  NativePlatformNotReady = 'TSH-LOCALAPI-PLATFORM-NOT-READY-001',
  NativeSecureStore = 'TSH-LOCALAPI-SECURE-STORE-001',
  NativeFailure = 'TSH-LOCALAPI-NATIVE-FAILURE-001',
  HttpFailure = 'TSH-LOCALAPI-HTTP-001',
  InvalidContentType = 'TSH-LOCALAPI-CONTENT-TYPE-001',
  ResponseLimitExceeded = 'TSH-LOCALAPI-RESPONSE-LIMIT-001',
  InvalidUtf8 = 'TSH-LOCALAPI-UTF8-001',
  InvalidJson = 'TSH-LOCALAPI-JSON-001',
  MalformedResponse = 'TSH-LOCALAPI-MALFORMED-001'
}

export class LocalApiRequest {
  readonly abiVersion: number;
  readonly method: LocalApiMethod;
  readonly path: string;
  readonly body: Uint8Array;
  readonly timeoutMs: number;

  constructor(method: LocalApiMethod, path: string, body: Uint8Array,
    timeoutMs: number = LOCAL_API_DEFAULT_TIMEOUT_MS,
    abiVersion: number = LOCAL_API_ABI_VERSION_1_1) {
    this.abiVersion = abiVersion;
    this.method = method;
    this.path = path;
    this.body = copyBytes(body);
    this.timeoutMs = timeoutMs;
  }
}

export class LocalApiResponse {
  readonly abiVersion: number;
  readonly nativeResult: LocalApiNativeResult;
  readonly statusCode: number;
  readonly body: Uint8Array;
  readonly contentType: string;

  constructor(nativeResult: LocalApiNativeResult, statusCode: number,
    body: Uint8Array, contentType: string,
    abiVersion: number = LOCAL_API_ABI_VERSION_1_1) {
    this.abiVersion = abiVersion;
    this.nativeResult = nativeResult;
    this.statusCode = statusCode;
    this.body = copyBytes(body);
    this.contentType = contentType;
  }
}

export interface LocalApiTransport {
  request(request: LocalApiRequest): Promise<LocalApiResponse>;
}

export class LocalApiError extends Error {
  readonly code: LocalApiErrorCode;
  readonly nativeResult: LocalApiNativeResult;
  readonly statusCode: number;
  readonly retryable: boolean;
  readonly structuredError: StructuredError;

  constructor(code: LocalApiErrorCode, message: string,
    category: ErrorCategory, origin: ErrorOrigin, technicalDiagnostic: string,
    occurredAtMs: number, nativeResult: LocalApiNativeResult =
      LocalApiNativeResult.Ok, statusCode: number = 0,
    retryable: boolean = false) {
    super(message);
    this.name = 'LocalApiError';
    this.code = code;
    this.nativeResult = nativeResult;
    this.statusCode = statusCode;
    this.retryable = retryable;
    this.structuredError = StructuredErrorCatalogue.create(
      category,
      technicalDiagnostic,
      'LocalAPI request failed; request bodies and response bodies are omitted',
      origin,
      occurredAtMs);
  }
}

export class LocalApiCodec {
  static encodeUtf8(value: string): Uint8Array {
    return new util.TextEncoder().encodeInto(value);
  }

  static decodeUtf8(value: Uint8Array, occurredAtMs: number): string {
    if (value.length > LOCAL_API_MAX_RESPONSE_BYTES) {
      throw LocalApiCodec.error(
        LocalApiErrorCode.ResponseLimitExceeded,
        'The LocalAPI response exceeded the supported size.',
        ErrorCategory.ControlPlane,
        ErrorOrigin.Native,
        'LocalAPI response exceeded the ABI 1.1 response bound',
        occurredAtMs);
    }
    try {
      return util.TextDecoder
        .create('utf-8', {
          fatal: true,
          ignoreBOM: true
        })
        .decodeToString(value);
    } catch (error) {
      throw LocalApiCodec.error(
        LocalApiErrorCode.InvalidUtf8,
        'The LocalAPI response was not valid UTF-8.',
        ErrorCategory.ControlPlane,
        ErrorOrigin.Native,
        'LocalAPI returned invalid UTF-8',
        occurredAtMs);
    }
  }

  static encodeJson(value: Object, occurredAtMs: number): Uint8Array {
    let json: string;
    try {
      json = JSON.stringify(value);
    } catch (error) {
      throw LocalApiCodec.error(
        LocalApiErrorCode.InvalidRequest,
        'The LocalAPI request could not be encoded.',
        ErrorCategory.Authentication,
        ErrorOrigin.ArkTS,
        'LocalAPI request JSON encoding failed',
        occurredAtMs);
    }
    const body: Uint8Array = LocalApiCodec.encodeUtf8(json);
    if (body.length > LOCAL_API_MAX_BODY_BYTES) {
      throw LocalApiCodec.error(
        LocalApiErrorCode.RequestLimitExceeded,
        'The LocalAPI request exceeded the supported size.',
        ErrorCategory.Authentication,
        ErrorOrigin.ArkTS,
        'LocalAPI request exceeded the ABI 1.1 body bound',
        occurredAtMs);
    }
    return body;
  }

  static parseJsonObject(value: Uint8Array, occurredAtMs: number): Object {
    const text: string = LocalApiCodec.decodeUtf8(value, occurredAtMs);
    if (text.length === 0) {
      throw LocalApiCodec.malformed(
        'LocalAPI returned an empty JSON response', occurredAtMs);
    }
    try {
      const decoded: Object = JSON.parse(text);
      if (decoded === null || Array.isArray(decoded) ||
        typeof decoded !== 'object') {
        throw LocalApiCodec.malformed(
          'LocalAPI JSON response was not an object', occurredAtMs);
      }
      return decoded;
    } catch (error) {
      if (error instanceof LocalApiError) {
        throw error;
      }
      throw LocalApiCodec.error(
        LocalApiErrorCode.InvalidJson,
        'The LocalAPI response was not valid JSON.',
        ErrorCategory.ControlPlane,
        ErrorOrigin.Native,
        'LocalAPI returned invalid JSON',
        occurredAtMs);
    }
  }

  static parseJsonArray(value: Uint8Array, occurredAtMs: number): Object[] {
    const text: string = LocalApiCodec.decodeUtf8(value, occurredAtMs);
    if (text.length === 0) {
      throw LocalApiCodec.malformed(
        'LocalAPI returned an empty JSON response', occurredAtMs);
    }
    try {
      const decoded: Object[] = JSON.parse(text);
      if (!Array.isArray(decoded)) {
        throw LocalApiCodec.malformed(
          'LocalAPI JSON response was not an array', occurredAtMs);
      }
      return decoded;
    } catch (error) {
      if (error instanceof LocalApiError) {
        throw error;
      }
      throw LocalApiCodec.error(
        LocalApiErrorCode.InvalidJson,
        'The LocalAPI response was not valid JSON.',
        ErrorCategory.ControlPlane,
        ErrorOrigin.Native,
        'LocalAPI returned invalid JSON',
        occurredAtMs);
    }
  }

  static validateRequest(request: LocalApiRequest, occurredAtMs: number): void {
    if (request.abiVersion !== LOCAL_API_ABI_VERSION_1_1) {
      throw LocalApiCodec.error(
        LocalApiErrorCode.AbiMismatch,
        'The LocalAPI ABI version is incompatible.',
        ErrorCategory.LibraryLoad,
        ErrorOrigin.ArkTS,
        'LocalAPI request ABI does not match ABI 1.1',
        occurredAtMs);
    }
    const methodLength: number =
      LocalApiCodec.encodeUtf8(request.method).length;
    const pathLength: number =
      LocalApiCodec.encodeUtf8(request.path).length;
    if (methodLength === 0 || methodLength > LOCAL_API_MAX_METHOD_BYTES ||
      pathLength === 0 || pathLength > LOCAL_API_MAX_PATH_BYTES ||
      request.body.length > LOCAL_API_MAX_BODY_BYTES) {
      throw LocalApiCodec.error(
        LocalApiErrorCode.RequestLimitExceeded,
        'The LocalAPI request exceeded the supported size.',
        ErrorCategory.Authentication,
        ErrorOrigin.ArkTS,
        'LocalAPI request exceeded an ABI 1.1 bound',
        occurredAtMs);
    }
    if (!request.path.startsWith('/localapi/v0/') ||
      request.path.includes('\u0000') || request.path.includes('\\') ||
      /[\u0000-\u0020\u007f]/.test(request.path) ||
      request.path.includes('/../') || request.path.includes('/./')) {
      throw LocalApiCodec.error(
        LocalApiErrorCode.InvalidRequest,
        'The LocalAPI request path is invalid.',
        ErrorCategory.Authentication,
        ErrorOrigin.ArkTS,
        'LocalAPI request path failed validation',
        occurredAtMs);
    }
    const pathOnly: string = request.path.split('?')[0];
    const segments: string[] = pathOnly.split('/');
    for (let index: number = 0; index < segments.length; index++) {
      let decodedSegment: string;
      try {
        decodedSegment = decodeURIComponent(segments[index]);
      } catch (error) {
        throw LocalApiCodec.error(
          LocalApiErrorCode.InvalidRequest,
          'The LocalAPI request path is invalid.',
          ErrorCategory.Authentication,
          ErrorOrigin.ArkTS,
          'LocalAPI request path contained invalid escaping',
          occurredAtMs);
      }
      if (decodedSegment === '.' || decodedSegment === '..') {
        throw LocalApiCodec.error(
          LocalApiErrorCode.InvalidRequest,
          'The LocalAPI request path is invalid.',
          ErrorCategory.Authentication,
          ErrorOrigin.ArkTS,
          'LocalAPI request path contained a traversal segment',
          occurredAtMs);
      }
    }
    if (request.timeoutMs < LOCAL_API_MIN_TIMEOUT_MS ||
      request.timeoutMs > LOCAL_API_MAX_TIMEOUT_MS) {
      throw LocalApiCodec.error(
        LocalApiErrorCode.InvalidRequest,
        'The LocalAPI timeout is invalid.',
        ErrorCategory.Authentication,
        ErrorOrigin.ArkTS,
        'LocalAPI request timeout was outside ABI 1.1 bounds',
        occurredAtMs);
    }
  }

  static validateResponse(response: LocalApiResponse,
    occurredAtMs: number): void {
    if (response.abiVersion !== LOCAL_API_ABI_VERSION_1_1) {
      throw LocalApiCodec.error(
        LocalApiErrorCode.AbiMismatch,
        'The LocalAPI ABI version is incompatible.',
        ErrorCategory.LibraryLoad,
        ErrorOrigin.Native,
        'LocalAPI response ABI does not match ABI 1.1',
        occurredAtMs,
        response.nativeResult,
        response.statusCode);
    }
    if (response.body.length > LOCAL_API_MAX_RESPONSE_BYTES) {
      throw LocalApiCodec.error(
        LocalApiErrorCode.ResponseLimitExceeded,
        'The LocalAPI response exceeded the supported size.',
        ErrorCategory.ControlPlane,
        ErrorOrigin.Native,
        'LocalAPI response exceeded the ABI 1.1 response bound',
        occurredAtMs,
        response.nativeResult,
        response.statusCode);
    }
    if (LocalApiCodec.encodeUtf8(response.contentType).length >
      LOCAL_API_MAX_CONTENT_TYPE_BYTES) {
      throw LocalApiCodec.error(
        LocalApiErrorCode.InvalidContentType,
        'The LocalAPI response metadata was invalid.',
        ErrorCategory.ControlPlane,
        ErrorOrigin.Native,
        'LocalAPI response content type exceeded ABI 1.1 capacity',
        occurredAtMs,
        response.nativeResult,
        response.statusCode);
    }
    if (response.nativeResult !== LocalApiNativeResult.Ok) {
      throw LocalApiCodec.nativeError(response.nativeResult, occurredAtMs);
    }
    if (!Number.isInteger(response.statusCode) ||
      response.statusCode < 100 || response.statusCode > 599) {
      throw LocalApiCodec.malformed(
        'LocalAPI returned an invalid HTTP status', occurredAtMs);
    }
  }

  static requireJsonContentType(response: LocalApiResponse,
    occurredAtMs: number): void {
    const normalized: string = response.contentType.toLowerCase();
    if (!normalized.startsWith('application/json')) {
      throw LocalApiCodec.error(
        LocalApiErrorCode.InvalidContentType,
        'The LocalAPI response had an unexpected content type.',
        ErrorCategory.ControlPlane,
        ErrorOrigin.Native,
        'LocalAPI JSON endpoint returned a non-JSON content type',
        occurredAtMs,
        response.nativeResult,
        response.statusCode);
    }
  }

  static malformed(technicalDiagnostic: string,
    occurredAtMs: number): LocalApiError {
    return LocalApiCodec.error(
      LocalApiErrorCode.MalformedResponse,
      'The LocalAPI response was malformed.',
      ErrorCategory.ControlPlane,
      ErrorOrigin.Native,
      technicalDiagnostic,
      occurredAtMs);
  }

  static error(code: LocalApiErrorCode, message: string,
    category: ErrorCategory, origin: ErrorOrigin, technicalDiagnostic: string,
    occurredAtMs: number, nativeResult: LocalApiNativeResult =
      LocalApiNativeResult.Ok, statusCode: number = 0,
    retryable: boolean = false): LocalApiError {
    return new LocalApiError(
      code,
      message,
      category,
      origin,
      technicalDiagnostic,
      occurredAtMs,
      nativeResult,
      statusCode,
      retryable);
  }

  private static nativeError(nativeResult: LocalApiNativeResult,
    occurredAtMs: number): LocalApiError {
    switch (nativeResult) {
      case LocalApiNativeResult.AbiMismatch:
        return LocalApiCodec.error(
          LocalApiErrorCode.AbiMismatch,
          'The LocalAPI ABI version is incompatible.',
          ErrorCategory.LibraryLoad,
          ErrorOrigin.Native,
          'Native LocalAPI rejected ABI 1.1',
          occurredAtMs,
          nativeResult);
      case LocalApiNativeResult.InvalidState:
      case LocalApiNativeResult.AlreadyRunning:
        return LocalApiCodec.error(
          LocalApiErrorCode.NativeInvalidState,
          'The Tailscale backend is not ready for this request.',
          ErrorCategory.EngineInitialization,
          ErrorOrigin.Native,
          'Native LocalAPI rejected the current lifecycle state',
          occurredAtMs,
          nativeResult,
          0,
          true);
      case LocalApiNativeResult.NotSupported:
        return LocalApiCodec.error(
          LocalApiErrorCode.NativeNotSupported,
          'This LocalAPI operation is not supported by the runtime.',
          ErrorCategory.UnsupportedPlatform,
          ErrorOrigin.Native,
          'Native LocalAPI reported an unsupported operation',
          occurredAtMs,
          nativeResult);
      case LocalApiNativeResult.LimitExceeded:
      case LocalApiNativeResult.OutOfMemory:
        return LocalApiCodec.error(
          LocalApiErrorCode.NativeLimitExceeded,
          'The LocalAPI request exceeded a native runtime limit.',
          ErrorCategory.Runtime,
          ErrorOrigin.Native,
          'Native LocalAPI reported a resource or size limit',
          occurredAtMs,
          nativeResult);
      case LocalApiNativeResult.Timeout:
        return LocalApiCodec.error(
          LocalApiErrorCode.NativeTimeout,
          'The LocalAPI request timed out.',
          ErrorCategory.ControlPlane,
          ErrorOrigin.Native,
          'Native LocalAPI request timed out',
          occurredAtMs,
          nativeResult,
          0,
          true);
      case LocalApiNativeResult.Cancelled:
        return LocalApiCodec.error(
          LocalApiErrorCode.NativeCancelled,
          'The LocalAPI request was cancelled.',
          ErrorCategory.Lifecycle,
          ErrorOrigin.Native,
          'Native LocalAPI request was cancelled',
          occurredAtMs,
          nativeResult,
          0,
          true);
      case LocalApiNativeResult.PlatformNotReady:
        return LocalApiCodec.error(
          LocalApiErrorCode.NativePlatformNotReady,
          'The HarmonyOS platform adapters are not ready.',
          ErrorCategory.EngineInitialization,
          ErrorOrigin.Platform,
          'Native LocalAPI rejected a write before platform readiness',
          occurredAtMs,
          nativeResult,
          0,
          true);
      case LocalApiNativeResult.SecureStoreError:
        return LocalApiCodec.error(
          LocalApiErrorCode.NativeSecureStore,
          'Secure Tailscale identity storage is unavailable.',
          ErrorCategory.StateStore,
          ErrorOrigin.StateStore,
          'Native LocalAPI reported a secure state-store failure',
          occurredAtMs,
          nativeResult);
      case LocalApiNativeResult.InvalidArgument:
        return LocalApiCodec.error(
          LocalApiErrorCode.InvalidRequest,
          'The native LocalAPI request was invalid.',
          ErrorCategory.Authentication,
          ErrorOrigin.Native,
          'Native LocalAPI rejected the request arguments',
          occurredAtMs,
          nativeResult);
      default:
        return LocalApiCodec.error(
          LocalApiErrorCode.NativeFailure,
          'The native LocalAPI request failed.',
          ErrorCategory.Runtime,
          ErrorOrigin.Native,
          'Native LocalAPI reported a runtime failure',
          occurredAtMs,
          nativeResult,
          0,
          true);
    }
  }
}

function copyBytes(value: Uint8Array): Uint8Array {
  const copy: Uint8Array = new Uint8Array(value.length);
  copy.set(value);
  return copy;
}

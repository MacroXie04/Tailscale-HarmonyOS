import { DiagnosticRedactor } from '../utils/Logger';

export enum ErrorCategory {
  Toolchain = 'Toolchain',
  LibraryLoad = 'LibraryLoad',
  Runtime = 'Runtime',
  EngineInitialization = 'EngineInitialization',
  StateStore = 'StateStore',
  HUKS = 'HUKS',
  Authentication = 'Authentication',
  Browser = 'Browser',
  ControlPlane = 'ControlPlane',
  VpnAuthorization = 'VpnAuthorization',
  VpnConfiguration = 'VpnConfiguration',
  Tun = 'Tun',
  SocketProtection = 'SocketProtection',
  NetworkMonitor = 'NetworkMonitor',
  DNS = 'DNS',
  PeerConnectivity = 'PeerConnectivity',
  ExitNode = 'ExitNode',
  Lifecycle = 'Lifecycle',
  UnsupportedPlatform = 'UnsupportedPlatform'
}

export enum StructuredErrorCode {
  Toolchain = 'TSH-TOOLCHAIN-001',
  LibraryLoad = 'TSH-LIBRARY-LOAD-001',
  Runtime = 'TSH-RUNTIME-001',
  EngineInitialization = 'TSH-ENGINE-INIT-001',
  StateStore = 'TSH-STATE-STORE-001',
  HUKS = 'TSH-HUKS-001',
  Authentication = 'TSH-AUTHENTICATION-001',
  Browser = 'TSH-BROWSER-001',
  ControlPlane = 'TSH-CONTROL-PLANE-001',
  VpnAuthorization = 'TSH-VPN-AUTHORIZATION-001',
  VpnConfiguration = 'TSH-VPN-CONFIGURATION-001',
  Tun = 'TSH-TUN-001',
  SocketProtection = 'TSH-SOCKET-PROTECTION-001',
  NetworkMonitor = 'TSH-NETWORK-MONITOR-001',
  DNS = 'TSH-DNS-001',
  PeerConnectivity = 'TSH-PEER-CONNECTIVITY-001',
  ExitNode = 'TSH-EXIT-NODE-001',
  Lifecycle = 'TSH-LIFECYCLE-001',
  UnsupportedPlatform = 'TSH-UNSUPPORTED-PLATFORM-001'
}

export enum ErrorRecoverability {
  Retryable = 'Retryable',
  UserActionRequired = 'UserActionRequired',
  ResetRequired = 'ResetRequired',
  Fatal = 'Fatal',
  Unsupported = 'Unsupported'
}

export enum RecommendedAction {
  Retry = 'Retry',
  RestartApplication = 'RestartApplication',
  ResetSecureState = 'ResetSecureState',
  SignInAgain = 'SignInAgain',
  OpenBrowserAgain = 'OpenBrowserAgain',
  CheckNetwork = 'CheckNetwork',
  RequestVpnAuthorization = 'RequestVpnAuthorization',
  Disconnect = 'Disconnect',
  DisableExitNode = 'DisableExitNode',
  UpdateApplication = 'UpdateApplication',
  ViewDiagnostics = 'ViewDiagnostics'
}

export enum ErrorOrigin {
  None = 'None',
  ArkTS = 'ArkTS',
  Native = 'Native',
  GoRuntime = 'GoRuntime',
  Platform = 'Platform',
  ControlPlane = 'ControlPlane',
  StateStore = 'StateStore',
  User = 'User',
  Unknown = 'Unknown'
}

class StructuredErrorDefinition {
  readonly category: ErrorCategory;
  readonly code: StructuredErrorCode;
  readonly userMessage: string;
  readonly recoverability: ErrorRecoverability;
  readonly recommendedAction: RecommendedAction;

  constructor(category: ErrorCategory, code: StructuredErrorCode, userMessage: string,
    recoverability: ErrorRecoverability, recommendedAction: RecommendedAction) {
    this.category = category;
    this.code = code;
    this.userMessage = userMessage;
    this.recoverability = recoverability;
    this.recommendedAction = recommendedAction;
  }
}

export class StructuredErrorRedactor {
  private static readonly MAX_DIAGNOSTIC_LENGTH: number = 2048;
  private static readonly MAX_CONTEXT_LENGTH: number = 1024;

  static redactDiagnostic(input: string): string {
    return StructuredErrorRedactor.redactAndBound(
      input, StructuredErrorRedactor.MAX_DIAGNOSTIC_LENGTH);
  }

  static redactContext(input: string): string {
    return StructuredErrorRedactor.redactAndBound(
      input, StructuredErrorRedactor.MAX_CONTEXT_LENGTH);
  }

  private static redactAndBound(input: string, maximumLength: number): string {
    let output: string = DiagnosticRedactor.redact(input);
    output = output.replace(/https?:\/\/[^\s"'<>]+/gi, '[REDACTED_URL]');
    output = output.replace(
      /\b(tskey|nodekey|machinekey|privkey|machine-private|node-private)[-:=/][A-Za-z0-9+/_=-]+/gi,
      '[REDACTED_KEY]');
    output = output.replace(/\beyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\b/g,
      '[REDACTED_TOKEN]');
    output = output.replace(/(panic(?:\s+value)?\s*[:=]\s*)[^\r\n]+/gi,
      '$1[REDACTED]');
    if (output.length > maximumLength) {
      return output.substring(0, maximumLength) + '[TRUNCATED]';
    }
    return output;
  }
}

export class StructuredError {
  readonly category: ErrorCategory;
  readonly code: StructuredErrorCode;
  readonly userMessage: string;
  readonly technicalDiagnostic: string;
  readonly recoverability: ErrorRecoverability;
  readonly recommendedAction: RecommendedAction;
  readonly redactedContext: string;
  readonly origin: ErrorOrigin;
  readonly occurredAtMs: number;

  constructor(definition: StructuredErrorDefinition, technicalDiagnostic: string,
    context: string, origin: ErrorOrigin, occurredAtMs: number) {
    this.category = definition.category;
    this.code = definition.code;
    this.userMessage = definition.userMessage;
    this.technicalDiagnostic =
      StructuredErrorRedactor.redactDiagnostic(technicalDiagnostic);
    this.recoverability = definition.recoverability;
    this.recommendedAction = definition.recommendedAction;
    this.redactedContext = StructuredErrorRedactor.redactContext(context);
    this.origin = origin;
    this.occurredAtMs = occurredAtMs;
  }
}

export class StructuredErrorCatalogue {
  static create(category: ErrorCategory, technicalDiagnostic: string, context: string,
    origin: ErrorOrigin, occurredAtMs: number): StructuredError {
    return new StructuredError(
      StructuredErrorCatalogue.definitionFor(category),
      technicalDiagnostic,
      context,
      origin,
      occurredAtMs);
  }

  static categories(): ErrorCategory[] {
    return [
      ErrorCategory.Toolchain,
      ErrorCategory.LibraryLoad,
      ErrorCategory.Runtime,
      ErrorCategory.EngineInitialization,
      ErrorCategory.StateStore,
      ErrorCategory.HUKS,
      ErrorCategory.Authentication,
      ErrorCategory.Browser,
      ErrorCategory.ControlPlane,
      ErrorCategory.VpnAuthorization,
      ErrorCategory.VpnConfiguration,
      ErrorCategory.Tun,
      ErrorCategory.SocketProtection,
      ErrorCategory.NetworkMonitor,
      ErrorCategory.DNS,
      ErrorCategory.PeerConnectivity,
      ErrorCategory.ExitNode,
      ErrorCategory.Lifecycle,
      ErrorCategory.UnsupportedPlatform
    ];
  }

  private static definitionFor(category: ErrorCategory): StructuredErrorDefinition {
    switch (category) {
      case ErrorCategory.Toolchain:
        return new StructuredErrorDefinition(category, StructuredErrorCode.Toolchain,
          'The native runtime is unavailable in this build.',
          ErrorRecoverability.Fatal, RecommendedAction.UpdateApplication);
      case ErrorCategory.LibraryLoad:
        return new StructuredErrorDefinition(category, StructuredErrorCode.LibraryLoad,
          'The Tailscale runtime could not be loaded.',
          ErrorRecoverability.Retryable, RecommendedAction.RestartApplication);
      case ErrorCategory.Runtime:
        return new StructuredErrorDefinition(category, StructuredErrorCode.Runtime,
          'The Tailscale runtime stopped unexpectedly.',
          ErrorRecoverability.Retryable, RecommendedAction.RestartApplication);
      case ErrorCategory.EngineInitialization:
        return new StructuredErrorDefinition(category, StructuredErrorCode.EngineInitialization,
          'Tailscale could not be initialized.',
          ErrorRecoverability.Retryable, RecommendedAction.Retry);
      case ErrorCategory.StateStore:
        return new StructuredErrorDefinition(category, StructuredErrorCode.StateStore,
          'The saved Tailscale identity could not be read safely.',
          ErrorRecoverability.ResetRequired, RecommendedAction.ResetSecureState);
      case ErrorCategory.HUKS:
        return new StructuredErrorDefinition(category, StructuredErrorCode.HUKS,
          'Secure identity storage is unavailable.',
          ErrorRecoverability.UserActionRequired, RecommendedAction.ViewDiagnostics);
      case ErrorCategory.Authentication:
        return new StructuredErrorDefinition(category, StructuredErrorCode.Authentication,
          'Tailscale sign-in could not be completed.',
          ErrorRecoverability.UserActionRequired, RecommendedAction.SignInAgain);
      case ErrorCategory.Browser:
        return new StructuredErrorDefinition(category, StructuredErrorCode.Browser,
          'The sign-in page could not be opened.',
          ErrorRecoverability.UserActionRequired, RecommendedAction.OpenBrowserAgain);
      case ErrorCategory.ControlPlane:
        return new StructuredErrorDefinition(category, StructuredErrorCode.ControlPlane,
          'The Tailscale coordination service is unreachable.',
          ErrorRecoverability.Retryable, RecommendedAction.CheckNetwork);
      case ErrorCategory.VpnAuthorization:
        return new StructuredErrorDefinition(category, StructuredErrorCode.VpnAuthorization,
          'VPN permission is required to connect.',
          ErrorRecoverability.UserActionRequired, RecommendedAction.RequestVpnAuthorization);
      case ErrorCategory.VpnConfiguration:
        return new StructuredErrorDefinition(category, StructuredErrorCode.VpnConfiguration,
          'The secure VPN connection could not be configured.',
          ErrorRecoverability.Retryable, RecommendedAction.Disconnect);
      case ErrorCategory.Tun:
        return new StructuredErrorDefinition(category, StructuredErrorCode.Tun,
          'The VPN packet interface is unavailable.',
          ErrorRecoverability.Retryable, RecommendedAction.Disconnect);
      case ErrorCategory.SocketProtection:
        return new StructuredErrorDefinition(category, StructuredErrorCode.SocketProtection,
          'The connection was stopped to prevent unsafe routing.',
          ErrorRecoverability.Retryable, RecommendedAction.Disconnect);
      case ErrorCategory.NetworkMonitor:
        return new StructuredErrorDefinition(category, StructuredErrorCode.NetworkMonitor,
          'Network changes could not be monitored.',
          ErrorRecoverability.Retryable, RecommendedAction.CheckNetwork);
      case ErrorCategory.DNS:
        return new StructuredErrorDefinition(category, StructuredErrorCode.DNS,
          'Tailnet names cannot be resolved safely.',
          ErrorRecoverability.Retryable, RecommendedAction.Disconnect);
      case ErrorCategory.PeerConnectivity:
        return new StructuredErrorDefinition(category, StructuredErrorCode.PeerConnectivity,
          'The selected tailnet device is unreachable.',
          ErrorRecoverability.Retryable, RecommendedAction.CheckNetwork);
      case ErrorCategory.ExitNode:
        return new StructuredErrorDefinition(category, StructuredErrorCode.ExitNode,
          'Exit Node protection is unavailable.',
          ErrorRecoverability.UserActionRequired, RecommendedAction.DisableExitNode);
      case ErrorCategory.Lifecycle:
        return new StructuredErrorDefinition(category, StructuredErrorCode.Lifecycle,
          'Tailscale could not complete the requested lifecycle change.',
          ErrorRecoverability.Retryable, RecommendedAction.RestartApplication);
      case ErrorCategory.UnsupportedPlatform:
        return new StructuredErrorDefinition(category, StructuredErrorCode.UnsupportedPlatform,
          'This device does not support the required VPN capability.',
          ErrorRecoverability.Unsupported, RecommendedAction.UpdateApplication);
      default:
        return new StructuredErrorDefinition(ErrorCategory.Lifecycle,
          StructuredErrorCode.Lifecycle,
          'Tailscale could not complete the requested action.',
          ErrorRecoverability.Retryable,
          RecommendedAction.ViewDiagnostics);
    }
  }
}

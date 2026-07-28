import { url } from '@kit.ArkTS';

const DEFAULT_CONTROL_SERVER: string = 'https://controlplane.tailscale.com';
const TAILSCALE_LOGIN_HOST: string = 'login.tailscale.com';
const MAXIMUM_AUTH_URL_LENGTH: number = 4096;

export interface LinkOpener {
  openLink(link: string): Promise<void>;
}

export class AuthUrlDescriptor {
  readonly rawUrl: string;
  readonly safeDisplay: string;
  readonly customControlServer: boolean;

  constructor(rawUrl: string, safeDisplay: string, customControlServer: boolean) {
    this.rawUrl = rawUrl;
    this.safeDisplay = safeDisplay;
    this.customControlServer = customControlServer;
  }
}

export class AuthUrlPolicy {
  static validate(
    candidate: string,
    controlServer: string = DEFAULT_CONTROL_SERVER,
    allowDebugLocalHttp: boolean = false
  ): AuthUrlDescriptor {
    if (candidate.length === 0 || candidate.length > MAXIMUM_AUTH_URL_LENGTH ||
      /[\u0000-\u0020\u007f]/.test(candidate)) {
      throw new Error('the authentication URL is empty, oversized, or contains whitespace');
    }

    let parsed: url.URL;
    let control: url.URL;
    try {
      parsed = url.URL.parseURL(candidate);
      control = url.URL.parseURL(controlServer);
    } catch (error) {
      throw new Error('the authentication or control-server URL is invalid');
    }

    AuthUrlPolicy.rejectCredentials(parsed);
    AuthUrlPolicy.rejectCredentials(control);
    const candidateHost: string = parsed.hostname.toLowerCase();
    const controlHost: string = control.hostname.toLowerCase();
    const candidateIsDebugLocal: boolean =
      parsed.protocol === 'http:' &&
      AuthUrlPolicy.isLoopbackHost(candidateHost) &&
      allowDebugLocalHttp;
    const controlIsDebugLocal: boolean =
      control.protocol === 'http:' &&
      AuthUrlPolicy.isLoopbackHost(controlHost) &&
      allowDebugLocalHttp;

    if (parsed.protocol !== 'https:' && !candidateIsDebugLocal) {
      throw new Error('authentication URLs must use HTTPS');
    }
    if (control.protocol !== 'https:' && !controlIsDebugLocal) {
      throw new Error('control-server URLs must use HTTPS');
    }

    const defaultSaasControl: boolean =
      control.protocol === 'https:' &&
      controlHost === 'controlplane.tailscale.com';
    const sameControlOrigin: boolean = parsed.origin === control.origin;
    const approvedSaasLogin: boolean =
      defaultSaasControl &&
      parsed.protocol === 'https:' &&
      candidateHost === TAILSCALE_LOGIN_HOST;
    const approvedDebugLocal: boolean =
      candidateIsDebugLocal && controlIsDebugLocal &&
      parsed.origin === control.origin;
    if (!sameControlOrigin && !approvedSaasLogin && !approvedDebugLocal) {
      throw new Error('the authentication URL origin is not approved for this control server');
    }

    const port: string = parsed.port.length > 0 ? ':' + parsed.port : '';
    return new AuthUrlDescriptor(
      candidate,
      parsed.protocol + '//' + candidateHost + port + '/<redacted>',
      !defaultSaasControl
    );
  }

  private static rejectCredentials(parsed: url.URL): void {
    if (parsed.username.length > 0 || parsed.password.length > 0) {
      throw new Error('URLs containing embedded credentials are not allowed');
    }
  }

  private static isLoopbackHost(host: string): boolean {
    return host === 'localhost' || host === '127.0.0.1' ||
      host === '[::1]' || host === '::1';
  }
}

export class AuthBrowserLauncher {
  private readonly opener: LinkOpener;
  private lastUrl?: AuthUrlDescriptor;

  constructor(opener: LinkOpener) {
    this.opener = opener;
  }

  async open(
    candidate: string,
    controlServer: string,
    foreground: boolean,
    allowDebugLocalHttp: boolean = false
  ): Promise<AuthUrlDescriptor> {
    if (!foreground) {
      throw new Error('authentication URLs can only be opened while the app is foregrounded');
    }
    const descriptor: AuthUrlDescriptor =
      AuthUrlPolicy.validate(candidate, controlServer, allowDebugLocalHttp);
    await this.opener.openLink(descriptor.rawUrl);
    this.lastUrl = descriptor;
    return descriptor;
  }

  async openAgain(foreground: boolean): Promise<AuthUrlDescriptor> {
    if (!foreground) {
      throw new Error('authentication URLs can only be opened while the app is foregrounded');
    }
    if (this.lastUrl === undefined) {
      throw new Error('there is no validated authentication URL to reopen');
    }
    await this.opener.openLink(this.lastUrl.rawUrl);
    return this.lastUrl;
  }

  cancel(): void {
    this.lastUrl = undefined;
  }

  hasPendingUrl(): boolean {
    return this.lastUrl !== undefined;
  }
}

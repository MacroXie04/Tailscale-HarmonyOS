import {
  ErrorCategory,
  ErrorOrigin
} from '../state/StructuredError';
import {
  LocalApiCodec,
  LocalApiError,
  LocalApiErrorCode,
  LocalApiMethod,
  LocalApiNativeResult,
  LocalApiRequest,
  LocalApiResponse,
  LocalApiTransport
} from './LocalApiTransport';
import {
  LocalApiModelDecoder,
  TailscaleLoginProfileView,
  TailscalePrefsView,
  TailscaleProfileStatusView,
  TailscaleStatusView
} from './LocalApiModels';

export const LOCAL_API_STATUS_PATH: string = '/localapi/v0/status';
export const LOCAL_API_PREFS_PATH: string = '/localapi/v0/prefs';
export const LOCAL_API_START_PATH: string = '/localapi/v0/start';
export const LOCAL_API_LOGIN_INTERACTIVE_PATH: string =
  '/localapi/v0/login-interactive';
export const LOCAL_API_LOGOUT_PATH: string = '/localapi/v0/logout';
export const LOCAL_API_PROFILES_PATH: string = '/localapi/v0/profiles/';
export const LOCAL_API_CURRENT_PROFILE_PATH: string =
  '/localapi/v0/profiles/current';

export interface LocalApiClock {
  nowMs(): number;
}

export class SystemLocalApiClock implements LocalApiClock {
  nowMs(): number {
    return Date.now();
  }
}

export interface LoginBackend {
  status(): Promise<TailscaleStatusView>;
  prefs(): Promise<TailscalePrefsView>;
  profileStatus(): Promise<TailscaleProfileStatusView>;
  startBackend(controlUrl: string, wantRunning: boolean): Promise<void>;
  resumeBackend(): Promise<void>;
  setWantRunning(wantRunning: boolean): Promise<TailscalePrefsView>;
  startLoginInteractive(): Promise<void>;
  logout(): Promise<void>;
  switchProfile(profileId: string): Promise<void>;
}

interface StartPrefsWire {
  ControlURL: string;
  WantRunning: boolean;
}

interface StartOptionsWire {
  UpdatePrefs: StartPrefsWire;
}

class ResumeOptionsWire {
}

interface WantRunningPrefsWire {
  WantRunning: boolean;
  WantRunningSet: boolean;
}

interface ExitNodePrefsWire {
  ExitNodeID: string;
  ExitNodeIDSet: boolean;
  ExitNodeAllowLANAccess: boolean;
  ExitNodeAllowLANAccessSet: boolean;
}

export class TailscaleLocalApiClient implements LoginBackend {
  private readonly transport: LocalApiTransport;
  private readonly clock: LocalApiClock;

  constructor(transport: LocalApiTransport,
    clock: LocalApiClock = new SystemLocalApiClock()) {
    this.transport = transport;
    this.clock = clock;
  }

  async status(): Promise<TailscaleStatusView> {
    const response: LocalApiResponse =
      await this.execute(LocalApiMethod.Get, LOCAL_API_STATUS_PATH,
        new Uint8Array(0), 200);
    LocalApiCodec.requireJsonContentType(response, this.clock.nowMs());
    return LocalApiModelDecoder.status(response.body, this.clock.nowMs());
  }

  async prefs(): Promise<TailscalePrefsView> {
    const response: LocalApiResponse =
      await this.execute(LocalApiMethod.Get, LOCAL_API_PREFS_PATH,
        new Uint8Array(0), 200);
    LocalApiCodec.requireJsonContentType(response, this.clock.nowMs());
    return LocalApiModelDecoder.prefs(response.body, this.clock.nowMs());
  }

  async profileStatus(): Promise<TailscaleProfileStatusView> {
    const currentResponse: LocalApiResponse =
      await this.execute(LocalApiMethod.Get, LOCAL_API_CURRENT_PROFILE_PATH,
        new Uint8Array(0), 200);
    LocalApiCodec.requireJsonContentType(
      currentResponse, this.clock.nowMs());
    const current: TailscaleLoginProfileView =
      LocalApiModelDecoder.profile(
        currentResponse.body, this.clock.nowMs());

    const allResponse: LocalApiResponse =
      await this.execute(LocalApiMethod.Get, LOCAL_API_PROFILES_PATH,
        new Uint8Array(0), 200);
    LocalApiCodec.requireJsonContentType(allResponse, this.clock.nowMs());
    const all: TailscaleLoginProfileView[] =
      LocalApiModelDecoder.profiles(
        allResponse.body, this.clock.nowMs());
    return new TailscaleProfileStatusView(current, all);
  }

  async startBackend(controlUrl: string,
    wantRunning: boolean): Promise<void> {
    const updatePrefs: StartPrefsWire = {
      ControlURL: controlUrl,
      WantRunning: wantRunning
    };
    const options: StartOptionsWire = {
      UpdatePrefs: updatePrefs
    };
    const body: Uint8Array =
      LocalApiCodec.encodeJson(options, this.clock.nowMs());
    await this.execute(
      LocalApiMethod.Post, LOCAL_API_START_PATH, body, 204);
  }

  async resumeBackend(): Promise<void> {
    const options: ResumeOptionsWire = new ResumeOptionsWire();
    await this.execute(
      LocalApiMethod.Post,
      LOCAL_API_START_PATH,
      LocalApiCodec.encodeJson(options, this.clock.nowMs()),
      204);
  }

  async setWantRunning(
    wantRunning: boolean): Promise<TailscalePrefsView> {
    const maskedPrefs: WantRunningPrefsWire = {
      WantRunning: wantRunning,
      WantRunningSet: true
    };
    const response: LocalApiResponse = await this.execute(
      LocalApiMethod.Patch,
      LOCAL_API_PREFS_PATH,
      LocalApiCodec.encodeJson(maskedPrefs, this.clock.nowMs()),
      200);
    LocalApiCodec.requireJsonContentType(response, this.clock.nowMs());
    return LocalApiModelDecoder.prefs(response.body, this.clock.nowMs());
  }

  async setExitNodePreference(
    stableNodeId: string,
    allowLanAccess: boolean
  ): Promise<TailscalePrefsView> {
    if (stableNodeId.length > 128 ||
      (stableNodeId.length > 0 && !/^[!-~]+$/.test(stableNodeId))) {
      throw LocalApiCodec.error(
        LocalApiErrorCode.InvalidRequest,
        'The selected Exit Node is invalid.',
        ErrorCategory.ExitNode,
        ErrorOrigin.ArkTS,
        'Exit Node stable ID failed validation',
        this.clock.nowMs());
    }
    const maskedPrefs: ExitNodePrefsWire = {
      ExitNodeID: stableNodeId,
      ExitNodeIDSet: true,
      ExitNodeAllowLANAccess: allowLanAccess,
      ExitNodeAllowLANAccessSet: true
    };
    const response: LocalApiResponse = await this.execute(
      LocalApiMethod.Patch,
      LOCAL_API_PREFS_PATH,
      LocalApiCodec.encodeJson(maskedPrefs, this.clock.nowMs()),
      200);
    LocalApiCodec.requireJsonContentType(response, this.clock.nowMs());
    return LocalApiModelDecoder.prefs(response.body, this.clock.nowMs());
  }

  async startLoginInteractive(): Promise<void> {
    await this.execute(
      LocalApiMethod.Post,
      LOCAL_API_LOGIN_INTERACTIVE_PATH,
      new Uint8Array(0),
      204);
  }

  async logout(): Promise<void> {
    await this.execute(
      LocalApiMethod.Post,
      LOCAL_API_LOGOUT_PATH,
      new Uint8Array(0),
      204);
  }

  async switchProfile(profileId: string): Promise<void> {
    if (profileId.length === 0 || profileId.length > 128 ||
      profileId.includes('\u0000')) {
      throw LocalApiCodec.error(
        LocalApiErrorCode.InvalidRequest,
        'The selected Tailscale profile is invalid.',
        ErrorCategory.Authentication,
        ErrorOrigin.ArkTS,
        'LocalAPI profile ID failed validation',
        this.clock.nowMs());
    }
    const encodedProfileId: string = encodeURIComponent(profileId);
    await this.execute(
      LocalApiMethod.Post,
      LOCAL_API_PROFILES_PATH + encodedProfileId,
      new Uint8Array(0),
      204);
  }

  private async execute(method: LocalApiMethod, path: string,
    body: Uint8Array, expectedStatus: number): Promise<LocalApiResponse> {
    const request: LocalApiRequest =
      new LocalApiRequest(method, path, body);
    LocalApiCodec.validateRequest(request, this.clock.nowMs());
    let response: LocalApiResponse;
    try {
      response = await this.transport.request(request);
    } catch (error) {
      if (error instanceof LocalApiError) {
        throw error;
      }
      throw LocalApiCodec.error(
        LocalApiErrorCode.NativeFailure,
        'The native LocalAPI transport failed.',
        ErrorCategory.Runtime,
        ErrorOrigin.Native,
        'LocalAPI transport rejected without an ABI response',
        this.clock.nowMs(),
        LocalApiNativeResult.SystemError,
        0,
        true);
    }
    LocalApiCodec.validateResponse(response, this.clock.nowMs());
    if (response.statusCode !== expectedStatus) {
      throw LocalApiCodec.error(
        LocalApiErrorCode.HttpFailure,
        'The Tailscale backend rejected the LocalAPI request.',
        response.statusCode >= 500 ?
          ErrorCategory.ControlPlane : ErrorCategory.Authentication,
        ErrorOrigin.GoRuntime,
        'LocalAPI returned HTTP status ' + response.statusCode.toString(),
        this.clock.nowMs(),
        response.nativeResult,
        response.statusCode,
        response.statusCode >= 500);
    }
    return response;
  }
}

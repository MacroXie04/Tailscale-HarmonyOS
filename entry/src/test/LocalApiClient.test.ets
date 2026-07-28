import { describe, expect, it } from '@ohos/hypium';
import {
  LOCAL_API_CURRENT_PROFILE_PATH,
  LOCAL_API_LOGIN_INTERACTIVE_PATH,
  LOCAL_API_LOGOUT_PATH,
  LOCAL_API_PREFS_PATH,
  LOCAL_API_PROFILES_PATH,
  LOCAL_API_START_PATH,
  LOCAL_API_STATUS_PATH,
  LocalApiClock,
  TailscaleLocalApiClient
} from '../main/ets/backend/LocalApiClient';
import {
  EngineNotification,
  EngineNotificationDecoder,
  EngineNotificationType
} from '../main/ets/backend/EngineNotification';
import {
  TailscaleBackendState,
  TailscaleProfileStatusView,
  TailscaleStatusView
} from '../main/ets/backend/LocalApiModels';
import {
  LOCAL_API_ABI_VERSION_1_1,
  LOCAL_API_MAX_RESPONSE_BYTES,
  LocalApiCodec,
  LocalApiError,
  LocalApiErrorCode,
  LocalApiMethod,
  LocalApiNativeResult,
  LocalApiRequest,
  LocalApiResponse,
  LocalApiTransport
} from '../main/ets/backend/LocalApiTransport';

class FixedClock implements LocalApiClock {
  nowMs(): number {
    return 1000;
  }
}

class FakeLocalApiTransport implements LocalApiTransport {
  readonly requests: LocalApiRequest[] = [];
  private readonly responses: LocalApiResponse[] = [];

  enqueue(response: LocalApiResponse): void {
    this.responses.push(response);
  }

  request(request: LocalApiRequest): Promise<LocalApiResponse> {
    this.requests.push(request);
    if (this.responses.length === 0) {
      return Promise.reject(new Error('no fake response'));
    }
    const response: LocalApiResponse = this.responses[0];
    this.responses.splice(0, 1);
    return Promise.resolve(response);
  }
}

interface StartPayload {
  UpdatePrefs: StartPrefsPayload;
}

interface StartPrefsPayload {
  ControlURL: string;
  WantRunning: boolean;
}

interface MaskedPrefsPayload {
  WantRunning: boolean;
  WantRunningSet: boolean;
}

interface ExitNodePrefsPayload {
  ExitNodeID: string;
  ExitNodeIDSet: boolean;
  ExitNodeAllowLANAccess: boolean;
  ExitNodeAllowLANAccessSet: boolean;
}

function jsonResponse(status: number, json: string): LocalApiResponse {
  return new LocalApiResponse(
    LocalApiNativeResult.Ok,
    status,
    LocalApiCodec.encodeUtf8(json),
    'application/json; charset=utf-8');
}

function emptyResponse(status: number): LocalApiResponse {
  return new LocalApiResponse(
    LocalApiNativeResult.Ok,
    status,
    new Uint8Array(0),
    '');
}

async function errorCode(promise: Promise<Object>): Promise<LocalApiErrorCode> {
  let code: LocalApiErrorCode = LocalApiErrorCode.NativeFailure;
  try {
    await promise;
  } catch (error) {
    code = (error as LocalApiError).code;
  }
  return code;
}

export default function localApiClientTest(): void {
  describe('LocalApiClient', () => {
    it('usesPinnedLocalApiMethodsPathsAndPayloads', 0, async () => {
      const transport: FakeLocalApiTransport =
        new FakeLocalApiTransport();
      const client: TailscaleLocalApiClient =
        new TailscaleLocalApiClient(transport, new FixedClock());
      transport.enqueue(emptyResponse(204));
      transport.enqueue(emptyResponse(204));
      transport.enqueue(jsonResponse(200,
        '{"ControlURL":"https://controlplane.tailscale.com",' +
          '"WantRunning":true,"LoggedOut":false}'));
      transport.enqueue(emptyResponse(204));
      transport.enqueue(emptyResponse(204));
      transport.enqueue(jsonResponse(200,
        '{"ID":"a001","Name":"alice",' +
          '"NetworkProfile":{"DomainName":"example.ts.net"},' +
          '"UserProfile":{"ID":1,"LoginName":"alice@example.com"},' +
          '"NodeID":"node-1",' +
          '"ControlURL":"https://controlplane.tailscale.com"}'));
      transport.enqueue(jsonResponse(200,
        '[{"ID":"a001","Name":"alice",' +
          '"NetworkProfile":{"DomainName":"example.ts.net"},' +
          '"UserProfile":{"ID":1,"LoginName":"alice@example.com"},' +
          '"NodeID":"node-1",' +
          '"ControlURL":"https://controlplane.tailscale.com"}]'));
      transport.enqueue(emptyResponse(204));

      await client.startBackend(
        'https://controlplane.tailscale.com', true);
      await client.resumeBackend();
      await client.setWantRunning(true);
      await client.startLoginInteractive();
      await client.logout();
      const profiles: TailscaleProfileStatusView =
        await client.profileStatus();
      await client.switchProfile('a001');

      expect(profiles.current.id).assertEqual('a001');
      expect(profiles.profiles.length).assertEqual(1);
      expect(transport.requests.length).assertEqual(8);
      expect(transport.requests[0].method)
        .assertEqual(LocalApiMethod.Post);
      expect(transport.requests[0].path)
        .assertEqual(LOCAL_API_START_PATH);
      const startPayload: StartPayload = JSON.parse(
        LocalApiCodec.decodeUtf8(transport.requests[0].body, 1000));
      expect(startPayload.UpdatePrefs.ControlURL)
        .assertEqual('https://controlplane.tailscale.com');
      expect(startPayload.UpdatePrefs.WantRunning).assertTrue();

      expect(transport.requests[1].method)
        .assertEqual(LocalApiMethod.Post);
      expect(transport.requests[1].path)
        .assertEqual(LOCAL_API_START_PATH);
      expect(LocalApiCodec.decodeUtf8(
        transport.requests[1].body, 1000)).assertEqual('{}');

      expect(transport.requests[2].method)
        .assertEqual(LocalApiMethod.Patch);
      expect(transport.requests[2].path)
        .assertEqual(LOCAL_API_PREFS_PATH);
      const maskedPrefs: MaskedPrefsPayload = JSON.parse(
        LocalApiCodec.decodeUtf8(transport.requests[2].body, 1000));
      expect(maskedPrefs.WantRunning).assertTrue();
      expect(maskedPrefs.WantRunningSet).assertTrue();

      expect(transport.requests[3].path)
        .assertEqual(LOCAL_API_LOGIN_INTERACTIVE_PATH);
      expect(transport.requests[4].path)
        .assertEqual(LOCAL_API_LOGOUT_PATH);
      expect(transport.requests[5].path)
        .assertEqual(LOCAL_API_CURRENT_PROFILE_PATH);
      expect(transport.requests[6].path)
        .assertEqual(LOCAL_API_PROFILES_PATH);
      expect(transport.requests[7].path)
        .assertEqual(LOCAL_API_PROFILES_PATH + 'a001');
      expect(transport.requests[0].abiVersion)
        .assertEqual(LOCAL_API_ABI_VERSION_1_1);
    });

    it('decodesStatusPeersHealthTailnetAndExitNodes', 0, async () => {
      const transport: FakeLocalApiTransport =
        new FakeLocalApiTransport();
      const client: TailscaleLocalApiClient =
        new TailscaleLocalApiClient(transport, new FixedClock());
      transport.enqueue(jsonResponse(200,
        '{"BackendState":"Running","HaveNodeKey":true,' +
          '"TailscaleIPs":["100.64.0.1","fd7a:115c:a1e0::1"],' +
          '"Self":{"ID":"self-1","HostName":"harmony",' +
          '"DNSName":"harmony.example.ts.net.","Online":true,' +
          '"TailscaleIPs":["100.64.0.1"]},' +
          '"CurrentTailnet":{"Name":"Example","MagicDNSSuffix":' +
          '"example.ts.net","MagicDNSEnabled":true},' +
          '"Health":["synthetic warning"],' +
          '"ExitNodeStatus":{"ID":"peer-1","Online":true},' +
          '"Peer":{"nodekey:synthetic":{"ID":"peer-1",' +
          '"HostName":"exit","DNSName":"exit.example.ts.net.",' +
          '"Online":true,"Active":true,"CurAddr":"192.0.2.8:41641",' +
          '"Relay":"sfo","LastSeen":"2026-07-28T01:02:03Z",' +
          '"ExitNode":true,"ExitNodeOption":true,' +
          '"TailscaleIPs":["100.64.0.2"]}}}'));

      const status: TailscaleStatusView = await client.status();

      expect(status.backendState)
        .assertEqual(TailscaleBackendState.Running);
      expect(status.localAddresses.length).assertEqual(2);
      expect(status.self?.displayName).assertEqual('harmony');
      expect(status.tailnet?.magicDnsEnabled).assertTrue();
      expect(status.peers.length).assertEqual(1);
      expect(status.health.length).assertEqual(1);
      expect(status.exitNodes.length).assertEqual(1);
      expect(status.exitNodes[0].selected).assertTrue();
      expect(status.exitNodes[0].keyValid).assertTrue();
      expect(status.peers[0].currentEndpoint)
        .assertEqual('192.0.2.8:41641');
      expect(status.peers[0].relayRegion).assertEqual('sfo');
      expect(status.peers[0].lastSeen)
        .assertEqual('2026-07-28T01:02:03Z');
      expect(transport.requests[0].path)
        .assertEqual(LOCAL_API_STATUS_PATH);
    });

    it('appliesMaskedExitNodePrefsByStableId', 0, async () => {
      const transport: FakeLocalApiTransport =
        new FakeLocalApiTransport();
      const client: TailscaleLocalApiClient =
        new TailscaleLocalApiClient(transport, new FixedClock());
      transport.enqueue(jsonResponse(
        200,
        '{"ControlURL":"https://controlplane.tailscale.com",' +
          '"WantRunning":true,"LoggedOut":false,' +
          '"ExitNodeID":"node-123","ExitNodeAllowLANAccess":true}'));
      const prefs = await client.setExitNodePreference(
        'node-123',
        true);

      expect(prefs.exitNodeId).assertEqual('node-123');
      expect(prefs.exitNodeAllowLanAccess).assertTrue();
      expect(transport.requests.length).assertEqual(1);
      expect(transport.requests[0].method)
        .assertEqual(LocalApiMethod.Patch);
      expect(transport.requests[0].path)
        .assertEqual(LOCAL_API_PREFS_PATH);
      const payload: ExitNodePrefsPayload = JSON.parse(
        LocalApiCodec.decodeUtf8(transport.requests[0].body, 1000));
      expect(payload.ExitNodeID).assertEqual('node-123');
      expect(payload.ExitNodeIDSet).assertTrue();
      expect(payload.ExitNodeAllowLANAccess).assertTrue();
      expect(payload.ExitNodeAllowLANAccessSet).assertTrue();

      expect(await errorCode(
        client.setExitNodePreference('bad id', false)))
        .assertEqual(LocalApiErrorCode.InvalidRequest);
      expect(transport.requests.length).assertEqual(1);
    });

    it('rejectsNativeHttpOversizedMalformedAndInvalidUtf8Responses',
      0, async () => {
        const transport: FakeLocalApiTransport =
          new FakeLocalApiTransport();
        const client: TailscaleLocalApiClient =
          new TailscaleLocalApiClient(transport, new FixedClock());
        transport.enqueue(new LocalApiResponse(
          LocalApiNativeResult.Timeout, 0, new Uint8Array(0), ''));
        expect(await errorCode(client.status()))
          .assertEqual(LocalApiErrorCode.NativeTimeout);

        transport.enqueue(new LocalApiResponse(
          LocalApiNativeResult.Ok,
          500,
          LocalApiCodec.encodeUtf8(
            'https://login.tailscale.com/a/private?token=secret'),
          'text/plain'));
        expect(await errorCode(client.status()))
          .assertEqual(LocalApiErrorCode.HttpFailure);

        transport.enqueue(new LocalApiResponse(
          LocalApiNativeResult.Ok,
          200,
          new Uint8Array(LOCAL_API_MAX_RESPONSE_BYTES + 1),
          'application/json'));
        expect(await errorCode(client.status()))
          .assertEqual(LocalApiErrorCode.ResponseLimitExceeded);

        transport.enqueue(jsonResponse(
          200, '{"BackendState":"InventedState"}'));
        expect(await errorCode(client.status()))
          .assertEqual(LocalApiErrorCode.MalformedResponse);

        transport.enqueue(new LocalApiResponse(
          LocalApiNativeResult.Ok,
          200,
          new Uint8Array([0xc3, 0x28]),
          'application/json'));
        expect(await errorCode(client.status()))
          .assertEqual(LocalApiErrorCode.InvalidUtf8);
      });

    it('decodesOnlySchemaOneGenerationScopedNotifications', 0, () => {
      const event: EngineNotification = EngineNotificationDecoder.decode(
        LocalApiCodec.encodeUtf8(
          '{"schema":1,"generation":7,"type":"BrowseToURL",' +
            '"url":"https://login.tailscale.com/a/synthetic"}'),
        1000);
      expect(event.schema).assertEqual(1);
      expect(event.generation).assertEqual(7);
      expect(event.type).assertEqual(EngineNotificationType.BrowseToURL);

      let badSchema: boolean = false;
      let oversized: boolean = false;
      try {
        EngineNotificationDecoder.decode(
          LocalApiCodec.encodeUtf8(
            '{"schema":2,"generation":7,"type":"NetMapChanged",' +
              '"present":true}'),
          1000);
      } catch (error) {
        badSchema = true;
      }
      try {
        EngineNotificationDecoder.decode(
          new Uint8Array(16 * 1024 + 1), 1000);
      } catch (error) {
        oversized = true;
      }
      expect(badSchema).assertTrue();
      expect(oversized).assertTrue();
    });

    it('rejectsEncodedTraversalBeforeCallingNativeTransport', 0, () => {
      let rejected: boolean = false;
      try {
        LocalApiCodec.validateRequest(
          new LocalApiRequest(
            LocalApiMethod.Get,
            '/localapi/v0/%2e%2e/status',
            new Uint8Array(0)),
          1000);
      } catch (error) {
        rejected = true;
      }
      expect(rejected).assertTrue();
    });
  });
}

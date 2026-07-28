import { describe, expect, it } from '@ohos/hypium';
import { ErrorNormalizer } from '../main/ets/utils/AppError';
import { DiagnosticRedactor } from '../main/ets/utils/Logger';
import {
  TEST_MTU,
  TEST_ROUTE_ADDRESS,
  TEST_ROUTE_PREFIX,
  TEST_TUN_ADDRESS,
  VpnConfigFactory
} from '../main/ets/vpn/VpnConfigFactory';
import { vpnExtension } from '@kit.NetworkKit';
import { UnavailableSecureStore } from '../main/ets/security/SecureStore';
import {
  DnsConfigPayload,
  RouterConfigPayload,
  VpnRoutePlan,
  VpnRoutePlanner
} from '../main/ets/vpn/VpnRoutePlanner';
import {
  AuthBrowserLauncher,
  AuthUrlDescriptor,
  AuthUrlPolicy,
  LinkOpener
} from '../main/ets/auth/AuthBrowserLauncher';
import {
  NetworkSnapshot,
  NetworkSnapshotCoalescer,
  PhysicalBearer
} from '../main/ets/network/HarmonyNetworkMonitor';

class RecordingLinkOpener implements LinkOpener {
  readonly opened: Array<string> = [];
  shouldFail: boolean = false;

  openLink(link: string): Promise<void> {
    if (this.shouldFail) {
      return Promise.reject(new Error('synthetic browser failure'));
    }
    this.opened.push(link);
    return Promise.resolve();
  }
}

export default function utilityTest(): void {
  describe('VpnUtilities', () => {
    it('buildsNarrowNonDefaultConfig', 0, () => {
      const config: vpnExtension.VpnConfig = VpnConfigFactory.createP0Config();
      expect(config.addresses.length).assertEqual(1);
      expect(config.addresses[0].address.address).assertEqual(TEST_TUN_ADDRESS);
      expect(config.addresses[0].prefixLength).assertEqual(32);
      expect(config.routes !== undefined).assertTrue();
      if (config.routes !== undefined) {
        expect(config.routes.length).assertEqual(1);
        expect(config.routes[0].destination.address.address).assertEqual(TEST_ROUTE_ADDRESS);
        expect(config.routes[0].destination.prefixLength).assertEqual(TEST_ROUTE_PREFIX);
        expect(config.routes[0].isDefaultRoute).assertFalse();
        expect(config.routes[0].hasGateway).assertFalse();
      }
      expect(config.mtu).assertEqual(TEST_MTU);
      expect(config.dnsAddresses === undefined).assertTrue();
      expect(config.isIPv4Accepted).assertTrue();
      expect(config.isIPv6Accepted).assertFalse();
      expect(config.isBlocking).assertFalse();
      expect(config.trustedApplications === undefined).assertTrue();
      expect(config.blockedApplications === undefined).assertTrue();
    });

    it('redactsDiagnostics', 0, () => {
      const unsafe: string =
        'auth' + 'key-secret123 access_token=abc123&next=/ privateKey":"node-secret"';
      const safe: string = DiagnosticRedactor.redact(unsafe);
      expect(safe.includes('secret123')).assertFalse();
      expect(safe.includes('abc123')).assertFalse();
      expect(safe.includes('node-secret')).assertFalse();
      expect(safe).assertContain('[REDACTED');
    });

    it('normalizesErrors', 0, () => {
      const normalized = ErrorNormalizer.fromError(
        new Error('request token=private-value failed'), 'Start');
      expect(normalized.code).assertEqual(0);
      expect(normalized.message).assertContain('Start');
      expect(normalized.message.includes('private-value')).assertFalse();
    });

    it('failsClosedWithoutSecureStorage', 0, async () => {
      const store: UnavailableSecureStore = new UnavailableSecureStore();
      expect(store.isAvailable()).assertFalse();
      let rejected: boolean = false;
      try {
        await store.get('node-identity');
      } catch (error) {
        rejected = true;
      }
      expect(rejected).assertTrue();
    });

    it('plansDeduplicatedIPv4RoutesDnsAndExplicitIpv6Suppression', 0, () => {
      const router: RouterConfigPayload = {
        schema: 1,
        active: true,
        localAddrs: [
          '100.64.10.20/32',
          '100.64.10.20/32',
          'fd7a:115c:a1e0::1/128'
        ],
        routes: [
          '100.64.0.0/10',
          '100.64.0.1/10',
          '0.0.0.0/0',
          'fd7a:115c:a1e0::/48'
        ],
        localRoutes: ['192.168.1.0/24', '192.168.1.99/24'],
        subnetRoutes: ['10.0.0.0/8'],
        mtu: 1280
      };
      const dns: DnsConfigPayload = {
        schema: 1,
        active: true,
        hosts: [{ address: '100.64.10.20', hosts: ['device.example.ts.net'] }],
        nameservers: [
          '100.100.100.100',
          '100.100.100.100',
          'fd7a:115c:a1e0::53'
        ],
        searchDomains: ['Example.TS.Net.', 'example.ts.net'],
        matchDomains: ['example.ts.net']
      };

      const plan: VpnRoutePlan = VpnRoutePlanner.plan(router, dns);
      expect(plan.active).assertTrue();
      expect(plan.defaultRouteActive).assertTrue();
      expect(plan.ipv6Suppressed).assertTrue();
      expect(plan.splitDnsDegraded).assertTrue();
      expect(plan.hostsUnsupported).assertTrue();
      expect(plan.config !== undefined).assertTrue();
      if (plan.config !== undefined) {
        expect(plan.config.addresses.length).assertEqual(1);
        expect(plan.config.routes?.length).assertEqual(3);
        expect(plan.config.routes?.[0].destination.address.address)
          .assertEqual('100.64.0.0');
        expect(plan.config.routes?.[1].isDefaultRoute).assertTrue();
        expect(plan.config.routes?.[2].isExcludedRoute).assertTrue();
        expect(plan.config.dnsAddresses?.length).assertEqual(1);
        expect(plan.config.dnsAddresses?.[0]).assertEqual('100.100.100.100');
        expect(plan.config.searchDomains?.[0]).assertEqual('example.ts.net');
        expect(plan.config.isIPv6Accepted).assertFalse();
      }
    });

    it('doesNotInstallAdvertisedSubnetRoutesAsClientRoutes', 0, () => {
      const router: RouterConfigPayload = {
        schema: 1,
        active: true,
        localAddrs: ['100.64.10.20/32'],
        routes: ['100.64.0.0/10'],
        subnetRoutes: ['10.1.0.0/16']
      };
      const dns: DnsConfigPayload = { schema: 1, active: false };
      const plan: VpnRoutePlan = VpnRoutePlanner.plan(router, dns);
      expect(plan.config?.routes?.length).assertEqual(1);
      expect(plan.config?.routes?.[0].destination.address.address)
        .assertEqual('100.64.0.0');
    });

    it('rejectsAmbiguousOrUnsafeVpnRoutePlans', 0, () => {
      const dns: DnsConfigPayload = { schema: 1, active: false };
      const conflict: RouterConfigPayload = {
        schema: 1,
        active: true,
        localAddrs: ['100.64.10.20/32'],
        routes: ['192.168.1.0/24'],
        localRoutes: ['192.168.1.99/24']
      };
      const bypass: RouterConfigPayload = {
        schema: 1,
        active: true,
        localAddrs: ['100.64.10.20/32'],
        routes: ['100.64.0.0/10'],
        localRoutes: ['0.0.0.0/0']
      };
      const invalidMtu: RouterConfigPayload = {
        schema: 1,
        active: true,
        localAddrs: ['100.64.10.20/32'],
        routes: ['100.64.0.0/10'],
        mtu: 1501
      };
      let conflictRejected: boolean = false;
      let bypassRejected: boolean = false;
      let mtuRejected: boolean = false;
      try {
        VpnRoutePlanner.plan(conflict, dns);
      } catch (error) {
        conflictRejected = true;
      }
      try {
        VpnRoutePlanner.plan(bypass, dns);
      } catch (error) {
        bypassRejected = true;
      }
      try {
        VpnRoutePlanner.plan(invalidMtu, dns);
      } catch (error) {
        mtuRejected = true;
      }
      expect(conflictRejected).assertTrue();
      expect(bypassRejected).assertTrue();
      expect(mtuRejected).assertTrue();
    });

    it('requiresAnIpv4AddressAndDisablesDnsWithTheRouter', 0, () => {
      const dns: DnsConfigPayload = {
        schema: 1,
        active: true,
        nameservers: ['100.100.100.100']
      };
      let missingIpv4Rejected: boolean = false;
      let dnsWithoutRouterRejected: boolean = false;
      try {
        VpnRoutePlanner.plan({
          schema: 1,
          active: true,
          localAddrs: ['fd7a:115c:a1e0::1/128'],
          routes: ['fd7a:115c:a1e0::/48']
        }, { schema: 1, active: false });
      } catch (error) {
        missingIpv4Rejected = true;
      }
      try {
        VpnRoutePlanner.plan({
          schema: 1,
          active: false
        }, dns);
      } catch (error) {
        dnsWithoutRouterRejected = true;
      }
      expect(missingIpv4Rejected).assertTrue();
      expect(dnsWithoutRouterRejected).assertTrue();
    });

    it('allowsOnlyApprovedAuthenticationOriginsWithoutExposingParameters', 0, () => {
      const descriptor: AuthUrlDescriptor = AuthUrlPolicy.validate(
        'https://login.tailscale.com/a/example?token=synthetic-secret',
        'https://controlplane.tailscale.com');
      expect(descriptor.safeDisplay)
        .assertEqual('https://login.tailscale.com/<redacted>');
      expect(descriptor.safeDisplay.includes('synthetic-secret')).assertFalse();
      expect(descriptor.customControlServer).assertFalse();

      const custom: AuthUrlDescriptor = AuthUrlPolicy.validate(
        'https://headscale.example.test/register/node?key=synthetic-secret',
        'https://headscale.example.test');
      expect(custom.customControlServer).assertTrue();

      let wrongOriginRejected: boolean = false;
      let credentialRejected: boolean = false;
      let insecureRejected: boolean = false;
      try {
        AuthUrlPolicy.validate(
          'https://login.tailscale.com.evil.example/a/example',
          'https://controlplane.tailscale.com');
      } catch (error) {
        wrongOriginRejected = true;
      }
      try {
        AuthUrlPolicy.validate(
          'https://user:password@login.tailscale.com/a/example',
          'https://controlplane.tailscale.com');
      } catch (error) {
        credentialRejected = true;
      }
      try {
        AuthUrlPolicy.validate(
          'http://login.tailscale.com/a/example',
          'https://controlplane.tailscale.com');
      } catch (error) {
        insecureRejected = true;
      }
      expect(wrongOriginRejected).assertTrue();
      expect(credentialRejected).assertTrue();
      expect(insecureRejected).assertTrue();
    });

    it('opensOnlyValidatedAuthUrlsInForegroundAndSupportsReopenAndCancel', 0, async () => {
      const opener: RecordingLinkOpener = new RecordingLinkOpener();
      const launcher: AuthBrowserLauncher = new AuthBrowserLauncher(opener);
      const descriptor: AuthUrlDescriptor = await launcher.open(
        'https://login.tailscale.com/a/example?token=synthetic-secret',
        'https://controlplane.tailscale.com',
        true);
      expect(descriptor.safeDisplay.includes('synthetic-secret')).assertFalse();
      expect(opener.opened.length).assertEqual(1);
      expect(launcher.hasPendingUrl()).assertTrue();
      await launcher.openAgain(true);
      expect(opener.opened.length).assertEqual(2);
      launcher.cancel();
      expect(launcher.hasPendingUrl()).assertFalse();

      let backgroundRejected: boolean = false;
      let reopenRejected: boolean = false;
      try {
        await launcher.open(
          'https://login.tailscale.com/a/example',
          'https://controlplane.tailscale.com',
          false);
      } catch (error) {
        backgroundRejected = true;
      }
      try {
        await launcher.openAgain(true);
      } catch (error) {
        reopenRejected = true;
      }
      expect(backgroundRejected).assertTrue();
      expect(reopenRejected).assertTrue();
    });

    it('doesNotRememberAnAuthUrlWhenBrowserLaunchFails', 0, async () => {
      const opener: RecordingLinkOpener = new RecordingLinkOpener();
      opener.shouldFail = true;
      const launcher: AuthBrowserLauncher = new AuthBrowserLauncher(opener);
      let rejected: boolean = false;
      try {
        await launcher.open(
          'https://login.tailscale.com/a/example',
          'https://controlplane.tailscale.com',
          true);
      } catch (error) {
        rejected = true;
      }
      expect(rejected).assertTrue();
      expect(launcher.hasPendingUrl()).assertFalse();
    });

    it('coalescesDuplicateNetworkEventsAndKeepsGenerationSafeSnapshots', 0, () => {
      const coalescer: NetworkSnapshotCoalescer =
        new NetworkSnapshotCoalescer();
      const wifi: NetworkSnapshot = new NetworkSnapshot(
        0,
        true,
        101,
        PhysicalBearer.WiFi,
        'wlan0',
        ['192.0.2.10/24', '2001:db8::10/64'],
        ['192.0.2.0/24'],
        ['192.0.2.53'],
        false,
        false,
        true,
        true,
        true);
      const first: NetworkSnapshot | undefined = coalescer.accept(wifi);
      const duplicate: NetworkSnapshot | undefined =
        coalescer.accept(wifi.withRevision(999));
      expect(first?.revision).assertEqual(1);
      expect(duplicate === undefined).assertTrue();

      const cellular: NetworkSnapshot = new NetworkSnapshot(
        0,
        true,
        102,
        PhysicalBearer.Cellular,
        'rmnet0',
        ['198.51.100.20/32'],
        [],
        ['198.51.100.53'],
        true,
        false,
        true,
        true,
        false);
      const transitioned: NetworkSnapshot | undefined =
        coalescer.accept(cellular);
      expect(transitioned?.revision).assertEqual(2);
      expect(transitioned?.bearer).assertEqual(PhysicalBearer.Cellular);

      const offline: NetworkSnapshot | undefined =
        coalescer.accept(NetworkSnapshot.offline());
      expect(offline?.revision).assertEqual(3);
      const exposedAddresses: Array<string> =
        transitioned?.addresses ?? [];
      exposedAddresses.push('203.0.113.5/32');
      expect(transitioned?.addresses.length).assertEqual(1);
    });
  });
}

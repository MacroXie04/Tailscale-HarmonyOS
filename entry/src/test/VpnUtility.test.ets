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
  });
}

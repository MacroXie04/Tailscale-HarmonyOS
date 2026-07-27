import { vpnExtension } from '@kit.NetworkKit';

export const TEST_TUN_ADDRESS: string = '198.18.0.1';
export const TEST_ROUTE_ADDRESS: string = '198.18.0.0';
export const TEST_ROUTE_PREFIX: number = 15;
export const TEST_MTU: number = 1280;

export class VpnConfigFactory {
  static createP0Config(): vpnExtension.VpnConfig {
    const config: vpnExtension.VpnConfig = {
      addresses: [
        {
          address: {
            address: TEST_TUN_ADDRESS,
            family: 1
          },
          prefixLength: 32
        }
      ],
      routes: [
        {
          interface: 'vpn-tun',
          destination: {
            address: {
              address: TEST_ROUTE_ADDRESS,
              family: 1
            },
            prefixLength: TEST_ROUTE_PREFIX
          },
          gateway: {
            address: '0.0.0.0',
            family: 1
          },
          hasGateway: false,
          isDefaultRoute: false
        }
      ],
      mtu: TEST_MTU,
      isIPv4Accepted: true,
      isIPv6Accepted: false,
      isInternal: false,
      isBlocking: false,
      trustedApplications: [],
      blockedApplications: []
    };
    return config;
  }
}

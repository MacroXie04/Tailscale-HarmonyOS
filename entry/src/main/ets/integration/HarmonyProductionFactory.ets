import { vpnExtension } from '@kit.NetworkKit';
import { AuthBrowserLauncher, LinkOpener } from '../auth/AuthBrowserLauncher';
import {
  LocalApiClock,
  SystemLocalApiClock
} from '../backend/LocalApiClient';
import {
  NativeEngineRuntimeRole
} from '../native/NativeEngineBridge';
import { HuksSecureStore } from '../security/SecureStore';
import {
  HarmonyNetworkMonitorFactory,
  HarmonyVpnConnectionProvider,
  NativeProductionEngineBridge,
  ProductionEngineBridge
} from './ProductionAdapters';
import {
  PlatformVpnBroker,
  SecureStorePlatformService
} from './PlatformVpnBroker';
import {
  TailscaleApplicationCoordinator
} from './TailscaleApplicationCoordinator';

/**
 * Creates the production dependency graph inside a VpnExtensionAbility
 * environment. The caller retains lifecycle ownership and must invoke
 * coordinator.stop() before releasing the extension context.
 *
 * No AtomicVpnReplacementProvider is installed for API 21. Live route
 * replacement is therefore rejected fail closed until a provider can prove
 * an inactive prepare plus atomic commit contract on a real target.
 */
export class HarmonyProductionFactory {
  static create(
    context: vpnExtension.VpnExtensionContext,
    linkOpener: LinkOpener,
    clock: LocalApiClock = new SystemLocalApiClock()
  ): TailscaleApplicationCoordinator {
    const engine: ProductionEngineBridge =
      new NativeProductionEngineBridge(
        NativeEngineRuntimeRole.Vpn);
    const vpnBroker: PlatformVpnBroker =
      new PlatformVpnBroker(
        new HarmonyVpnConnectionProvider(context),
        engine);
    return new TailscaleApplicationCoordinator(
      engine,
      vpnBroker,
      new SecureStorePlatformService(
        new HuksSecureStore(context)),
      new HarmonyNetworkMonitorFactory(),
      new AuthBrowserLauncher(linkOpener),
      clock);
  }
}

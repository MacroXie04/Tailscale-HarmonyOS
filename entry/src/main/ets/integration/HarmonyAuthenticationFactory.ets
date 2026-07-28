import { common } from '@kit.AbilityKit';
import {
  AuthBrowserLauncher,
  LinkOpener
} from '../auth/AuthBrowserLauncher';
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
  NativeProductionEngineBridge,
  ProductionEngineBridge
} from './ProductionAdapters';
import {
  PlatformVpnBroker,
  SecureStorePlatformService
} from './PlatformVpnBroker';
import {
  ProductionCoordinatorRole,
  TailscaleApplicationCoordinator
} from './TailscaleApplicationCoordinator';
import {
  AuthOnlyVpnConnectionProvider
} from './AuthOnlyVpnConnectionProvider';

class UiAbilityLinkOpener implements LinkOpener {
  private readonly context: common.UIAbilityContext;

  constructor(context: common.UIAbilityContext) {
    this.context = context;
  }

  openLink(link: string): Promise<void> {
    return this.context.openLink(link);
  }
}

/**
 * Creates the dependency graph used to authenticate before VPN authorization.
 *
 * This graph must only run while the VpnExtensionAbility engine is absent.
 * The owner must stop and destroy this coordinator before starting the
 * extension so the native state directory and HUKS persistence never have two
 * writers. The native authentication role performs no VPN platform callbacks;
 * the auth-only provider rejects any such callback as a fail-closed invariant.
 */
export class HarmonyAuthenticationFactory {
  static create(
    context: common.UIAbilityContext,
    clock: LocalApiClock = new SystemLocalApiClock()
  ): TailscaleApplicationCoordinator {
    const engine: ProductionEngineBridge =
      new NativeProductionEngineBridge(
        NativeEngineRuntimeRole.Authentication);
    const vpnBroker: PlatformVpnBroker =
      new PlatformVpnBroker(
        new AuthOnlyVpnConnectionProvider(),
        engine);
    return new TailscaleApplicationCoordinator(
      engine,
      vpnBroker,
      new SecureStorePlatformService(
        new HuksSecureStore(context)),
      new HarmonyNetworkMonitorFactory(),
      new AuthBrowserLauncher(
        new UiAbilityLinkOpener(context)),
      clock,
      undefined,
      ProductionCoordinatorRole.Authentication);
  }
}

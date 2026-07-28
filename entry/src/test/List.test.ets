import applicationStateTest from './ApplicationState.test';
import authOnlyVpnConnectionProviderTest
  from './AuthOnlyVpnConnectionProvider.test';
import structuredErrorTest from './StructuredError.test';
import controllerTest from './VpnController.test';
import exitNodePolicyTest from './ExitNodePolicy.test';
import harmonyNetworkMonitorTest from './HarmonyNetworkMonitor.test';
import localApiClientTest from './LocalApiClient.test';
import loginControllerTest from './LoginController.test';
import nativeEngineBridgeTest from './NativeEngineBridge.test';
import productionIpcBridgeTest from './ProductionIpcBridge.test';
import productionIntegrationTest from './ProductionIntegration.test';
import secureStoreTest from './SecureStore.test';
import stateTest from './VpnState.test';
import vpnSessionCoordinatorTest from './VpnSessionCoordinator.test';
import utilityTest from './VpnUtility.test';

export default function testsuite(): void {
  applicationStateTest();
  authOnlyVpnConnectionProviderTest();
  exitNodePolicyTest();
  harmonyNetworkMonitorTest();
  localApiClientTest();
  loginControllerTest();
  nativeEngineBridgeTest();
  productionIpcBridgeTest();
  productionIntegrationTest();
  secureStoreTest();
  structuredErrorTest();
  stateTest();
  vpnSessionCoordinatorTest();
  utilityTest();
  controllerTest();
}

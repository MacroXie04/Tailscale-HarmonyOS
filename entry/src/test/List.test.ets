import applicationStateTest from './ApplicationState.test';
import structuredErrorTest from './StructuredError.test';
import controllerTest from './VpnController.test';
import exitNodePolicyTest from './ExitNodePolicy.test';
import localApiClientTest from './LocalApiClient.test';
import loginControllerTest from './LoginController.test';
import secureStoreTest from './SecureStore.test';
import stateTest from './VpnState.test';
import vpnSessionCoordinatorTest from './VpnSessionCoordinator.test';
import utilityTest from './VpnUtility.test';

export default function testsuite(): void {
  applicationStateTest();
  exitNodePolicyTest();
  localApiClientTest();
  loginControllerTest();
  secureStoreTest();
  structuredErrorTest();
  stateTest();
  vpnSessionCoordinatorTest();
  utilityTest();
  controllerTest();
}

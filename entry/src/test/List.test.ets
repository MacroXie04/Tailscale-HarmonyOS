import applicationStateTest from './ApplicationState.test';
import structuredErrorTest from './StructuredError.test';
import controllerTest from './VpnController.test';
import exitNodePolicyTest from './ExitNodePolicy.test';
import secureStoreTest from './SecureStore.test';
import stateTest from './VpnState.test';
import utilityTest from './VpnUtility.test';

export default function testsuite(): void {
  applicationStateTest();
  exitNodePolicyTest();
  secureStoreTest();
  structuredErrorTest();
  stateTest();
  utilityTest();
  controllerTest();
}

import applicationStateTest from './ApplicationState.test';
import structuredErrorTest from './StructuredError.test';
import controllerTest from './VpnController.test';
import stateTest from './VpnState.test';
import utilityTest from './VpnUtility.test';

export default function testsuite(): void {
  applicationStateTest();
  structuredErrorTest();
  stateTest();
  utilityTest();
  controllerTest();
}

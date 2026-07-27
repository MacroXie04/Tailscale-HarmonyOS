import controllerTest from './VpnController.test';
import stateTest from './VpnState.test';
import utilityTest from './VpnUtility.test';

export default function testsuite(): void {
  stateTest();
  utilityTest();
  controllerTest();
}

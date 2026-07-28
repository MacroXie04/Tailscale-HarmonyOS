import { AbilityConstant, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { ProductionRuntime } from '../app/ProductionRuntime';
import {
  P2_DEFAULT_LIFECYCLE_CYCLES,
  P2_HARNESS_CYCLES_KEY,
  P2_HARNESS_REQUEST_KEY
} from '../diagnostics/P2DeviceHarness';
import { Logger } from '../utils/Logger';

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    ProductionRuntime.attachUiContext(this.context);
    this.configureP2DeviceHarness(want);
    try {
      this.context.getApplicationContext().setColorMode(
        ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET);
    } catch (error) {
      const colorError: Error = error as Error;
      Logger.warn('Unable to follow the system color mode: ' + colorError.message);
    }
    Logger.info('EntryAbility onCreate');
  }

  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    this.configureP2DeviceHarness(want);
    Logger.info('EntryAbility onNewWant');
  }

  onDestroy(): void {
    ProductionRuntime.detachUiContext(this.context);
    Logger.info('EntryAbility onDestroy');
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    windowStage.loadContent('pages/Index', (error) => {
      if (error.code !== 0) {
        Logger.error('Failed to load the main page: code ' + error.code.toString());
        return;
      }
      Logger.info('Main page loaded');
    });
  }

  onWindowStageDestroy(): void {
    Logger.info('EntryAbility window stage destroyed');
  }

  onForeground(): void {
    ProductionRuntime.setForeground(true);
    Logger.info('EntryAbility foreground');
  }

  onBackground(): void {
    ProductionRuntime.setForeground(false);
    Logger.info('EntryAbility background');
  }

  private configureP2DeviceHarness(want: Want): void {
    if (want.parameters === undefined) {
      return;
    }
    const requested: boolean =
      want.parameters['p2DeviceHarness'] as boolean;
    if (requested !== true) {
      return;
    }
    let cycles: number = want.parameters['p2HarnessCycles'] as number;
    if (!Number.isInteger(cycles) || cycles < 1 || cycles > 100) {
      cycles = P2_DEFAULT_LIFECYCLE_CYCLES;
    }
    AppStorage.setOrCreate<boolean>(P2_HARNESS_REQUEST_KEY, true);
    AppStorage.setOrCreate<number>(P2_HARNESS_CYCLES_KEY, cycles);
    Logger.info(
      'P2 target harness requested for ' + cycles.toString() + ' cycles');
  }
}

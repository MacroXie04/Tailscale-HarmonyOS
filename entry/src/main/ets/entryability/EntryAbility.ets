import { AbilityConstant, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { Logger } from '../utils/Logger';

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    try {
      this.context.getApplicationContext().setColorMode(
        ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET);
    } catch (error) {
      const colorError: Error = error as Error;
      Logger.warn('Unable to follow the system color mode: ' + colorError.message);
    }
    Logger.info('EntryAbility onCreate');
  }

  onDestroy(): void {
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
    Logger.info('EntryAbility foreground');
  }

  onBackground(): void {
    Logger.info('EntryAbility background');
  }
}

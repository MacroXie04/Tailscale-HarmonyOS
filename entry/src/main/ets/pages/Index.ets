import {
  NativeEngineMode,
  NativeTunBridge
} from '../native/NativeTunBridge';
import { P2DiagnosticPage } from './P2DiagnosticPage';
import { ProductionClientPage } from './ProductionClientPage';

@Entry
@Component
struct Index {
  @State engineMode: NativeEngineMode = 'Stub';
  @State engineDetectionFailed: boolean = false;

  aboutToAppear(): void {
    try {
      this.engineMode = NativeTunBridge.getGoRuntimeInfo().mode;
      this.engineDetectionFailed = false;
    } catch (error) {
      this.engineMode = 'Stub';
      this.engineDetectionFailed = true;
    }
  }

  build() {
    if (this.engineDetectionFailed) {
      Column({ space: 12 }) {
        Text('Tailscale engine unavailable')
          .fontSize(24)
          .fontWeight(FontWeight.Bold)
        Text(
          'Native engine mode could not be verified. VPN startup is disabled.')
          .fontSize(16)
          .textAlign(TextAlign.Center)
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
      .padding(32)
    } else if (this.engineMode === 'Tailscale') {
      ProductionClientPage()
    } else if (this.engineMode === 'GoProbe' ||
      this.engineMode === 'Stub') {
      P2DiagnosticPage()
    } else {
      Column() {
        Text('Unsupported native engine mode')
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
    }
  }
}

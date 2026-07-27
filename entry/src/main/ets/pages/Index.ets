import { NativeTunBridge, TunStats } from '../native/NativeTunBridge';
import { DiagnosticRedactor } from '../utils/Logger';
import { VpnController } from '../vpn/VpnController';
import { VpnState, VpnStateSnapshot } from '../vpn/VpnState';

@Entry
@Component
struct Index {
  private readonly controller: VpnController = new VpnController();
  private timerId: number = -1;

  @State currentState: VpnState = VpnState.Idle;
  @State stateDetail: string = 'Test tunnel is stopped';
  @State lastError: string = '';
  @State tunFd: number = -1;
  @State startEnabled: boolean = true;
  @State stopEnabled: boolean = false;
  @State nativeRunning: boolean = false;
  @State packetsRead: number = 0;
  @State bytesRead: number = 0;
  @State ipv4Packets: number = 0;
  @State ipv6Packets: number = 0;
  @State malformedPackets: number = 0;
  @State nativeErrno: number = 0;
  @State nativeError: string = '';
  @State nativeVersion: string = 'Unavailable';
  @State diagnosticsExpanded: boolean = false;

  aboutToAppear(): void {
    this.refresh();
    this.timerId = setInterval(() => {
      this.refresh();
    }, 500);
  }

  aboutToDisappear(): void {
    if (this.timerId >= 0) {
      clearInterval(this.timerId);
      this.timerId = -1;
    }
  }

  private refresh(): void {
    const snapshot: VpnStateSnapshot = this.controller.snapshot();
    this.currentState = snapshot.state;
    this.stateDetail = snapshot.detail;
    this.lastError = snapshot.lastError;
    this.tunFd = snapshot.tunFd;
    this.startEnabled = this.controller.canStart();
    this.stopEnabled = this.controller.canStop();

    try {
      const stats: TunStats = NativeTunBridge.getTunStats();
      this.nativeRunning = stats.running;
      this.packetsRead = stats.packetsRead;
      this.bytesRead = stats.bytesRead;
      this.ipv4Packets = stats.ipv4Packets;
      this.ipv6Packets = stats.ipv6Packets;
      this.malformedPackets = stats.malformedPackets;
      this.nativeErrno = stats.lastErrno;
      this.nativeError = DiagnosticRedactor.redact(stats.lastError);
      this.nativeVersion = NativeTunBridge.nativeVersion();
    } catch (error) {
      const nativeFailure: Error = error as Error;
      this.nativeRunning = false;
      this.nativeError = DiagnosticRedactor.redact(nativeFailure.message);
    }
  }

  private startTunnel(): void {
    this.controller.start().then(() => {
      this.refresh();
    });
    this.refresh();
  }

  private stopTunnel(): void {
    this.controller.stop().then(() => {
      this.refresh();
    });
    this.refresh();
  }

  private stateTitle(): string {
    switch (this.currentState) {
      case VpnState.Running:
        return 'Test Tunnel Running';
      case VpnState.RequestingAuthorization:
        return 'VPN Authorization Requested';
      case VpnState.StartingExtension:
        return 'Starting VPN Extension';
      case VpnState.CreatingTunnel:
        return 'Creating Test Tunnel';
      case VpnState.Stopping:
        return 'Stopping Test Tunnel';
      case VpnState.Error:
        return 'Test Tunnel Error';
      default:
        return 'Test Tunnel Stopped';
    }
  }

  private formatCount(value: number): string {
    return value.toString();
  }

  build() {
    Scroll() {
      Column({ space: 16 }) {
        Column({ space: 6 }) {
          Text('TAILNET CLIENT')
            .fontSize(13)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.accent'))
            .letterSpacing(1.5)
            .width('100%')
          Text('HarmonyOS VPN Foundation')
            .fontSize(28)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.primary_text'))
            .width('100%')
          Text('Independent P0 data-path proof of concept')
            .fontSize(15)
            .fontColor($r('app.color.secondary_text'))
            .width('100%')
        }
        .width('100%')

        Column({ space: 10 }) {
          Row() {
            Column({ space: 4 }) {
              Text(this.stateTitle())
                .fontSize(20)
                .fontWeight(FontWeight.Bold)
                .fontColor(this.currentState === VpnState.Error ?
                  $r('app.color.danger') : $r('app.color.primary_text'))
                .width('100%')
              Text(this.stateDetail)
                .fontSize(14)
                .fontColor($r('app.color.secondary_text'))
                .width('100%')
            }
            .layoutWeight(1)
            Text(this.nativeRunning ? 'ACTIVE' : 'INACTIVE')
              .fontSize(12)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.nativeRunning ?
                $r('app.color.success') : $r('app.color.secondary_text'))
          }
          .width('100%')

          Divider()
            .color($r('app.color.divider'))

          Row({ space: 12 }) {
            Button('Start Test Tunnel')
              .layoutWeight(1)
              .height(48)
              .enabled(this.startEnabled)
              .opacity(this.startEnabled ? 1.0 : 0.45)
              .backgroundColor($r('app.color.accent'))
              .fontColor($r('app.color.surface'))
              .accessibilityText('Request VPN authorization and start isolated test tunnel')
              .onClick(() => {
                this.startTunnel();
              })
            Button('Disconnect')
              .layoutWeight(1)
              .height(48)
              .enabled(this.stopEnabled)
              .opacity(this.stopEnabled ? 1.0 : 0.45)
              .backgroundColor(Color.Transparent)
              .fontColor($r('app.color.danger'))
              .border({
                width: 1,
                color: $r('app.color.danger'),
                radius: 24
              })
              .accessibilityText('Stop native reader and destroy test tunnel')
              .onClick(() => {
                this.stopTunnel();
              })
          }
          .width('100%')
        }
        .width('100%')
        .padding(20)
        .backgroundColor($r('app.color.surface'))
        .borderRadius(20)

        Column({ space: 12 }) {
          Text('Data Path')
            .fontSize(18)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.primary_text'))
            .width('100%')

          Row() {
            Text('TUN descriptor')
              .fontColor($r('app.color.secondary_text'))
            Blank()
            Text(this.tunFd >= 0 ? 'Allocated' : 'Released')
              .fontWeight(FontWeight.Medium)
              .fontColor(this.tunFd >= 0 ?
                $r('app.color.success') : $r('app.color.primary_text'))
          }
          .width('100%')
          Row() {
            Text('Native reader')
              .fontColor($r('app.color.secondary_text'))
            Blank()
            Text(this.nativeRunning ? 'Active' : 'Stopped')
              .fontWeight(FontWeight.Medium)
              .fontColor(this.nativeRunning ?
                $r('app.color.success') : $r('app.color.primary_text'))
          }
          .width('100%')

          Divider()
            .color($r('app.color.divider'))

          Row() {
            Column({ space: 3 }) {
              Text(this.formatCount(this.packetsRead))
                .fontSize(24)
                .fontWeight(FontWeight.Bold)
                .fontColor($r('app.color.primary_text'))
              Text('Packets')
                .fontSize(13)
                .fontColor($r('app.color.secondary_text'))
            }
            .layoutWeight(1)
            Column({ space: 3 }) {
              Text(this.formatCount(this.bytesRead))
                .fontSize(24)
                .fontWeight(FontWeight.Bold)
                .fontColor($r('app.color.primary_text'))
              Text('Bytes')
                .fontSize(13)
                .fontColor($r('app.color.secondary_text'))
            }
            .layoutWeight(1)
          }
          .width('100%')

          Row() {
            Text('IPv4')
              .fontColor($r('app.color.secondary_text'))
            Blank()
            Text(this.formatCount(this.ipv4Packets))
              .fontColor($r('app.color.primary_text'))
          }
          .width('100%')
          Row() {
            Text('IPv6')
              .fontColor($r('app.color.secondary_text'))
            Blank()
            Text(this.formatCount(this.ipv6Packets))
              .fontColor($r('app.color.primary_text'))
          }
          .width('100%')
          Row() {
            Text('Malformed / unsupported')
              .fontColor($r('app.color.secondary_text'))
            Blank()
            Text(this.formatCount(this.malformedPackets))
              .fontColor($r('app.color.primary_text'))
          }
          .width('100%')
        }
        .width('100%')
        .padding(20)
        .backgroundColor($r('app.color.surface'))
        .borderRadius(20)

        Column({ space: 10 }) {
          Text('Engine')
            .fontSize(18)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.primary_text'))
            .width('100%')
          Row() {
            Text('Native engine mode')
              .fontColor($r('app.color.secondary_text'))
            Blank()
            Text('Stub')
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.accent'))
          }
          .width('100%')
          Text('Tailscale Engine Not Integrated')
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.primary_text'))
            .width('100%')
          Text('Packets routed to 198.18.0.0/15 are counted and dropped. No traffic is encrypted or forwarded.')
            .fontSize(13)
            .fontColor($r('app.color.secondary_text'))
            .width('100%')
        }
        .width('100%')
        .padding(20)
        .backgroundColor($r('app.color.surface'))
        .borderRadius(20)

        if (this.lastError.length > 0 || this.nativeError.length > 0) {
          Column({ space: 6 }) {
            Text('Action required')
              .fontSize(16)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.danger'))
              .width('100%')
            if (this.lastError.length > 0) {
              Text(this.lastError)
                .fontSize(13)
                .fontColor($r('app.color.primary_text'))
                .width('100%')
            }
            if (this.nativeError.length > 0) {
              Text(this.nativeError)
                .fontSize(13)
                .fontColor($r('app.color.primary_text'))
                .width('100%')
            }
          }
          .width('100%')
          .padding(18)
          .backgroundColor($r('app.color.surface'))
          .border({
            width: 1,
            color: $r('app.color.danger'),
            radius: 16
          })
        }

        Column({ space: 10 }) {
          Row() {
            Text('Diagnostics')
              .fontSize(17)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.primary_text'))
            Blank()
            Text(this.diagnosticsExpanded ? 'Hide' : 'Show')
              .fontSize(14)
              .fontColor($r('app.color.accent'))
          }
          .width('100%')
          .accessibilityText('Toggle diagnostic details')
          .onClick(() => {
            this.diagnosticsExpanded = !this.diagnosticsExpanded;
          })

          if (this.diagnosticsExpanded) {
            Divider()
              .color($r('app.color.divider'))
            Text('State: ' + this.currentState)
              .fontSize(13)
              .fontColor($r('app.color.secondary_text'))
              .width('100%')
            Text('TUN fd: ' + (this.tunFd >= 0 ? this.tunFd.toString() : 'none'))
              .fontSize(13)
              .fontColor($r('app.color.secondary_text'))
              .width('100%')
            Text('Native ABI: ' + this.nativeVersion)
              .fontSize(13)
              .fontColor($r('app.color.secondary_text'))
              .width('100%')
            Text('Native errno: ' + this.nativeErrno.toString())
              .fontSize(13)
              .fontColor($r('app.color.secondary_text'))
              .width('100%')
            Text('SDK target: HarmonyOS/OpenHarmony API 21')
              .fontSize(13)
              .fontColor($r('app.color.secondary_text'))
              .width('100%')
          }
        }
        .width('100%')
        .padding(18)
        .backgroundColor($r('app.color.surface'))
        .borderRadius(16)

        Text('Independent community project — not affiliated with, endorsed by, or sponsored by Tailscale Inc.')
          .fontSize(12)
          .fontColor($r('app.color.secondary_text'))
          .textAlign(TextAlign.Center)
          .width('100%')
          .padding({ bottom: 12 })
      }
      .width('100%')
      .padding({
        top: 28,
        left: 20,
        right: 20,
        bottom: 28
      })
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.page_background'))
    .scrollBar(BarState.Auto)
  }
}

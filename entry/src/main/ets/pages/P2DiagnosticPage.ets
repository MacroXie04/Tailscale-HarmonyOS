import {
  GoProbeStats,
  GoRuntimeInfo,
  NativeEngineMode,
  NativeReaderMode,
  NativeTunBridge,
  TunStats
} from '../native/NativeTunBridge';
import {
  P2_DEFAULT_LIFECYCLE_CYCLES,
  P2DeviceHarness,
  P2HarnessProgress,
  P2_HARNESS_CYCLES_KEY,
  P2_HARNESS_REQUEST_KEY
} from '../diagnostics/P2DeviceHarness';
import { DiagnosticRedactor, Logger } from '../utils/Logger';
import { VpnController } from '../vpn/VpnController';
import { VpnState, VpnStateSnapshot } from '../vpn/VpnState';

@Component
export struct P2DiagnosticPage {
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
  @State engineMode: NativeEngineMode = 'Stub';
  @State readerMode: NativeReaderMode = 'None';
  @State goAvailable: boolean = false;
  @State goLibraryLoaded: boolean = false;
  @State goVersion: string = 'Unavailable';
  @State goTargetOS: string = '';
  @State goTargetArchitecture: string = '';
  @State goRuntimeIndicator: string = '';
  @State goBuildCommit: string = '';
  @State goPatchManifestHash: string = '';
  @State goAbiVersion: number = 0;
  @State goCalls: number = 0;
  @State goGoroutinesStarted: number = 0;
  @State goGoroutinesStopped: number = 0;
  @State goGcCycles: number = 0;
  @State goLastErrorCode: number = 0;
  @State diagnosticsExpanded: boolean = false;
  @State p2HarnessRunning: boolean = false;
  @State p2HarnessCycle: number = 0;
  @State p2HarnessTotal: number = P2_DEFAULT_LIFECYCLE_CYCLES;
  @State p2HarnessDetail: string = 'Target harness has not run';

  aboutToAppear(): void {
    this.refresh();
    this.timerId = setInterval(() => {
      this.refresh();
    }, 500);
    const requested: boolean =
      AppStorage.get<boolean>(P2_HARNESS_REQUEST_KEY) === true;
    if (requested) {
      AppStorage.set<boolean>(P2_HARNESS_REQUEST_KEY, false);
      const configuredCycles: number =
        AppStorage.get<number>(P2_HARNESS_CYCLES_KEY) ??
        P2_DEFAULT_LIFECYCLE_CYCLES;
      setTimeout(() => {
        this.runP2DeviceHarness(configuredCycles);
      }, 0);
    }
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
      const runtime: GoRuntimeInfo = NativeTunBridge.getGoRuntimeInfo();
      this.engineMode = runtime.mode;
      this.readerMode = runtime.readerMode;
      this.goAvailable = runtime.available;
      this.goLibraryLoaded = runtime.sharedLibraryLoaded;
      this.goVersion = runtime.goVersion.length > 0 ? runtime.goVersion : 'Unavailable';
      this.goTargetOS = runtime.targetOS;
      this.goTargetArchitecture = runtime.targetArchitecture;
      this.goRuntimeIndicator = runtime.runtimeIndicator;
      this.goBuildCommit = runtime.buildCommit;
      this.goPatchManifestHash = runtime.patchManifestHash;
      this.goAbiVersion = runtime.abiVersion;

      if (runtime.mode === 'GoProbe') {
        const goStats: GoProbeStats = NativeTunBridge.getGoProbeStats();
        this.nativeRunning = goStats.running;
        this.packetsRead = goStats.packetsRead;
        this.bytesRead = goStats.bytesRead;
        this.ipv4Packets = goStats.ipv4Packets;
        this.ipv6Packets = goStats.ipv6Packets;
        this.malformedPackets = goStats.malformedPackets;
        this.nativeErrno = goStats.lastErrorCode;
        this.nativeError = DiagnosticRedactor.redact(goStats.lastError);
        this.goCalls = goStats.calls;
        this.goGoroutinesStarted = goStats.goroutinesStarted;
        this.goGoroutinesStopped = goStats.goroutinesStopped;
        this.goGcCycles = goStats.gcCycles;
        this.goLastErrorCode = goStats.lastErrorCode;
      } else {
        const stats: TunStats = NativeTunBridge.getTunStats();
        this.nativeRunning = stats.running;
        this.packetsRead = stats.packetsRead;
        this.bytesRead = stats.bytesRead;
        this.ipv4Packets = stats.ipv4Packets;
        this.ipv6Packets = stats.ipv6Packets;
        this.malformedPackets = stats.malformedPackets;
        this.nativeErrno = stats.lastErrno;
        this.nativeError = DiagnosticRedactor.redact(stats.lastError);
      }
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

  private runP2DeviceHarness(
    cycles: number = P2_DEFAULT_LIFECYCLE_CYCLES
  ): void {
    if (this.p2HarnessRunning) {
      return;
    }
    this.p2HarnessRunning = true;
    this.p2HarnessCycle = 0;
    this.p2HarnessTotal = cycles;
    this.p2HarnessDetail = 'Preparing target runtime verification';
    const harness: P2DeviceHarness = new P2DeviceHarness(
      this.controller,
      (progress: P2HarnessProgress) => {
        this.p2HarnessRunning = progress.running;
        this.p2HarnessCycle = progress.cycle;
        this.p2HarnessTotal = progress.totalCycles;
        this.p2HarnessDetail = progress.detail;
        this.refresh();
      });
    harness.run(cycles).catch((error: Error) => {
      this.p2HarnessRunning = false;
      this.p2HarnessDetail =
        'Target harness failed: ' + DiagnosticRedactor.redact(error.message);
      Logger.error(this.p2HarnessDetail);
      this.refresh();
    });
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

  private goProbeStatus(): string {
    if (this.engineMode !== 'GoProbe') {
      return 'GoProbe Blocked — Stub Build Selected';
    }
    if (!this.goAvailable || !this.goLibraryLoaded) {
      return 'GoProbe Blocked';
    }
    if (this.nativeRunning && this.readerMode === 'GoProbeReader') {
      return 'GoProbe Running';
    }
    return 'GoProbe Loaded — Build Only, Not Device Verified';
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
              .enabled(this.startEnabled && !this.p2HarnessRunning)
              .opacity(this.startEnabled && !this.p2HarnessRunning ? 1.0 : 0.45)
              .backgroundColor($r('app.color.accent'))
              .fontColor($r('app.color.surface'))
              .accessibilityText('Request VPN authorization and start isolated test tunnel')
              .onClick(() => {
                this.startTunnel();
              })
            Button('Disconnect')
              .layoutWeight(1)
              .height(48)
              .enabled(this.stopEnabled && !this.p2HarnessRunning)
              .opacity(this.stopEnabled && !this.p2HarnessRunning ? 1.0 : 0.45)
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
            Text('Packet reader')
              .fontColor($r('app.color.secondary_text'))
            Blank()
            Text((this.readerMode === 'None' ?
              (this.engineMode === 'GoProbe' ? 'GoProbeReader' : 'CppReader') :
              this.readerMode) + (this.nativeRunning ? ' Active' : ' Stopped'))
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
            Text(this.engineMode)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.accent'))
          }
          .width('100%')
          Text(this.goProbeStatus())
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.primary_text'))
            .width('100%')
          if (this.engineMode === 'GoProbe') {
            Row() {
              Text('Go runtime')
                .fontColor($r('app.color.secondary_text'))
              Blank()
              Text(this.goVersion)
                .fontColor($r('app.color.primary_text'))
            }
            .width('100%')
            Row() {
              Text('Calls / GC cycles')
                .fontColor($r('app.color.secondary_text'))
              Blank()
              Text(this.goCalls.toString() + ' / ' + this.goGcCycles.toString())
                .fontColor($r('app.color.primary_text'))
            }
            .width('100%')
            Row() {
              Text('Goroutines started / stopped')
                .fontColor($r('app.color.secondary_text'))
              Blank()
              Text(this.goGoroutinesStarted.toString() + ' / ' +
                this.goGoroutinesStopped.toString())
                .fontColor($r('app.color.primary_text'))
            }
            .width('100%')
          }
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
            Text('Engine / reader: ' + this.engineMode + ' / ' + this.readerMode)
              .fontSize(13)
              .fontColor($r('app.color.secondary_text'))
              .width('100%')
            Text('Go library loaded: ' + this.goLibraryLoaded.toString())
              .fontSize(13)
              .fontColor($r('app.color.secondary_text'))
              .width('100%')
            Text('Go target: ' + (this.goTargetOS.length > 0 ? this.goTargetOS : 'n/a') +
              ' / ' + (this.goTargetArchitecture.length > 0 ?
              this.goTargetArchitecture : 'n/a'))
              .fontSize(13)
              .fontColor($r('app.color.secondary_text'))
              .width('100%')
            Text('Go runtime indicator: ' +
              (this.goRuntimeIndicator.length > 0 ? this.goRuntimeIndicator : 'n/a'))
              .fontSize(13)
              .fontColor($r('app.color.secondary_text'))
              .width('100%')
            Text('Go ABI: ' + this.goAbiVersion.toString() +
              '; last error: ' + this.goLastErrorCode.toString())
              .fontSize(13)
              .fontColor($r('app.color.secondary_text'))
              .width('100%')
            Text('Go build commit: ' +
              (this.goBuildCommit.length > 0 ? this.goBuildCommit : 'n/a'))
              .fontSize(13)
              .fontColor($r('app.color.secondary_text'))
              .width('100%')
            Text('Patch manifest: ' +
              (this.goPatchManifestHash.length > 0 ? this.goPatchManifestHash : 'n/a'))
              .fontSize(13)
              .fontColor($r('app.color.secondary_text'))
              .width('100%')
            Text('Device verification: Build Only — Not Device Verified')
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

        Column({ space: 10 }) {
          Text('P2 Target Harness')
            .fontSize(17)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.primary_text'))
            .width('100%')
          Text(this.p2HarnessDetail)
            .fontSize(13)
            .fontColor($r('app.color.secondary_text'))
            .width('100%')
          Text(
            'Cycle ' + this.p2HarnessCycle.toString() +
            ' of ' + this.p2HarnessTotal.toString())
            .fontSize(13)
            .fontColor($r('app.color.secondary_text'))
            .width('100%')
          Button(this.p2HarnessRunning ?
            'P2 Harness Running' : 'Run 25-Cycle P2 Harness')
            .height(44)
            .width('100%')
            .enabled(!this.p2HarnessRunning && this.engineMode === 'GoProbe')
            .opacity(!this.p2HarnessRunning && this.engineMode === 'GoProbe' ?
              1.0 : 0.45)
            .backgroundColor(Color.Transparent)
            .fontColor($r('app.color.accent'))
            .border({
              width: 1,
              color: $r('app.color.accent'),
              radius: 22
            })
            .accessibilityText('Run automated P2 target runtime and TUN lifecycle harness')
            .onClick(() => {
              this.runP2DeviceHarness();
            })
          Text(
            'Uses only the isolated 198.18.0.0/15 route. Host-side evidence ' +
            'collection and VPN authorization remain mandatory.')
            .fontSize(12)
            .fontColor($r('app.color.secondary_text'))
            .width('100%')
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

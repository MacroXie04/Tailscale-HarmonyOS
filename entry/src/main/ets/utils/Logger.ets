import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN: number = 0x0000;
const TAG: string = 'TailnetP0';

export class DiagnosticRedactor {
  static redact(input: string): string {
    if (input.length === 0) {
      return input;
    }

    let output: string = input;
    output = output.replace(/authkey-[A-Za-z0-9_-]+/gi, '[REDACTED_AUTH_KEY]');
    output = output.replace(/(access_token|auth_token|session|token|key)=([^&\s]+)/gi, '$1=[REDACTED]');
    output = output.replace(/("?(accessToken|authToken|privateKey|sessionSecret)"?\s*:\s*")[^"]+(")/gi,
      '$1[REDACTED]$3');
    return output;
  }
}

export class Logger {
  static info(message: string): void {
    hilog.info(DOMAIN, TAG, '%{public}s', DiagnosticRedactor.redact(message));
  }

  static warn(message: string): void {
    hilog.warn(DOMAIN, TAG, '%{public}s', DiagnosticRedactor.redact(message));
  }

  static error(message: string): void {
    hilog.error(DOMAIN, TAG, '%{public}s', DiagnosticRedactor.redact(message));
  }
}

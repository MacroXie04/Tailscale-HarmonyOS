import { BusinessError } from '@kit.BasicServicesKit';
import { DiagnosticRedactor } from './Logger';

export class AppError {
  readonly code: number;
  readonly message: string;

  constructor(code: number, message: string) {
    this.code = code;
    this.message = message;
  }
}

export class ErrorNormalizer {
  static fromError(error: Error, operation: string): AppError {
    let message: string = error.message;
    if (message.length === 0) {
      message = 'Unknown failure';
    }
    return new AppError(0, DiagnosticRedactor.redact(operation + ': ' + message));
  }

  static fromBusinessError(error: BusinessError, operation: string): AppError {
    const code: number = Number.isFinite(error.code) ? error.code : 0;
    let message: string = error.message;
    if (message.length === 0) {
      message = 'HarmonyOS operation failed';
    }
    return new AppError(code, DiagnosticRedactor.redact(
      operation + ' failed (' + code.toString() + '): ' + message));
  }
}

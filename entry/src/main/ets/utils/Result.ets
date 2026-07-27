export class OperationResult {
  readonly ok: boolean;
  readonly message: string;

  private constructor(ok: boolean, message: string) {
    this.ok = ok;
    this.message = message;
  }

  static success(): OperationResult {
    return new OperationResult(true, '');
  }

  static failure(message: string): OperationResult {
    return new OperationResult(false, message);
  }
}

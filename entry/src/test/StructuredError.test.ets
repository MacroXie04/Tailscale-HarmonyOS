import { describe, expect, it } from '@ohos/hypium';
import {
  ErrorCategory,
  ErrorOrigin,
  ErrorRecoverability,
  RecommendedAction,
  StructuredError,
  StructuredErrorCatalogue
} from '../main/ets/state/StructuredError';

export default function structuredErrorTest(): void {
  describe('StructuredError', () => {
    it('definesEveryRequiredCategoryWithAStableUniqueCode', 0, () => {
      const categories: ErrorCategory[] = StructuredErrorCatalogue.categories();
      const codes: string[] = [];
      expect(categories.length).assertEqual(19);

      for (let index: number = 0; index < categories.length; index += 1) {
        const first: StructuredError = StructuredErrorCatalogue.create(
          categories[index], 'diagnostic', 'context', ErrorOrigin.ArkTS, 100);
        const second: StructuredError = StructuredErrorCatalogue.create(
          categories[index], 'different diagnostic', 'different context',
          ErrorOrigin.Native, 200);
        expect(first.code).assertEqual(second.code);
        expect(first.code.indexOf('TSH-') === 0).assertTrue();
        expect(first.userMessage.length > 0).assertTrue();
        expect(first.recoverability.length > 0).assertTrue();
        expect(first.recommendedAction.length > 0).assertTrue();
        expect(codes.indexOf(first.code) < 0).assertTrue();
        codes.push(first.code);
      }
    });

    it('redactsSecretsUrlsTokensAndRawPanicValuesAtConstruction', 0, () => {
      const error: StructuredError = StructuredErrorCatalogue.create(
        ErrorCategory.Authentication,
        'panic: private-panic token=synthetic-redaction-fixture ' +
          'https://login.tailscale.com/a/secret?token=hidden',
        'nodekey:abc123 session=topsecret eyJabc.def.ghi',
        ErrorOrigin.GoRuntime,
        1234);

      expect(error.technicalDiagnostic.indexOf('private-panic') < 0).assertTrue();
      expect(error.technicalDiagnostic.indexOf('synthetic-redaction-fixture') < 0).assertTrue();
      expect(error.technicalDiagnostic.indexOf('login.tailscale.com') < 0).assertTrue();
      expect(error.technicalDiagnostic.indexOf('hidden') < 0).assertTrue();
      expect(error.redactedContext.indexOf('abc123') < 0).assertTrue();
      expect(error.redactedContext.indexOf('topsecret') < 0).assertTrue();
      expect(error.redactedContext.indexOf('eyJabc.def.ghi') < 0).assertTrue();
      expect(error.technicalDiagnostic.indexOf('[REDACTED]') >= 0).assertTrue();
    });

    it('providesRecoverabilityAndAnActionWithoutExposingDiagnosticsAsUiText', 0, () => {
      const error: StructuredError = StructuredErrorCatalogue.create(
        ErrorCategory.SocketProtection,
        'protect(fd=42) returned platform error 5',
        'network=wifi',
        ErrorOrigin.Platform,
        300);

      expect(error.recoverability).assertEqual(ErrorRecoverability.Retryable);
      expect(error.recommendedAction).assertEqual(RecommendedAction.Disconnect);
      expect(error.userMessage).assertEqual(
        'The connection was stopped to prevent unsafe routing.');
      expect(error.userMessage === error.technicalDiagnostic).assertFalse();
      expect(error.origin).assertEqual(ErrorOrigin.Platform);
      expect(error.occurredAtMs).assertEqual(300);
    });
  });
}

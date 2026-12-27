import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/content_quality/reader_error_diagnoser.dart';

void main() {
  const diagnoser = ReaderErrorDiagnoser();

  group('ReaderErrorDiagnoser', () {
    test('detects empty content', () {
      final result = diagnoser.diagnose('章節內容為空');
      expect(result.cause, ReaderErrorCause.emptyContent);
      expect(result.autoFallbackEligible, isTrue);
    });

    test('detects login requirement', () {
      final result = diagnoser.diagnose('請先登入後閱讀');
      expect(result.cause, ReaderErrorCause.loginRequired);
      expect(result.suggestion, contains('登入'));
    });

    test('detects anti-theft / garbled content', () {
      final result = diagnoser.diagnose('防盜亂碼，請開啟 JavaScript');
      expect(result.cause, ReaderErrorCause.antiTheft);
    });

    test('detects paywall', () {
      final result = diagnoser.diagnose('本章為 VIP 付費章節');
      expect(result.cause, ReaderErrorCause.paywall);
      expect(result.suggestion, contains('借'));
    });

    test('detects source down and allows auto fallback', () {
      final result = diagnoser.diagnose('網站回應 503，服務不可用');
      expect(result.cause, ReaderErrorCause.sourceDown);
      expect(result.autoFallbackEligible, isTrue);
    });

    test('detects network errors', () {
      final result = diagnoser.diagnose(SocketException('boom'));
      expect(result.cause, ReaderErrorCause.network);
    });

    test('classifies unknown error without auto fallback', () {
      final result = diagnoser.diagnose('some weird failure');
      expect(result.cause, ReaderErrorCause.unknown);
      expect(result.autoFallbackEligible, isFalse);
    });
  });
}

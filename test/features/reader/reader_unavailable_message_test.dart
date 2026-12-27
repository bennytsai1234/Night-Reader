import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/content_quality/reader_error_diagnoser.dart';
import 'package:night_reader/features/reader/text_view/overlay/reader_unavailable_message.dart';

void main() {
  testWidgets('shows diagnosis detail under the unavailable message', (
    tester,
  ) async {
    const diagnosis = ReaderErrorDiagnosis(
      cause: ReaderErrorCause.sourceDown,
      confidence: ReaderErrorConfidence.high,
      reason: '書源無法使用',
      suggestion: '建議換源後重試',
      autoFallbackEligible: true,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ReaderUnavailableMessage(
            message: '閱讀內容暫時無法顯示，請稍後再試',
            textColor: Colors.black,
            detail: '${diagnosis.reason}。${diagnosis.suggestion}',
          ),
        ),
      ),
    );
    expect(find.textContaining('書源無法使用'), findsOneWidget);
    expect(find.textContaining('建議換源後重試'), findsOneWidget);
  });
}

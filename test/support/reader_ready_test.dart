import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/text_view/overlay/reader_unavailable_message.dart';

import '../../integration_test/reader_ready.dart';
import 'reader_interaction.dart';

void main() {
  testWidgets('空畫面與掀紙途中都不算正文就緒', (tester) async {
    await tester.pumpWidget(const SizedBox());
    expect(readerTextReady(), isFalse);
    final reader = ReaderInteractionHarness();
    await reader.pumpReader(tester);
    expect(readerTextReady(), isFalse);
    await reader.settle(tester);
    expect(readerTextReady(), isTrue);
  });

  testWidgets('無法閱讀時立即帶出原因', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: ReaderUnavailableMessage(
          message: '匯入失敗',
          textColor: Colors.black,
        ),
      ),
    );
    expect(
      readerTextReady,
      throwsA(
        isA<TestFailure>().having(
          (error) => error.message,
          '原因',
          contains('匯入失敗'),
        ),
      ),
    );
  });
}

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/widgets/text/filled_text_builder.dart';

void main() {
  test('只有空白也算沒填', () {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    expect(controller.isFilled, isFalse);
    controller.text = '  \n ';
    expect(controller.isFilled, isFalse);
    controller.text = ' a ';
    expect(controller.isFilled, isTrue);
  });

  testWidgets('輸入框每變一次就重建，帶出現在有沒有填', (tester) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: FilledTextBuilder(
          controller: controller,
          builder: (context, filled) => Text(filled ? '有字' : '空的'),
        ),
      ),
    );
    expect(find.text('空的'), findsOneWidget);

    controller.text = '書名';
    await tester.pump();
    expect(find.text('有字'), findsOneWidget);

    controller.clear();
    await tester.pump();
    expect(find.text('空的'), findsOneWidget);
  });
}

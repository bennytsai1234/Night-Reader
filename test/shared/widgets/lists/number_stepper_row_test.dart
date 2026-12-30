import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/chinese/chinese_utils.dart';
import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/lists/number_stepper_row.dart';
import 'package:night_reader/shared/widgets/lists/press_ink.dart';

import '../../../support/alert_action.dart';

void main() {
  group('NumberStepperRow.snap', () {
    test('aligns to step grid without floating point drift', () {
      expect(NumberStepperRow.snap(1.2 + 0.1, 1.2, 3.0, 0.1), 1.3);
      expect(NumberStepperRow.snap(17.38, 14, 40, 1), 17);
      expect(NumberStepperRow.snap(0.123, 0.02, 0.45, 0.01), 0.12);
    });

    test('clamps to range', () {
      expect(NumberStepperRow.snap(99, 14, 40, 1), 40);
      expect(NumberStepperRow.snap(-1, 0, 3, 0.1), 0);
      expect(NumberStepperRow.snap(double.nan, 0, 3, 0.1), 0);
    });
  });

  Future<List<double>> pumpRow(
    WidgetTester tester, {
    required double value,
    double min = 14,
    double max = 40,
    double step = 1,
    int fractionDigits = 0,
    double displayScale = 1,
    String unit = '',
    bool trimZeroFraction = false,
    bool simplified = false,
  }) async {
    final changes = <double>[];
    await tester.pumpWidget(
      UiLanguageScope(
        locale: simplified
            ? const Locale('zh', 'CN')
            : const Locale('zh', 'TW'),
        child: MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => NumberStepperRow(
                label: '字號',
                value: value,
                min: min,
                max: max,
                step: step,
                fractionDigits: fractionDigits,
                displayScale: displayScale,
                unit: unit,
                trimZeroFraction: trimZeroFraction,
                onChanged: (next) {
                  changes.add(next);
                  setState(() => value = next);
                },
              ),
            ),
          ),
        ),
      ),
    );
    return changes;
  }

  testWidgets('plus and minus step by one unit', (tester) async {
    final changes = await pumpRow(tester, value: 18);
    await tester.tap(find.byIcon(Icons.add_rounded));
    await tester.pump();
    expect(find.text('19'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.remove_rounded));
    await tester.tap(find.byIcon(Icons.remove_rounded));
    await tester.pump();
    expect(changes, [19, 18, 17]);
  });

  testWidgets('disables stepping at bounds', (tester) async {
    final changes = await pumpRow(tester, value: 40);
    await tester.tap(find.byIcon(Icons.add_rounded));
    await tester.pump();
    expect(changes, isEmpty);
    final plus = tester.widget<PressInk>(
      find.ancestor(
        of: find.byIcon(Icons.add_rounded),
        matching: find.byType(PressInk),
      ),
    );
    expect(plus.onTap, isNull);
    expect(
      tester.getSemantics(find.bySemanticsLabel('增加字號')),
      isSemantics(isButton: true, hasEnabledState: true, isEnabled: false),
    );
  });

  testWidgets('long press repeats until released', (tester) async {
    final changes = await pumpRow(tester, value: 18);
    final gesture = await tester.startGesture(
      tester.getCenter(find.byIcon(Icons.add_rounded)),
    );
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 10));
    await tester.pump(const Duration(milliseconds: 300));
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 300));
    final countAfterRelease = changes.length;
    expect(countAfterRelease, greaterThan(2));
    expect(changes.first, 19);
    await tester.pump(const Duration(milliseconds: 500));
    expect(changes.length, countAfterRelease);
  });

  testWidgets('tapping the value accepts typed input', (tester) async {
    final changes = await pumpRow(tester, value: 18);
    await tester.tap(find.text('18'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '24');
    await tester.pump();
    await tester.tap(find.text('確定'));
    await tester.pumpAndSettle();
    expect(changes, [24]);
    expect(find.text('24'), findsOneWidget);
  });

  testWidgets('typed input outside range shows error and keeps dialog', (
    tester,
  ) async {
    final changes = await pumpRow(tester, value: 18);
    await tester.tap(find.text('18'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '99');
    await tester.pump();
    await tester.tap(find.text('確定'));
    await tester.pumpAndSettle();
    expect(changes, isEmpty);
    expect(find.text('超出範圍 14–40'), findsOneWidget);
  });

  testWidgets('an empty field greys the confirm button and the keyboard done '
      'key', (tester) async {
    final changes = await pumpRow(tester, value: 18);
    await tester.tap(find.text('18'));
    await tester.pumpAndSettle();
    expect(alertActionEnabled(tester, '確定'), isTrue);

    await tester.enterText(find.byType(TextField), '');
    await tester.pump();
    expect(alertActionEnabled(tester, '確定'), isFalse);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
    expect(find.text('請輸入數字'), findsNothing);
    expect(changes, isEmpty);
  });

  group('簡體介面', () {
    setUpAll(
      () => ChineseUtils.initializeFromDictionaryData([
        '',
        '',
        '',
        '請\t请\n輸\t输\n數\t数\n範\t范\n圍\t围\n',
      ]),
    );
    setUp(UiLanguageText.clearCache);

    testWidgets('輸入框的錯誤跟著介面轉成簡體', (tester) async {
      final changes = await pumpRow(
        tester,
        value: 18,
        fractionDigits: 1,
        trimZeroFraction: true,
        simplified: true,
      );
      await tester.tap(find.text('18').last);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '.');
      await tester.pump();
      // 簡體介面的按鈕字是一個 UiText 包著轉好的 Text，同一個字找得到兩個。
      await tester.tap(find.text('確定').last);
      await tester.pumpAndSettle();
      expect(find.text('请输入数字'), findsOneWidget);

      await tester.enterText(find.byType(TextField), '99');
      await tester.pump();
      await tester.tap(find.text('確定').last);
      await tester.pumpAndSettle();
      expect(find.text('超出范围 14–40'), findsOneWidget);
      expect(changes, isEmpty);
    });
  });

  testWidgets('percent display converts typed value back to storage unit', (
    tester,
  ) async {
    final changes = await pumpRow(
      tester,
      value: 0.12,
      min: 0.02,
      max: 0.45,
      step: 0.01,
      displayScale: 100,
      unit: '%',
    );
    expect(find.text('12%'), findsOneWidget);
    await tester.tap(find.text('12%'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '45');
    await tester.pump();
    await tester.tap(find.text('確定'));
    await tester.pumpAndSettle();
    expect(changes, [0.45]);
  });

  testWidgets('whole values drop the decimals when asked', (tester) async {
    await pumpRow(
      tester,
      value: 18,
      step: 0.5,
      fractionDigits: 1,
      trimZeroFraction: true,
    );
    expect(find.text('18'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.add_rounded));
    await tester.pump();
    expect(find.text('18.5'), findsOneWidget);
  });

  testWidgets('units other than percent sit one space after the number', (
    tester,
  ) async {
    await pumpRow(
      tester,
      value: 1,
      min: 0.5,
      max: 3,
      step: 0.1,
      fractionDigits: 1,
      unit: '倍',
    );
    expect(find.text('1.0 倍'), findsOneWidget);
  });

  testWidgets('a narrow card at 200% text keeps the row inside its width', (
    tester,
  ) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            // 320 寬的手機上，卡片內距之內的一列。
            child: SizedBox(
              width: 256,
              child: NumberStepperRow(
                label: '語速',
                value: 2.75,
                min: 0.5,
                max: 3,
                step: 0.25,
                fractionDigits: 2,
                trimZeroFraction: true,
                unit: '倍',
                onChanged: (_) {},
              ),
            ),
          ),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.text('語速')).width, greaterThan(0));
  });

  testWidgets('同一張卡片的數值框一樣寬，「＋」和開關、箭頭同一條右緣', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    // 測試字型每個字都是全寬，只用兩個字以內的值，和真字型一樣裝得進 64。
    final steppers = [
      for (final (label, value, min, max, unit) in [
        ('字號', 18.0, 14.0, 40.0, ''),
        ('首行縮排', 2.0, 0.0, 4.0, ''),
        ('左右留白', 5.0, 2.0, 9.0, '%'),
      ])
        NumberStepperRow(
          label: label,
          value: value,
          min: min,
          max: max,
          step: 1,
          unit: unit,
          onChanged: (_) {},
        ),
    ];
    for (final width in [320.0, 360.0, 390.0]) {
      for (final scale in [1.0, 2.0]) {
        final reason = '寬 $width、字級 $scale';
        tester.view.physicalSize = Size(width, 1600);
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: GroupedSection(
                  children: [
                    GroupedSwitchRow(
                      title: '開關',
                      value: true,
                      onChanged: (_) {},
                    ),
                    GroupedRow(title: '下一頁', onTap: () {}),
                    for (final row in steppers)
                      GroupedContent(
                        padding: GroupedContent.stepperPadding,
                        child: row,
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
        expect(tester.takeException(), isNull, reason: reason);

        // 數值膠囊是列裡唯一有底色的 Material。
        final boxes = [
          for (final row in steppers)
            tester.getRect(
              find.descendant(
                of: find.byWidget(row),
                matching: find.byType(Material),
              ),
            ),
        ];
        for (final box in boxes) {
          expect(box.width, boxes.first.width, reason: reason);
          expect(box.right, boxes.first.right, reason: reason);
        }
        if (scale == 1) expect(boxes.first.width, 64);

        // 數值框讓出標題的位置：一行至少放得下兩個字。
        final size = tester.renderObject<RenderBox>(find.text('字號')).size;
        expect(size.width, greaterThan(size.height), reason: '標題一行，$reason');

        final edge = tester
            .getRect(
              find.descendant(
                of: find.byType(GroupedSwitch),
                matching: find.byType(AnimatedContainer),
              ),
            )
            .right;
        for (final row in steppers) {
          final plus = tester.getRect(
            find
                .ancestor(
                  of: find.descendant(
                    of: find.byWidget(row),
                    matching: find.byIcon(Icons.add_rounded),
                  ),
                  matching: find.byType(DecoratedBox),
                )
                .first,
          );
          expect(plus.right, edge, reason: '「＋」和開關，$reason');
        }
        // 箭頭的字形右緣也停在列的內距，one_row_height_test 量。
        expect(
          edge,
          tester.getRect(find.byType(GroupedRow).last).right -
              AppGrouped.rowPadding,
          reason: reason,
        );
      }
    }
  });
}

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/glass/bar_text_button.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';

/// 多選工具列上的數量：兩側的動作佔掉多少寬度，都看得到完整的數字。
void main() {
  Future<void> pump(
    WidgetTester tester, {
    required double width,
    required double scale,
    int selected = 2,
    int visibleSelected = 2,
    int visible = 5,
  }) => tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(AppStyle.paper, Brightness.light),
      home: MediaQuery(
        data: MediaQueryData(textScaler: TextScaler.linear(scale)),
        child: Scaffold(
          body: Center(
            child: SizedBox(
              width: width,
              child: FloatingGlassToolbar(
                height: 60,
                child: Row(
                  children: [
                    Expanded(
                      child: SelectionCount(
                        selected: selected,
                        visibleSelected: visibleSelected,
                        visible: visible,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );

  /// 每一段字畫在畫面上的範圍（含縮小）。
  List<Rect> texts(WidgetTester tester) => [
    for (final element
        in find
            .descendant(
              of: find.byType(SelectionCount),
              matching: find.byType(RichText),
            )
            .evaluate())
      () {
        final box = element.renderObject! as RenderParagraph;
        expect(box.didExceedMaxLines, isFalse);
        expect(
          box.getMaxIntrinsicWidth(double.infinity),
          lessThanOrEqualTo(box.size.width + 0.01),
        );
        return MatrixUtils.transformRect(
          box.getTransformTo(null),
          Offset.zero & box.size,
        );
      }(),
  ];

  testWidgets('放得下時是一行，放不下時數量與另選的分成兩行，都在工具列裡', (tester) async {
    await pump(tester, width: 260, scale: 1, selected: 3);
    expect(find.text('2/5，另選 1 個'), findsOneWidget);

    for (final (width, scale) in [(120.0, 1.3), (76.0, 1.6), (76.0, 2.0)]) {
      await pump(tester, width: width, scale: scale, selected: 3);
      final reason = '寬 $width、字級 $scale';
      expect(find.text('2/5'), findsOneWidget, reason: reason);
      expect(find.text('另選 1 個'), findsOneWidget, reason: reason);
      final bar = tester.getRect(find.byType(FloatingGlassToolbar));
      final [count, hidden] = texts(tester);
      // 字墨置中時整行會移一點點，疊到的只是行框的留白。
      expect(count.bottom, lessThanOrEqualTo(hidden.top + 2));
      for (final rect in [count, hidden]) {
        expect(rect.left, greaterThanOrEqualTo(bar.left), reason: reason);
        expect(rect.right, lessThanOrEqualTo(bar.right), reason: reason);
        expect(rect.top, greaterThanOrEqualTo(bar.top), reason: reason);
        expect(rect.bottom, lessThanOrEqualTo(bar.bottom), reason: reason);
      }
      expect(tester.takeException(), isNull, reason: reason);
      // 讀屏照舊念一整句。
      expect(find.bySemanticsLabel('2/5，另選 1 個'), findsOneWidget);
    }
  });

  testWidgets('只有數量、或清單是空的：縮到看得完，不分行', (tester) async {
    await pump(
      tester,
      width: 76,
      scale: 2,
      selected: 128,
      visibleSelected: 128,
      visible: 1280,
    );
    expect(texts(tester), hasLength(1));

    await pump(
      tester,
      width: 120,
      scale: 2,
      selected: 3,
      visibleSelected: 0,
      visible: 0,
    );
    expect(find.text('已選 3 個'), findsOneWidget);
    expect(find.bySemanticsLabel('已選 3 個（目前篩選無項目）'), findsOneWidget);
  });
}

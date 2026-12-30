import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/features/source_manager/source_editor_page.dart';
import 'package:night_reader/features/source_manager/widgets/rule_field_list.dart';
import 'package:night_reader/features/source_manager/widgets/rule_text_field.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';

import '../../support/opener.dart';

/// 書源編輯切分頁的頭幾格：輸入框分幾格建，高度第一格就定下
/// （ADR 0037 策略一）。
void main() {
  Future<void> openEditor(WidgetTester tester, {bool still = false}) async {
    tester.view.physicalSize = const Size(1179, 2556);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await pumpOpener(
      tester,
      (context) => Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: still),
            child: SourceEditorPage(
              source: BookSource(
                bookSourceUrl: 'https://a.example',
                bookSourceName: '甲書源',
              ),
            ),
          ),
        ),
      ),
      theme: buildAppTheme(AppStyle.paper, Brightness.light),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  final fields = find.byType(RuleTextField, skipOffstage: false);
  final page = find.byType(RuleFieldList, skipOffstage: false);
  final list = find.descendant(
    of: page,
    matching: find.byType(Scrollable, skipOffstage: false),
    skipOffstage: false,
  );
  double extent(WidgetTester tester) =>
      tester.state<ScrollableState>(list.first).position.maxScrollExtent;

  testWidgets('切到搜尋：第一格不建輸入框，一格最多三個，四格建完，清單高度不變', (tester) async {
    await openEditor(tester);
    await tester.tap(find.text('搜尋'));
    final counts = <int>[];
    final extents = <double>[];
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(microseconds: 8333));
      if (page.evaluate().isEmpty) continue;
      counts.add(fields.evaluate().length);
      extents.add(extent(tester));
    }
    expect(counts.take(4), [0, 3, 6, 9]);
    expect(extents.toSet(), hasLength(1));
    await tester.pumpAndSettle();
    expect(find.text('搜尋網址'), findsOneWidget);
    expect(find.text('詳情網址規則'), findsOneWidget);
  });

  for (final ms in [8, 16, 33, 50, 120, 200, 250, 300, 350]) {
    testWidgets('切到搜尋，一格隔 $ms 毫秒：露出來的地方輸入框都在', (tester) async {
      await openEditor(tester);
      await tester.tap(find.text('搜尋'));
      await tester.pump();
      for (var i = 0; i < 40; i++) {
        await tester.pump(Duration(milliseconds: ms));
        if (page.evaluate().isEmpty) continue;
        // 還沒建的只佔高度；露出來的寬度過了卡片外距與內距就看得到輸入框。
        final edge = tester.getTopLeft(list.first).dx;
        if (edge + AppGrouped.margin + AppGrouped.rowPadding >= 393) {
          continue;
        }
        expect(fields, findsNWidgets(9), reason: '第 $i 格，左緣在 $edge');
      }
      await tester.pumpAndSettle();
    });
  }

  testWidgets('系統關閉動畫時切過去就是完整的', (tester) async {
    await openEditor(tester, still: true);
    await tester.tap(find.text('搜尋'));
    for (var i = 0; i < 40 && fields.evaluate().isEmpty; i++) {
      await tester.pump(const Duration(microseconds: 8333));
    }
    expect(fields, findsNWidgets(9));
    await tester.pumpAndSettle();
  });
}

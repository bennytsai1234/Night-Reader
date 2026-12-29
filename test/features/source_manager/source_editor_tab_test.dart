import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/features/source_manager/source_editor_page.dart';
import 'package:night_reader/features/source_manager/widgets/rule_text_field.dart';
import 'package:night_reader/shared/theme/app_style.dart';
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
  final list = find.ancestor(
    of: find.byType(RuleTextField, skipOffstage: false).first,
    matching: find.byType(Scrollable, skipOffstage: false),
  );
  double extent(WidgetTester tester) =>
      tester.state<ScrollableState>(list.first).position.maxScrollExtent;

  testWidgets('切到搜尋：一格最多建五個輸入框，三格建完，清單高度不變', (tester) async {
    await openEditor(tester);
    await tester.tap(find.text('搜尋'));
    final counts = <int>[];
    final extents = <double>[];
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(microseconds: 8333));
      if (fields.evaluate().isEmpty) continue;
      counts.add(fields.evaluate().length);
      extents.add(extent(tester));
    }
    expect(counts.take(3), [5, 9, 9]);
    expect(extents.toSet(), hasLength(1));
    await tester.pumpAndSettle();
    expect(find.text('搜尋網址'), findsOneWidget);
    expect(find.text('詳情網址規則'), findsOneWidget);
  });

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

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/models/replace_rule.dart';
import 'package:night_reader/features/replace_rule/replace_rule_exchange.dart';
import 'package:night_reader/features/replace_rule/widgets/replace_rule_import_sheet.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';

import '../../support/opener.dart';

void main() {
  testWidgets('匯入預覽列出每一條，已有的預設不勾，勾了才一起匯入', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final preview = ReplaceRuleImportPreview(
      items: [
        ReplaceRuleImportItem(
          ReplaceRule(id: 5, name: '這台有的', pattern: '甲'),
          ReplaceRuleImportState.updated,
        ),
        ReplaceRuleImportItem(
          ReplaceRule(id: 6, name: '新規則', group: '淨化', pattern: '乙'),
          ReplaceRuleImportState.added,
        ),
        ReplaceRuleImportItem(
          ReplaceRule(id: 7, name: '一樣的', pattern: '丙'),
          ReplaceRuleImportState.unchanged,
        ),
      ],
      invalidCount: 2,
    );
    List<ReplaceRule>? chosen;
    await pumpOpener(
      tester,
      (context) async =>
          chosen = await showReplaceRuleImportSheet(context, preview),
      theme: buildAppTheme(AppStyle.paper, Brightness.light),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('匯入 3 個替換規則'), findsOneWidget);
    expect(find.text('這台有的'), findsOneWidget);
    expect(find.text('新規則 (淨化)'), findsOneWidget);
    expect(find.text('更新'), findsOneWidget);
    expect(find.text('新增'), findsOneWidget);
    expect(find.text('已有'), findsOneWidget);
    expect(find.text('格式不對的 2 個，不匯入'), findsOneWidget);
    expect(find.text('匯入 1 個'), findsOneWidget);

    await tester.tap(find.text('這台有的'));
    await tester.pumpAndSettle();
    expect(find.text('匯入 2 個'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('放棄這次的修改？'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(chosen, isNull);
    await tester.tap(find.text('匯入 2 個'));
    await tester.pumpAndSettle();
    expect([for (final rule in chosen!) rule.id], [5, 6]);
  });

  testWidgets('匯入 500 條時只建畫面附近的列，捲到底仍看得到最後一條', (tester) async {
    final preview = ReplaceRuleImportPreview(
      items: [
        for (var i = 0; i < 500; i++)
          ReplaceRuleImportItem(
            ReplaceRule(id: i + 1, name: '規則$i', pattern: '廣告$i'),
            ReplaceRuleImportState.added,
          ),
      ],
      invalidCount: 1,
    );
    List<ReplaceRule>? chosen;
    await pumpOpener(
      tester,
      (context) async =>
          chosen = await showReplaceRuleImportSheet(context, preview),
      theme: buildAppTheme(AppStyle.paper, Brightness.light),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(
      find.byType(GroupedCheckRow, skipOffstage: false).evaluate().length,
      lessThan(60),
    );

    // 勾掉的列捲出畫面再回來仍是勾掉的，匯入時也不含它。
    await tester.tap(find.text('規則3'));
    await tester.pumpAndSettle();
    expect(find.text('匯入 499 個'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('格式不對的 1 個，不匯入'),
      4000,
      scrollable: find.byType(Scrollable).last,
    );
    expect(find.text('規則499'), findsOneWidget);
    await tester.tap(find.text('匯入 499 個'));
    await tester.pumpAndSettle();
    expect(chosen, hasLength(499));
    expect(chosen!.map((rule) => rule.name), isNot(contains('規則3')));
  });

  testWidgets('打開匯入預覽，列分幾格建，滑入時面板的高度不變', (tester) async {
    tester.view.physicalSize = const Size(1179, 2556);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final preview = ReplaceRuleImportPreview(
      items: [
        for (var i = 0; i < 300; i++)
          ReplaceRuleImportItem(
            ReplaceRule(id: i, name: '規則$i${i % 4 == 0 ? '很長的名稱' * 8 : ''}'),
            ReplaceRuleImportState.added,
          ),
      ],
      invalidCount: 0,
    );
    await pumpOpener(
      tester,
      (context) => showReplaceRuleImportSheet(context, preview),
      theme: buildAppTheme(AppStyle.paper, Brightness.light),
    );
    await tester.tap(find.text('open'));
    final rows = find.byType(GroupedCheckRow, skipOffstage: false);
    final counts = <int>[];
    final heights = <double>{};
    final extents = <double>{};
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(microseconds: 8333));
      counts.add(rows.evaluate().length);
      heights.add(tester.getSize(find.byType(AppBottomSheet)).height);
      extents.add(
        tester
            .getRect(find.byType(GroupedSliceItem, skipOffstage: false).last)
            .height,
      );
    }
    expect(counts.first, 0);
    for (var i = 1; i < counts.length; i++) {
      expect(counts[i] - counts[i - 1], lessThanOrEqualTo(3));
    }
    expect(counts.last, greaterThan(10));
    expect(heights, hasLength(1));
    expect(extents, hasLength(1));
  });
}

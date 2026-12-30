import 'package:flutter/material.dart';
import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:night_reader/core/database/dao/replace_rule_dao.dart';
import 'package:night_reader/core/models/replace_rule.dart';
import 'package:night_reader/core/sync/replace_rule_sync.dart';
import 'package:night_reader/features/replace_rule/replace_rule_exchange.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/lists/paced_rows.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';

/// 匯入替換規則都走這一段：解析 [json]、開匯入預覽、匯入勾的、從底部提示
/// 結果（同書源的 `importSourcesWithPreview`），寫完通知開著的規則頁重讀。
/// 解析或寫入出錯照樣丟出，由呼叫的地方提示。
Future<void> importReplaceRulesWithPreview(
  BuildContext context,
  String json, {
  required ReplaceRuleDao dao,
}) async {
  final notices = AppNotice.of(context);
  final preview = await previewReplaceRuleImport(json, dao);
  if (!context.mounted) return;
  if (preview.items.isEmpty) {
    notices.show('讀不出替換規則');
    return;
  }
  final chosen = await showReplaceRuleImportSheet(context, preview);
  if (chosen == null || chosen.isEmpty) return;
  final count = await importReplaceRules(chosen, dao);
  ReplaceRuleSync.applied.value++;
  notices.show('已匯入 $count 個替換規則');
}

/// 匯入前的底部面板：每一條規則一列，寫名稱（與分組）和它與這台的關係
/// （新增、更新、已有）；新的預設勾，這台已有的預設不勾（同 Legado）。
/// 格式不對、不匯入的數量寫在卡片最後一列。回傳勾選的規則；關掉面板時回傳
/// null。
Future<List<ReplaceRule>?> showReplaceRuleImportSheet(
  BuildContext context,
  ReplaceRuleImportPreview preview,
) {
  final items = preview.items;
  final selected = [for (final item in items) item.selectedByDefault];
  final rowCount = items.length + (preview.invalidCount > 0 ? 1 : 0);
  List<ReplaceRule> chosen() => [
    for (var i = 0; i < items.length; i++)
      if (selected[i]) items[i].rule,
  ];
  return AppBottomSheet.showCustom<List<ReplaceRule>>(
    context: context,
    isScrollControlled: true,
    builder: (sheetContext) => StatefulBuilder(
      builder: (sheetContext, setState) {
        final count = selected.where((value) => value).length;
        return AppBottomSheet(
          title: '匯入 ${items.length} 個替換規則',
          dirty: items.indexed.any(
            (entry) => selected[entry.$1] != entry.$2.selectedByDefault,
          ),
          trailing: GlassTextButton(
            label: count == 0 ? '匯入' : '匯入 $count 個',
            emphasized: true,
            onPressed: count == 0
                ? null
                : () => Navigator.pop(sheetContext, chosen()),
          ),
          // 規則檔可能有幾百條，只建畫面附近的列。
          scrollableContent: PacedRows(
            unseen: AppBottomSheet.isOpening,
            builder: (context, pace) => LayoutBuilder(
              builder: (context, constraints) => ListView.builder(
                shrinkWrap: true,
                padding: const EdgeInsets.only(bottom: AppGrouped.sectionGap),
                itemCount: rowCount,
                itemBuilder: (context, i) => GroupedSliceItem(
                  index: i,
                  count: rowCount,
                  child: pace.row(
                    context,
                    i == items.length
                        ? GroupedRow(
                            title: '格式不對的 ${preview.invalidCount} 個，不匯入',
                            showChevron: false,
                            maxTitleLines: 2,
                          )
                        : GroupedCheckRow(
                            // 名稱與分組是規則的資料，照原文（ADR 0066）。
                            translate: false,
                            exclusive: false,
                            title: _titleOf(items[i].rule),
                            subtitle: context.ui(items[i].state.label),
                            selected: selected[i],
                            onTap: () =>
                                setState(() => selected[i] = !selected[i]),
                          ),
                    constraints.maxWidth - AppGrouped.margin * 2,
                  ),
                ),
              ),
            ),
          ),
          children: const [],
        );
      },
    ),
  );
}

/// 名稱（沒有名稱時寫規則內容），有分組時接在後面（同 Legado）。
String _titleOf(ReplaceRule rule) {
  final name = rule.name.isEmpty ? rule.pattern : rule.name;
  final group = rule.group;
  return group == null || group.isEmpty ? name : '$name ($group)';
}

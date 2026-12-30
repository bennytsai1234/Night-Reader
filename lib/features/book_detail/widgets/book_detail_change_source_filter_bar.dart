import 'package:flutter/material.dart';
import 'package:night_reader/features/book_detail/source/book_detail_change_source_provider.dart';
import 'package:night_reader/shared/widgets/lists/group_filter_bar.dart';
import 'package:night_reader/shared/widgets/lists/search_field.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/hit_slop.dart';
import 'package:provider/provider.dart';

/// 分組列、篩選框左右的外距。
const _margin = EdgeInsets.symmetric(horizontal: AppGrouped.margin);

/// 換源面板的篩選列：書源分組篩選列，下方是結果內篩選框。
class BookDetailChangeSourceFilterBar extends StatelessWidget {
  const BookDetailChangeSourceFilterBar({
    super.key,
    required this.provider,
    required this.filterController,
    this.fieldKey,
  });

  final BookDetailChangeSourceProvider provider;
  final TextEditingController filterController;

  /// 面板矮時篩選框搬到會捲的清單裡：同一個 key 讓它帶著輸入焦點過去。
  final Key? fieldKey;

  @override
  Widget build(BuildContext context) {
    // 分組列（34 高）與篩選框（36 高）的點擊範圍各補到 44：上面用頁首鈕底下
    // 的空白，下面用進度條那一條，剩下的分中間的間隔。左右的外距包在兩列
    // 外面，分組列最右的鈕才能往外補。
    const above = (AppGlass.sheetHeaderHeight - AppGlass.buttonSize) / 2;
    const groupsBelow = AppGlass.buttonSize - GroupFilterBar.height - above;
    const filterAbove = AppSpacing.sm - groupsBelow;
    const filterBelow = AppGlass.buttonSize - SearchField.height - filterAbove;
    return HitSlop(
      inflate: const EdgeInsets.only(top: above, bottom: filterBelow),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          HitSlop(
            inflate: const EdgeInsets.only(top: above, bottom: groupsBelow),
            child: BookDetailChangeSourceGroupBar(provider: provider),
          ),
          const SizedBox(height: AppSpacing.sm),
          HitSlop(
            inflate: const EdgeInsets.only(
              top: filterAbove,
              bottom: filterBelow,
            ),
            child: BookDetailChangeSourceFilterField(
              key: fieldKey,
              provider: provider,
              controller: filterController,
            ),
          ),
        ],
      ),
    );
  }
}

/// 書源分組篩選列。一直在，沒有分組時只有「全部」（ADR 0059）。
class BookDetailChangeSourceGroupBar extends StatelessWidget {
  const BookDetailChangeSourceGroupBar({super.key, required this.provider});

  final BookDetailChangeSourceProvider provider;

  @override
  Widget build(BuildContext context) => Padding(
    padding: _margin,
    // 只有分組或選的那個變了才重建，不跟著搜尋的每次通知。
    child:
        Selector<
          BookDetailChangeSourceProvider,
          ({
            List<String> groups,
            Map<String, int> counts,
            int total,
            String? selected,
          })
        >(
          selector: (_, p) => (
            groups: p.groups,
            counts: p.groupCounts,
            total: p.enabledSourceCount,
            selected: p.selectedGroup,
          ),
          builder: (_, shown, _) => GroupFilterBar<String?>(
            all: GroupFilterOption(null, '全部', count: shown.total),
            groups: [
              for (final group in shown.groups)
                GroupFilterOption(
                  group,
                  group,
                  count: shown.counts[group],
                  translate: false,
                ),
            ],
            selected: shown.selected,
            onChanged: provider.updateSelectedGroup,
          ),
        ),
  );
}

/// 結果內篩選框。
class BookDetailChangeSourceFilterField extends StatelessWidget {
  const BookDetailChangeSourceFilterField({
    super.key,
    required this.provider,
    required this.controller,
  });

  final BookDetailChangeSourceProvider provider;
  final TextEditingController controller;

  @override
  Widget build(BuildContext context) => Padding(
    padding: _margin,
    child: SearchField(
      controller: controller,
      hintText: '篩選',
      textInputAction: TextInputAction.done,
      onChanged: provider.applyFilter,
    ),
  );
}

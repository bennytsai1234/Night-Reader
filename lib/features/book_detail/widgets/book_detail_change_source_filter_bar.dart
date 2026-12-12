import 'package:flutter/material.dart';
import 'package:night_reader/features/book_detail/source/book_detail_change_source_provider.dart';
import 'package:night_reader/shared/widgets/lists/group_filter_bar.dart';
import 'package:night_reader/shared/widgets/lists/search_field.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/hit_slop.dart';

/// 換源面板的篩選列：書源分組篩選列，下方是結果內篩選框。
class BookDetailChangeSourceFilterBar extends StatelessWidget {
  const BookDetailChangeSourceFilterBar({
    super.key,
    required this.provider,
    required this.filterController,
  });

  final BookDetailChangeSourceProvider provider;
  final TextEditingController filterController;

  @override
  Widget build(BuildContext context) {
    // 分組列（34 高）上緣補到 44 的點擊範圍：頁首與這一列之間的空白接得住。
    return HitSlop(
      inflate: const EdgeInsets.only(
        top: (AppGlass.buttonSize - GroupFilterBar.height) / 2,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppGrouped.margin),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 一直在，沒有分組時只有「全部」（ADR 0059）。
            ...[
              GroupFilterBar<String?>(
                all: GroupFilterOption(
                  null,
                  '全部',
                  count: provider.enabledSourceCount,
                ),
                groups: [
                  for (final group in provider.groups)
                    GroupFilterOption(
                      group,
                      group,
                      count: provider.groupCounts[group],
                      translate: false,
                    ),
                ],
                selected: provider.selectedGroup,
                onChanged: provider.updateSelectedGroup,
              ),
              const SizedBox(height: AppSpacing.sm),
            ],
            SearchField(
              controller: filterController,
              hintText: '篩選',
              textInputAction: TextInputAction.done,
              onChanged: provider.applyFilter,
            ),
          ],
        ),
      ),
    );
  }
}

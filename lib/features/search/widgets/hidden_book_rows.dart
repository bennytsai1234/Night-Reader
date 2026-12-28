import 'package:flutter/material.dart';
import 'package:night_reader/core/chinese/chinese_display.dart';
import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/book/toc_volume_row.dart';
import 'package:night_reader/shared/widgets/glass/glass_menu.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';

import '../hidden_books.dart';

Future<void> showHideBookMenu(BuildContext context, SearchBook book) async {
  final hide = await showGlassMenu<bool>(
    context: context,
    anchor: globalRectOf(context),
    entries: const [
      GlassMenuItem(
        value: true,
        label: '隱藏',
        icon: Icons.visibility_off_outlined,
      ),
    ],
  );
  if (hide == true && context.mounted) await _save(context, book, true);
}

Future<void> _save(BuildContext context, SearchBook book, bool hide) async {
  if (!await HiddenBooks.current.setHidden(book, hide) && context.mounted) {
    AppNotice.of(context).show('書單設定未儲存');
  }
}

/// 和搜尋或發現的清單共用一個捲動區，展開時也只建畫面附近的列。
class HiddenBookRows {
  HiddenBookRows(this.books, this.expanded, this.onToggle);

  final List<SearchBook> books;
  final bool expanded;
  final VoidCallback onToggle;

  int get length => books.isEmpty ? 0 : 1 + (expanded ? books.length : 0);

  Widget build(BuildContext context, int index) {
    final book = index == 0 ? null : books[index - 1];
    return Padding(
      padding: EdgeInsets.only(top: index == 0 ? AppGrouped.sectionGap : 0),
      child: GroupedSliceItem(
        index: index,
        count: length,
        child: book == null
            ? TocVolumeRow(
                title: context.ui('已隱藏'),
                count: books.length,
                unit: '筆',
                collapsed: !expanded,
                onToggle: onToggle,
              )
            : GroupedRow(
                title: context.zh(book.name),
                translateTitle: false,
                subtitle: book.author?.isNotEmpty == true
                    ? context.zh(book.author!)
                    : null,
                translateSubtitle: false,
                trailing: UiText(
                  '放回',
                  style: AppTextStyles.bodyBase.copyWith(
                    color: Theme.of(context).colorScheme.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                onTap: () => _save(context, book, false),
              ),
      ),
    );
  }
}

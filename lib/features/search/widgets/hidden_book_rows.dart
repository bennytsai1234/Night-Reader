import 'package:flutter/material.dart';
import 'package:night_reader/core/chinese/chinese_display.dart';
import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/book/toc_volume_row.dart';
import 'package:night_reader/shared/widgets/glass/glass_menu.dart';
import 'package:night_reader/shared/widgets/lists/expandable_rows.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';

import '../hidden_books.dart';

/// 長按書卡：書卡浮起預覽，旁邊是「隱藏」。[context] 是頁面的，不是書卡的：
/// 選單開著時結果還在進來，書卡可能已經捲出畫面。
Future<void> showHideBookMenu(
  BuildContext context, {
  required Rect sourceRect,
  required SearchBook book,
  required Widget preview,
  required UndoNotice undo,
}) async {
  final hide = await showContextPreviewMenu<bool>(
    context: context,
    sourceRect: sourceRect,
    // 底色在預覽裡取，選單開著時系統切換深淺也跟著換。
    preview: Builder(
      builder: (context) => Material(
        color: AppChrome.of(context).groupedBackground,
        child: preview,
      ),
    ),
    entries: const [
      GlassMenuItem(
        value: true,
        label: '隱藏',
        icon: Icons.visibility_off_outlined,
      ),
    ],
  );
  if (hide != true) return;
  // 結果多時重新合卡要好幾幀，等選單收完再做，不卡在收起的動畫裡。
  await Future<void>.delayed(AppMotion.viewSwitchWait);
  final takeBack = await HiddenBooks.current.hide(book);
  if (!context.mounted) return;
  final notices = AppNotice.of(context);
  if (takeBack == null) {
    notices.show(_notSaved);
    return;
  }
  undo.show(
    context,
    message: (_) => '已隱藏',
    undo: () async {
      if (!await takeBack()) notices.show(_notSaved);
    },
  );
}

const _notSaved = '書單設定未儲存';

/// [context] 是這一列的，等存好時可能已經捲走了，先取好提示。
Future<void> _restore(BuildContext context, SearchBook book) async {
  final notices = AppNotice.of(context);
  if (!await HiddenBooks.current.restore(book)) notices.show(_notSaved);
}

/// 和搜尋或發現的清單共用一個捲動區，展開時也只建畫面附近的列。
class HiddenBookRows {
  HiddenBookRows(BuildContext context, this.books, this.expansion)
    : _rows = books.isEmpty
          ? const []
          : expansion.rowsOf(
              context,
              key,
              count: books.length,
              row: (i) => _HiddenBookRow(books[i]),
            );

  /// [ExpandableRows] 裡這一段的名字。
  static const key = 'hidden';

  final List<SearchBook> books;
  final ExpandableRows<String> expansion;
  final List<Widget> _rows;

  int get length => books.isEmpty ? 0 : 1 + _rows.length;

  Widget build(BuildContext context, int index) => Padding(
    padding: EdgeInsets.only(top: index == 0 ? AppGrouped.sectionGap : 0),
    child: GroupedSliceItem(
      index: index,
      count: length,
      tail: index == length - 2 ? GroupedTail.of(_rows.last) : null,
      child: index == 0
          ? TocVolumeRow(
              title: context.ui('已隱藏'),
              count: books.length,
              unit: '筆',
              collapsed: !expansion.isOpen(key),
              turn: expansion.turnOf(key),
              onToggle: () => expansion.toggle(context, key),
            )
          : _rows[index - 1],
    ),
  );
}

class _HiddenBookRow extends StatelessWidget {
  const _HiddenBookRow(this.book);

  final SearchBook book;

  @override
  Widget build(BuildContext context) => GroupedRow(
    title: context.zh(book.name),
    translateTitle: false,
    subtitle: book.author?.isNotEmpty == true ? context.zh(book.author!) : null,
    translateSubtitle: false,
    trailing: UiText(
      '放回',
      style: AppTextStyles.bodyBase.copyWith(
        color: Theme.of(context).colorScheme.primary,
        fontWeight: FontWeight.w600,
      ),
    ),
    onTap: () => _restore(context, book),
  );
}

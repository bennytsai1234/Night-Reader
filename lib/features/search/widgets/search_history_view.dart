import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:night_reader/core/models/search/ai_find_record.dart';
import 'package:night_reader/core/models/search/search_keyword.dart';
import 'package:night_reader/shared/layout/readable_width.dart';
import 'package:night_reader/shared/navigation/app_page_transition.dart';
import 'package:night_reader/shared/navigation/transition_settled.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';

import '../ai_find/ai_find_page.dart';
import '../search_provider.dart';
import 'sliced_rows.dart';

/// 頁面推入時紀錄清單建到哪。
enum _HistoryEntrance {
  /// 第一格，新頁還藏著：只建前幾列。
  hidden,

  /// 換頁中：建滿畫面，畫面外的列不建。
  moving,

  /// 播完或不是推入時掛上的：照一般清單，畫面外也先建幾列。
  settled,
}

/// SearchHistoryView - 搜尋歷史顯示元件
/// (對標 Legado SearchActivity 的輸入輔助區域 + HistoryKeyAdapter)
///
/// 功能：
/// - 搜尋歷史關鍵字分組列（按最後使用時間排序）
/// - 長按單條直接刪除（對標 Legado HistoryKeyAdapter 長按刪除），提示可
///   「復原」；搜尋紀錄重搜就回來，不先問
/// - 組標題旁「清除」清空全部歷史
class SearchHistoryView extends StatefulWidget {
  final SearchProvider provider;
  final TextEditingController controller;
  final Function(String) onSearch;

  /// 清單最上方的狀態列（失敗書源），跟著清單捲動。
  final List<Widget> leading;

  const SearchHistoryView({
    super.key,
    required this.provider,
    required this.controller,
    required this.onSearch,
    this.leading = const [],
  });

  @override
  State<SearchHistoryView> createState() => _SearchHistoryViewState();
}

class _SearchHistoryViewState extends State<SearchHistoryView> {
  /// 列首圖示寬度 20，文字從 16 + 20 + 14 開始。
  static const double _separatorIndent =
      AppGrouped.rowPadding + 20 + AppGrouped.iconGap;

  final UndoNotice _undoNotice = UndoNotice();

  SearchProvider get provider => widget.provider;

  /// 上次建好的清單，與它照著畫的內容。搜尋頁的通知大多和紀錄無關（書源數、
  /// 書架讀好、設定），內容一樣就給同一個元件，一列都不重建。
  Widget? _list;
  List<Object>? _drawn;

  /// 推入的第一格新頁還藏著（Hero 量位置），只建這麼多列；露出來的下一格
  /// 補滿畫面。整頁與整個畫面的紀錄擠在同一格，點下去會慢一拍才動。
  static const int _hiddenFrameRows = 6;

  /// null 是還沒看過路由（第一次 [didChangeDependencies]）。
  _HistoryEntrance? _entrance;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_entrance != null) return;
    final route = pageRouteOf(context);
    final hidden = route?.offstage ?? false;
    if (!hidden && (route?.animation?.isCompleted ?? true)) {
      _entrance = _HistoryEntrance.settled;
      return;
    }
    _entrance = hidden ? _HistoryEntrance.hidden : _HistoryEntrance.moving;
    if (hidden) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (_entrance == _HistoryEntrance.hidden) {
          _enter(_HistoryEntrance.moving);
        }
      });
    }
    TransitionSettled.entered(context).then((_) async {
      // 進場最後一格之後才建畫面外的列。
      await SchedulerBinding.instance.endOfFrame;
      _enter(_HistoryEntrance.settled);
    });
  }

  void _enter(_HistoryEntrance entrance) {
    if (mounted) setState(() => _entrance = entrance);
  }

  @override
  Widget build(BuildContext context) {
    final padding = MediaQuery.paddingOf(context);
    final insets =
        EdgeInsets.only(
          top: padding.top,
          bottom: padding.bottom + AppGrouped.sectionGap,
        ) +
        ReadableWidth.insetOf(context);
    final icon = AppChrome.of(context).sectionText;
    final accent = Theme.of(context).colorScheme.primary;
    final drawn = [
      _entrance!,
      insets,
      icon,
      accent,
      provider.historyLoaded,
      for (final find in provider.pastFinds) (find.id, find.description),
      for (final keyword in provider.historyKeywords) keyword.word,
    ];
    final list = _list;
    if (list != null && widget.leading.isEmpty && listEquals(drawn, _drawn)) {
      return list;
    }
    // 進場換階段時內容沒變：沿用同一批列，建好的不重建。
    final rows =
        list != null &&
            widget.leading.isEmpty &&
            _drawn != null &&
            listEquals(drawn.sublist(1), _drawn!.sublist(1))
        ? _rows
        : _rows = _buildRows(icon: icon, accent: accent);
    // 上方有狀態列時每次照建：它的內容不在 [drawn] 裡。
    _drawn = widget.leading.isEmpty ? drawn : null;
    return _list = ListView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: insets,
      scrollCacheExtent: _entrance == _HistoryEntrance.settled
          ? null
          : const ScrollCacheExtent.pixels(0),
      children: _entrance == _HistoryEntrance.hidden
          ? rows.take(_hiddenFrameRows).toList()
          : rows,
    );
  }

  List<Widget> _rows = const [];

  /// 紀錄可能上百筆：一列一項，清單只建畫面附近的列。
  List<Widget> _buildRows({required Color icon, required Color accent}) =>
      slicedRowsOf(
        GroupedListView.itemsOf([
          ...widget.leading,
          if (provider.pastFinds.isNotEmpty)
            GroupedSection(
              sliced: true,
              separatorIndent: _separatorIndent,
              children: [
                for (final find in provider.pastFinds)
                  GroupedRow(
                    title: find.description,
                    translateTitle: false,
                    maxTitleLines: 1,
                    leading: Icon(
                      Icons.auto_awesome_outlined,
                      size: 20,
                      color: icon,
                    ),
                    // 同一筆在列的字沒變時不重建，報告照 id 拿最新讀到的。
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => AiFindPage(
                          record: provider.pastFindById(find.id) ?? find,
                        ),
                      ),
                    ),
                    onLongPress: () => _confirmDeleteFind(context, find),
                  ),
              ],
            ),
          if (provider.historyKeywords.isNotEmpty)
            GroupedSection(
              sliced: true,
              separatorIndent: _separatorIndent,
              children: [
                for (final keyword in provider.historyKeywords)
                  GroupedRow(
                    translateTitle: false,
                    title: keyword.word,
                    leading: Icon(Icons.history_rounded, size: 20, color: icon),
                    showChevron: false,
                    onTap: () {
                      widget.controller.text = keyword.word;
                      widget.onSearch(keyword.word);
                    },
                    onLongPress: () => _deleteKeyword(context, keyword),
                  ),
                GroupedRow(
                  leading: Icon(
                    Icons.delete_sweep_outlined,
                    size: 20,
                    color: accent,
                  ),
                  title: '清除搜尋紀錄',
                  accent: true,
                  showChevron: false,
                  onTap: () => _confirmClearHistory(context),
                ),
              ],
            )
          // 還在讀紀錄時不畫「沒有紀錄」的空頁（開 App 後還沒讀到就點進來）。
          else if (provider.historyLoaded && provider.pastFinds.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 80),
              child: Icon(
                Icons.search_rounded,
                key: const ValueKey('emptyHistory'),
                size: 64,
                color: icon.withValues(alpha: 0.35),
              ),
            ),
        ]),
      );

  /// 長按一筆：直接刪，提示可「復原」（連使用次數與時間一起放回）。
  void _deleteKeyword(BuildContext context, SearchKeyword row) {
    // 列的字沒變時不重建，次數與時間照最新讀到的。
    final keyword = provider.historyKeywords.firstWhere(
      (keyword) => keyword.word == row.word,
      orElse: () => row,
    );
    unawaited(provider.deleteHistoryKeyword(keyword));
    _undoNotice.show(
      context,
      message: (count) => count == 1 ? '已刪除搜尋紀錄' : '已刪除 $count 筆搜尋紀錄',
      undo: () => provider.restoreHistoryKeyword(keyword),
    );
  }

  Future<void> _confirmDeleteFind(
    BuildContext context,
    AiFindRecord find,
  ) async {
    final confirmed = await showAppConfirm(
      context: context,
      title: '刪除這筆找書紀錄？',
      message: find.description,
      translateMessage: false,
      confirmLabel: '刪除',
    );
    if (confirmed) unawaited(provider.deletePastFind(find));
  }

  Future<void> _confirmClearHistory(BuildContext context) async {
    final confirmed = await showAppConfirm(
      context: context,
      title: '清除所有搜尋紀錄？',
      confirmLabel: '清除',
    );
    if (confirmed) unawaited(provider.clearHistory());
  }
}

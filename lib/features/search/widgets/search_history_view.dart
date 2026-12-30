import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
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

import 'package:night_reader/shared/widgets/lists/kept_rows.dart';
import 'package:night_reader/shared/widgets/lists/offscreen_rows.dart';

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

  /// 清單最上方的狀態列（失敗書源），跟著清單捲動。第一條自己帶著
  /// [leadingSlop] 的上方留白。
  final List<Widget> leading;

  /// [leading] 每一條上方的留白，也收點擊。清單往上讓出同樣多，第一條畫出來
  /// 的上緣和別頁的第一張卡在同一條線上。
  static const double leadingSlop = AppSpacing.sm;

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

  /// 推入的頭兩格新頁還看不到（第一格在 offstage 給 Hero 量位置，第二格停在
  /// 換頁動畫的起點），各只建到這麼多列；第三格開始露出來，補滿整個畫面。
  /// 第一格還要建頁首，所以列最少；第二、三格各補一半，才不會有一格特別重。
  static const List<int> _hiddenFrameRows = [1, 7];

  /// 看不到的頭兩格走到第幾格；看得到了是 null。
  int? _hiddenFrame;

  /// 換頁途中只建滿畫面，畫面外的列等進場最後一格之後才建。
  final OffscreenRows _offscreen = OffscreenRows();
  bool _entranceSeen = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_entranceSeen) return;
    _entranceSeen = true;
    final route = pageRouteOf(context);
    if (route != null && route.offstage) {
      _hiddenFrame = 0;
      _awaitNextFrame(route);
    } else if (route?.animation?.isCompleted ?? true) {
      return;
    }
    _offscreen.holdUntil(
      TransitionSettled.entered(context)
          .then((_) => SchedulerBinding.instance.endOfFrame),
    );
  }

  void _awaitNextFrame(ModalRoute<Object?> route) {
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final next = _hiddenFrame! + 1;
      // 系統關閉動畫、或第一格久到換頁時間已經走完：下一格就整頁露出來。
      final shown =
          next == _hiddenFrameRows.length ||
          MediaQuery.disableAnimationsOf(context) ||
          !route.offstage && route.animation!.isCompleted;
      setState(() => _hiddenFrame = shown ? null : next);
      if (!shown) _awaitNextFrame(route);
    });
  }

  /// 被別頁整個蓋住時多了一筆（AI 找書做完）：那一頁正在換成結果，看不到的
  /// 這一頁等它播完再換上。一開始往回就馬上換上。
  Timer? _catchUp;
  Animation<double>? _cover;

  bool _waitWhileCovered() {
    if (_catchUp != null) return true;
    final cover = pageRouteOf(context)?.secondaryAnimation;
    if (cover == null || !cover.isCompleted) return false;
    _cover = cover..addStatusListener(_onCover);
    _catchUp = Timer(AppMotion.fade * 2, _showLatest);
    return true;
  }

  void _onCover(AnimationStatus status) => _showLatest();

  void _showLatest() {
    _stopWaiting();
    _behind = true;
    setState(() {});
  }

  /// 等過了：這一次建照最新的。
  bool _behind = false;

  void _stopWaiting() {
    _catchUp?.cancel();
    _catchUp = null;
    _cover?.removeStatusListener(_onCover);
    _cover = null;
  }

  @override
  void dispose() {
    _stopWaiting();
    _offscreen.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final padding = MediaQuery.paddingOf(context);
    final insets =
        EdgeInsets.only(
          top:
              padding.top -
              (widget.leading.isEmpty ? 0 : SearchHistoryView.leadingSlop),
          bottom: padding.bottom + AppGrouped.sectionGap,
        ) +
        ReadableWidth.insetOf(context);
    final icon = AppChrome.of(context).sectionText;
    final accent = Theme.of(context).colorScheme.primary;
    final hiddenFrame = _hiddenFrame;
    final drawn = [
      hiddenFrame ?? _hiddenFrameRows.length,
      insets,
      icon,
      accent,
      for (final find in provider.pastFinds) (find.id, find.description),
      for (final keyword in provider.historyKeywords) keyword.word,
    ];
    final list = _list;
    if (list != null && widget.leading.isEmpty && listEquals(drawn, _drawn)) {
      return list;
    }
    final behind = _behind;
    _behind = false;
    if (list != null &&
        widget.leading.isEmpty &&
        _drawn != null &&
        !behind &&
        _waitWhileCovered()) {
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
    return _list = OffscreenRowsListView(
      offscreen: _offscreen,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: insets,
      children: hiddenFrame == null
          ? rows
          : rows.take(_hiddenFrameRows[hiddenFrame]).toList(),
    );
  }

  List<Widget> _rows = const [];

  /// 找書在背景做完、刪掉一筆時只差一列：其他列照自己的 key 移位，內容和在
  /// 卡片裡的頭尾都沒變的不重建。
  final KeptRows _kept = KeptRows();

  /// 紀錄可能上百筆：一列一項，清單只建畫面附近的列。
  List<Widget> _buildRows({required Color icon, required Color accent}) {
    final look = (icon, accent);
    return [
      for (final item in GroupedListView.itemsOf(
        _sections(icon: icon, accent: accent),
      ))
        if (item is GroupedSection && item.sliced)
          ...switch (item.slices()) {
            (:final lead, :final rows) => [
              ?lead,
              for (final (i, row) in rows.indexed)
                _kept.of(row.key!, (
                  look,
                  i == 0,
                  i == rows.length - 1,
                ), () => row),
            ],
          }
        else
          item,
    ];
  }

  List<Widget> _sections({required Color icon, required Color accent}) => [
    ...widget.leading,
    if (provider.pastFinds.isNotEmpty)
      GroupedSection(
        key: const ValueKey('finds'),
        sliced: true,
        separatorIndent: _separatorIndent,
        children: [
          for (final find in provider.pastFinds)
            GroupedRow(
              key: ValueKey((find.id, find.description)),
              title: find.description,
              translateTitle: false,
              maxTitleLines: 1,
              leading: Icon(Icons.auto_awesome_outlined, size: 20, color: icon),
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
        key: const ValueKey('keywords'),
        sliced: true,
        separatorIndent: _separatorIndent,
        children: [
          for (final keyword in provider.historyKeywords)
            GroupedRow(
              key: ValueKey(keyword.word),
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
            key: const ValueKey(#clear),
            leading: Icon(Icons.delete_sweep_outlined, size: 20, color: accent),
            title: '清除搜尋紀錄',
            accent: true,
            showChevron: false,
            onTap: () => _confirmClearHistory(context),
          ),
        ],
      ),
  ];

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

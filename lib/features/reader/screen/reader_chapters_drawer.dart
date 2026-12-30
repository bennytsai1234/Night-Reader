import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable, listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:flutter/scheduler.dart';
import 'package:provider/provider.dart';
import 'package:super_sliver_list/super_sliver_list.dart' as super_list;
import 'package:night_reader/features/settings/settings_provider.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/core/backup/bookmark_highlight_export.dart';
import 'package:night_reader/shared/widgets/popups/popup_routes.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:night_reader/core/models/reading/bookmark.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/reading/highlight.dart';
import 'package:night_reader/core/models/book/toc_search.dart';
import 'package:night_reader/core/models/book/toc_volumes.dart';
import 'package:night_reader/features/book_detail/widgets/book_toc_chapter_row.dart';
import 'package:night_reader/features/reader/text_view/overlay/highlight_marks.dart';
import 'package:night_reader/features/reader/features/menu/reader_menu_style.dart';
import 'package:night_reader/features/reader/features/reader_marks.dart';
import 'package:night_reader/features/reader/screen/drawer_row_pace.dart';
import 'package:night_reader/features/reader/screen/listen_select.dart';
import 'package:night_reader/shared/widgets/text/steady_text_style.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/app_state_view.dart';
import 'package:night_reader/shared/widgets/book/chapter_scrollbar.dart';
import 'package:night_reader/shared/widgets/glass/glass_segmented.dart';
import 'package:night_reader/shared/widgets/hit_slop.dart';
import 'package:night_reader/shared/widgets/lists/expandable_rows.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/lists/swipe_actions.dart';
import 'package:night_reader/shared/widgets/book/locked_chapter_icon.dart';
import 'package:night_reader/shared/widgets/book/toc_search_dialog.dart';
import 'package:night_reader/shared/widgets/book/toc_volume_row.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';
import 'package:night_reader/shared/widgets/text/drag_overflow_text.dart';
import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:night_reader/core/chinese/chinese_display.dart';
import 'package:night_reader/core/models/reading/excerpt_text.dart';

/// 閱讀器左側的面板：「目錄」「書籤」「標註」三個分頁，頂端的分段切換。
class ReaderChaptersDrawer extends StatefulWidget {
  const ReaderChaptersDrawer({
    super.key,
    required this.chapters,
    required this.currentChapter,
    required this.titleFor,
    required this.onChapterTap,
    this.bookmarks,
    this.bookmarkChapters,
    this.onBookmarkTap,
    this.onBookmarkDelete,
    this.highlights,
    this.highlightChapters,
    this.onHighlightTap,
    this.onHighlightDelete,
    this.onExport,
    this.shown,
    this.settled,
    this.preparing,
    this.onPreparing,
    this.listenable,
  });

  /// 這本書的書籤；書籤與標註都沒給就只有目錄、沒有分段。
  final ValueListenable<List<Bookmark>>? bookmarks;

  /// 這些書籤在這台目錄裡各是第幾章，照給的順序（列上寫那一章的章名）。
  final List<int> Function(List<Bookmark> bookmarks)? bookmarkChapters;

  /// 點了一個書籤。收起面板與跳過去都由呼叫端負責。
  final ValueChanged<Bookmark>? onBookmarkTap;

  /// 往左滑刪掉一個書籤。
  final ValueChanged<Bookmark>? onBookmarkDelete;

  /// 這本書的標註；沒給就沒有標註分頁。
  final ValueListenable<List<Highlight>>? highlights;

  /// 這些標註在這台目錄裡各是第幾章，照給的順序（列上寫那一章的章名）。
  final List<int> Function(List<Highlight> highlights)? highlightChapters;

  /// 點了一個標註。收起面板與跳過去都由呼叫端負責。
  final ValueChanged<Highlight>? onHighlightTap;

  /// 往左滑刪掉一個標註。
  final ValueChanged<Highlight>? onHighlightDelete;

  /// 按了「匯出」，等書庫的異動都交回後，才讀這本書的書籤與標註。
  final ValueChanged<List<BookmarkHighlightExportItem> Function()>? onExport;

  final List<BookChapter> chapters;

  /// 畫面上這一章（打勾、捲到它）。目錄開著時換章也跟著換。
  final ValueListenable<int> currentChapter;
  final String Function(int index) titleFor;

  /// 點了一章。收起目錄、蓋紙與載入都由呼叫端負責。
  final ValueChanged<int> onChapterTap;

  /// 面板在畫面上（`ReaderSidePanelController.shown`）。面板收著時一直掛著，
  /// 每次變成 true 就重設成剛打開的樣子：從目錄分頁開始、照目前這章重新決定
  /// 收起哪些卷並捲到這章，書籤與標註頁回到頂端；收著時不理會換章。沒給時
  /// 當作一直在畫面上。
  final ValueListenable<bool>? shown;

  /// 面板全開、停著（`ReaderSidePanelController.settled`）：看不到的列與
  /// 書籤、標註清單這時才建。沒給時目錄建好就接著建。
  final ValueListenable<bool>? settled;

  /// 面板還在左邊外面準備（`ReaderSidePanelController.preparing`）：只有這時
  /// 目錄的列才分格建。手指一開始拖，還沒建的看得到的列當下一次建完。沒給時
  /// 一律分格。
  final ValueListenable<bool>? preparing;

  /// 剛打開、開始分格建目錄的列（[DrawerRowPace]），看得到的都建好時完成；
  /// 面板等它才滑出來。
  final ValueChanged<Future<void>>? onPreparing;
  final Listenable? listenable;

  @override
  State<ReaderChaptersDrawer> createState() => _ReaderChaptersDrawerState();
}

class _ReaderChaptersDrawerState extends State<ReaderChaptersDrawer>
    with TickerProviderStateMixin {
  /// 列高，和書籍詳情的目錄一樣；捲動定位用同一個值。
  double get _tileExtent => tocRowExtentOf(context);

  late final _scrollController = _TocScrollController(_takeLanding);

  /// 剛打開、第一次排目錄時要直接排在目前這章（[_takeLanding]）。
  bool _landPending = false;
  final super_list.ListController _listController = super_list.ListController();
  int _lastScrolledChapterIndex = -1;

  /// 正在看哪個分頁；每次打開都從目錄開始。
  final _tab = ValueNotifier(_DrawerTab.chapters);

  /// 剛打開、下一次建畫面時重設（[ReaderChaptersDrawer.shown]）。等到建
  /// 畫面時才做，用的是打開那一刻換上的最新目錄。
  bool _resetPending = false;

  /// 這次打開分格建列的進度；沒給 [ReaderChaptersDrawer.shown] 時為 null，
  /// 每一列直接建。
  DrawerRowPace? _pace;

  /// 每次打開加一：書籤與標註清單照它重建，捲動位置與滑開的列回到原樣。
  int _opening = 0;

  bool get _isShown => widget.shown?.value ?? true;

  int get _currentChapterIndex => widget.currentChapter.value;

  /// 分卷與收起的卷；畫面上第幾列對到第幾章看 [_rows]。每次打開都照
  /// 目前這章重新決定收起哪些（[TocVolumes.initiallyCollapsed]）。
  late TocVolumes _volumes;
  late Set<int> _collapsed;
  late List<int> _rows;

  /// 正在展開或收起的卷，動畫中各留前幾章（[RowMotion]）。
  final Map<int, int> _moving = {};
  late final _volumeMotion = RowMotion<int>(vsync: this);

  /// 目錄搜尋（「搜尋目錄」，同書籍詳情）；空的是沒在搜。搜尋時只列章名
  /// 對得到的（[TocSearch]），不照卷收起。每次打開清掉。
  String _query = '';
  final TocSearch _search = TocSearch();

  bool _hideUnread = false;

  String? _hiddenTitle(int position) =>
      _volumes.hiddenTitle(position, _hideUnread ? _currentChapterIndex : null);

  String _tocTitle(int position) =>
      _hiddenTitle(position) ?? widget.titleFor(position);

  List<int> _rowsFor() => _query.isEmpty
      ? _volumes.rows(_collapsed, moving: _moving)
      : _search.matches(
          widget.chapters,
          _query,
          hiddenTitle: _hideUnread ? _hiddenTitle : null,
        );

  /// 換了搜尋字：照新的結果排列、捲回頂端；清掉搜尋時捲回目前這章。
  void _setQuery(String query) {
    if (!mounted || query == _query) return;
    setState(() {
      _settleVolumes();
      _query = query;
      _rows = _rowsFor();
    });
    if (query.isEmpty) {
      _lastScrolledChapterIndex = -1;
      _scheduleScrollToCurrentChapter();
    } else if (_scrollController.hasClients) {
      _scrollController.jumpTo(0);
    }
  }

  Future<void> _openSearch() =>
      showTocSearchDialog(context, initial: _query, onChanged: _setQuery);

  @override
  void initState() {
    super.initState();
    _resetVolumes();
    widget.listenable?.addListener(_handleChanged);
    widget.currentChapter.addListener(_handleCurrentChapterChanged);
    widget.shown?.addListener(_handleShown);
    widget.settled?.addListener(_handleSettled);
    widget.preparing?.addListener(_handlePreparing);
    _landPending = _isShown;
    if (widget.shown?.value ?? false) _startPace();
  }

  void _handleShown() {
    if (!mounted) return;
    if (!_isShown) {
      _search.clear();
      _pace?.stop();
      return;
    }
    setState(() => _resetPending = true);
  }

  void _handleSettled() => _pace?.rest(widget.settled?.value ?? _isShown);

  /// 沒在準備、面板卻在畫面上：正跟著手指出來，不能再等。
  void _handlePreparing() {
    if (_isShown && !(widget.preparing?.value ?? true)) _pace?.showNow();
  }

  void _startPace() {
    _pace?.dispose();
    final pace = _pace = DrawerRowPace(
      visibleRows: _visibleRows,
      markLists: _tabs.length - 1,
    );
    widget.onPreparing?.call(pace.ready);
    _handlePreparing();
    _handleSettled();
  }

  /// 目錄現在看得到的列；沒有清單（搜尋不到）時為 null。
  ({int first, int last})? _visibleRows() {
    if (!_scrollController.hasClients || _rows.isEmpty) return null;
    final position = _scrollController.position;
    if (!position.hasViewportDimension) return null;
    return (
      first: position.pixels ~/ _tileExtent,
      last: ((position.pixels + position.viewportDimension) / _tileExtent)
          .ceil(),
    );
  }

  /// 剛打開：回到從目錄分頁開始的樣子，捲到目前這章。
  void _resetForOpening() {
    _resetPending = false;
    _tab.value = _DrawerTab.chapters;
    _opening++;
    _query = '';
    _resetVolumes();
    _lastScrolledChapterIndex = -1;
    _landPending = true;
    _scrollController.layOut();
    _scheduleScrollToCurrentChapter();
    _startPace();
  }

  void _resetVolumes() {
    _settleVolumes();
    _volumes = TocVolumes(widget.chapters);
    _collapsed = _volumes.initiallyCollapsed(_currentChapterIndex);
    _rows = _rowsFor();
  }

  /// 目前這章所在的卷收著時展開，打勾的那章一定看得到。
  void _revealCurrentChapter() {
    final volume = _volumes.volumeAt(_currentChapterIndex);
    if (_collapsed.remove(volume) ||
        _moving.isNotEmpty ||
        (_hideUnread && _query.isNotEmpty)) {
      _settleVolumes();
      _rows = _rowsFor();
    }
  }

  void _toggleVolume(BuildContext title, int volume) {
    final opening = _collapsed.remove(volume);
    if (!opening) _collapsed.add(volume);
    final head = math.min(
      _volumes.countOf(volume),
      RowMotion.headRows(context, title: title),
    );
    final moving = _volumeMotion.run(
      context,
      volume,
      opening: opening,
      whole: () => head == _volumes.countOf(volume),
      onDone: () => setState(() {
        if (opening) {
          _moving.remove(volume);
          RowMotion.restoreRows(
            _listController,
            _scrollController,
            first: _rows.indexOf(volume) + 1,
            count: head,
          );
        } else {
          _finishVolume(volume);
        }
        _rows = _rowsFor();
      }),
    );
    setState(() {
      moving ? _moving[volume] = head : _moving.remove(volume);
      _rows = _rowsFor();
    });
  }

  /// [volume] 收完了，或還沒播完（拉開或收起）就要到位。
  void _finishVolume(int volume) {
    final head = _moving.remove(volume);
    if (head == null) return;
    // 拉開的卷列還在，只重新記高度；當成拿掉的話，捲在它下面時會往上跳。
    final finish = _collapsed.contains(volume)
        ? RowMotion.forgetRows
        : RowMotion.restoreRows;
    finish(
      _listController,
      _scrollController,
      first: _rows.indexOf(volume) + 1,
      count: head,
    );
  }

  /// 清單要換了，還在動的卷直接到位。
  void _settleVolumes() {
    _volumeMotion.clear();
    _moving.keys.toList().forEach(_finishVolume);
  }

  void _handleCurrentChapterChanged() {
    // 收著時不跟：下次打開時照當時的這章重設。
    if (!mounted || !_isShown) return;
    setState(_revealCurrentChapter);
    _scheduleScrollToCurrentChapter();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _scheduleScrollToCurrentChapter();
  }

  @override
  void didUpdateWidget(covariant ReaderChaptersDrawer oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 執行階段每次給一份新的清單；分卷的位置沒變（例如只多了新章）就
    // 沿用收起的卷，列照新的目錄重排。剛打開時接著就會整個重設，不必照上次
    // 的搜尋再找一次。
    if (!_resetPending && !identical(oldWidget.chapters, widget.chapters)) {
      final volumes = TocVolumes(widget.chapters);
      if (volumes.sameVolumes(_volumes)) {
        // 只是閱讀頁重建（鍵盤、旋轉），目錄還是同一份：動畫照播。
        if (!listEquals(oldWidget.chapters, widget.chapters)) _settleVolumes();
        _volumes = volumes;
        _rows = _rowsFor();
      } else {
        _resetVolumes();
        _lastScrolledChapterIndex = -1;
      }
    }
    if (oldWidget.listenable != widget.listenable) {
      oldWidget.listenable?.removeListener(_handleChanged);
      widget.listenable?.addListener(_handleChanged);
      _lastScrolledChapterIndex = -1;
    }
    if (!identical(oldWidget.currentChapter, widget.currentChapter)) {
      oldWidget.currentChapter.removeListener(_handleCurrentChapterChanged);
      widget.currentChapter.addListener(_handleCurrentChapterChanged);
      if (_hideUnread && _query.isNotEmpty) _rows = _rowsFor();
    }
    if (oldWidget.shown != widget.shown) {
      oldWidget.shown?.removeListener(_handleShown);
      widget.shown?.addListener(_handleShown);
    }
    if (oldWidget.settled != widget.settled) {
      oldWidget.settled?.removeListener(_handleSettled);
      widget.settled?.addListener(_handleSettled);
    }
    if (oldWidget.preparing != widget.preparing) {
      oldWidget.preparing?.removeListener(_handlePreparing);
      widget.preparing?.addListener(_handlePreparing);
    }
    _scheduleScrollToCurrentChapter();
  }

  @override
  void dispose() {
    widget.listenable?.removeListener(_handleChanged);
    widget.currentChapter.removeListener(_handleCurrentChapterChanged);
    widget.shown?.removeListener(_handleShown);
    widget.settled?.removeListener(_handleSettled);
    widget.preparing?.removeListener(_handlePreparing);
    _pace?.dispose();
    _tab.dispose();
    _volumeMotion.dispose();
    _listController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  /// Telegram 式平面列：固定高度（捲動定位依賴 [_tileExtent]），
  /// 目前章節以主色加粗並在右側打勾，付費還沒買的章節右側鎖頭，列間以
  /// 髮絲線分隔。分卷是粗體的一列，點了收起或展開；卷內的章名和卷名同一條左緣。
  Widget _buildChapterTile(BuildContext context, int row) {
    final scheme = Theme.of(context).colorScheme;
    final index = _rows[row];
    final chapterTitle = _tocTitle(index);
    final Widget tile;
    if (widget.chapters[index].isVolume) {
      // 搜尋時不照卷收起（同書籍詳情）。
      final grouped = _query.isEmpty;
      tile = Builder(
        builder: (title) => TocVolumeRow(
          title: chapterTitle,
          count: _volumes.countOf(index),
          collapsed: grouped ? _collapsed.contains(index) : null,
          turn: grouped
              ? _volumeMotion.turnOf(index, open: !_collapsed.contains(index))
              : null,
          onToggle: grouped ? () => _toggleVolume(title, index) : null,
        ),
      );
    } else {
      final isCurrentChapter = _currentChapterIndex == index;
      final Widget? trailing = isCurrentChapter
          ? Icon(Icons.check_rounded, size: 20, color: scheme.primary)
          : widget.chapters[index].isLocked
          ? const LockedChapterIcon()
          : null;
      tile = GroupedRow(
        title: chapterTitle,
        titleWidget: DragOverflowText(
          child: UiText(
            chapterTitle,
            translate: false,
            maxLines: 1,
            style: AppTextStyles.bodyBase.copyWith(
              height: 1.3,
              color: isCurrentChapter ? scheme.primary : scheme.onSurface,
              fontWeight: isCurrentChapter ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
        ),
        trailing: trailing,
        showChevron: false,
        onTap: () => widget.onChapterTap(index),
      );
    }
    final sized = SizedBox(
      height: _tileExtent,
      child: Column(
        children: [
          Expanded(child: Center(child: tile)),
          _separator(context),
        ],
      ),
    );
    final volume = _query.isEmpty ? _volumes.volumeOf(index) : -1;
    return _volumeMotion.reveal(
      volume,
      index: index - volume - 1,
      head: _moving[volume],
      child: sized,
    );
  }

  void _scrollToCurrentChapter() {
    if (!mounted || !_isShown || !_scrollController.hasClients) return;
    final currentChapterIndex = _currentChapterIndex;
    if (currentChapterIndex == _lastScrolledChapterIndex) return;
    final row = _rows.indexOf(currentChapterIndex);
    if (row < 0) return;
    _lastScrolledChapterIndex = currentChapterIndex;
    _landPending = false;

    final position = _scrollController.position;
    _scrollController.jumpTo(
      _centred(row, position.viewportDimension, position.maxScrollExtent),
    );
  }

  /// 第 [row] 列放在 [viewport] 高的清單正中間時捲到哪。
  double _centred(int row, double viewport, double maxExtent) =>
      (row * _tileExtent - (viewport - _tileExtent) / 2).clamp(0.0, maxExtent);

  /// 剛打開時清單第一次排版要排在哪；其他時候是 null，停在原處。先排在上次
  /// 停的地方、排好再捲過去的話，會白建一整頁馬上就捲走的列。
  double? _takeLanding(double viewport) {
    if (!_landPending) return null;
    _landPending = false;
    final row = _rows.indexOf(_currentChapterIndex);
    if (row < 0) return null;
    final content =
        _rows.length * _tileExtent + MediaQuery.paddingOf(context).bottom;
    return _centred(row, viewport, math.max(0, content - viewport));
  }

  /// 列高固定，位置直接由捲動位置換算；右側捲動條數的是列，不是章。
  ChapterScrollPosition? _scrollPosition() {
    if (!_scrollController.hasClients || _rows.isEmpty) return null;
    final position = _scrollController.position;
    return (
      row: position.pixels / _tileExtent,
      end: position.maxScrollExtent / _tileExtent,
    );
  }

  void _jumpToChapterRow(int index) {
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;
    _scrollController.jumpTo(
      (index * _tileExtent).clamp(0.0, position.maxScrollExtent),
    );
  }

  void _handleChanged() {
    _scheduleScrollToCurrentChapter();
  }

  void _scheduleScrollToCurrentChapter() {
    if (!mounted || !_isShown) return;
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _scrollToCurrentChapter(),
    );
  }

  @override
  Widget build(BuildContext context) {
    // 只聽這一項：聽整份設定的話，切換日夜也會叫醒收著的目錄。
    final hide = context.select<SettingsProvider?, bool>(
      (settings) => settings?.hideUnreadChapterTitles ?? false,
    );
    if (_hideUnread != hide) {
      _hideUnread = hide;
      if (_query.isNotEmpty) _rows = _rowsFor();
    }
    if (_resetPending) _resetForOpening();
    // 目錄屬於閱讀選單區域，配色取選單配色。
    final theme = ReaderMenuStyle.of(context).toSheetTheme(Theme.of(context));
    // 此處的 context 仍在 App 主題下，衍生色直接取選單主題上的擴充。
    final chrome = theme.extension<AppChrome>()!;
    // 切換只更新頁首與顯示的分頁。三份清單留在原位，資料、目錄或搜尋
    // 條件改變時才重排，不在每次點分頁時重算書籤和標註所在的章節。
    final pages = <Widget>[
      _buildChapterList(context),
      if (widget.bookmarks case final bookmarks?)
        KeyedSubtree(
          key: ValueKey(('bookmarks', _opening)),
          child: _whenPaced(1, () => _buildBookmarkList(bookmarks)),
        )
      else
        const SizedBox.shrink(),
      if (widget.highlights case final highlights?)
        KeyedSubtree(
          key: ValueKey(('highlights', _opening)),
          child: _whenPaced(2, () => _buildHighlightList(highlights)),
        )
      else
        const SizedBox.shrink(),
    ];
    return DerivedTheme(
      derive: ReaderMenuStyle.menuThemeOf,
      child: Drawer(
        width: _widthOf(context),
        backgroundColor: theme.colorScheme.surface,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.horizontal(
            right: Radius.circular(AppRadius.xl),
          ),
        ),
        child: SteadyTextStyle(
          child: ValueListenableBuilder(
            valueListenable: _tab,
            builder: (context, tab, _) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SafeArea(
                  bottom: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(
                      AppGrouped.margin,
                      AppSpacing.lg,
                      AppGrouped.margin - _iconInset,
                      AppSpacing.md,
                    ),
                    child: _buildHeader(theme),
                  ),
                ),
                Container(height: AppGlass.hairline, color: chrome.separator),
                Expanded(child: _buildPages(theme, tab, pages)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 輪到頁首才建（[DrawerRowPace.header]）；之前先留一樣高的位置，底下的
  /// 清單不會跳。
  Widget _buildHeader(ThemeData theme) => switch (_pace) {
    null => _buildTabs(theme),
    final pace => ValueListenableBuilder(
      valueListenable: pace.header,
      builder: (context, ready, _) =>
          ready ? _buildTabs(theme) : SizedBox(height: _tabsHeight(context)),
    ),
  };

  /// 頁首那一列多高：字放大後分段比圖示鈕高。
  static double _tabsHeight(BuildContext context) =>
      math.max(_actionSize, GlassSegmented.trackHeightOf(context));

  /// 每個分頁都留著：切回目錄時捲動位置不變。書籤與標註分格建的時候墊在
  /// 目錄底下跟著畫，字先畫過一次，切過去那一格不必整頁從頭畫。
  Widget _buildPages(ThemeData theme, _DrawerTab tab, List<Widget> pages) =>
      ValueListenableBuilder(
        valueListenable: _pace?.warming ?? const AlwaysStoppedAnimation(false),
        builder: (context, warming, _) {
          final under = warming && tab == _DrawerTab.chapters;
          return Stack(
            fit: StackFit.expand,
            children: [
              for (final page in _tabs.reversed)
                Offstage(
                  key: ValueKey(page),
                  offstage: page != tab && !under,
                  child: ExcludeSemantics(
                    excluding: page != tab,
                    child: ColoredBox(
                      color: under && page == _DrawerTab.chapters
                          ? theme.colorScheme.surface
                          : Colors.transparent,
                      // 列按下的高亮畫在最近的 [Material] 上：底色蓋住了
                      // 抽屜那一塊，要在底色裡面另給一塊。
                      child: Material(
                        type: MaterialType.transparency,
                        child: SteadyTextStyle(child: pages[page.index]),
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      );

  /// 第 [list] 份清單（書籤、標註），輪到它才掛上（[DrawerRowPace.marks]）。
  Widget _whenPaced(int list, Widget Function() build) {
    final pace = _pace;
    if (pace == null) return build();
    // 只在輪到自己時重建：下一份清單掛上時，這一份已經掛好的列不必重來。
    return ListenSelect(
      listenable: pace.marks,
      select: () => pace.marks.value >= list,
      builder: (context, mounted, _) =>
          mounted ? build() : const SizedBox.shrink(),
    );
  }

  /// 三個分頁一直在；沒給書籤或標註（漫畫）時那一段灰掉（ADR 0059）。
  static const List<_DrawerTab> _tabs = _DrawerTab.values;

  bool _tabEnabled(_DrawerTab tab) => switch (tab) {
    _DrawerTab.chapters => true,
    _DrawerTab.bookmarks => widget.bookmarks != null,
    _DrawerTab.highlights => widget.highlights != null,
  };

  /// 頂端分段切換目錄、書籤與標註，右側寫這一頁有幾章、幾個書籤或標註；
  /// 書籤與標註有內容時另有「匯出」。
  Widget _buildTabs(ThemeData theme) {
    // 這一列 40 高，分段（36）和右側的鈕上下各補到 44 的點擊範圍，內距接得住。
    // 右側的圖示鈕貼著列尾：列尾外面那 2 也算點到它（[_iconAction]）。
    return HitSlop(
      inflate: const EdgeInsets.only(right: _iconSlop),
      minSize: const Size(0, AppGlass.buttonSize),
      child: Row(
        children: [
          _fittedSegments(context),
          // 右側在分段之後剩下的寬度裡靠右。
          Expanded(
            // 書籤和標註都空白時沒有匯出鈕，保留搜尋鈕的高度，分段才不會跳。
            child: ConstrainedBox(
              // 字放大後分段比圖示鈕高，這一格跟著一樣高，圖示鈕上下才有地方
              // 補點擊範圍。
              constraints: BoxConstraints(minHeight: _tabsHeight(context)),
              child: Align(
                alignment: Alignment.centerRight,
                child: switch (_tab.value) {
                  _DrawerTab.chapters => _buildChapterActions(theme),
                  _DrawerTab.bookmarks ||
                  _DrawerTab.highlights => _buildMarksActions(theme),
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 面板加寬到頂還放不下時分段先收緊左右留白；連圖示鈕的位置都不夠時，分段
  /// 只佔剩下的寬度、字整排一起縮（[GlassSegmented.expand]）。
  Widget _fittedSegments(BuildContext context) {
    if (_tabsNeed(context) <= _maxWidthOf(context)) return _segments();
    final dense = _segments(dense: true);
    final room =
        _widthOf(context) - AppGrouped.margin * 2 + _iconInset - _actionSize;
    if (dense.skeletonShape(context, width: 0).width! <= room) return dense;
    return SizedBox(width: room, child: _segments(expand: true));
  }

  GlassSegmented<_DrawerTab> _segments({
    bool dense = false,
    bool expand = false,
  }) => GlassSegmented(
    // 每次打開換一份：選取塊直接停在目錄，不從上次的分頁滑回來、和面板滑出
    // 疊在一起。同一次打開裡切分頁照常滑過去。
    key: ValueKey(('tabs', _opening)),
    expand: expand,
    dense: dense,
    segments: [
      for (final tab in _tabs)
        GlassSegment(tab, tab.label, enabled: _tabEnabled(tab)),
    ],
    selected: _tab.value,
    onChanged: (tab) {
      _tab.value = tab;
      if (tab == _DrawerTab.chapters) {
        _scheduleScrollToCurrentChapter();
        return;
      }
      _pace?.finish();
      final marks = tab == _DrawerTab.bookmarks
          ? widget.bookmarks
          : widget.highlights;
      if (marks is ReaderMarks<Object>) marks.visit();
    },
  );

  /// 面板的寬，和系統的抽屜一樣；右邊至少露出這麼多底下的頁面，點那裡收起。
  static const double _width = 304;
  static const double _minOutside = 56;

  /// 字放大到上面那一列放不下時面板跟著加寬；加到頂還放不下時見
  /// [_fittedSegments]。
  double _widthOf(BuildContext context) =>
      math.max(_width, math.min(_tabsNeed(context), _maxWidthOf(context)));

  static double _maxWidthOf(BuildContext context) =>
      math.max(_width, MediaQuery.sizeOf(context).width - _minOutside);

  /// 上面那一列要多寬：分段、留給章數的一格（[_countLabel]）與一顆圖示鈕。
  double _tabsNeed(BuildContext context) =>
      _segments().skeletonShape(context, width: 0).width! +
      AppGlass.buttonSize +
      _actionSize +
      AppGrouped.margin * 2 -
      _iconInset;

  /// 緊湊的 [IconButton] 佔 40 見方。點擊範圍左右各補一半差額到 44。
  static const double _actionSize = 40;
  static const double _iconSlop = (AppGlass.buttonSize - _actionSize) / 2;

  /// 圖示（20，同列尾的勾）在鈕框裡的內距。這一排往右多排這麼多，看得到的
  /// 圖示才和下面各列的勾右緣切齊。
  static const double _iconSize = 20;
  static const double _iconInset = (_actionSize - _iconSize) / 2;

  /// 右上的圖示鈕：看得到的大小與位置不變，四邊各補到 44 的點擊範圍。右邊
  /// 那一截在這一排外面，由整列接（[_buildTabs]）；左邊緊貼著字時由這裡接，
  /// 前面沒有字時由外面這一排接（[_actions]）。
  static Widget _iconAction({
    required String tooltip,
    required Widget icon,
    required VoidCallback onPressed,
  }) => HitSlop.toMinSize(
    const Size.square(AppGlass.buttonSize),
    child: PressScaleButton(
      builder: (_, states) => IconButton(
        statesController: states,
        style: PressScaleButton.style,
        tooltip: tooltip,
        visualDensity: VisualDensity.compact,
        icon: icon,
        onPressed: onPressed,
      ),
    ),
  );

  /// 右上那一排：左邊多出 [_iconSlop]，只有一顆圖示鈕時它的左側也點得到。
  static Widget _actions(List<Widget> children) => HitSlop(
    inflate: const EdgeInsets.only(left: _iconSlop),
    minSize: const Size(0, AppGlass.buttonSize),
    child: Row(mainAxisSize: MainAxisSize.min, children: children),
  );

  /// 目錄頁右上：共幾章（搜尋時寫找到幾章）與「搜尋目錄」，和書籤頁的
  /// 幾個加「匯出」同樣大小；搜尋中圖示用強調色，點了在提示框裡改字或
  /// 清空（面板窄，不另放清除鈕）。
  Widget _buildChapterActions(ThemeData theme) {
    final searching = _query.isNotEmpty;
    final total = _volumes.chapterCount;
    final found = searching
        ? _rows.where((index) => !widget.chapters[index].isVolume).length
        : total;
    return _actions([
      _countLabel(theme, searching ? '$found/$total 章' : '共 $total 章'),
      _iconAction(
        tooltip: context.ui('搜尋目錄'),
        icon: Icon(
          Icons.search_rounded,
          size: _iconSize,
          color: searching ? theme.colorScheme.primary : null,
        ),
        onPressed: _openSearch,
      ),
    ]);
  }

  /// 書籤與標註頁右上：這頁有幾個，以及「匯出」（兩頁都匯出同一個檔）。
  /// 兩邊都沒有時不畫；另一頁有的話只畫「匯出」。
  Widget _buildMarksActions(ThemeData theme) {
    return ListenableBuilder(
      listenable: Listenable.merge([widget.bookmarks, widget.highlights]),
      builder: (context, _) {
        final bookmarks = widget.bookmarks?.value.length ?? 0;
        final highlights = widget.highlights?.value.length ?? 0;
        if (bookmarks == 0 && highlights == 0) return const SizedBox.shrink();
        final count = _tab.value == _DrawerTab.bookmarks
            ? bookmarks
            : highlights;
        return _actions([
          if (count > 0) _countLabel(theme, '$count 個'),
          if (widget.onExport case final onExport?)
            _iconAction(
              tooltip: context.ui('匯出'),
              icon: const Icon(Icons.ios_share_rounded, size: _iconSize),
              onPressed: () => onExport(_exportItems),
            ),
        ]);
      },
    );
  }

  /// 每個書籤配上在這台目錄裡是第幾章，照原本的順序。
  List<_Placed<Bookmark>> _withBookmarkChapters(List<Bookmark> items) {
    final chapters = widget.bookmarkChapters?.call(items);
    return [
      for (final (i, bookmark) in items.indexed)
        (mark: bookmark, chapter: chapters?[i] ?? bookmark.chapterIndex),
    ];
  }

  /// 同 [_withBookmarkChapters]，標註的。
  List<_Placed<Highlight>> _withHighlightChapters(List<Highlight> items) {
    final chapters = widget.highlightChapters?.call(items);
    return [
      for (final (i, highlight) in items.indexed)
        (mark: highlight, chapter: chapters?[i] ?? highlight.chapterIndex),
    ];
  }

  /// 這本書的書籤與標註，章節序號已對到這台目錄。
  List<BookmarkHighlightExportItem> _exportItems() => [
    for (final (mark: bookmark, :chapter) in _withBookmarkChapters(
      widget.bookmarks?.value ?? const [],
    ))
      (
        chapter: chapter,
        charOffset: bookmark.charOffset,
        chapterTitle: bookmark.chapterTitle,
        text: bookmark.excerpt,
        note: '',
      ),
    for (final (mark: highlight, :chapter) in _withHighlightChapters(
      widget.highlights?.value ?? const [],
    ))
      (
        chapter: chapter,
        charOffset: highlight.charOffset,
        chapterTitle: highlight.chapterTitle,
        text: highlight.quote,
        note: highlight.note,
      ),
  ];

  /// 分段之後剩下的寬度放得下整串才顯示：數字只露一截會看成別的數目。放不下
  /// 時留白，讀屏照樣念完整的總數。
  Widget _countLabel(ThemeData theme, String text) => Flexible(
    child: LayoutBuilder(
      builder: (context, box) {
        final style = AppTextStyles.uiSm.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        );
        final needed = GroupedItemShape.textSize(
          context,
          context.ui(text),
          style: style,
          maxWidth: double.infinity,
          maxLines: 1,
        ).width;
        return Opacity(
          opacity: needed <= box.maxWidth ? 1 : 0,
          alwaysIncludeSemantics: true,
          child: UiText(text, maxLines: 1, style: style),
        );
      },
    ),
  );

  Widget _separator(BuildContext context) => Container(
    height: AppGlass.hairline,
    margin: const EdgeInsets.only(left: AppGrouped.rowPadding),
    color: AppChrome.of(context).separator,
  );

  /// 書籤列：選到的字（最多兩行）、下面寫在哪一章。
  Widget _buildBookmarkList(ValueListenable<List<Bookmark>> bookmarks) =>
      _buildMarkList(
        bookmarks,
        empty: const AppStateView(
          icon: Icons.bookmark_border_rounded,
          title: '沒有書籤',
        ),
        placed: _withBookmarkChapters,
        placeOf: (bookmark) => (id: bookmark.id, at: bookmark.charOffset),
        onDelete: widget.onBookmarkDelete,
        rowOf: (context, bookmark, chapter) => GroupedRow(
          translateTitle: false,
          title: context.zh(withSingleLineBreaks(bookmark.excerpt)),
          maxTitleLines: 2,
          translateSubtitle: false,
          subtitle: widget.bookmarkChapters == null
              ? context.zh(bookmark.chapterTitle)
              : widget.titleFor(chapter),
          maxSubtitleLines: 1,
          showChevron: false,
          onTap: () => widget.onBookmarkTap?.call(bookmark),
        ),
      );

  /// 標註列：左邊一條標註的顏色，畫到的字（最多三行）、下面寫在哪一章與
  /// 備忘。
  Widget _buildHighlightList(ValueListenable<List<Highlight>> highlights) =>
      _buildMarkList(
        highlights,
        empty: const AppStateView(
          icon: Icons.border_color_outlined,
          title: '沒有標註',
        ),
        placed: _withHighlightChapters,
        placeOf: (highlight) => (id: highlight.id, at: highlight.charOffset),
        onDelete: widget.onHighlightDelete,
        rowOf: (context, highlight, chapter) => GroupedRow(
          leading: HighlightColorBar(color: highlight.color),
          translateTitle: false,
          title: context.zh(withSingleLineBreaks(highlight.quote)),
          maxTitleLines: 3,
          // 章名一行，有備忘時接在下面（最多兩行）。
          translateSubtitle: false,
          subtitle: [
            widget.highlightChapters == null
                ? context.zh(highlight.chapterTitle)
                : widget.titleFor(chapter),
            if (highlight.note.isNotEmpty) highlight.note,
          ].join('\n'),
          maxSubtitleLines: highlight.note.isEmpty ? 1 : 3,
          showChevron: false,
          onTap: () => widget.onHighlightTap?.call(highlight),
        ),
      );

  /// 書籤或標註的清單，往左滑刪除。照在這台目錄裡的章排（可能來自另一個
  /// 書源，記下的序號是那邊的），同一章照第幾個字。
  Widget _buildMarkList<T>(
    ValueListenable<List<T>> marks, {
    required Widget empty,
    required List<_Placed<T>> Function(List<T> items) placed,
    required ({int id, int at}) Function(T mark) placeOf,
    required void Function(T mark)? onDelete,
    required Widget Function(BuildContext context, T mark, int chapter) rowOf,
  }) {
    Widget? list;
    return ValueListenableBuilder(
      valueListenable: marks,
      builder: (context, items, _) {
        // 面板收著時加了、刪了標註：看不到的清單不跟著重排，下次打開本來就
        // 整份重建。
        if (list case final list? when !_isShown) return list;
        return list = _buildMarks(
          items: items,
          marks: marks,
          empty: empty,
          placed: placed,
          placeOf: placeOf,
          onDelete: onDelete,
          rowOf: rowOf,
        );
      },
    );
  }

  Widget _buildMarks<T>({
    required List<T> items,
    required ValueListenable<List<T>> marks,
    required Widget empty,
    required List<_Placed<T>> Function(List<T> items) placed,
    required ({int id, int at}) Function(T mark) placeOf,
    required void Function(T mark)? onDelete,
    required Widget Function(BuildContext context, T mark, int chapter) rowOf,
  }) {
    if (marks is ReaderMarks<T> && marks.readFailed) {
      return AppStateView(
        icon: Icons.error_outline_rounded,
        title: identical(marks, widget.bookmarks) ? '讀取書籤失敗' : '讀取標註失敗',
        tone: AppStateTone.error,
        actions: [
          AppStateAction(
            label: '重試',
            icon: Icons.refresh_rounded,
            onPressed: marks.retryRead,
          ),
        ],
      );
    }
    if (items.isEmpty) return empty;
    final rows = placed(items)
      ..sort(
        (a, b) => a.chapter != b.chapter
            ? a.chapter.compareTo(b.chapter)
            : placeOf(a.mark).at.compareTo(placeOf(b.mark).at),
      );
    return SwipeActionsGroup(
      child: ListView.builder(
        padding: EdgeInsets.only(bottom: MediaQuery.paddingOf(context).bottom),
        itemCount: rows.length,
        itemBuilder: (context, index) {
          final (:mark, :chapter) = rows[index];
          return PacedDrawerRow(
            key: ValueKey(placeOf(mark).id),
            pace: _pace,
            list: identical(marks, widget.bookmarks) ? 1 : 2,
            index: index,
            // 還沒建的一列先佔滿一頁：清單掛上那一格只有頭兩列，前面的建好
            // 縮回去，後面的才跟著掛上。
            extent: MediaQuery.sizeOf(context).height,
            builder: (context) => SwipeActions(
              enabled: onDelete != null,
              trailing: [
                SwipeAction(
                  label: '刪除',
                  icon: Icons.delete_outline_rounded,
                  color: AppTint.rust.color,
                  destructive: true,
                  onPressed: () => onDelete?.call(mark),
                ),
              ],
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [rowOf(context, mark, chapter), _separator(context)],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildChapterList(BuildContext context) {
    if (_query.isNotEmpty && _rows.isEmpty) {
      return AppStateView(
        icon: Icons.search_off,
        title: '找不到相符章節',
        actions: [
          AppStateAction(
            label: '清除搜尋',
            icon: Icons.clear_rounded,
            onPressed: () => _setQuery(''),
          ),
        ],
      );
    }
    return ChapterScrollbar(
      itemCount: _rows.length,
      position: _scrollPosition,
      onJumpTo: _jumpToChapterRow,
      labelFor: (row) => _tocTitle(_rows[row]),
      padding: EdgeInsets.only(bottom: MediaQuery.paddingOf(context).bottom),
      // 每列一樣高（[_tileExtent]），只有正在展開或收起的卷裡，下緣經過的
      // 那一列比較矮。
      child: super_list.SuperListView.builder(
        key: ValueKey(_tileExtent),
        controller: _scrollController,
        listController: _listController,
        extentEstimation: (_, _) => _tileExtent,
        padding: EdgeInsets.only(bottom: MediaQuery.paddingOf(context).bottom),
        itemCount: _rows.length,
        itemBuilder: (_, row) => PacedDrawerRow(
          pace: _pace,
          list: 0,
          index: row,
          extent: _tileExtent,
          builder: (context) => _buildChapterTile(context, row),
        ),
      ),
    );
  }
}

/// 目錄的捲動位置：剛打開時，第一次排版就停在 [landing] 給的位置。
class _TocScrollController extends ScrollController {
  _TocScrollController(this.landing);

  /// 知道清單多高時問一次；null 是停在原處。
  final double? Function(double viewport) landing;

  /// 叫已經掛著的清單這一格一定重排、來問 [landing]：打開時內容都沒變的話，
  /// 清單不會自己重排，第一格會停在上次的位置。
  void layOut() {
    void visit(RenderObject object) => object is RenderAbstractViewport
        ? object.markNeedsLayout()
        : object.visitChildren(visit);
    for (final position in positions) {
      position.context.notificationContext?.findRenderObject()?.visitChildren(
        visit,
      );
    }
  }

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _TocScrollPosition(
    landing: landing,
    physics: physics,
    context: context,
    oldPosition: oldPosition,
  );
}

class _TocScrollPosition extends ScrollPositionWithSingleContext {
  _TocScrollPosition({
    required this.landing,
    required super.physics,
    required super.context,
    super.oldPosition,
  });

  final double? Function(double viewport) landing;

  @override
  bool applyViewportDimension(double viewportDimension) {
    final to = landing(viewportDimension);
    if (to != null && to != pixels) {
      final moved = to - pixels;
      correctPixels(to);
      // 排版途中不能通知；排好後照平常捲動一樣說一聲，捲動條才會出現。
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (!context.notificationContext!.mounted) return;
        notifyListeners();
        didUpdateScrollPositionBy(moved);
      });
    }
    return super.applyViewportDimension(viewportDimension);
  }
}

enum _DrawerTab {
  chapters('目錄'),
  bookmarks('書籤'),
  highlights('標註');

  const _DrawerTab(this.label);

  final String label;
}

/// 一則書籤或標註，和它在這台目錄裡是第幾章。
typedef _Placed<T> = ({T mark, int chapter});

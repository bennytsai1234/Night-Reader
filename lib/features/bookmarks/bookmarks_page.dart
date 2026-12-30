import 'dart:async';

import 'package:drift/drift.dart' show TableUpdateQuery;
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:night_reader/core/database/dao/bookmark_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/database/dao/highlight_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source_logic.dart';
import 'package:night_reader/core/models/reading/bookmark.dart';
import 'package:night_reader/core/models/book/chapter_alignment.dart';
import 'package:night_reader/core/models/reading/highlight.dart';
import 'package:night_reader/core/chinese/chinese_display.dart';
import 'package:night_reader/core/backup/bookmark_highlight_export.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/features/reader/features/bookmark/reader_bookmarks.dart';
import 'package:night_reader/features/reader/features/highlight/reader_highlights.dart';
import 'package:night_reader/features/reader/text_view/overlay/highlight_marks.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';
import 'package:night_reader/features/reader/session/reader_open_target.dart';
import 'package:night_reader/features/search/search_page.dart';
import 'package:night_reader/shared/navigation/app_page_transition.dart';
import 'package:night_reader/shared/navigation/app_route_observer.dart';
import 'package:night_reader/shared/navigation/book_open_route.dart';
import 'package:night_reader/shared/navigation/transition_settled.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/app_state_view.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/glass/glass_segmented.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/lists/list_swap.dart';
import 'package:night_reader/shared/widgets/lists/swipe_actions.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';

import 'bookmarks_tocs.dart';
import 'reading_stats_view.dart';

import 'package:night_reader/core/models/reading/excerpt_text.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';

/// 「我的 → 閱讀紀錄」：頂端分段切換統計、書籤與標註，打開時在統計（見
/// [ReadingStatsView]）。書籤與標註都是一本書一組（最近留過的書在上），組裡
/// 照在書裡的先後排。點了開那本書、跳過去；書不在手機上時用書名搜尋。往左
/// 滑刪除，提示可「復原」。標註可以匯出。
///
/// 點下去馬上推入（[open]），頁首與分段先畫出來，統計先是骨架；換頁動畫
/// 播完才開始讀書籤、標註與統計（ADR 0018），讀好照骨架換場換上。排序照這台
/// 目錄的章（ADR 0029、0042）：第一次切到清單或按匯出才讀目錄，只看統計時
/// 不讀。之後資料表一變（閱讀器裡新增、另一台同步過來）就跟著更新。
class BookmarksPage extends StatefulWidget {
  const BookmarksPage({super.key});

  /// 推入這一頁；資料在頁面裡、換頁動畫播完才讀。
  static Future<void> open(BuildContext context) => Navigator.push(
    context,
    MaterialPageRoute<void>(builder: (_) => const BookmarksPage()),
  );

  @override
  State<BookmarksPage> createState() => _BookmarksPageState();
}

enum _Tab { stats, bookmarks, highlights }

/// 清單與匯出用同一份資料，書籤、標註與目錄一起換。
typedef _Marks = ({
  List<Bookmark> items,
  List<Highlight> highlights,
  Map<String, BookmarksToc> tocs,
});

/// 書籤與標註這兩段讀到哪了。
enum _MarksPhase { loading, loaded, failed, retrying }

enum _ExportPhase { idle, waiting, sharing }

/// 從開始監看到失敗或離頁為一輪。重試換一輪，舊目錄回來也不能接手新匯出。
class _MarksWatch {
  final tocs = BookmarksTocs();
  final subscriptions = <StreamSubscription<void>>[];
  final waiting = {_Tab.bookmarks, _Tab.highlights};
  List<Bookmark> items = const [];
  List<Highlight> highlights = const [];
  bool get hasMarks => items.isNotEmpty || highlights.isNotEmpty;

  // 讀取中仍會收到變動。合併這段時間的通知，讀完再對一次。
  bool reading = false;
  bool outdated = true;
  _ExportPhase export = _ExportPhase.idle;
  int exportId = 0;
  Completer<void>? _checking;

  Future<void>? pendingUpdate() {
    if (!outdated && !reading && waiting.isEmpty) return null;
    return (_checking ??= Completer<void>()).future;
  }

  void finishCheck() {
    _checking?.complete();
    _checking = null;
  }

  // 取消後立刻可以再按。舊的檔案即使晚到，也不能接手或結束新的匯出。
  void cancelExport() {
    exportId++;
    export = _ExportPhase.idle;
    finishCheck();
  }

  void stop() {
    finishCheck();
    tocs.close();
    for (final subscription in subscriptions) {
      unawaited(subscription.cancel());
    }
  }
}

/// 一列要的東西：書籤與標註共用分組、排序與開書。
typedef _Entry = ({
  int id,
  String bookName,
  String bookAuthor,
  int chapterIndex,
  String chapterTitle,
  bool? tocReversed,
  int charOffset,
});

class _BookmarksPageState extends State<BookmarksPage> with RouteAware {
  _MarksWatch? _watch;
  _Marks _shown = (items: const [], highlights: const [], tocs: const {});
  _MarksPhase _marks = _MarksPhase.loading;
  Object? _marksError;
  bool get _retrying => _marks == _MarksPhase.retrying;

  final _tab = ValueNotifier(_Tab.stats);
  final _visited = {_Tab.stats};

  /// 建好的分頁：點過的，加上趁畫面停著先建的另一份清單。
  final _built = ValueNotifier(const {_Tab.stats});

  /// 露出過內容（清單或「沒有…」）的分頁：之後清單再出現（刪掉最後一筆又復原）
  /// 直接畫，不先留白。
  final _listed = <_Tab>{};
  final _statsVisible = ValueNotifier(true);
  late final _statsPage = ReadingStatsView(visible: _statsVisible);

  void _select(_Tab tab) {
    _visited.add(tab);
    _built.value = {..._built.value, tab};
    _tab.value = tab;
    final watch = _watch;
    if (tab != _Tab.stats && watch != null) unawaited(_update(watch));
    _statsVisible.value = tab == _Tab.stats;
  }

  /// 進場動畫播完時完成；書籤與標註等它才讀（ADR 0018）。
  Future<void>? _entrance;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_entrance != null) return;
    final route = pageRouteOf(context);
    if (route != null) appRouteObserver.subscribe(this, route);
    _entrance = TransitionSettled.entered(context);
    unawaited(_loadMarks());
  }

  // 即使回到這頁時檔案還沒準備好，離開前按的那一次也不再分享。
  @override
  void didPushNext() => _watch?.cancelExport();

  @override
  void didPop() => _watch?.cancelExport();

  Future<void> _loadMarks() async {
    await _entrance;
    if (!mounted) return;
    final watch = _watch = _MarksWatch();
    void listen<T>(Stream<T> stream, void Function(T) use) {
      watch.subscriptions.add(
        stream.listen(
          (value) {
            if (_watch != watch) return;
            final had = watch.hasMarks;
            use(value);
            if (had != watch.hasMarks) setState(() {});
            watch.outdated = true;
            unawaited(_update(watch));
          },
          onError: (Object error, StackTrace stack) =>
              _failed(watch, error, stack),
        ),
      );
    }

    final bookmarks = getIt<BookmarkDao>();
    final highlights = getIt<HighlightDao>();
    // 同一筆交易可能同時改了兩份清單。通知先到，等改過的每一份都回覆才換上，
    // 避免用新書籤搭配舊標註。第一次通知就是初始資料，不另查一遍。
    listen(
      bookmarks.attachedDatabase.tableUpdates(
        TableUpdateQuery.onAllTables([
          bookmarks.bookmarks,
          highlights.highlights,
        ]),
      ),
      (updates) {
        for (final update in updates) {
          watch.waiting.add(
            update.table == bookmarks.bookmarks.actualTableName
                ? _Tab.bookmarks
                : _Tab.highlights,
          );
        }
      },
    );
    listen(bookmarks.watchAll(), (items) {
      watch.items = items;
      watch.waiting.remove(_Tab.bookmarks);
    });
    listen(highlights.watchAll(), (items) {
      watch.highlights = items;
      watch.waiting.remove(_Tab.highlights);
    });
    listen(watch.tocs.changes, (_) {});
  }

  /// 目錄只讀一輪。還在等任一份資料時，匯出也留著一起等。
  Future<void> _update(_MarksWatch watch) async {
    // 統計只需要知道能不能匯出。用到清單或按了匯出再對目錄。
    if (_visited.length == 1 && watch.export == _ExportPhase.idle) return;
    if (watch.reading || watch.waiting.isNotEmpty) return;
    watch.reading = true;
    try {
      while (watch.outdated) {
        // 閱讀中會一直寫進度，回到這頁才核對書源與目錄。
        if (!mounted) return;
        await TransitionSettled.uncovered(context);
        if (_watch != watch || watch.waiting.isNotEmpty) return;
        watch.outdated = false;
        final items = watch.items;
        final highlights = watch.highlights;
        final tocs = await watch.tocs.read({
          for (final bookmark in items)
            (bookmark.bookName, bookmark.bookAuthor),
          for (final highlight in highlights)
            (highlight.bookName, highlight.bookAuthor),
        });
        if (_watch != watch) return;
        if (watch.outdated) continue;
        final marks = (items: items, highlights: highlights, tocs: tocs);
        if (_marks == _MarksPhase.loaded && _shown == marks) continue;
        // 另一部書的背景檢查也會通知。只在匯出內容或章序真的變了才取消舊檔。
        if (watch.export == _ExportPhase.sharing &&
            !_sameExport(_shown, marks)) {
          watch.cancelExport();
        }
        setState(() {
          _shown = marks;
          _marks = _MarksPhase.loaded;
          _marksError = null;
        });
      }
    } catch (error, stack) {
      _failed(watch, error, stack);
      return;
    } finally {
      watch.reading = false;
      if (!watch.outdated && watch.waiting.isEmpty) watch.finishCheck();
    }
    if (!mounted || watch.export != _ExportPhase.waiting) return;
    final route = pageRouteOf(context);
    final request = watch.exportId;
    bool canShare() =>
        _watch == watch &&
        watch.exportId == request &&
        route?.isCurrent != false;

    watch.export = _ExportPhase.sharing;
    try {
      if (!canShare()) return;
      await shareBookmarksAndHighlights(
        _exportBooks(_shown),
        canShare: canShare,
        pendingUpdate: watch.pendingUpdate,
      );
    } catch (error) {
      final message = failureMessage('匯出', error);
      if (mounted && canShare()) AppNotice.of(context).show(message);
    } finally {
      if (watch.exportId == request) watch.export = _ExportPhase.idle;
    }
  }

  void _failed(_MarksWatch watch, Object error, StackTrace stack) {
    if (_watch != watch) return;
    _watch = null;
    watch.stop();
    AppLog.e('讀取書籤與標註失敗', error: error, stackTrace: stack);
    setState(() {
      _marks = _MarksPhase.failed;
      _marksError = error;
    });
    if (watch.export != _ExportPhase.idle &&
        pageRouteOf(context)?.isCurrent != false) {
      AppNotice.of(context).show('匯出失敗：${userErrorReason(error)}');
    }
  }

  void _retryMarks() {
    if (_marks != _MarksPhase.failed) return;
    setState(() => _marks = _MarksPhase.retrying);
    unawaited(_loadMarks());
  }

  @override
  void dispose() {
    appRouteObserver.unsubscribe(this);
    _watch?.stop();
    _watch = null;
    _tab.dispose();
    _built.dispose();
    _statsVisible.dispose();
    super.dispose();
  }

  static _Entry _bookmarkEntry(Bookmark b) => (
    id: b.id,
    bookName: b.bookName,
    bookAuthor: b.bookAuthor,
    chapterIndex: b.chapterIndex,
    chapterTitle: b.chapterTitle,
    tocReversed: b.tocReversed,
    charOffset: b.charOffset,
  );

  static _Entry _highlightEntry(Highlight h) => (
    id: h.id,
    bookName: h.bookName,
    bookAuthor: h.bookAuthor,
    chapterIndex: h.chapterIndex,
    chapterTitle: h.chapterTitle,
    tocReversed: h.tocReversed,
    charOffset: h.charOffset,
  );

  /// 一本書（書名加作者）一組，最近留過的書在上；組裡照在書裡的先後排：
  /// 章照這台目錄（可能來自另一個書源，記下的序號是那邊的），同一章照第幾
  /// 個字。
  List<List<T>> _groups<T>(List<T> items, _Entry Function(T item) entryOf) {
    final books = <String, List<T>>{};
    for (final item in items) {
      final entry = entryOf(item);
      (books[BookmarksTocs.keyOf(entry.bookName, entry.bookAuthor)] ??= []).add(
        item,
      );
    }
    int latest(List<T> group) =>
        group.map((item) => entryOf(item).id).reduce((a, b) => a > b ? a : b);
    return [
      for (final MapEntry(:key, value: group) in books.entries)
        _inReadingOrder(group, _shown.tocs[key]!, entryOf),
    ]..sort((a, b) => latest(b).compareTo(latest(a)));
  }

  final _grouped =
      <_Tab, ({Object items, Object tocs, List<List<Object?>> groups})>{};

  /// [_groups]，清單與目錄都沒換時沿用上一次分好的。
  List<List<T>> _groupsOf<T>(
    _Tab tab,
    List<T> items,
    _Entry Function(T item) entryOf,
  ) {
    final last = _grouped[tab];
    if (last != null &&
        identical(last.items, items) &&
        identical(last.tocs, _shown.tocs)) {
      return last.groups as List<List<T>>;
    }
    final groups = _groups(items, entryOf);
    _grouped[tab] = (items: items, tocs: _shown.tocs, groups: groups);
    return groups;
  }

  static List<T> _inReadingOrder<T>(
    List<T> group,
    BookmarksToc toc,
    _Entry Function(T item) entryOf,
  ) {
    final chapterOf = {
      for (final item in group)
        entryOf(item).id: toc.matcher.recordedIndex(
          chapterIndex: entryOf(item).chapterIndex,
          chapterTitle: entryOf(item).chapterTitle,
          countedReversed: entryOf(item).tocReversed,
          reversed: toc.reversed,
        ),
    };
    return group..sort((x, y) {
      final a = entryOf(x);
      final b = entryOf(y);
      final byChapter = chapterOf[a.id]!.compareTo(chapterOf[b.id]!);
      return byChapter != 0 ? byChapter : a.charOffset.compareTo(b.charOffset);
    });
  }

  bool _opening = false;

  /// 手機上有這本書就開它、跳到 [locationOf] 給的位置；沒有就用書名搜尋。
  /// 找書、讀目錄期間還沒換頁，連點兩下會疊兩頁；開啟中就忽略。
  Future<void> _open(
    _Entry entry,
    ReaderLocation Function(int chapterIndex) locationOf,
  ) async {
    if (_opening) return;
    _opening = true;
    try {
      await _openEntry(entry, locationOf);
    } finally {
      _opening = false;
    }
  }

  Future<void> _openEntry(
    _Entry entry,
    ReaderLocation Function(int chapterIndex) locationOf,
  ) async {
    final watch = _watch;
    if (watch == null) return;
    final book = await watch.tocs.findBook(entry.bookName, entry.bookAuthor);
    if (book == null) {
      if (!mounted) return;
      await Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) {
            final record = BookSourceKind.splitRecordName(entry.bookName);
            return SearchPage(
              initialQuery: record.name,
              initialKind: record.kind,
            );
          },
        ),
      );
      return;
    }
    final chapters = await getIt<ChapterDao>().getByBook(book.bookUrl);
    if (!mounted) return;
    await Navigator.push(
      context,
      BookOpenRoute(
        book: book,
        initialChapters: chapters,
        // 目錄還沒抓時（剛還原、剛同步來的書），閱讀器讀到目錄後再照章名
        // 對一次章。
        openTarget: ReaderOpenTarget.location(
          locationOf(
            chapterIndexByTitle(
              chapterIndex: entry.chapterIndex,
              chapterTitle: entry.chapterTitle,
              countedReversed: entry.tocReversed,
              reversed: book.getReverseToc(),
              chapters: chapters,
            ),
          ),
          chapterTitle: entry.chapterTitle,
        ),
      ),
    );
  }

  final _bookmarkUndo = UndoNotice();
  final _highlightUndo = UndoNotice();

  void _delete(Bookmark bookmark) {
    final dao = getIt<BookmarkDao>();
    unawaited(
      _remove(
        '書籤',
        _bookmarkUndo,
        delete: () => dao.deleteByIds([bookmark.id]),
        restore: () => dao.upsertAll([bookmark]),
      ),
    );
  }

  void _deleteHighlight(Highlight highlight) {
    final dao = getIt<HighlightDao>();
    unawaited(
      _remove(
        '標註',
        _highlightUndo,
        delete: () => dao.deleteByIds([highlight.id]),
        restore: () => dao.upsertAll([highlight]),
      ),
    );
  }

  /// 寫進去了才說已刪除；沒寫進去就說明原因，那一列還在（同閱讀器）。
  Future<void> _remove(
    String name,
    UndoNotice undo, {
    required Future<void> Function() delete,
    required Future<void> Function() restore,
  }) async {
    final notices = AppNotice.of(context);
    try {
      await delete();
    } catch (error, stackTrace) {
      notices.show(failureMessage('刪除$name', error, stackTrace));
      return;
    }
    if (!mounted) return;
    undo.show(
      context,
      message: (count) => count == 1 ? '已刪除$name' : '已刪除 $count 個$name',
      undo: restore,
    );
  }

  void _exportMarks() {
    final watch = _watch;
    if (watch == null || watch.export != _ExportPhase.idle) return;
    watch.export = _ExportPhase.waiting;
    unawaited(_update(watch));
  }

  bool _sameExport(_Marks before, _Marks after) {
    final a = _exportBooks(before);
    final b = _exportBooks(after);
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].bookName != b[i].bookName ||
          a[i].bookAuthor != b[i].bookAuthor ||
          !listEquals(a[i].items, b[i].items)) {
        return false;
      }
    }
    return true;
  }

  /// 所有書的書籤與標註匯出成一個檔：一本書一組，最近留過的書在上。
  List<BookmarkHighlightExportBook> _exportBooks(_Marks shown) {
    final bookmarks = <String, List<Bookmark>>{};
    final highlights = <String, List<Highlight>>{};
    for (final bookmark in shown.items) {
      final key = BookmarksTocs.keyOf(bookmark.bookName, bookmark.bookAuthor);
      (bookmarks[key] ??= []).add(bookmark);
    }
    for (final highlight in shown.highlights) {
      final key = BookmarksTocs.keyOf(highlight.bookName, highlight.bookAuthor);
      (highlights[key] ??= []).add(highlight);
    }
    int latest(String key) {
      var latest = 0;
      for (final item in bookmarks[key] ?? const <Bookmark>[]) {
        if (item.id > latest) latest = item.id;
      }
      for (final item in highlights[key] ?? const <Highlight>[]) {
        if (item.id > latest) latest = item.id;
      }
      return latest;
    }

    final keys = {...bookmarks.keys, ...highlights.keys}.toList()
      ..sort((a, b) => latest(b).compareTo(latest(a)));
    return [
      for (final key in keys)
        _exportBook(
          shown.tocs[key]!,
          bookmarks[key] ?? const [],
          highlights[key] ?? const [],
        ),
    ];
  }

  BookmarkHighlightExportBook _exportBook(
    BookmarksToc toc,
    List<Bookmark> bookmarks,
    List<Highlight> highlights,
  ) {
    final recordName = bookmarks.isNotEmpty
        ? bookmarks.first.bookName
        : highlights.first.bookName;
    final author = bookmarks.isNotEmpty
        ? bookmarks.first.bookAuthor
        : highlights.first.bookAuthor;
    return (
      bookName: BookSourceKind.splitRecordName(recordName).name,
      bookAuthor: author,
      items: bookmarkHighlightExportItems(
        bookmarks: bookmarks,
        highlights: highlights,
        toc: toc.matcher,
        reversed: toc.reversed,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // 第一次點到才建清單。分頁切換沿用原本的子樹，保留各自的捲動位置，
    // 資料通知進來時才重新分組、排序。統計另由自己的監看更新。
    final pages = [
      _statsPage,
      Builder(builder: (context) => _whenRead(context, _buildBookmarks)),
      Builder(builder: (context) => _whenRead(context, _buildHighlights)),
    ];
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: GlassNavHeader(
        title: '閱讀紀錄',
        actions: [
          // 每個分頁都在，書籤與標註都空時灰掉（ADR 0059）。
          GlassIconButton(
            tooltip: '匯出書籤與標註',
            icon: Icons.ios_share_rounded,
            onPressed: _watch?.hasMarks == true ? _exportMarks : null,
          ),
        ],
        bottomHeight: GlassSegmented.trackHeightOf(context),
        bottom: Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppGrouped.margin),
          child: ValueListenableBuilder(
            valueListenable: _tab,
            builder: (context, tab, _) => GlassSegmented<_Tab>(
              segments: const [
                GlassSegment(_Tab.stats, '統計'),
                GlassSegment(_Tab.bookmarks, '書籤'),
                GlassSegment(_Tab.highlights, '標註'),
              ],
              selected: tab,
              onChanged: _select,
            ),
          ),
        ),
      ),
      body: ValueListenableBuilder(
        valueListenable: _built,
        builder: (context, built, _) => ValueListenableBuilder(
          valueListenable: _tab,
          builder: (context, tab, _) => IndexedStack(
            index: tab.index,
            sizing: StackFit.expand,
            children: [
              for (final page in _Tab.values)
                built.contains(page)
                    ? pages[page.index]
                    : const SizedBox.shrink(),
            ],
          ),
        ),
      ),
    );
  }

  /// 書籤與標註還沒讀好時不畫（點得比換頁動畫播完還早才會碰到）；讀失敗時
  /// 畫錯誤與「重試」，統計那一段照常。
  Widget _whenRead(BuildContext context, Widget Function(BuildContext) build) =>
      switch (_marks) {
        _MarksPhase.loading => const SizedBox.shrink(),
        _MarksPhase.failed || _MarksPhase.retrying => Padding(
          padding: EdgeInsets.only(top: MediaQuery.paddingOf(context).top),
          child: AppStateView(
            icon: Icons.error_outline_rounded,
            title: '書籤與標註載入失敗',
            description: userErrorReason(_marksError!),
            tone: AppStateTone.error,
            actions: [
              AppStateAction(
                label: _retrying ? '重新載入中…' : '重試',
                icon: Icons.refresh_rounded,
                onPressed: _retrying ? null : _retryMarks,
              ),
            ],
          ),
        ),
        _MarksPhase.loaded => build(context),
      };

  Widget _empty(BuildContext context, IconData icon, String title) => Padding(
    padding: EdgeInsets.only(top: MediaQuery.paddingOf(context).top),
    child: AppStateView(icon: icon, title: title),
  );

  Widget _buildBookmarks(BuildContext context) => _buildMarks(
    context,
    tab: _Tab.bookmarks,
    empty: (Icons.bookmark_border_rounded, '沒有書籤'),
    items: _shown.items,
    entryOf: _bookmarkEntry,
    delete: _delete,
    look: (bookmark) => (bookmark.excerpt, bookmark.chapterTitle),
    open: (bookmark) => _open(
      _bookmarkEntry(bookmark),
      (chapterIndex) =>
          ReaderBookmarks.locationOf(bookmark, chapterIndex: chapterIndex),
    ),
    rowOf: (context, bookmark, open) => GroupedRow(
      translateTitle: false,
      title: context.zh(withSingleLineBreaks(bookmark.excerpt)),
      maxTitleLines: 2,
      translateSubtitle: false,
      subtitle: context.zh(bookmark.chapterTitle),
      maxSubtitleLines: 1,
      showChevron: false,
      onTap: open,
    ),
  );

  Widget _buildHighlights(BuildContext context) => _buildMarks(
    context,
    tab: _Tab.highlights,
    empty: (Icons.border_color_outlined, '沒有標註'),
    items: _shown.highlights,
    entryOf: _highlightEntry,
    delete: _deleteHighlight,
    separatorIndent: AppGrouped.separatorIndentWithIcon,
    look: (highlight) => (
      highlight.quote,
      highlight.chapterTitle,
      highlight.note,
      highlight.color,
    ),
    open: (highlight) => _open(
      _highlightEntry(highlight),
      (chapterIndex) =>
          ReaderHighlights.locationOf(highlight, chapterIndex: chapterIndex),
    ),
    rowOf: (context, highlight, open) => GroupedRow(
      leading: _ColorBar(highlight.color),
      translateTitle: false,
      title: context.zh(withSingleLineBreaks(highlight.quote)),
      maxTitleLines: 3,
      // 章名一行，有備忘時接在下面（最多兩行）。備忘是自己寫的，不做繁簡
      // 轉換。
      translateSubtitle: false,
      subtitle: [
        context.zh(highlight.chapterTitle),
        if (highlight.note.isNotEmpty) highlight.note,
      ].join('\n'),
      maxSubtitleLines: highlight.note.isEmpty ? 1 : 3,
      showChevron: false,
      onTap: open,
    ),
  );

  /// 一本書一張卡片，每一列往左滑可以刪除。書籤可能幾千筆，畫面附近的列才
  /// 轉摘錄的繁簡；列還沒建時看不出有沒有列首，分隔線縮排由
  /// [separatorIndent] 給。
  ///
  /// 第一次切過來時一幀建一列，排好才露出來；這份換上後畫面停著，另一份清單
  /// 接著先建，切過去就有（ADR 0037 策略一）。
  Widget _buildMarks<T>(
    BuildContext context, {
    required _Tab tab,
    required (IconData, String) empty,
    required List<T> items,
    required _Entry Function(T item) entryOf,
    required void Function(T item) delete,
    required Object Function(T item) look,
    required Future<void> Function(T item) open,
    required _MarkContent<T> rowOf,
    double separatorIndent = AppGrouped.rowPadding,
  }) {
    if (items.isEmpty) {
      _listed.add(tab);
      return _empty(context, empty.$1, empty.$2);
    }
    return SwipeActionsGroup(
      key: ValueKey(tab),
      child: ListSwap(
        view: tab,
        fromBlank: !_listed.contains(tab),
        onSwapped: () {
          _listed.add(tab);
          _built.value = {..._built.value, _Tab.bookmarks, _Tab.highlights};
        },
        builder: (context, controller) => GroupedListView(
          controller: controller,
          children: [
            for (final group in _groupsOf(tab, items, entryOf))
              GroupedSection(
                sliced: true,
                separatorIndent: separatorIndent,
                children: [
                  GroupedRow(
                    title: context.zh(
                      BookSourceKind.splitRecordName(
                        entryOf(group.first).bookName,
                      ).name,
                    ),
                    heading: true,
                    translateTitle: false,
                  ),
                  for (final item in group)
                    _MarkRow(
                      key: ValueKey(entryOf(item).id),
                      item: item,
                      look: look,
                      content: rowOf,
                      onOpen: open,
                      onDelete: delete,
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

typedef _MarkContent<T> = GroupedRow Function(
  BuildContext context,
  T item,
  VoidCallback open,
);

/// 一筆書籤或標註。每次通知都是整份新讀的資料；看得見的內容（[look]）沒變時
/// 沿用原本的那一列，刪一筆只動少掉的那一筆。
class _MarkRow<T> extends StatefulWidget implements GroupedSkeletonItem {
  const _MarkRow({
    super.key,
    required this.item,
    required this.look,
    required this.content,
    required this.onOpen,
    required this.onDelete,
  });

  final T item;
  final Object Function(T item) look;
  final _MarkContent<T> content;
  final Future<void> Function(T item) onOpen;
  final void Function(T item) onDelete;

  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) => content(context, item, () {}).skeletonShape(context, width: width);

  @override
  State<_MarkRow<T>> createState() => _MarkRowState<T>();
}

class _MarkRowState<T> extends State<_MarkRow<T>> {
  late Widget _content = _build();

  @override
  void didUpdateWidget(_MarkRow<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.item, widget.item)) return;
    if (widget.look(oldWidget.item) != widget.look(widget.item)) {
      _content = _build();
    }
  }

  /// 動作做的是按下當時的那一筆。
  Widget _build() {
    final item = widget.item;
    return ListSwapSlot(
      // 還沒露出來時佔位，照最矮的算就好：照字排出真正的高度，第一格要把
      // 整個畫面的摘錄都排過一遍。
      placeholderBuilder: (_) =>
          const SizedBox(height: AppGrouped.rowTallMinHeight),
      child: SwipeActions(
        trailing: [
          SwipeAction(
            label: '刪除',
            icon: Icons.delete_outline_rounded,
            color: AppTint.rust.color,
            destructive: true,
            onPressed: () => widget.onDelete(widget.item),
          ),
        ],
        child: Builder(
          builder: (context) => widget.content(
            context,
            item,
            () => unawaited(widget.onOpen(widget.item)),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => _content;
}

/// 標註的顏色；換頁途中資料就讀好時，骨架照它的大小算列高。
class _ColorBar extends StatelessWidget implements GroupedSkeletonItem {
  const _ColorBar(this.color);

  final HighlightColor color;

  /// [HighlightColorBar] 的大小。
  static const Size _size = Size(4, 28);

  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) => GroupedItemShape(_size.height, width: _size.width);

  @override
  Widget build(BuildContext context) => HighlightColorBar(color: color);
}

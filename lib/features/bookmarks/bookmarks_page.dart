import 'dart:async';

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
import 'package:night_reader/shared/navigation/book_open_route.dart';
import 'package:night_reader/shared/navigation/transition_settled.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/app_state_view.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/glass/glass_segmented.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/lists/swipe_actions.dart';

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

/// 清單與匯出用的一份：記錄與那時每本書的目錄，三樣一起換。
typedef _Marks = ({
  List<Bookmark> items,
  List<Highlight> highlights,
  Map<String, BookmarksToc> tocs,
});

/// 書籤與標註這兩段讀到哪了。
enum _MarksPhase { loading, loaded, failed }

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

class _BookmarksPageState extends State<BookmarksPage> {
  /// 資料表現在的書籤與標註；還沒讀到是 null。
  List<Bookmark>? _items;
  List<Highlight>? _highlights;
  late BookmarksTocs _tocReader;

  /// 對好目錄、畫在清單上的那一份。
  _Marks _shown = (items: const [], highlights: const [], tocs: const {});

  /// [_shown] 不是最新的：書籤、標註、書或目錄後來又變了。
  bool _outdated = true;
  Future<void>? _updating;
  _MarksPhase _marks = _MarksPhase.loading;
  Object? _marksError;

  /// 載入失敗後按了「重試」、還在讀：錯誤畫面留著，按鈕寫「重新載入中…」。
  bool _retrying = false;
  final _subscriptions = <StreamSubscription<void>>[];
  final _tab = ValueNotifier(_Tab.stats);
  final _visited = {_Tab.stats};
  final _statsVisible = ValueNotifier(true);
  late final _statsPage = ReadingStatsView(visible: _statsVisible);

  void _select(_Tab tab) {
    _visited.add(tab);
    _tab.value = tab;
    if (tab != _Tab.stats) _update().ignore();
    _statsVisible.value = tab == _Tab.stats;
  }

  /// 進場動畫播完時完成；書籤與標註等它才讀（ADR 0018）。
  Future<void>? _entrance;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_entrance != null) return;
    _entrance = TransitionSettled.entered(context);
    unawaited(_loadMarks());
  }

  Future<void> _loadMarks() async {
    await _entrance;
    if (!mounted) return;
    // 失敗後重試也從頭讀：沒在聽的時候目錄可能換過。
    _tocReader = BookmarksTocs();
    void listen<T>(Stream<T> stream, void Function(T value) use) {
      _subscriptions.add(
        stream.listen((value) {
          if (mounted) use(value);
        }, onError: _watchFailed),
      );
    }

    // 兩份清單的第一次通知就是初始資料。
    listen(getIt<BookmarkDao>().watchAll(), (items) {
      _marksChanged(() => _items = items);
    });
    listen(getIt<HighlightDao>().watchAll(), (highlights) {
      _marksChanged(() => _highlights = highlights);
    });
    listen(_tocReader.changes, (_) => _tocsChanged());
  }

  bool get _hasMarks =>
      (_items?.isNotEmpty ?? false) || (_highlights?.isNotEmpty ?? false);

  void _marksChanged(void Function() change) {
    final had = _hasMarks;
    change();
    // 匯出鈕只看有沒有；清單等對好目錄再換上。
    if (_hasMarks != had) setState(() {});
    _outdate();
  }

  bool _waitingForReturn = false;

  /// 書或目錄改過：等這一頁露出來再對一次目錄，閱讀中一直在寫進度。
  Future<void> _tocsChanged() async {
    if (_waitingForReturn) return;
    _waitingForReturn = true;
    await TransitionSettled.uncovered(context);
    _waitingForReturn = false;
    if (!mounted) return;
    _tocReader.recheck();
    _outdate();
  }

  void _outdate() {
    _outdated = true;
    // 還沒看過清單就不讀目錄。
    if (_visited.length > 1) _update().ignore();
  }

  /// 把 [_shown] 換成最新的，換好時完成；讀不到時丟出錯誤。清單與匯出共用
  /// 同一次讀取，途中又變了就接著再讀，先開始的不會蓋掉後來的。
  Future<void> _update() =>
      _updating ??= _readTocs().whenComplete(() => _updating = null);

  Future<void> _readTocs() async {
    try {
      while (_outdated) {
        final items = _items;
        final highlights = _highlights;
        if (items == null || highlights == null) return;
        _outdated = false;
        final tocs = await _tocReader.read({
          for (final bookmark in items)
            (bookmark.bookName, bookmark.bookAuthor),
          for (final highlight in highlights)
            (highlight.bookName, highlight.bookAuthor),
        });
        if (!mounted) return;
        // 書改過、但目錄沒換：不必重新分組排序。
        if (_marks == _MarksPhase.loaded &&
            identical(items, _shown.items) &&
            identical(highlights, _shown.highlights) &&
            identical(tocs, _shown.tocs)) {
          continue;
        }
        setState(() {
          _shown = (items: items, highlights: highlights, tocs: tocs);
          _marks = _MarksPhase.loaded;
          _retrying = false;
        });
      }
    } catch (error, stackTrace) {
      _outdated = true;
      _marksFailed(error, stackTrace);
      rethrow;
    }
  }

  void _watchFailed(Object error, StackTrace stackTrace) {
    _stopWatching();
    _marksFailed(error, stackTrace);
  }

  void _marksFailed(Object error, StackTrace stackTrace) {
    AppLog.e('讀取書籤與標註失敗', error: error, stackTrace: stackTrace);
    if (!mounted) return;
    setState(() {
      _marks = _MarksPhase.failed;
      _marksError = error;
      _retrying = false;
    });
  }

  void _retryMarks() {
    setState(() => _retrying = true);
    _subscriptions.isEmpty ? unawaited(_loadMarks()) : _update().ignore();
  }

  void _stopWatching() {
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _subscriptions.clear();
  }

  @override
  void dispose() {
    _tab.dispose();
    _statsVisible.dispose();
    _stopWatching();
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

  /// 手機上有這本書就開它、跳到 [locationOf] 給的位置；沒有就用書名搜尋。
  Future<void> _open(
    _Entry entry,
    ReaderLocation Function(int chapterIndex) locationOf,
  ) async {
    final book = await _tocReader.findBook(entry.bookName, entry.bookAuthor);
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
    unawaited(dao.deleteByIds([bookmark.id]));
    _bookmarkUndo.show(
      context,
      message: (count) => count == 1 ? '已刪除書籤' : '已刪除 $count 個書籤',
      undo: () => dao.upsertAll([bookmark]),
    );
  }

  void _deleteHighlight(Highlight highlight) {
    final dao = getIt<HighlightDao>();
    unawaited(dao.deleteByIds([highlight.id]));
    _highlightUndo.show(
      context,
      message: (count) => count == 1 ? '已刪除標註' : '已刪除 $count 個標註',
      undo: () => dao.upsertAll([highlight]),
    );
  }

  bool _exporting = false;

  Future<void> _exportMarks() async {
    if (_exporting) return;
    _exporting = true;
    try {
      await _update();
      if (mounted) await _shareMarks();
    } catch (e) {
      final message = failureMessage('匯出', e);
      if (!mounted) return;
      AppNotice.of(context).show(message);
    } finally {
      _exporting = false;
    }
  }

  /// 所有書的書籤與標註匯出成一個檔：一本書一組，最近留過的書在上。
  Future<void> _shareMarks() async {
    final shown = _shown;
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
    await shareBookmarksAndHighlights([
      for (final key in keys)
        _exportBook(
          shown.tocs[key]!,
          bookmarks[key] ?? const [],
          highlights[key] ?? const [],
        ),
    ]);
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
            onPressed: _hasMarks ? _exportMarks : null,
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
        valueListenable: _tab,
        builder: (context, tab, _) => IndexedStack(
          index: tab.index,
          sizing: StackFit.expand,
          children: [
            for (final page in _Tab.values)
              _visited.contains(page)
                  ? pages[page.index]
                  : const SizedBox.shrink(),
          ],
        ),
      ),
    );
  }

  /// 書籤與標註還沒讀好時不畫（點得比換頁動畫播完還早才會碰到）；讀失敗時
  /// 畫錯誤與「重試」，統計那一段照常。
  Widget _whenRead(BuildContext context, Widget Function(BuildContext) build) =>
      switch (_marks) {
        _MarksPhase.loading => const SizedBox.shrink(),
        _MarksPhase.failed => Padding(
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
    rowOf: (bookmark) => GroupedRow(
      translateTitle: false,
      title: context.zh(withSingleLineBreaks(bookmark.excerpt)),
      maxTitleLines: 2,
      translateSubtitle: false,
      subtitle: context.zh(bookmark.chapterTitle),
      maxSubtitleLines: 1,
      showChevron: false,
      onTap: () => unawaited(
        _open(
          _bookmarkEntry(bookmark),
          (chapterIndex) =>
              ReaderBookmarks.locationOf(bookmark, chapterIndex: chapterIndex),
        ),
      ),
    ),
  );

  Widget _buildHighlights(BuildContext context) => _buildMarks(
    context,
    tab: _Tab.highlights,
    empty: (Icons.border_color_outlined, '沒有標註'),
    items: _shown.highlights,
    entryOf: _highlightEntry,
    delete: _deleteHighlight,
    rowOf: (highlight) => GroupedRow(
      leading: HighlightColorBar(color: highlight.color),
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
      onTap: () => unawaited(
        _open(
          _highlightEntry(highlight),
          (chapterIndex) => ReaderHighlights.locationOf(
            highlight,
            chapterIndex: chapterIndex,
          ),
        ),
      ),
    ),
  );

  /// 一本書一張卡片，每一列往左滑可以刪除。
  Widget _buildMarks<T>(
    BuildContext context, {
    required _Tab tab,
    required (IconData, String) empty,
    required List<T> items,
    required _Entry Function(T item) entryOf,
    required void Function(T item) delete,
    required GroupedRow Function(T item) rowOf,
  }) {
    if (items.isEmpty) return _empty(context, empty.$1, empty.$2);
    return SwipeActionsGroup(
      key: ValueKey(tab),
      child: GroupedListView(
        children: [
          for (final group in _groups(items, entryOf))
            GroupedSection(
              sliced: true,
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
                  SwipeActions(
                    key: ValueKey(entryOf(item).id),
                    trailing: [
                      SwipeAction(
                        label: '刪除',
                        icon: Icons.delete_outline_rounded,
                        color: AppTint.rust.color,
                        destructive: true,
                        onPressed: () => delete(item),
                      ),
                    ],
                    child: rowOf(item),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

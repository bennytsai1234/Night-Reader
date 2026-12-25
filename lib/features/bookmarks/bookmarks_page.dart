import 'dart:async';

import 'package:flutter/material.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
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

import 'reading_stats_view.dart';

import 'package:night_reader/core/models/reading/excerpt_text.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';

/// 「我的 → 閱讀紀錄」：頂端分段切換統計、書籤與標註，打開時在統計（見
/// [ReadingStatsView]）。書籤與標註都是一本書一組（最近留過的書在上），組裡
/// 照在書裡的先後排。點了開那本書、跳過去；書不在手機上時用書名搜尋。往左
/// 滑刪除，提示可「復原」。標註可以匯出。
///
/// 點下去馬上推入（[open]），頁首與分段先畫出來，統計先是骨架；換頁動畫
/// 播完才開始讀書籤、標註、每本書在這台的目錄與統計（ADR 0018），讀好照骨架
/// 換場換上，排序照這台目錄的章（ADR 0029、0042）。之後資料表一變（閱讀器裡
/// 新增、另一台同步過來）就跟著更新。
class BookmarksPage extends StatefulWidget {
  const BookmarksPage({super.key});

  static String keyOf(String bookName, String bookAuthor) =>
      '$bookName\t$bookAuthor';

  /// 推入這一頁；資料在頁面裡、換頁動畫播完才讀。
  static Future<void> open(BuildContext context) => Navigator.push(
    context,
    MaterialPageRoute<void>(builder: (_) => const BookmarksPage()),
  );

  /// 兩份清單的第一次通知就是初始資料。後續只為新出現的書讀章名。
  static Stream<_Marks> _watchMarks() {
    final cache = <String, BookmarksToc>{};
    return Stream<(List<Bookmark>, List<Highlight>)>.multi((out) {
      List<Bookmark>? items;
      List<Highlight>? highlights;
      void emit() {
        if (items != null && highlights != null) out.add((items!, highlights!));
      }

      final marks = getIt<BookmarkDao>().watchAll();
      final notes = getIt<HighlightDao>().watchAll();
      final a = marks.listen((value) {
        items = value;
        emit();
      }, onError: out.addError);
      final b = notes.listen((value) {
        highlights = value;
        emit();
      }, onError: out.addError);
      out.onCancel = () => Future.wait([a.cancel(), b.cancel()]);
    }).asyncMap((pair) async {
      final (items, highlights) = pair;
      final tocs = <String, BookmarksToc>{};
      for (final (name, author) in {
        for (final bookmark in items) (bookmark.bookName, bookmark.bookAuthor),
        for (final highlight in highlights)
          (highlight.bookName, highlight.bookAuthor),
      }) {
        final key = keyOf(name, author);
        tocs[key] = cache[key] ?? await _readToc(name, author);
      }
      cache
        ..clear()
        ..addAll(tocs);
      return (items: items, highlights: highlights, tocs: tocs);
    });
  }

  static Future<BookmarksToc> _readToc(String name, String author) async {
    final book = await _findBook(name, author);
    final titles = book == null
        ? const <String>[]
        : await getIt<ChapterDao>().titlesByBook(book.bookUrl);
    return (
      matcher: ChapterMatcher.fromTitles(titles),
      reversed: book?.getReverseToc() ?? false,
    );
  }

  /// 書籤與標註跟著書名加作者（ADR 0042）：手機上的這本書，書架上的優先，
  /// 其次最近讀的那本（同閱讀統計）。[name] 是記錄裡的書名，帶類別前綴
  /// （ADR 0053）。
  static Future<Book?> _findBook(String name, String author) async {
    Book? book;
    for (final candidate in await getIt<BookDao>().getByRecordName(name)) {
      if (candidate.author != author) continue;
      if (book == null ||
          (candidate.isInBookshelf && !book.isInBookshelf) ||
          (candidate.isInBookshelf == book.isInBookshelf &&
              candidate.durChapterTime > book.durChapterTime)) {
        book = candidate;
      }
    }
    return book;
  }

  @override
  State<BookmarksPage> createState() => _BookmarksPageState();
}

enum _Tab { stats, bookmarks, highlights }

/// 書籤與標註這兩段要的資料：記錄與每本書的目錄。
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

/// 一本書在這台的目錄，與這本書反轉了沒（反轉目錄，ADR 0085）。
typedef BookmarksToc = ({ChapterMatcher matcher, bool reversed});

class _BookmarksPageState extends State<BookmarksPage> {
  List<Bookmark> _items = const [];
  List<Highlight> _highlights = const [];
  Map<String, BookmarksToc> _tocs = const {};
  _MarksPhase _marks = _MarksPhase.loading;
  Object? _marksError;

  /// 載入失敗後按了「重試」、還在讀：錯誤畫面留著，按鈕寫「重新載入中…」。
  bool _retrying = false;
  StreamSubscription<_Marks>? _subscription;
  _Tab _tab = _Tab.stats;
  final _stats = ReadingStatsMemory();

  /// 進場動畫播完時完成；書籤、標註與目錄等它才讀（ADR 0018）。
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
    _subscription = BookmarksPage._watchMarks().listen(
      (marks) {
        if (!mounted) return;
        setState(() {
          _items = marks.items;
          _highlights = marks.highlights;
          _tocs = marks.tocs;
          _marks = _MarksPhase.loaded;
          _retrying = false;
        });
      },
      onError: (Object error, StackTrace stackTrace) {
        AppLog.e('讀取書籤與標註失敗', error: error, stackTrace: stackTrace);
        if (!mounted) return;
        setState(() {
          _marks = _MarksPhase.failed;
          _marksError = error;
          _retrying = false;
        });
      },
      cancelOnError: true,
    );
  }

  void _retryMarks() {
    setState(() => _retrying = true);
    unawaited(_loadMarks());
  }

  @override
  void dispose() {
    unawaited(_subscription?.cancel());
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
      (books[BookmarksPage.keyOf(entry.bookName, entry.bookAuthor)] ??= []).add(
        item,
      );
    }
    int latest(List<T> group) =>
        group.map((item) => entryOf(item).id).reduce((a, b) => a > b ? a : b);
    return [
      for (final MapEntry(:key, value: group) in books.entries)
        _inReadingOrder(group, _tocs[key]!, entryOf),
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
    final book = await BookmarksPage._findBook(
      entry.bookName,
      entry.bookAuthor,
    );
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

  /// 所有書的書籤與標註匯出成一個檔：一本書一組，最近留過的書在上。
  Future<void> _exportMarks() async {
    final bookmarks = <String, List<Bookmark>>{};
    final highlights = <String, List<Highlight>>{};
    for (final bookmark in _items) {
      final key = BookmarksPage.keyOf(bookmark.bookName, bookmark.bookAuthor);
      (bookmarks[key] ??= []).add(bookmark);
    }
    for (final highlight in _highlights) {
      final key = BookmarksPage.keyOf(highlight.bookName, highlight.bookAuthor);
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
    try {
      await shareBookmarksAndHighlights([
        for (final key in keys)
          _exportBook(
            key,
            bookmarks[key] ?? const [],
            highlights[key] ?? const [],
          ),
      ]);
    } catch (e) {
      final message = failureMessage('匯出', e);
      if (!mounted) return;
      AppNotice.of(context).show(message);
    }
  }

  BookmarkHighlightExportBook _exportBook(
    String key,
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
        toc: _tocs[key]!.matcher,
        reversed: _tocs[key]!.reversed,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: GlassNavHeader(
        title: '閱讀紀錄',
        actions: [
          // 每個分頁都在，書籤與標註都空時灰掉（ADR 0059）。
          GlassIconButton(
            tooltip: '匯出書籤與標註',
            icon: Icons.ios_share_rounded,
            onPressed: _items.isNotEmpty || _highlights.isNotEmpty
                ? _exportMarks
                : null,
          ),
        ],
        bottomHeight: GlassSegmented.trackHeightOf(context),
        bottom: Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppGrouped.margin),
          child: GlassSegmented<_Tab>(
            segments: const [
              GlassSegment(_Tab.stats, '統計'),
              GlassSegment(_Tab.bookmarks, '書籤'),
              GlassSegment(_Tab.highlights, '標註'),
            ],
            selected: _tab,
            onChanged: (tab) => setState(() => _tab = tab),
          ),
        ),
      ),
      body: switch (_tab) {
        _Tab.bookmarks => _whenRead(context, _buildBookmarks),
        _Tab.highlights => _whenRead(context, _buildHighlights),
        _Tab.stats => ReadingStatsView(memory: _stats),
      },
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

  Widget _buildBookmarks(BuildContext context) {
    if (_items.isEmpty) {
      return _empty(context, Icons.bookmark_border_rounded, '沒有書籤');
    }
    return SwipeActionsGroup(
      key: const ValueKey(_Tab.bookmarks),
      child: GroupedListView(
        children: [
          for (final group in _groups(_items, _bookmarkEntry))
            GroupedSection(
              sliced: true,
              children: [
                GroupedRow(
                  title: context.zh(
                    BookSourceKind.splitRecordName(group.first.bookName).name,
                  ),
                  heading: true,
                  translateTitle: false,
                ),
                for (final bookmark in group)
                  SwipeActions(
                    key: ValueKey(bookmark.id),
                    trailing: [
                      SwipeAction(
                        label: '刪除',
                        icon: Icons.delete_outline_rounded,
                        color: AppTint.rust.color,
                        destructive: true,
                        onPressed: () => _delete(bookmark),
                      ),
                    ],
                    child: GroupedRow(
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
                          (chapterIndex) => ReaderBookmarks.locationOf(
                            bookmark,
                            chapterIndex: chapterIndex,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _buildHighlights(BuildContext context) {
    if (_highlights.isEmpty) {
      return _empty(context, Icons.border_color_outlined, '沒有標註');
    }
    return SwipeActionsGroup(
      key: const ValueKey(_Tab.highlights),
      child: GroupedListView(
        children: [
          for (final group in _groups(_highlights, _highlightEntry))
            GroupedSection(
              sliced: true,
              children: [
                GroupedRow(
                  title: context.zh(
                    BookSourceKind.splitRecordName(group.first.bookName).name,
                  ),
                  heading: true,
                  translateTitle: false,
                ),
                for (final highlight in group)
                  SwipeActions(
                    key: ValueKey(highlight.id),
                    trailing: [
                      SwipeAction(
                        label: '刪除',
                        icon: Icons.delete_outline_rounded,
                        color: AppTint.rust.color,
                        destructive: true,
                        onPressed: () => _deleteHighlight(highlight),
                      ),
                    ],
                    child: GroupedRow(
                      leading: HighlightColorBar(color: highlight.color),
                      translateTitle: false,
                      title: context.zh(withSingleLineBreaks(highlight.quote)),
                      maxTitleLines: 3,
                      // 章名一行，有備忘時接在下面（最多兩行）。備忘是
                      // 自己寫的，不做繁簡轉換。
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
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

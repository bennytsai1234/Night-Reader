import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/bookmark_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/database/dao/highlight_dao.dart';
import 'package:night_reader/core/database/dao/read_record_dao.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/reading/bookmark.dart';
import 'package:night_reader/core/models/reading/highlight.dart';
import 'package:night_reader/core/models/reading/read_record.dart';
import 'package:night_reader/core/storage/book_toc_reverser.dart';
import 'package:night_reader/features/bookmarks/bookmarks_page.dart';
import 'package:night_reader/shared/navigation/app_route_observer.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';

import '../../support/opener.dart';
import '../../support/settle_io.dart';

/// 清單已備妥，先不回覆匯出檔要放在哪裡。
class _DelayedTemporaryPath extends PathProviderPlatform {
  final allow = Completer<String?>();
  bool requested = false;

  @override
  Future<String?> getTemporaryPath() {
    requested = true;
    return allow.future;
  }
}

/// 數摘錄讀了幾次（畫一列要讀一次）。
class _CountedBookmark extends Bookmark {
  _CountedBookmark(Bookmark from, this._onRead)
    : super(
        id: from.id,
        bookName: from.bookName,
        bookAuthor: from.bookAuthor,
        chapterIndex: from.chapterIndex,
        chapterTitle: from.chapterTitle,
        charOffset: from.charOffset,
        excerpt: from.excerpt,
      );

  final void Function() _onRead;

  @override
  String get excerpt {
    _onRead();
    return super.excerpt;
  }
}

/// 數有沒有人來讀、也能讓讀取失敗的書籤資料。
class _ProbeBookmarkDao extends BookmarkDao {
  _ProbeBookmarkDao(super.db);

  Object? deleteFailure;

  @override
  Future<void> deleteByIds(Iterable<int> ids) async {
    if (deleteFailure case final failure?) throw failure;
    return super.deleteByIds(ids);
  }

  /// 設了就數每一筆的摘錄讀了幾次。
  void Function()? onExcerptRead;

  Object? failure;
  int reads = 0;
  int watches = 0;

  @override
  Stream<List<Bookmark>> watchAll() {
    watches++;
    if (failure case final failure?) return Stream.error(failure);
    final onRead = onExcerptRead;
    if (onRead == null) return super.watchAll();
    return super.watchAll().map(
      (items) => [for (final item in items) _CountedBookmark(item, onRead)],
    );
  }

  @override
  Future<List<Bookmark>> getAll() {
    reads++;
    if (failure case final failure?) return Future.error(failure);
    return super.getAll();
  }
}

/// 數有沒有人來讀、也能讓讀取失敗的閱讀統計資料。
class _ProbeReadRecordDao extends ReadRecordDao {
  _ProbeReadRecordDao(super.db);

  Object? failure;
  int reads = 0;

  @override
  Future<List<ReadRecord>> getAllShow() {
    reads++;
    if (failure case final failure?) return Future.error(failure);
    return super.getAllShow();
  }
}

/// 記下讀過哪幾本書的章名，也能讓讀取停住或失敗。
class _ProbeChapterDao extends ChapterDao {
  _ProbeChapterDao(super.db);

  final titleReads = <String>[];
  Object? failure;
  Future<void>? hold;

  @override
  Future<List<String>> titlesByBook(String bookUrl) async {
    // 暫停回覆時保留已查到的那一版，才測得到途中又換目錄的情況。
    final titles = await super.titlesByBook(bookUrl);
    titleReads.add(bookUrl);
    await hold;
    if (failure case final failure?) throw failure;
    return titles;
  }
}

/// 照常監看，能延後回覆或在監看中途回報一次錯誤。
class _ProbeHighlightDao extends HighlightDao {
  _ProbeHighlightDao(super.db);

  Future<void>? hold;
  late void Function() fail;
  int watches = 0;

  @override
  Stream<List<Highlight>> watchAll() => Stream.multi((out) {
    watches++;
    final sub = super.watchAll().listen((list) async {
      await hold;
      out.add(list);
    }, onError: out.addError);
    fail = () => out.addError(StateError('模擬讀取標註失敗'));
    out.onCancel = sub.cancel;
  });
}

/// 《夜雨聽書》讀過 1234 秒。
Future<void> recordReading(WidgetTester tester) => tester.runAsync(
  () => GetIt.instance<ReadRecordDao>().upsert(
    ReadRecord(
      id: 1,
      bookName: '夜雨聽書',
      readTime: 1234,
      lastRead: DateTime.now().millisecondsSinceEpoch,
    ),
  ),
);

void main() {
  late AppDatabase db;
  late _ProbeBookmarkDao dao;
  late _ProbeHighlightDao highlightDao;
  late _ProbeReadRecordDao readRecordDao;
  late _ProbeChapterDao chapterDao;

  setUp(() async {
    await GetIt.instance.reset();
    SharedPreferences.setMockInitialValues({});
    GetIt.instance.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
    db = AppDatabase.forTesting(NativeDatabase.memory());
    dao = _ProbeBookmarkDao(db);
    GetIt.instance.registerSingleton<BookmarkDao>(dao);
    highlightDao = _ProbeHighlightDao(db);
    GetIt.instance.registerSingleton<HighlightDao>(highlightDao);
    readRecordDao = _ProbeReadRecordDao(db);
    GetIt.instance.registerSingleton<ReadRecordDao>(readRecordDao);
    GetIt.instance.registerSingleton<BookDao>(_HoldBookRead(db));
    GetIt.instance.registerSingleton<ChapterDao>(
      chapterDao = _ProbeChapterDao(db),
    );
  });

  tearDown(() async {
    await db.close();
    await GetIt.instance.reset();
  });

  Bookmark mark(
    int id,
    String book, {
    int chapter = 0,
    int offset = 0,
    String excerpt = '',
  }) => Bookmark(
    id: id,
    bookName: book,
    bookAuthor: '作者',
    chapterIndex: chapter,
    chapterTitle: '第${chapter + 1}章',
    charOffset: offset,
    excerpt: excerpt,
  );

  /// 資料庫在真的非同步裡回覆，一段一段推進（提示列與資料庫的監看讓
  /// `pumpAndSettle` 等不完）。
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  /// 拆掉頁面；取消資料庫監看留下的計時器、提示列都跑完。
  Future<void> closePage(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 10));
  }

  Highlight highlight(
    int id,
    String book, {
    int chapter = 0,
    int offset = 0,
    String quote = '',
  }) => Highlight(
    id: id,
    bookName: book,
    bookAuthor: '作者',
    chapterIndex: chapter,
    chapterTitle: '第${chapter + 1}章',
    charOffset: offset,
    quote: quote,
  );

  Future<void> pumpPage(
    WidgetTester tester,
    List<Bookmark> items, {
    List<Highlight> highlights = const [],
    String? tab = '書籤',
  }) async {
    await tester.runAsync(() async {
      await dao.upsertAll(items);
      await highlightDao.upsertAll(highlights);
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        navigatorObservers: [appRouteObserver],
        home: const BookmarksPage(),
      ),
    );
    await settle(tester);
    // 打開時在「統計」；要看的分段先點過去。
    if (tab != null) {
      await tester.tap(find.text(tab));
      await settle(tester);
    }
  }

  testWidgets('one group per book, the book bookmarked most recently first; '
      'bookmarks in reading order within a book', (tester) async {
    await pumpPage(tester, [
      mark(1, '夜雨聽書', chapter: 3, excerpt: '後面的一句'),
      mark(2, '夜雨聽書', chapter: 1, excerpt: '前面的一句'),
      mark(3, '松煙墨', excerpt: '另一本書'),
    ]);

    expect(dao.reads, 0);
    expect(dao.watches, 1);
    double top(String text) => tester.getTopLeft(find.text(text)).dy;
    expect(top('松煙墨'), lessThan(top('夜雨聽書')));
    expect(top('前面的一句'), lessThan(top('後面的一句')));
    expect(find.text('第2章'), findsOneWidget);
    await closePage(tester);
  });

  testWidgets('停留在書籤時收到另一本書的書籤，不用重進頁面', (tester) async {
    await pumpPage(tester, [mark(1, '舊書', excerpt: '舊句')]);
    await tester.runAsync(() => dao.upsertAll([mark(2, '新書', excerpt: '新句')]));
    await settle(tester);
    expect(find.text('新句'), findsOneWidget);
    expect(find.text('舊句'), findsOneWidget);
    expect(dao.reads, 0);
    expect(dao.watches, 1);
    await closePage(tester);
  });

  testWidgets('幾十本書、上百筆書籤時，書一次查完，只轉畫面附近的摘錄', (tester) async {
    var excerpts = 0;
    dao.onExcerptRead = () => excerpts++;
    final books = GetIt.instance<BookDao>() as _HoldBookRead;
    Book book(int i, {int readAt = 0}) => Book(
      bookUrl: 'https://s.example/$i',
      name: '書$i',
      author: '作者',
      isInBookshelf: true,
      durChapterTime: readAt,
    );
    await tester.runAsync(
      () => db.transaction(() async {
        for (var i = 0; i < 40; i++) {
          await db.bookDao.upsert(book(i));
        }
      }),
    );
    await pumpPage(tester, [
      for (var i = 1; i <= 400; i++)
        mark(i, '書${i % 40}', chapter: i, excerpt: '摘錄$i'),
    ]);
    expect(find.text('摘錄40'), findsOneWidget);
    expect(books.reads, 1);
    expect(excerpts, lessThan(60));

    // 刪一筆只重畫看得到的；別本書存了進度也只再查一次書。
    excerpts = 0;
    await tester.runAsync(() => dao.deleteByIds([1]));
    await settle(tester);
    expect(excerpts, lessThan(60));
    books.reads = 0;
    await tester.runAsync(() => db.bookDao.upsert(book(3, readAt: 5)));
    await settle(tester);
    expect(books.reads, 1);
    await closePage(tester);
  });

  testWidgets('swiping deletes a bookmark and「復原」brings it back', (
    tester,
  ) async {
    await pumpPage(tester, [mark(1, '夜雨聽書', excerpt: '燈下的字句')]);

    await tester.drag(find.text('燈下的字句'), const Offset(-500, 0));
    await settle(tester);
    expect(await tester.runAsync(dao.getAll), isEmpty);
    expect(find.text('沒有書籤'), findsOneWidget);

    await tester.tap(find.text('復原'));
    await settle(tester);
    expect((await tester.runAsync(dao.getAll))!.single.id, 1);
    expect(find.text('燈下的字句'), findsOneWidget);
    await closePage(tester);
  });

  testWidgets('刪除書籤沒寫進去時說明原因，那一筆留著，不說已刪除', (tester) async {
    await pumpPage(tester, [mark(1, '夜雨聽書', excerpt: '燈下的字句')]);
    dao.deleteFailure = const FileSystemException('壞了');

    await tester.drag(find.text('燈下的字句'), const Offset(-500, 0));
    await settle(tester);

    expect(find.text('已刪除書籤'), findsNothing);
    expect(find.textContaining('刪除書籤失敗'), findsOneWidget);
    expect(find.text('燈下的字句'), findsOneWidget);

    dao.deleteFailure = null;
    await tester.drag(find.text('燈下的字句'), const Offset(-500, 0));
    await settle(tester);
    expect(find.text('已刪除書籤'), findsOneWidget);
    expect(await tester.runAsync(dao.getAll), isEmpty);
    await closePage(tester);
  });

  for (final (tab, row) in [('書籤', '燈下的字句'), ('統計', '夜雨聽書')]) {
    testWidgets('在「$tab」連點同一列兩下只開一次', (tester) async {
      await recordReading(tester);
      await pumpPage(tester, [
        mark(1, '夜雨聽書', excerpt: '燈下的字句'),
      ], tab: tab == '統計' ? null : tab);
      final books = GetIt.instance<BookDao>() as _HoldBookRead;
      // 還在找書、還沒換頁：這時第二下照樣點得到。
      books.allow = Completer<void>().future;
      books.held = 0;

      await tester.tap(find.text(row));
      await settle(tester);
      await tester.tap(find.text(row));
      await settle(tester);

      expect(books.held, 1);
      await closePage(tester);
    });
  }

  testWidgets('the 標註 tab lists highlights per book in reading order', (
    tester,
  ) async {
    await pumpPage(
      tester,
      [mark(1, '夜雨聽書', excerpt: '書籤那一句')],
      highlights: [
        highlight(10, '夜雨聽書', chapter: 2, quote: '後面畫的字'),
        highlight(11, '夜雨聽書', chapter: 0, quote: '前面畫的字'),
      ],
    );
    expect(find.text('閱讀紀錄'), findsOneWidget);
    expect(find.text('書籤那一句'), findsOneWidget);
    expect(find.text('前面畫的字'), findsNothing);

    await tester.tap(find.text('標註'));
    await settle(tester);
    double top(String text) => tester.getTopLeft(find.text(text)).dy;
    expect(find.text('書籤那一句'), findsNothing);
    expect(top('前面畫的字'), lessThan(top('後面畫的字')));
    expect(find.byTooltip('匯出書籤與標註'), findsOneWidget);
    await closePage(tester);
  });

  testWidgets('只有書籤、沒有標註時也能匯出', (tester) async {
    await pumpPage(tester, [mark(1, '夜雨聽書', excerpt: '燈下的字句')]);
    final button = tester.widget<GlassIconButton>(find.byType(GlassIconButton));
    expect(button.onPressed, isNotNull);
    expect(find.byTooltip('匯出書籤與標註'), findsOneWidget);
    await closePage(tester);
  });

  testWidgets('打開時在「統計」，分段照統計、書籤、標註排', (tester) async {
    await pumpPage(tester, const [], tab: null);
    expect(find.text('沒有閱讀紀錄'), findsOneWidget);
    double left(String text) => tester.getTopLeft(find.text(text)).dx;
    expect(left('統計'), lessThan(left('書籤')));
    expect(left('書籤'), lessThan(left('標註')));
    await closePage(tester);
  });

  testWidgets('切回「統計」先畫上一次的統計，不閃載入圈', (tester) async {
    await recordReading(tester);
    await pumpPage(tester, const [], tab: null);
    expect(find.text('夜雨聽書'), findsOneWidget);

    await tester.tap(find.text('書籤'));
    await settle(tester);
    await tester.tap(find.text('統計'));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('夜雨聽書'), findsOneWidget);
    await settle(tester);
    await closePage(tester);
  });

  testWidgets('swiping deletes a highlight and「復原」brings it back', (
    tester,
  ) async {
    await pumpPage(
      tester,
      const [],
      highlights: [highlight(10, '夜雨聽書', quote: '燈下畫的字')],
    );
    await tester.tap(find.text('標註'));
    await settle(tester);

    await tester.drag(find.text('燈下畫的字'), const Offset(-500, 0));
    await settle(tester);
    expect(await tester.runAsync(highlightDao.getAll), isEmpty);
    expect(find.text('沒有標註'), findsOneWidget);

    await tester.tap(find.text('復原'));
    await settle(tester);
    expect((await tester.runAsync(highlightDao.getAll))!.single.id, 10);
    expect(find.text('燈下畫的字'), findsOneWidget);
    await closePage(tester);
  });

  /// 從「我的」點進來那樣：一個按鈕推 [BookmarksPage.open]。
  Future<void> openBookmarks(WidgetTester tester) async {
    await pumpOpener(
      tester,
      (context) => BookmarksPage.open(context),
      label: '打開',
      theme: buildAppTheme(AppStyle.paper, Brightness.light),
    );
    await tester.tap(find.text('打開'));
  }

  /// 資料庫在真的非同步裡回覆；換頁動畫走的是假時間，兩邊各推一小步。
  Future<void> step(WidgetTester tester, [int millis = 16]) async {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(Duration(milliseconds: millis));
  }

  /// 讀好、骨架換場播完（一格建一列、再 0.6 秒換場）：[shown] 出現、骨架
  /// 不在了。
  Future<void> untilShown(WidgetTester tester, Finder shown) async {
    for (var i = 0; i < 100; i++) {
      await step(tester, 100);
      if (shown.evaluate().isNotEmpty &&
          find.byType(SkeletonShapes).evaluate().isEmpty) {
        return;
      }
    }
  }

  testWidgets('來回切換不重讀沒變的統計，停在別頁時有新紀錄仍會更新', (tester) async {
    await recordReading(tester);
    await pumpPage(tester, const [], tab: null);
    final initial = readRecordDao.reads;
    expect(initial, greaterThan(0));
    for (final label in ['書籤', '統計', '標註', '統計']) {
      await tester.tap(find.text(label));
      await settle(tester);
    }
    expect(readRecordDao.reads, initial);
    await tester.tap(find.text('書籤'));
    await settle(tester);
    await tester.runAsync(
      () => readRecordDao.upsert(
        ReadRecord(
          id: 2,
          bookName: '街口微雨',
          readTime: 300,
          lastRead: DateTime.now().millisecondsSinceEpoch,
        ),
      ),
    );
    await settle(tester);
    expect(readRecordDao.reads, initial);
    await tester.tap(find.text('統計'));
    await untilShown(tester, find.text('街口微雨'));
    expect(readRecordDao.reads, initial + 1);
    await tester.tap(find.text('書籤'));
    await settle(tester);
    await tester.runAsync(
      () => db
          .into(db.readDays)
          .insert(
            ReadDay(
              bookName: '街口微雨',
              day: ReadRecordDao.dayKey(DateTime.now()),
              seconds: 180,
            ),
          ),
    );
    await tester.tap(find.text('統計'));
    await settle(tester);
    expect(readRecordDao.reads, initial + 2);
    expect(find.text('3 分鐘', findRichText: true), findsNWidgets(2));
    await closePage(tester);
  });

  testWidgets('從統計開書後返回，顯示剛讀過的書，蓋著統計時不用反覆讀', (tester) async {
    await recordReading(tester);
    await pumpPage(tester, const [], tab: null);
    final initial = readRecordDao.reads;
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    final route = MaterialPageRoute<void>(
      builder: (_) => const Scaffold(body: Text('閱讀中')),
    );
    final popped = navigator.push(route);
    await settle(tester);
    for (final seconds in [120, 300]) {
      await tester.runAsync(
        () => readRecordDao.upsert(
          ReadRecord(
            id: 2,
            bookName: '街口微雨',
            readTime: seconds,
            lastRead: DateTime.now().millisecondsSinceEpoch,
          ),
        ),
      );
      await settle(tester);
      expect(readRecordDao.reads, initial);
    }
    navigator.pop();
    await settle(tester);
    await popped;
    expect(find.text('街口微雨'), findsOneWidget);
    expect(find.text('5 分鐘'), findsOneWidget);
    expect(readRecordDao.reads, initial + 1);
    await closePage(tester);
  });

  testWidgets('切回統計只建立畫面附近的列，仍能捲到最後一本', (tester) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await tester.runAsync(
      () => db.transaction(() async {
        for (var i = 0; i < 200; i++) {
          await readRecordDao.upsert(
            ReadRecord(
              id: i + 1,
              bookName: '測試書$i',
              readTime: 60,
              lastRead: now - i,
            ),
          );
        }
      }),
    );
    await pumpPage(tester, const []);
    await tester.tap(find.text('統計'));
    await tester.pump();
    expect(find.text('測試書0'), findsOneWidget);
    expect(find.text('測試書199', skipOffstage: false), findsNothing);
    await settle(tester);
    expect(find.text('測試書199', skipOffstage: false), findsNothing);
    await tester.scrollUntilVisible(
      find.text('測試書199'),
      600,
      scrollable: find
          .descendant(
            of: find.byType(GroupedListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(find.text('測試書199'), findsOneWidget);
    await closePage(tester);
  });

  testWidgets('展開舊紀錄捲到底後往返三個分頁，各自停在原本的位置', (tester) async {
    await recordReading(tester);
    final now = DateTime.now();
    final old = DateTime(now.year, now.month, now.day - 8, 12);
    await tester.runAsync(
      () => db.transaction(() async {
        for (var i = 0; i < 80; i++) {
          await readRecordDao.upsert(
            ReadRecord(
              id: i + 2,
              bookName: '舊書$i',
              readTime: 60,
              lastRead: old.millisecondsSinceEpoch - i,
            ),
          );
        }
        await dao.upsertAll([
          for (var i = 0; i < 80; i++)
            mark(i + 1, '書名', chapter: i, excerpt: '書籤摘錄$i'),
        ]);
        await highlightDao.upsertAll([highlight(1, '書名', quote: '一段標註')]);
      }),
    );
    await openBookmarks(tester);
    await untilShown(tester, find.text('1 週前'));
    expect(find.text('舊書0', skipOffstage: false), findsNothing);
    expect(find.text('書籤摘錄0', skipOffstage: false), findsNothing);
    await tester.tap(find.text('1 週前'));
    await settle(tester);
    expect(find.text('舊書0'), findsOneWidget);
    expect(find.text('舊書79', skipOffstage: false), findsNothing);
    Future<double> last(String title) async {
      final row = find.text(title);
      await tester.scrollUntilVisible(
        row,
        500,
        scrollable: find
            .descendant(
              of: find.byType(GroupedListView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await settle(tester);
      return tester.getCenter(row).dy;
    }

    Future<void> select(String label) async {
      await tester.tap(find.text(label));
      await settle(tester);
    }

    final bookY = await last('舊書79');
    await select('書籤');
    final markY = await last('書籤摘錄79');
    await select('標註');
    expect(find.text('一段標註'), findsOneWidget);
    await select('統計');
    expect(find.text('舊書79'), findsOneWidget);
    expect(tester.getCenter(find.text('舊書79')).dy, bookY);
    await select('書籤');
    expect(find.text('書籤摘錄79'), findsOneWidget);
    expect(tester.getCenter(find.text('書籤摘錄79')).dy, markY);
    await closePage(tester);
  });

  testWidgets('舊紀錄的收展留到離開整頁，切去書籤再回來仍展開', (tester) async {
    await recordReading(tester);
    final now = DateTime.now();
    await tester.runAsync(
      () => readRecordDao.upsert(
        ReadRecord(
          id: 2,
          bookName: '島上來信',
          readTime: 900,
          lastRead: DateTime(
            now.year,
            now.month,
            now.day - 8,
          ).millisecondsSinceEpoch,
        ),
      ),
    );
    await pumpPage(tester, const [], tab: null);
    expect(find.text('島上來信'), findsNothing);
    for (final label in ['1 週前', '書籤', '統計']) {
      await tester.tap(find.text(label));
      await settle(tester);
    }
    expect(find.text('島上來信'), findsOneWidget);
    await closePage(tester);
    await pumpPage(tester, const [], tab: null);
    expect(find.text('島上來信'), findsNothing);
    expect(find.text('1 週前'), findsOneWidget);
    await closePage(tester);
  });

  testWidgets('點下去下一幀頁面就推上來，先畫骨架，不轉圈', (tester) async {
    await openBookmarks(tester);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));

    expect(find.byType(BookmarksPage), findsOneWidget);
    expect(find.text('閱讀紀錄'), findsOneWidget);
    expect(find.text('統計'), findsOneWidget);
    expect(find.byType(SkeletonShapes), findsWidgets);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await settle(tester);
    await closePage(tester);
  });

  testWidgets('換頁動畫播完才開始讀；讀好照骨架換場換成統計', (tester) async {
    await recordReading(tester);
    await openBookmarks(tester);
    // 換頁動畫還在播：資料庫沒人讀，畫面是骨架。
    for (var i = 0; i < 4; i++) {
      await step(tester, 50);
      expect(find.byType(CircularProgressIndicator), findsNothing);
    }
    expect(readRecordDao.reads, 0);
    expect(dao.reads, 0);
    expect(dao.watches, 0);
    expect(find.text('夜雨聽書'), findsNothing);

    await untilShown(tester, find.text('夜雨聽書'));
    expect(readRecordDao.reads, greaterThan(0));
    expect(find.text('夜雨聽書'), findsOneWidget);
    expect(find.byType(SkeletonShapes), findsNothing);
    await closePage(tester);
  });

  for (final (scale, count) in [(1.0, 1), (2.0, 80)]) {
    testWidgets('推入閱讀紀錄時只有舊書，第一組直接展開也能收起（字級 $scale 倍）', (tester) async {
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final now = DateTime.now();
      final old = DateTime(now.year, now.month, now.day - 8, 12);
      await tester.runAsync(
        () => db.transaction(() async {
          for (var i = 0; i < count; i++) {
            await readRecordDao.upsert(
              ReadRecord(
                bookName: '舊書$i',
                readTime: 1234,
                lastRead: old.millisecondsSinceEpoch - i,
              ),
            );
          }
        }),
      );

      await openBookmarks(tester);
      await untilShown(tester, find.text('舊書0'));
      expect(tester.takeException(), isNull);
      expect(readRecordDao.reads, 1);
      expect(find.byType(SkeletonShapes), findsNothing);
      expect(find.text('舊書0').hitTestable(), findsOneWidget);
      if (count > 1) {
        expect(find.text('舊書${count - 1}', skipOffstage: false), findsNothing);
      }
      await tester.tap(find.text('1 週前'));
      await settle(tester);
      expect(find.text('舊書0'), findsNothing);
      expect(find.text('$count 本'), findsOneWidget);
      await closePage(tester);
    });
  }

  testWidgets('什麼紀錄都沒有時，骨架換成「沒有閱讀紀錄」，不停在骨架', (tester) async {
    await openBookmarks(tester);
    await untilShown(tester, find.text('沒有閱讀紀錄'));

    expect(find.text('沒有閱讀紀錄'), findsOneWidget);
    expect(find.byType(SkeletonShapes), findsNothing);
    await closePage(tester);
  });

  testWidgets('統計讀不出來時顯示載入失敗與「重試」，重試後讀到', (tester) async {
    await recordReading(tester);
    readRecordDao.failure = StateError('壞了');
    await openBookmarks(tester);
    await untilShown(tester, find.text('閱讀統計載入失敗'));

    expect(find.text('閱讀統計載入失敗'), findsOneWidget);
    expect(find.byType(SkeletonShapes), findsNothing);

    readRecordDao.failure = null;
    await tester.tap(find.text('重試'));
    await settle(tester);
    expect(find.text('閱讀統計載入失敗'), findsNothing);
    expect(find.text('夜雨聽書'), findsOneWidget);
    await closePage(tester);
  });

  testWidgets('書籤讀不出來時顯示載入失敗與「重試」，重試後讀到', (tester) async {
    await tester.runAsync(
      () => dao.upsertAll([mark(1, '夜雨聽書', excerpt: '燈下的字句')]),
    );
    dao.failure = StateError('壞了');
    await openBookmarks(tester);
    await settle(tester);
    await tester.tap(find.text('書籤'));
    await settle(tester);

    expect(find.text('書籤與標註載入失敗'), findsOneWidget);
    expect(find.byType(SkeletonShapes), findsNothing);

    dao.failure = null;
    await tester.tap(find.text('重試'));
    await settle(tester);
    expect(find.text('書籤與標註載入失敗'), findsNothing);
    expect(find.text('燈下的字句'), findsOneWidget);
    await closePage(tester);
  });
  testWidgets('先刪書籤再刪標註：點分頁時書籤的復原收起，標註的照常復原', (tester) async {
    await pumpPage(
      tester,
      [mark(1, '夜雨聽書', excerpt: '書籤那一句')],
      highlights: [highlight(10, '夜雨聽書', quote: '燈下畫的字')],
    );
    await tester.drag(find.text('書籤那一句'), const Offset(-500, 0));
    await settle(tester);
    expect(await tester.runAsync(dao.getAll), isEmpty);
    await tester.tap(find.text('標註'));
    await settle(tester);
    await tester.drag(find.text('燈下畫的字'), const Offset(-500, 0));
    await settle(tester);
    expect(await tester.runAsync(highlightDao.getAll), isEmpty);
    expect(find.text('已刪除書籤'), findsNothing, reason: '點「標註」分頁時已收起');
    expect(find.text('已刪除標註'), findsOneWidget);
    await tester.tap(find.text('復原'));
    await settle(tester);
    expect((await tester.runAsync(highlightDao.getAll))!.single.id, 10);
    expect(await tester.runAsync(dao.getAll), isEmpty);
    await closePage(tester);
  });

  testWidgets('匯出失敗時提示原因，不是沒有反應', (tester) async {
    // 匯出資料夾的位置被一個檔案占住，寫不出匯出檔。
    final temporary = await PathProviderPlatform.instance.getTemporaryPath();
    final blocker = File('$temporary/exports')..writeAsStringSync('');
    addTearDown(blocker.deleteSync);
    await pumpPage(tester, [mark(1, '夜雨聽書', excerpt: '燈下的字句')]);
    final logged = <String>[];
    AppLog.delegate = (message, _, _, isError) {
      if (isError) logged.add(message);
    };
    addTearDown(() => AppLog.delegate = null);

    await tester.tap(find.byTooltip('匯出書籤與標註'));
    final notice = find.text('匯出失敗：讀寫檔案失敗');
    await pumpUntil(
      tester,
      () => notice.evaluate().isNotEmpty,
      what: '匯出失敗的提示',
    );

    expect(tester.takeException(), isNull);
    expect(notice, findsOneWidget);
    expect(logged, [startsWith('匯出失敗')]);
    await closePage(tester);
  });

  group('每本書的目錄', () {
    late Map<String, Book> books;
    final shared = <String>[];
    final files = <File>[];

    setUp(() async {
      final temporary = await PathProviderPlatform.instance.getTemporaryPath();
      final exports = File('$temporary/exports/夜讀書籤與標註.md');
      if (exports.existsSync()) exports.deleteSync();
      shared.clear();
      files.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('dev.fluttercommunity.plus/share'),
            (call) async {
              final paths = (call.arguments as Map)['paths'] as List;
              final file = File(paths.single as String);
              files.add(file);
              shared.add(file.readAsStringSync());
              return 'dev.fluttercommunity.plus/share/unavailable';
            },
          );
    });

    BookChapter chapter(String book, int index, int number) => BookChapter(
      url: 'https://a.test/$book/$number',
      bookUrl: 'https://a.test/$book',
      title: '第$number章',
      index: index,
    );

    /// 《夜航》《孤帆》《遠燈》各三章，第 1、3 章有書籤；《夜航》的第 1、3
    /// 章另有標註。
    Future<void> open(WidgetTester tester, {String? tab = '書籤'}) async {
      books = {};
      await tester.runAsync(() async {
        for (final name in ['夜航', '孤帆', '遠燈']) {
          final book = books[name] = Book(
            bookUrl: 'https://a.test/$name',
            name: name,
            author: '作者',
            isInBookshelf: true,
            totalChapterNum: 3,
          );
          await db.bookDao.upsert(book);
          await db.chapterDao.insertChapters([
            for (var i = 0; i < 3; i++) chapter(name, i, i + 1),
          ]);
        }
      });
      await pumpPage(
        tester,
        [
          mark(5, '夜航', excerpt: '夜航首'),
          mark(6, '夜航', chapter: 2, excerpt: '夜航末'),
          mark(3, '孤帆', excerpt: '孤帆首'),
          mark(4, '孤帆', chapter: 2, excerpt: '孤帆末'),
          mark(1, '遠燈', excerpt: '遠燈首'),
          mark(2, '遠燈', chapter: 2, excerpt: '遠燈末'),
        ],
        highlights: [
          highlight(11, '夜航', quote: '夜航首句'),
          highlight(12, '夜航', chapter: 2, quote: '夜航末句'),
        ],
        tab: tab,
      );
    }

    bool canExport(WidgetTester tester) =>
        tester
            .widget<GlassIconButton>(
              find.ancestor(
                of: find.byTooltip('匯出書籤與標註'),
                matching: find.byType(GlassIconButton),
              ),
            )
            .onPressed !=
        null;

    /// 等第 [count] 份交給分享選單，再把畫面推完，多交的也會出現。匯出真的會
    /// 寫檔，寫多久看磁碟，不照固定時間等。
    Future<void> untilShared(WidgetTester tester, [int count = 1]) async {
      await pumpUntil(
        tester,
        () => shared.length >= count,
        what: '第 $count 份匯出交給分享選單',
      );
      await settle(tester);
    }

    /// 只按一次，直接檢查交給分享選單的那一份檔案。
    Future<String> exported(WidgetTester tester) async {
      await tester.tap(find.byTooltip('匯出書籤與標註'));
      await untilShared(tester);
      return shared.single;
    }

    Future<void Function()> holdExport(WidgetTester tester) async {
      final old = PathProviderPlatform.instance;
      final delayed = _DelayedTemporaryPath();
      PathProviderPlatform.instance = delayed;
      try {
        await tester.tap(find.byTooltip('匯出書籤與標註'));
        await settle(tester);
        expect(delayed.requested, isTrue);
        expect(shared, isEmpty);
        return () => delayed.allow.complete(old.getTemporaryPath());
      } finally {
        PathProviderPlatform.instance = old;
      }
    }

    Future<NavigatorState> openReader(WidgetTester tester) async {
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      unawaited(
        navigator.push(
          MaterialPageRoute<void>(builder: (_) => const Text('閱讀頁')),
        ),
      );
      await settle(tester);
      expect(find.text('閱讀頁'), findsOneWidget);
      return navigator;
    }

    bool inOrder(WidgetTester tester, String first, String second) =>
        tester.getTopLeft(find.text(first)).dy <
        tester.getTopLeft(find.text(second)).dy;

    Future<void> reverse(WidgetTester tester, String name) => tester.runAsync(
      () => BookTocReverser(
        bookDao: db.bookDao,
        chapterDao: db.chapterDao,
        bookmarkDao: db.bookmarkDao,
        highlightDao: db.highlightDao,
      ).setReversed(books[name]!, true),
    );

    testWidgets('反轉目錄後，書籤與標註照新的章序排，別本書不重讀', (tester) async {
      await open(tester);
      expect(inOrder(tester, '夜航首', '夜航末'), isTrue);
      chapterDao.titleReads.clear();
      await reverse(tester, '夜航');
      await settle(tester);
      expect(inOrder(tester, '夜航末', '夜航首'), isTrue);
      expect(inOrder(tester, '孤帆首', '孤帆末'), isTrue);
      expect(chapterDao.titleReads, [books['夜航']!.bookUrl]);
      await tester.tap(find.text('標註'));
      await settle(tester);
      expect(inOrder(tester, '夜航末句', '夜航首句'), isTrue);

      // 再反轉另一本：上一本已經是新的，不再讀。
      chapterDao.titleReads.clear();
      await reverse(tester, '孤帆');
      await settle(tester);
      expect(chapterDao.titleReads, [books['孤帆']!.bookUrl]);
      await closePage(tester);
    });

    Future<void> replace(WidgetTester tester, String name) => tester.runAsync(
      () => db.chapterDao.replaceByBook(books[name]!.bookUrl, [
        for (final (i, number) in [3, 2, 1].indexed) chapter(name, i, number),
      ]),
    );

    testWidgets('檢查更新把章節換了順序、章數沒變，也照新的排', (tester) async {
      await open(tester);
      for (final name in ['夜航', '遠燈']) {
        chapterDao.titleReads.clear();
        await replace(tester, name);
        await settle(tester);
        expect(inOrder(tester, '$name末', '$name首'), isTrue);
        expect(chapterDao.titleReads, [books[name]!.bookUrl]);
      }
      expect(inOrder(tester, '孤帆首', '孤帆末'), isTrue);
      await closePage(tester);
    });

    testWidgets('原本沒有目錄的書，抓到目錄後照目錄排', (tester) async {
      await open(tester);
      final name = books['孤帆']!;
      await tester.runAsync(() => db.chapterDao.deleteByBook(name.bookUrl));
      await settle(tester);
      expect(inOrder(tester, '孤帆首', '孤帆末'), isTrue);
      await tester.runAsync(
        () => db.chapterDao.insertChaptersIfNone(name.bookUrl, [
          for (final (i, number) in [3, 2, 1].indexed) chapter('孤帆', i, number),
        ]),
      );
      await settle(tester);
      expect(inOrder(tester, '孤帆末', '孤帆首'), isTrue);
      await closePage(tester);
    });

    testWidgets('讀書時一直寫進度，沒換目錄就不重讀章名', (tester) async {
      await open(tester);
      chapterDao.titleReads.clear();
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(
          () => db.bookDao.writeFields(
            books['遠燈']!,
            BooksCompanion(charOffset: Value(i)),
          ),
        );
        await settle(tester);
      }
      await tester.runAsync(
        () => db.chapterDao.updateFetchedChapter(
          chapter('夜航', 0, 1)..wordCount = '123',
        ),
      );
      await settle(tester);
      expect(chapterDao.titleReads, isEmpty);
      await closePage(tester);
    });

    testWidgets('閱讀頁蓋著時不讀，回來才照新的章序排', (tester) async {
      await open(tester);
      chapterDao.titleReads.clear();
      final navigator = await openReader(tester);
      await reverse(tester, '夜航');
      await settle(tester);
      expect(chapterDao.titleReads, isEmpty);
      navigator.pop();
      await settle(tester);
      expect(inOrder(tester, '夜航末', '夜航首'), isTrue);
      await closePage(tester);
    });

    testWidgets('抓正文補齊章名後，清單與第一次匯出都跟重開一致', (tester) async {
      final book = Book(
        bookUrl: 'https://a.test/夜航',
        name: '夜航',
        author: '作者',
        isInBookshelf: true,
      );
      await tester.runAsync(() async {
        await db.bookDao.upsert(book);
        await db.chapterDao.insertChapters([
          chapter('夜航', 0, 1)..title = '序幕',
          chapter('夜航', 1, 2)..title = '岸邊',
          chapter('夜航', 2, 3)..title = '未命名',
          chapter('孤帆', 0, 1),
        ]);
      });
      await pumpPage(tester, [
        mark(1, '夜航', excerpt: '月色').copyWith(chapterTitle: '渡口'),
        mark(2, '夜航', chapter: 1, excerpt: '白帆').copyWith(chapterTitle: '岸邊'),
      ]);
      expect(inOrder(tester, '月色', '白帆'), isTrue);
      chapterDao.titleReads.clear();
      await tester.runAsync(
        () => db.chapterDao.updateFetchedChapter(
          chapter('夜航', 2, 3)..title = '渡口',
        ),
      );
      await settle(tester);
      expect(inOrder(tester, '白帆', '月色'), isTrue);
      expect(chapterDao.titleReads, [book.bookUrl]);
      final text = await exported(tester);
      expect(text, stringContainsInOrder(['> 白帆', '> 月色']));
      await closePage(tester);
      await pumpPage(tester, const []);
      expect(inOrder(tester, '白帆', '月色'), isTrue);
      await closePage(tester);
    });

    testWidgets('反轉後新目錄還在讀，第一次匯出等新章序且只分享一次', (tester) async {
      await open(tester);
      final hold = Completer<void>();
      chapterDao.titleReads.clear();
      chapterDao.hold = hold.future;
      await reverse(tester, '夜航');
      await settle(tester);
      expect(chapterDao.titleReads, contains(books['夜航']!.bookUrl));
      await tester.tap(find.byTooltip('匯出書籤與標註'));
      await settle(tester);
      final premature = shared.isNotEmpty;
      hold.complete();
      await untilShared(tester);
      expect(premature, isFalse);
      expect(inOrder(tester, '夜航末', '夜航首'), isTrue);
      expect(
        shared.single,
        stringContainsInOrder(['> 夜航末\n', '> 夜航末句', '> 夜航首\n', '> 夜航首句']),
      );
      await closePage(tester);
    });

    testWidgets('首次匯出時書籤已到、標註稍晚，按一次就等兩份一起分享', (tester) async {
      final hold = Completer<void>();
      highlightDao.hold = hold.future;
      await open(tester, tab: null);
      final enabled = canExport(tester);
      await tester.tap(find.byTooltip('匯出書籤與標註'));
      await settle(tester);
      final premature = shared.isNotEmpty;
      hold.complete();
      await untilShared(tester);
      expect(premature, isFalse);
      expect(enabled, isTrue);
      expect(shared.single, contains('> 孤帆末'));
      expect(shared.single, contains('> 夜航首句'));
      await closePage(tester);
    });

    testWidgets('首次匯出時同一輪刪書籤又加標註，兩份都更新才分享', (tester) async {
      await open(tester);
      final hold = Completer<void>();
      highlightDao.hold = hold.future;
      await tester.runAsync(
        () => db.transaction(() async {
          await dao.deleteByIds([5]);
          await highlightDao.upsertAll([highlight(13, '孤帆', quote: '孤帆新句')]);
        }),
      );
      await settle(tester);
      await tester.tap(find.byTooltip('匯出書籤與標註'));
      await settle(tester);
      final premature = shared.isNotEmpty;
      hold.complete();
      await untilShared(tester);
      expect(premature, isFalse);
      expect(shared.single, contains('> 孤帆新句'));
      expect(shared.single, isNot(contains('> 夜航首\n')));
      expect(find.text('夜航首'), findsNothing);
      await closePage(tester);
    });

    testWidgets('讀目錄時標註監看失敗，保留重試，已刪書籤不能分享', (tester) async {
      final hold = Completer<void>();
      chapterDao.hold = hold.future;
      await open(tester);
      expect(chapterDao.titleReads, isNotEmpty);
      await tester.tap(find.byTooltip('匯出書籤與標註'));
      highlightDao.fail();
      await settle(tester);
      final before = find.text('重試').evaluate().length;
      hold.complete();
      await settle(tester);
      expect(before, 1);
      expect(find.text('重試'), findsOneWidget);
      await tester.runAsync(() => dao.deleteByIds([5]));
      await settle(tester);
      expect(find.text('夜航首'), findsNothing);
      expect(canExport(tester), isFalse);
      expect(shared, isEmpty);
      final retry = Completer<void>();
      highlightDao.hold = retry.future;
      await tester.tap(find.text('重試'));
      await settle(tester);
      expect(find.text('重新載入中…'), findsOneWidget);
      expect(dao.watches, 2);
      expect(highlightDao.watches, 2);
      await tester.tap(find.byTooltip('匯出書籤與標註'));
      await settle(tester);
      expect(shared, isEmpty);
      retry.complete();
      await untilShared(tester);
      expect(find.text('夜航首'), findsNothing);
      expect(find.text('夜航末'), findsOneWidget);
      expect(shared.single, isNot(contains('> 夜航首\n')));
      expect(shared.single, contains('> 夜航首句'));
      await closePage(tester);
    });

    testWidgets('等待匯出時按返回，退場途中到的目錄不能再分享', (tester) async {
      await open(tester, tab: null);
      await closePage(tester);
      final hold = Completer<void>();
      chapterDao.hold = hold.future;
      chapterDao.titleReads.clear();
      await openBookmarks(tester);
      await settle(tester);
      await tester.tap(find.text('書籤'));
      await settle(tester);
      expect(chapterDao.titleReads, isNotEmpty);
      await tester.tap(find.byTooltip('匯出書籤與標註'));
      await tester.pump();
      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      await tester.pump();
      hold.complete();
      for (var i = 0; i < 25; i++) {
        await step(tester, 2);
      }
      expect(find.byType(BookmarksPage), findsOneWidget);
      await settle(tester);
      expect(find.byType(BookmarksPage), findsNothing);
      expect(shared, isEmpty);
      await closePage(tester);
    });

    for (final tab in [null, '書籤']) {
      testWidgets('${tab ?? '統計'}匯出等背景核對，另一本書的檢查不取消分享', (tester) async {
        final other = Book(
          bookUrl: 'https://a.test/無書籤',
          name: '無書籤',
          author: '甲',
          isInBookshelf: true,
        );
        await tester.runAsync(() => db.bookDao.upsert(other));
        await open(tester, tab: tab);
        final release = await holdExport(tester);
        final bookDao = GetIt.instance<BookDao>() as _HoldBookRead;
        chapterDao.titleReads.clear();
        final check = Completer<void>();
        bookDao.allow = check.future;
        await tester.runAsync(
          () => db.bookDao.updateLastCheckTime(other.bookUrl, 98123),
        );
        await settle(tester);
        expect(bookDao.held, greaterThan(0));
        release();
        await settle(tester);
        expect(shared, isEmpty);
        check.complete();
        await untilShared(tester);
        expect(shared.single, contains('> 夜航首\n'));
        expect(shared.single, contains('> 夜航末句\n'));
        expect(shared.single, isNot(contains('無書籤')));
        expect(chapterDao.titleReads, isEmpty);
        await closePage(tester);
      });
    }

    testWidgets('再次匯出同名的檔案，分享已收到的那一份仍能讀到原內容', (tester) async {
      await pumpPage(tester, [mark(1, '夜航', excerpt: '首份書籤')]);
      final first = await exported(tester);
      await tester.runAsync(
        () => dao.upsertAll([mark(1, '夜航', excerpt: '更新後')]),
      );
      await settle(tester);
      await tester.tap(find.byTooltip('匯出書籤與標註'));
      await untilShared(tester, 2);
      expect(files, hasLength(2));
      expect(files.first.uri.pathSegments.last, '夜航_書籤與標註.md');
      expect(files.last.uri.pathSegments.last, '夜航_書籤與標註.md');
      expect(files.first.parent.path, isNot(files.last.parent.path));
      expect(files.first.readAsStringSync(), first);
      expect(files.last.readAsStringSync(), contains('> 更新後'));
      await closePage(tester);
    });

    testWidgets('準備匯出檔時按返回，離頁後不再分享', (tester) async {
      await tester.runAsync(
        () => dao.upsertAll([mark(1, '夜航', excerpt: '夜航首')]),
      );
      await openBookmarks(tester);
      await settle(tester);
      expect(canExport(tester), isTrue);
      final release = await holdExport(tester);
      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      await settle(tester);
      expect(find.byType(BookmarksPage), findsNothing);
      release();
      await settle(tester);
      expect(shared, isEmpty);
      await closePage(tester);
    });

    testWidgets('匯出等新目錄時切到閱讀頁，目錄回來不打斷閱讀', (tester) async {
      await open(tester);
      final hold = Completer<void>();
      chapterDao.titleReads.clear();
      chapterDao.hold = hold.future;
      await reverse(tester, '夜航');
      await settle(tester);
      expect(chapterDao.titleReads, [books['夜航']!.bookUrl]);
      expect(find.text('夜航首').hitTestable(), findsOneWidget);
      await tester.tap(find.byTooltip('匯出書籤與標註'));
      await settle(tester);
      expect(shared, isEmpty);
      final navigator = await openReader(tester);
      hold.complete();
      await settle(tester);
      expect(shared, isEmpty);
      navigator.pop();
      await settle(tester);
      expect(shared, isEmpty);
      expect(
        await exported(tester),
        stringContainsInOrder(['> 夜航末\n', '> 夜航首\n']),
      );
      await closePage(tester);
    });

    testWidgets('切到閱讀頁又回來可以立刻重按，前次匯出晚到不影響這一次', (tester) async {
      await pumpPage(tester, [mark(1, '夜航', excerpt: '夜航首')]);
      final first = await holdExport(tester);
      final navigator = await openReader(tester);
      navigator.pop();
      await settle(tester);
      final second = await holdExport(tester);
      first();
      await settle(tester);
      expect(shared, isEmpty);
      await tester.tap(find.byTooltip('匯出書籤與標註'));
      await settle(tester);
      expect(shared, isEmpty);
      second();
      await untilShared(tester);
      expect(shared.single, contains('> 夜航首'));
      await closePage(tester);
    });

    testWidgets('準備匯出檔時書籤已刪除，取消舊檔，重按只分享新清單', (tester) async {
      await open(tester);
      final release = await holdExport(tester);
      await tester.runAsync(() => dao.deleteByIds([5]));
      await settle(tester);
      expect(find.text('夜航首'), findsNothing);
      release();
      await settle(tester);
      expect(shared, isEmpty);
      final text = await exported(tester);
      expect(text, isNot(contains('> 夜航首\n')));
      expect(text, contains('> 夜航首句'));
      await closePage(tester);
    });

    testWidgets('在統計停著時反轉，匯出的檔照新的章序排', (tester) async {
      await open(tester, tab: null);
      await reverse(tester, '夜航');
      await settle(tester);
      expect(chapterDao.titleReads, isEmpty);
      final text = await exported(tester);
      expect(text, stringContainsInOrder(['> 夜航末', '> 夜航首']));
      expect(text, stringContainsInOrder(['> 孤帆首', '> 孤帆末']));
      await closePage(tester);
    });

    testWidgets('只看統計時不讀章名；切到清單才讀，之後來回切換不再讀', (tester) async {
      await open(tester, tab: null);
      expect(chapterDao.titleReads, isEmpty);
      expect(canExport(tester), isTrue, reason: '有書籤就能匯出，不必先讀目錄');
      expect(dao.watches, 1);
      expect(highlightDao.watches, 1);
      for (final tab in ['書籤', '標註', '統計', '書籤']) {
        await tester.tap(find.text(tab));
        await settle(tester);
      }
      expect(
        chapterDao.titleReads,
        unorderedEquals([for (final book in books.values) book.bookUrl]),
      );
      expect(inOrder(tester, '夜航首', '夜航末'), isTrue);
      await closePage(tester);
    });

    testWidgets('按匯出又馬上切到書籤，共用同一次讀取；兩邊都對', (tester) async {
      await open(tester, tab: null);
      await reverse(tester, '夜航');
      await settle(tester);
      final hold = Completer<void>();
      chapterDao.hold = hold.future;
      await tester.tap(find.byTooltip('匯出書籤與標註'));
      await tester.tap(find.text('書籤'));
      await settle(tester);
      expect(find.text('夜航首'), findsNothing, reason: '還沒對好目錄先不畫');
      expect(shared, isEmpty);
      hold.complete();
      await untilShared(tester);
      expect(inOrder(tester, '夜航末', '夜航首'), isTrue);
      expect(
        chapterDao.titleReads,
        unorderedEquals([for (final book in books.values) book.bookUrl]),
      );
      expect(
        shared.single,
        stringContainsInOrder(['> 夜航末\n', '> 夜航末句', '> 夜航首\n', '> 夜航首句']),
      );
      await closePage(tester);
    });

    testWidgets('首次匯出的途中又換目錄，等新的章序再分享，只重查那一本', (tester) async {
      await open(tester, tab: null);
      final hold = Completer<void>();
      chapterDao.hold = hold.future;
      await tester.tap(find.byTooltip('匯出書籤與標註'));
      await settle(tester);
      final first = books['夜航']!.bookUrl;
      expect(chapterDao.titleReads, [first]);
      await replace(tester, '夜航');
      await settle(tester);
      expect(shared, isEmpty);
      hold.complete();
      await untilShared(tester);
      expect(shared.single, stringContainsInOrder(['> 夜航末', '> 夜航首']));
      await tester.tap(find.text('書籤'));
      await settle(tester);
      expect(inOrder(tester, '夜航末', '夜航首'), isTrue);
      expect(
        chapterDao.titleReads,
        unorderedEquals([first, for (final book in books.values) book.bookUrl]),
      );
      await closePage(tester);
    });

    testWidgets('目錄讀到一半時刪了書籤、加了標註，畫出來的是最新的', (tester) async {
      await open(tester, tab: null);
      final hold = Completer<void>();
      chapterDao.hold = hold.future;
      await tester.tap(find.text('書籤'));
      await settle(tester);
      await tester.tap(find.byTooltip('匯出書籤與標註'));
      // 一次一件：頁面的重查在假時鐘裡，同一個 runAsync 做兩件會互相等。
      await tester.runAsync(() => dao.deleteByIds([5]));
      await settle(tester);
      await tester.runAsync(
        () => highlightDao.upsertAll([highlight(13, '孤帆', quote: '孤帆新句')]),
      );
      await settle(tester);
      hold.complete();
      await untilShared(tester);
      expect(find.text('夜航首'), findsNothing);
      expect(find.text('夜航末'), findsOneWidget);
      await tester.tap(find.text('標註'));
      await settle(tester);
      expect(find.text('孤帆新句'), findsOneWidget);
      expect(shared.single, contains('> 孤帆新句'));
      expect(shared.single, isNot(contains('> 夜航首\n')));
      await closePage(tester);
    });

    testWidgets('目錄讀不出來時可以重試；匯出說明原因，之後也能再匯出', (tester) async {
      await open(tester, tab: null);
      chapterDao.failure = StateError('壞了');
      await tester.tap(find.byTooltip('匯出書籤與標註'));
      await settle(tester);
      expect(find.textContaining('匯出失敗'), findsOneWidget);
      expect(shared, isEmpty);
      expect(canExport(tester), isFalse);
      await tester.tap(find.text('書籤'));
      await settle(tester);
      expect(find.text('書籤與標註載入失敗'), findsOneWidget);
      chapterDao.failure = null;
      await tester.tap(find.text('重試'));
      await settle(tester);
      expect(inOrder(tester, '夜航首', '夜航末'), isTrue);
      final text = await exported(tester);
      expect(text, contains('夜航首'));
      await closePage(tester);
    });

    testWidgets('目錄還在讀就離開，不出錯也不匯出', (tester) async {
      await open(tester, tab: null);
      final hold = Completer<void>();
      chapterDao.hold = hold.future;
      await tester.tap(find.byTooltip('匯出書籤與標註'));
      await tester.tap(find.text('書籤'));
      await settle(tester);
      await closePage(tester);
      hold.complete();
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(shared, isEmpty);
      expect(chapterDao.titleReads, hasLength(1));
      final temporary = await PathProviderPlatform.instance.getTemporaryPath();
      expect(File('$temporary/exports/夜讀書籤與標註.md').existsSync(), isFalse);
    });
  });
}

class _HoldBookRead extends BookDao {
  _HoldBookRead(super.db);
  Future<void>? allow;
  int held = 0;
  int reads = 0;
  @override
  Future<Map<String, List<Book>>> getByRecordNames(
    Set<String> recordNames,
  ) async {
    if (recordNames.isNotEmpty) reads++;
    final rows = await super.getByRecordNames(recordNames);
    if (allow != null) {
      held++;
      await allow;
    }
    return rows;
  }
}

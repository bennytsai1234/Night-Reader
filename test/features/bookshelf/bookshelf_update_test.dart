import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/config/app_config.dart';
import 'package:night_reader/core/constant/book_type.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/engine/app_event_bus.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/download/book_update_service.dart';
import 'package:night_reader/features/bookshelf/bookshelf_provider.dart';
import 'package:night_reader/shared/widgets/lists/drag_reorder.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/waiting_book_source_dao.dart';
import '../../test_helper.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late BookDao bookDao;
  late ReaderChapterContentDao contentDao;
  late BookshelfProvider provider;

  /// 排進書架自動下載的書：(bookUrl, hasNewChapters)。
  final downloads = <(String, bool)>[];

  /// 角標計時：記下時長與到時要做的事，由測試決定何時「到時」。
  final timers = <(Duration, void Function())>[];

  // 這個書源不在資料庫裡：檢查會失敗，但仍會記下檢查時間，用來看出
  // 哪些書被檢查過，不必連網。
  const missingOrigin = 'https://missing.example';
  const sourceUrl = 'https://source.example';

  // 詳情與目錄在同一頁，放在 infoHtml 裡就不必連網。
  const detailHtml = '''
<html><body>
  <h1>書源上的書名</h1>
  <p class="author">書源上的作者</p>
  <div class="list">
    <a href="/c/1.html">第一章</a>
    <a href="/c/2.html">第二章</a>
    <a href="/c/3.html">第三章</a>
  </div>
</body></html>
''';

  Book shelfBook(
    String url, {
    String origin = missingOrigin,
    bool canUpdate = true,
  }) => Book(
    bookUrl: url,
    origin: origin,
    name: url,
    author: '作者',
    isInBookshelf: true,
    canUpdate: canUpdate,
  );

  Future<int> lastCheckTimeOf(String url) async =>
      (await bookDao.getByUrl(url))!.lastCheckTime;

  setUpAll(() async {
    await GetIt.instance.reset();
    setupTestDI();
    SharedPreferences.setMockInitialValues(<String, Object>{});
    db = AppDatabase.forTesting(NativeDatabase.memory());
    bookDao = BookDao(db);
    GetIt.instance
      ..registerSingleton<SharedPreferences>(
        await SharedPreferences.getInstance(),
      )
      ..registerSingleton<BookDao>(bookDao)
      ..registerSingleton<BookSourceDao>(BookSourceDao(db))
      ..registerSingleton<ChapterDao>(ChapterDao(db))
      ..registerSingleton<ReaderChapterContentDao>(
        contentDao = ReaderChapterContentDao(db),
      );
    await BookSourceDao(db).upsert(
      BookSource.fromJson({
        'bookSourceName': '測試',
        'bookSourceUrl': sourceUrl,
        'ruleBookInfo': {'name': 'tag.h1@text', 'author': 'class.author@text'},
        'ruleToc': {
          'chapterList': 'class.list@a',
          'chapterName': 'a@text',
          'chapterUrl': 'a@href',
        },
      }),
    );
  });

  tearDownAll(() async {
    await db.close();
    await GetIt.instance.reset();
  });

  setUp(() async {
    AppConfig.autoRefresh = true;
    await db.delete(db.books).go();
    await db.delete(db.chapters).go();
    await db.delete(db.readerChapterContents).go();
    downloads.clear();
    timers.clear();
    provider = BookshelfProvider(
      keepBookDownloaded: (url, {hasNewChapters = false}) async =>
          downloads.add((url, hasNewChapters)),
    );
  });

  tearDown(() => provider.dispose());

  test(
    'reordering in custom order keeps what a background check wrote',
    () async {
      await bookDao.upsert(shelfBook('https://a.example/1'));
      await bookDao.upsert(shelfBook('https://a.example/2'));
      final previousSort = provider.sortMode;
      await provider.setSortMode(BookshelfSortMode.custom);
      // 排序方式存在共用的偏好設定裡，之後的測試照預設的排序。
      addTearDown(() async {
        final prefs = GetIt.instance<SharedPreferences>();
        await prefs.setInt(PreferKey.bookshelfSort, previousSort.index);
      });
      await provider.loadBooks();
      final before = [for (final book in provider.books) book.bookUrl];
      // 背景檢查寫回第一本的新章節，書架記憶體裡還是查之前的。
      final checked = (await bookDao.getByUrl(before.first))!
        ..totalChapterNum = 12
        ..latestChapterTitle = '第十二章';
      await bookDao.upsert(checked);

      // 放下的那一刻剛好有一次書架重讀在跑（例如某本書下載完成）。
      final reloading = provider.loadBooks();
      await provider.moveBook(ReorderMove(before[1], next: before[0]));
      await reloading;

      expect([
        for (final book in provider.books) book.bookUrl,
      ], before.reversed.toList());
      final first = (await bookDao.getByUrl(before.first))!;
      final second = (await bookDao.getByUrl(before.last))!;
      expect(first.totalChapterNum, 12);
      expect(first.latestChapterTitle, '第十二章');
      expect(second.order, 0);
      expect(first.order, 1);
    },
  );

  test('a download finishing while the shelf is covered reloads it only '
      'once uncovered', () async {
    await provider.loadBooks();
    await bookDao.upsert(shelfBook('https://a.example/1'));
    var notified = 0;
    provider.addListener(() => notified++);

    provider.setCovered(true);
    AppEventBus().fire(AppEventBus.upBookshelf, data: 'https://a.example/1');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(notified, 0, reason: '蓋著時不重讀');
    expect(provider.books, isEmpty);

    provider.setCovered(false);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(provider.books.map((b) => b.bookUrl), ['https://a.example/1']);
  });

  test(
    'returning from the reader after a download finished reloads once',
    () async {
      await bookDao.upsert(shelfBook('https://a.example/1'));
      await provider.loadBooks();
      var notified = 0;
      provider.addListener(() => notified++);

      // 書架開書：先記下露出來要重讀，再被閱讀器蓋上。
      provider.reloadWhenUncovered();
      provider.setCovered(true);
      AppEventBus().fire(AppEventBus.upBookshelf, data: 'https://a.example/1');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(notified, 0);

      // 蓋著時書架多了一本，露出來重讀時清單變了才通知整頁。
      await bookDao.upsert(shelfBook('https://a.example/2'));
      provider.setCovered(false);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      // 書架有書時重讀只在讀完通知一次；兩個原因併成一次重讀。
      expect(notified, 1);
    },
  );

  group('shelf refresh', () {
    test('skips books the user took out of updates and local books', () async {
      await bookDao.upsertAll([
        shelfBook('https://a.example/1'),
        shelfBook('https://a.example/2', canUpdate: false),
        shelfBook('/local/book.txt', origin: BookType.localTag),
      ]);

      await provider.refreshBookshelf();

      expect(await lastCheckTimeOf('https://a.example/1'), greaterThan(0));
      expect(await lastCheckTimeOf('https://a.example/2'), 0);
      expect(await lastCheckTimeOf('/local/book.txt'), 0);
    });

    test('an explicit check still covers a book out of updates', () async {
      await bookDao.upsert(shelfBook('https://a.example/2', canUpdate: false));

      final result = await provider.batchCheckUpdate({'https://a.example/2'});

      expect(result.results, hasLength(1));
      expect(result.ended, isFalse);
      expect(await lastCheckTimeOf('https://a.example/2'), greaterThan(0));
    });

    test('多選檢查按結束：正在查的那本查完就停，單本檢查照跑，結束後馬上能再查', () async {
      const urls = {
        'https://a.example/1',
        'https://a.example/2',
        'https://a.example/3',
      };
      await bookDao.upsertAll([
        for (final url in urls) shelfBook(url),
        shelfBook('https://a.example/single'),
      ]);
      final sources = WaitingBookSourceDao.install(db);

      var ending = false;
      final batch = provider.batchCheckUpdate(urls, ending: () => ending);
      await sources.began.future;
      final single = provider.checkBookUpdate(
        shelfBook('https://a.example/single'),
      );
      expect(provider.updatingCount, 3);
      ending = true;
      sources.finish.complete();

      final result = await batch;
      expect(result.ended, isTrue);
      expect(result.results.map((r) => r.bookUrl), ['https://a.example/1']);
      expect(provider.updatingCount, 0);
      expect(await lastCheckTimeOf('https://a.example/1'), greaterThan(0));
      expect(await lastCheckTimeOf('https://a.example/2'), 0);
      expect(await lastCheckTimeOf('https://a.example/3'), 0);

      expect((await single).bookUrl, 'https://a.example/single');
      expect(await lastCheckTimeOf('https://a.example/single'), greaterThan(0));
      expect(provider.updatingCount, 0);

      final again = await provider.batchCheckUpdate(urls);
      expect(again.ended, isFalse);
      expect(again.results, hasLength(3));
    });

    test('pulling down while a refresh runs joins it', () async {
      await bookDao.upsert(shelfBook('https://a.example/1'));

      final first = provider.refreshBookshelf();
      final second = provider.refreshBookshelf();

      expect(identical(first, second), isTrue);
      await first;
    });

    test(
      'signals a running shelf check without notifying the whole shelf',
      () async {
        await bookDao.upsert(shelfBook('https://a.example/1'));
        final states = <bool>[];
        provider.checkingShelf.addListener(
          () => states.add(provider.checkingShelf.value),
        );

        final refresh = provider.refreshBookshelf();
        expect(provider.checkingShelf.value, isTrue);
        await refresh;

        expect(provider.checkingShelf.value, isFalse);
        expect(states, [true, false]);
      },
    );

    test(
      'a shelf reload notifies the page only when the list changed, once, '
      'at the end; a book that looks different notifies only its card',
      () async {
        await bookDao.upsertAll([
          shelfBook('https://a.example/1'),
          shelfBook('https://a.example/2'),
        ]);
        await provider.loadBooks();
        var notified = 0;
        provider.addListener(() => notified++);
        final firstShown = provider.books.first;
        final first = provider.bookListenable(firstShown);
        final second = provider.bookListenable(provider.books.last);
        final cards = <String>[];
        first.addListener(() => cards.add(first.value.bookUrl));
        second.addListener(() => cards.add(second.value.bookUrl));

        // 檢查更新做完、只改了檢查時間：清單與書卡上看得到的都沒變。
        await bookDao.upsert(provider.books.first.copyWith(lastCheckTime: 1));
        await provider.loadBooks();
        expect(notified, 0, reason: '書架有書時不換回骨架，清單沒變不必讓整頁重建');
        expect(cards, isEmpty);
        // 書卡沒重建，手上還是畫的時候那一本；按下去時拿的是書架上現在的。
        final pressed = provider.current(firstShown);
        expect(pressed, isNot(same(firstShown)));
        expect(pressed.lastCheckTime, 1, reason: '點開、選單用的是最新的那一本');

        // 一本讀到下一章：只有那張書卡更新。
        final url = provider.books.last.bookUrl;
        await bookDao.upsert(
          provider.books.last.copyWith(totalChapterNum: 10, chapterIndex: 3),
        );
        await provider.loadBooks();
        expect(notified, 0);
        expect(cards, [url]);

        // 多了一本：清單變了，讀完通知整頁一次。
        await bookDao.upsert(shelfBook('https://a.example/3'));
        await provider.loadBooks();
        expect(notified, 1);
      },
    );

    test('a reload that changes nothing still tells whoever waits that the '
        'shelf has been read', () async {
      await bookDao.upsert(shelfBook('https://a.example/1'));
      await provider.loadBooks();
      var notified = 0;
      provider.addListener(() => notified++);

      final reload = provider.loadBooks();
      var loaded = false;
      unawaited(provider.loaded.then((_) => loaded = true));
      await reload;
      await Future<void>.delayed(Duration.zero);
      expect(notified, 0, reason: '清單沒變，不通知');
      expect(loaded, isTrue, reason: '等讀完的照樣等得到');
    });

    test('changing the sort mode tells the page even when the order stays '
        'the same', () async {
      await bookDao.upsert(shelfBook('https://a.example/1'));
      await provider.loadBooks();
      var notified = 0;
      provider.addListener(() => notified++);

      await provider.setSortMode(BookshelfSortMode.custom);
      expect(notified, 1, reason: '頁面照排序方式決定能不能拖曳');
    });

    test(
      'changing the sort mode notifies once, after the new order is read',
      () async {
        await bookDao.upsertAll([
          shelfBook('https://a.example/1')
            ..name = '甲'
            ..durChapterTime = 200,
          shelfBook('https://a.example/2')
            ..name = '乙'
            ..durChapterTime = 100,
        ]);
        await provider.loadBooks();
        expect(provider.books.map((book) => book.name), ['甲', '乙']);

        // 通知的那一刻看書架上的順序：換排序後才通知，交叉淡化開始時清單
        // 已經是新的，淡化途中不會再換一次（ADR 0037 策略一）。
        final orders = <List<String>>[];
        provider.addListener(
          () => orders.add([for (final book in provider.books) book.name]),
        );

        await provider.setSortMode(BookshelfSortMode.bookName);

        expect(orders, hasLength(1));
        expect(orders.single, ['乙', '甲']);
      },
    );

    test('a check that ends after the provider is disposed stays '
        'quiet', () async {
      final shelf = BookshelfProvider(
        keepBookDownloaded: (url, {hasNewChapters = false}) async {},
      );

      final refresh = shelf.refreshBookshelf();
      shelf.dispose();

      await expectLater(refresh, completes);
    });

    test('a launch whose downloads finish after the shelf closes does not '
        'start a check', () async {
      await bookDao.upsert(shelfBook('https://a.example/1'));
      final downloading = Completer<void>();
      final shelf = BookshelfProvider(
        keepBookDownloaded: (url, {hasNewChapters = false}) =>
            downloading.future,
      );

      final launch = shelf.onAppLaunch();
      await Future<void>.delayed(Duration.zero);
      expect(shelf.launchWorkFinished, isFalse);
      shelf.dispose();
      downloading.complete();

      // 不寫已釋放的訊號，也不開始檢查。
      await expectLater(launch, completes);
      expect(shelf.launchWorkFinished, isTrue);
      expect(await lastCheckTimeOf('https://a.example/1'), 0);
    });
  });

  group('App launch', () {
    test('does not check for updates when the setting is off', () async {
      await bookDao.upsert(shelfBook('https://a.example/1'));
      AppConfig.autoRefresh = false;

      await provider.onAppLaunch();

      expect(await lastCheckTimeOf('https://a.example/1'), 0);
    });

    test('checks the shelf when the setting is on', () async {
      await bookDao.upsert(shelfBook('https://a.example/1'));

      await provider.onAppLaunch();

      expect(await lastCheckTimeOf('https://a.example/1'), greaterThan(0));
    });

    test('queues every online shelf book for download, even with checks '
        'off', () async {
      await bookDao.upsertAll([
        shelfBook('https://a.example/1'),
        shelfBook('https://a.example/2', canUpdate: false),
        shelfBook('/local/book.txt', origin: BookType.localTag),
      ]);
      AppConfig.autoRefresh = false;

      await provider.onAppLaunch();

      expect(downloads.map((d) => d.$1).toSet(), {
        'https://a.example/1',
        'https://a.example/2',
      });
    });
  });

  group('update badges', () {
    late _ScriptedShelf shelf;

    setUp(() {
      shelf = _ScriptedShelf(
        startTimer: (duration, callback) {
          timers.add((duration, callback));
          return Timer(const Duration(days: 1), () {});
        },
      );
    });

    tearDown(() => shelf.dispose());

    void scriptNewAndBroken() {
      shelf.results = {
        'https://a.example/new': const BookUpdateCheckResult(
          bookUrl: 'https://a.example/new',
          newChapterCount: 2,
        ),
        'https://a.example/broken': BookUpdateCheckResult(
          bookUrl: 'https://a.example/broken',
          newChapterCount: 0,
          error: StateError('書源壞了'),
        ),
      };
    }

    test('the launch check shows new chapters but hides failures', () async {
      await bookDao.upsertAll([
        shelfBook('https://a.example/new'),
        shelfBook('https://a.example/broken'),
      ]);
      scriptNewAndBroken();

      await shelf.refreshBookshelf();

      expect(
        shelf.updateBadges.value['https://a.example/new']?.newChapterCount,
        2,
      );
      expect(shelf.updateBadges.value['https://a.example/broken'], isNull);
    });

    test('pulling down during the launch check shows failures too', () async {
      await bookDao.upsertAll([
        shelfBook('https://a.example/new'),
        shelfBook('https://a.example/broken'),
      ]);
      scriptNewAndBroken();

      final launch = shelf.refreshBookshelf();
      final pull = shelf.refreshBookshelf(userInitiated: true);
      await Future.wait([launch, pull]);

      expect(
        shelf.updateBadges.value['https://a.example/broken']?.failed,
        isTrue,
      );

      // 下一次自動檢查不再沿用這次的手動標記。
      await shelf.refreshBookshelf();
      expect(shelf.updateBadges.value['https://a.example/broken'], isNull);
    });

    test('a pull-down shows new chapters and failures, then clears after '
        '5 s', () async {
      await bookDao.upsertAll([
        shelfBook('https://a.example/new'),
        shelfBook('https://a.example/broken'),
        shelfBook('https://a.example/same'),
      ]);
      shelf.results = {
        'https://a.example/new': const BookUpdateCheckResult(
          bookUrl: 'https://a.example/new',
          newChapterCount: 3,
        ),
        'https://a.example/broken': BookUpdateCheckResult(
          bookUrl: 'https://a.example/broken',
          newChapterCount: 0,
          error: StateError('書源壞了'),
        ),
        'https://a.example/same': const BookUpdateCheckResult(
          bookUrl: 'https://a.example/same',
          newChapterCount: 0,
        ),
      };

      await shelf.refreshBookshelf(userInitiated: true);

      expect(
        shelf.updateBadges.value['https://a.example/new']?.newChapterCount,
        3,
      );
      expect(
        shelf.updateBadges.value['https://a.example/broken']?.failed,
        isTrue,
      );
      expect(shelf.updateBadges.value['https://a.example/same'], isNull);
      expect(timers.single.$1, const Duration(seconds: 5));

      // 角標消失只通知角標，不讓整個書架重建。
      var shelfNotified = false;
      var badgesNotified = false;
      shelf.addListener(() => shelfNotified = true);
      shelf.updateBadges.addListener(() => badgesNotified = true);
      timers.single.$2();

      expect(badgesNotified, isTrue);
      expect(shelfNotified, isFalse);
      expect(shelf.updateBadges.value['https://a.example/new'], isNull);
      expect(shelf.updateBadges.value['https://a.example/broken'], isNull);
    });

    test('a check with nothing to show starts no timer', () async {
      await bookDao.upsert(shelfBook('https://a.example/same'));
      shelf.results = {
        'https://a.example/same': const BookUpdateCheckResult(
          bookUrl: 'https://a.example/same',
          newChapterCount: 0,
        ),
      };

      await shelf.refreshBookshelf();

      expect(shelf.updateBadges.value['https://a.example/same'], isNull);
      expect(timers, isEmpty);
    });
  });

  test('turning updates off for one book is saved', () async {
    final book = shelfBook('https://a.example/1');
    await bookDao.upsert(book);

    await provider.setBookCanUpdate(book, false);

    expect((await bookDao.getByUrl(book.bookUrl))!.canUpdate, isFalse);
    expect(book.canUpdate, isFalse);
  });

  group('writing back a check', () {
    Book onlineBook() =>
        shelfBook('https://source.example/book/1', origin: sourceUrl)
          ..infoHtml = detailHtml;

    test('a check that finds new chapters queues them for download', () async {
      final book = onlineBook()..totalChapterNum = 2;
      await bookDao.upsert(book);

      final result = await provider.checkBookUpdate(book);

      expect(result.newChapterCount, 1);
      expect(downloads, [(book.bookUrl, true)]);
    });

    // 同 Legado `MainViewModel`：書架的檢查更新只看書源在不在，不看「啟用」。
    test('a book whose source is disabled is still checked', () async {
      await BookSourceDao(db).updateEnabledByUrl(sourceUrl, false);
      addTearDown(() => BookSourceDao(db).updateEnabledByUrl(sourceUrl, true));
      final book = onlineBook()..totalChapterNum = 2;
      await bookDao.upsert(book);

      final result = await provider.checkBookUpdate(book);

      expect(result.failed, isFalse);
      expect(result.newChapterCount, 1);
    });

    test('checks of the same book at the same time share one run', () async {
      final book = onlineBook()..totalChapterNum = 2;
      await bookDao.upsert(book);

      // 例如開 App 的檢查還在跑，使用者又對這本按了「檢查更新」。
      final results = await Future.wait([
        provider.checkBookUpdate(book),
        provider.checkBookUpdate(book),
      ]);

      expect(results.map((r) => r.newChapterCount), [1, 1]);
      expect(downloads, [(book.bookUrl, true)]);
    });

    test('a check from book detail joins the running shelf check', () async {
      final book = onlineBook()..totalChapterNum = 2;
      await bookDao.upsert(book);
      // 書籍詳情自己建一個實例，不經過書架的 provider。
      final detail = BookUpdateService(
        keepDownloaded: (url, {hasNewChapters = false}) async =>
            downloads.add((url, hasNewChapters)),
      );

      final results = await Future.wait([
        provider.checkBookUpdate(book),
        detail.check(book.copyWith()),
      ]);

      expect(results.map((r) => r.newChapterCount), [1, 1]);
      expect(downloads, [(book.bookUrl, true)]);
    });

    test('a book not on the shelf is written back', () async {
      // 從搜尋或發現打開的詳情：書還不在書架上，也可能還沒存過。
      final book = onlineBook()..isInBookshelf = false;

      final result = await provider.checkBookUpdate(book);

      expect(result.failed, isFalse);
      final saved = (await bookDao.getByUrl(book.bookUrl))!;
      expect(saved.isInBookshelf, isFalse);
      expect(saved.totalChapterNum, 3);
      expect(await ChapterDao(db).getByBook(book.bookUrl), hasLength(3));
    });

    test(
      'a book with its TOC reversed keeps it reversed after a check',
      () async {
        final book = onlineBook()..readConfig = ReadConfig(reverseToc: true);
        await bookDao.upsert(book);

        await provider.checkBookUpdate(book);

        final toc = await ChapterDao(db).getByBook(book.bookUrl);
        expect(toc.map((c) => c.title), ['第三章', '第二章', '第一章']);
      },
    );

    test('reversing the TOC while a check fetches it still stores it '
        'reversed', () async {
      // 檢查開始時還沒反轉（照書源的順序抓），寫回前讀者打開了反轉目錄。
      final fetching = onlineBook();
      await bookDao.upsert(
        fetching.copyWith()..readConfig = ReadConfig(reverseToc: true),
      );

      await provider.checkBookUpdate(fetching);

      final toc = await ChapterDao(db).getByBook(fetching.bookUrl);
      expect(toc.map((c) => c.title), ['第三章', '第二章', '第一章']);
      expect(
        (await bookDao.getByUrl(fetching.bookUrl))!.readConfig!.reverseToc,
        isTrue,
      );
    });

    test('chapters the source dropped leave the TOC', () async {
      final book = onlineBook();
      await bookDao.upsert(book);
      await ChapterDao(db).insertChapters([
        for (var i = 0; i < 4; i++)
          BookChapter(
            url: 'https://source.example/old/$i.html',
            title: '舊第 $i 章',
            bookUrl: book.bookUrl,
            index: i,
          ),
      ]);

      await provider.checkBookUpdate(book);

      final toc = await ChapterDao(db).getByBook(book.bookUrl);
      expect(toc.map((c) => c.title), ['第一章', '第二章', '第三章']);
    });

    /// 舊目錄：照 [chapters] 的（網址路徑, 標題）依序編號。
    Future<void> storeToc(Book book, List<(String, String)> chapters) =>
        ChapterDao(db).insertChapters([
          for (final (i, (path, title)) in chapters.indexed)
            BookChapter(
              url: 'https://source.example$path',
              title: title,
              bookUrl: book.bookUrl,
              index: i,
            ),
        ]);

    test('progress follows its chapter when the source inserts one '
        'before it', () async {
      final book = onlineBook()..totalChapterNum = 2;
      await bookDao.upsert(book);
      await storeToc(book, [('/c/1.html', '第一章'), ('/c/3.html', '第三章')]);
      await bookDao.updateProgress(
        book.bookUrl,
        1,
        '第三章',
        120,
        readerAnchorJson: '{"chapterIndex":1,"charOffset":120}',
      );

      await provider.checkBookUpdate(book);

      final saved = (await bookDao.getByUrl(book.bookUrl))!;
      expect(saved.chapterIndex, 2);
      expect(saved.durChapterTitle, '第三章');
      expect(saved.charOffset, 120);
      expect(saved.readerAnchorJson, '{"chapterIndex":2,"charOffset":120}');
    });

    test('progress follows its chapter when the source removes one '
        'before it', () async {
      final book = onlineBook()..totalChapterNum = 4;
      await bookDao.upsert(book);
      await storeToc(book, [
        ('/c/1.html', '第一章'),
        ('/c/1b.html', '公告'),
        ('/c/2.html', '第二章'),
        ('/c/3.html', '第三章'),
      ]);
      await bookDao.updateProgress(book.bookUrl, 2, '第二章', 40);

      await provider.checkBookUpdate(book);

      final saved = (await bookDao.getByUrl(book.bookUrl))!;
      expect(saved.chapterIndex, 1);
      expect(saved.durChapterTitle, '第二章');
      expect(saved.charOffset, 40);
    });

    test('a chapter that changed its address is found by title, from its '
        'start', () async {
      final book = onlineBook()..totalChapterNum = 2;
      await bookDao.upsert(book);
      await storeToc(book, [('/c/1.html', '第一章'), ('/old/3.html', '第三章')]);
      await bookDao.updateProgress(book.bookUrl, 1, '第三章', 80);

      await provider.checkBookUpdate(book);

      final saved = (await bookDao.getByUrl(book.bookUrl))!;
      expect(saved.chapterIndex, 2);
      expect(saved.durChapterTitle, '第三章');
      // 網址不同，不能確定是同一份正文，從章首開始。
      expect(saved.charOffset, 0);
    });

    test('an empty TOC from the source changes nothing', () async {
      // 網站壞了：詳情頁還在，目錄卻一章都抓不到。
      final book = onlineBook()
        ..totalChapterNum = 2
        ..infoHtml = '<html><body><h1>書源上的書名</h1></body></html>';
      await bookDao.upsert(book);
      await storeToc(book, [('/c/1.html', '第一章'), ('/c/2.html', '第二章')]);

      final result = await provider.checkBookUpdate(book);

      expect(result.failed, isTrue);
      expect(downloads, isEmpty);
      final saved = (await bookDao.getByUrl(book.bookUrl))!;
      expect(saved.totalChapterNum, 2);
      expect(await ChapterDao(db).getByBook(book.bookUrl), hasLength(2));
    });

    test('chapters the source dropped stay when downloaded or being read, '
        'in their old place', () async {
      final book = onlineBook()..totalChapterNum = 6;
      await bookDao.upsert(book);
      await storeToc(book, [
        ('/c/1.html', '第一章'),
        ('/c/notice.html', '公告'),
        ('/c/2.html', '第二章'),
        ('/c/extra.html', '番外'),
        ('/c/gone.html', '刪掉的章'),
        ('/c/3.html', '第三章'),
      ]);
      await contentDao.saveContent(
        contentKey: 'notice',
        origin: sourceUrl,
        bookUrl: book.bookUrl,
        chapterUrl: 'https://source.example/c/notice.html',
        chapterIndex: 1,
        content: '公告內容',
        updatedAt: 1,
      );
      await bookDao.updateProgress(book.bookUrl, 3, '番外', 50);

      await provider.checkBookUpdate(book);

      final toc = await ChapterDao(db).getByBook(book.bookUrl);
      expect(toc.map((c) => c.title), ['第一章', '公告', '第二章', '番外', '第三章']);
      expect(toc.map((c) => c.index), [0, 1, 2, 3, 4]);
      final saved = (await bookDao.getByUrl(book.bookUrl))!;
      expect(saved.chapterIndex, 3);
      expect(saved.charOffset, 50);
      expect(saved.totalChapterNum, 5);
    });

    test('progress follows a kept chapter that moved down', () async {
      final book = onlineBook()..totalChapterNum = 3;
      await bookDao.upsert(book);
      await storeToc(book, [
        ('/c/2.html', '第二章'),
        ('/c/extra.html', '番外'),
        ('/c/3.html', '第三章'),
      ]);
      await bookDao.updateProgress(book.bookUrl, 1, '番外', 50);

      await provider.checkBookUpdate(book);

      final toc = await ChapterDao(db).getByBook(book.bookUrl);
      expect(toc.map((c) => c.title), ['第一章', '第二章', '番外', '第三章']);
      final saved = (await bookDao.getByUrl(book.bookUrl))!;
      expect(saved.chapterIndex, 2);
      expect(saved.charOffset, 50);
    });

    test('a chapter at a new address with the same title and place starts '
        'over unless the anchor binds its text', () async {
      final book = onlineBook()..totalChapterNum = 3;
      await bookDao.upsert(book);
      await storeToc(book, [
        ('/c/1.html', '第一章'),
        ('/old/2.html', '第二章'),
        ('/c/3.html', '第三章'),
      ]);
      await bookDao.updateProgress(book.bookUrl, 1, '第二章', 30);

      await provider.checkBookUpdate(book);

      final saved = (await bookDao.getByUrl(book.bookUrl))!;
      expect(saved.chapterIndex, 1);
      expect(saved.charOffset, 0);
    });

    test('the first chapter at a new address is found by title', () async {
      final book = onlineBook()..totalChapterNum = 2;
      await bookDao.upsert(book);
      await storeToc(book, [('/old/2.html', '第二章'), ('/c/3.html', '第三章')]);
      await bookDao.updateProgress(book.bookUrl, 0, '第二章', 0);

      await provider.checkBookUpdate(book);

      expect((await bookDao.getByUrl(book.bookUrl))!.chapterIndex, 1);
    });

    test('a downloaded chapter that only moved to a new address is not '
        'listed twice', () async {
      final book = onlineBook();
      await bookDao.upsert(book);
      await storeToc(book, [('/old/1.html', '第一章')]);
      await contentDao.saveContent(
        contentKey: 'old-1',
        origin: sourceUrl,
        bookUrl: book.bookUrl,
        chapterUrl: 'https://source.example/old/1.html',
        chapterIndex: 0,
        content: '正文',
        updatedAt: 1,
      );

      await provider.checkBookUpdate(book);

      final toc = await ChapterDao(db).getByBook(book.bookUrl);
      expect(toc.map((c) => c.title), ['第一章', '第二章', '第三章']);
    });

    test('a failed check queues no download', () async {
      final book = shelfBook('https://a.example/1');
      await bookDao.upsert(book);

      await provider.checkBookUpdate(book);

      expect(downloads, isEmpty);
    });

    test('keeps progress saved after the book was read', () async {
      final stale = onlineBook();
      await bookDao.upsert(stale);
      // 書架手上的是舊資料；之後閱讀器寫入了新進度。
      await bookDao.updateProgress(stale.bookUrl, 2, '第三章', 120);

      final result = await provider.checkBookUpdate(stale);

      expect(result.failed, isFalse);
      final saved = (await bookDao.getByUrl(stale.bookUrl))!;
      expect(saved.chapterIndex, 2);
      expect(saved.durChapterTitle, '第三章');
      expect(saved.charOffset, 120);
      expect(saved.totalChapterNum, 3);
      expect(saved.latestChapterTitle, '第三章');
    });

    test('等目錄時編輯書名、封面和閱讀進度，更新仍可補章且保留三者', () async {
      final book = onlineBook();
      await bookDao.upsert(book);
      final sources = WaitingBookSourceDao.install(db);
      final run = provider.checkBookUpdate(book);
      await sources.began.future;
      await bookDao.upsertEditedBookInfo(
        book,
        book.copyWith(name: '剛改的書名', customCoverUrl: 'new.jpg'),
      );
      await bookDao.updateProgress(book.bookUrl, 1, '第二章', 36);
      sources.finish.complete();
      await run;
      final saved = (await bookDao.getByUrl(book.bookUrl))!;
      expect(saved.name, '剛改的書名');
      expect(saved.customCoverUrl, 'new.jpg');
      expect((saved.chapterIndex, saved.charOffset), (1, 36));
      expect(await db.chapterDao.getByBook(book.bookUrl), hasLength(3));
    });

    for (final fail in [false, true]) {
      test('檢查中刪掉又加回同網址的書，晚到的${fail ? '失敗' : '目錄'}不更新新書', () async {
        final stale = onlineBook();
        if (fail) stale.origin = missingOrigin;
        await bookDao.upsert(stale);
        final sources = WaitingBookSourceDao.install(db);
        final run = provider.checkBookUpdate(stale);
        await sources.began.future;
        await bookDao.deleteByUrl(stale.bookUrl);
        await bookDao.upsert(stale.copyWith(name: '新加入的書'));
        sources.finish.complete();
        await run;
        final saved = (await bookDao.getByUrl(stale.bookUrl))!;
        expect(saved.lastCheckTime, 0);
        expect(saved.name, '新加入的書');
        expect(await db.chapterDao.getByBook(stale.bookUrl), isEmpty);
        expect(downloads, isEmpty);
      });
    }

    test('does not bring back a book removed during the check', () async {
      final stale = onlineBook();
      await bookDao.upsert(stale);
      await bookDao.deleteByUrl(stale.bookUrl);

      await provider.checkBookUpdate(stale);

      expect(await bookDao.getByUrl(stale.bookUrl), isNull);
    });

    test('a failed check only records the check time', () async {
      final stale = shelfBook('https://a.example/1');
      await bookDao.upsert(stale);
      await bookDao.updateProgress(stale.bookUrl, 5, '第六章', 30);

      final result = await provider.checkBookUpdate(stale);

      expect(result.failed, isTrue);
      final saved = (await bookDao.getByUrl(stale.bookUrl))!;
      expect(saved.chapterIndex, 5);
      expect(saved.lastCheckTime, greaterThan(0));
    });
  });
}

/// 檢查結果照劇本回傳，不連網。
class _ScriptedShelf extends BookshelfProvider {
  _ScriptedShelf({super.startTimer})
    : super(keepBookDownloaded: (_, {hasNewChapters = false}) async {});

  Map<String, BookUpdateCheckResult> results = {};

  @override
  Future<BookUpdateCheckResult> checkBookUpdate(Book book) async =>
      results[book.bookUrl]!;
}

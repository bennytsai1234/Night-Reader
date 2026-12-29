import 'dart:async';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/source_switch/source_switch_operation_lease.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/engine/web_book/book_info_parser.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/utils/app_event_bus.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/source_switch/auto_source_switch.dart';
import 'package:night_reader/core/background_work/background_work.dart';
import 'package:night_reader/core/source/book_source_service.dart';
import 'package:night_reader/core/source_switch/source_switch_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/background_jobs.dart';
import '../../test_helper.dart';

class _Platform implements BackgroundWorkPlatform {
  @override
  void Function(String)? onAction;

  @override
  Future<bool> show(BackgroundWorkStatus status) async => true;

  @override
  Future<void> hide() async {}
}

/// 每個書源的網站：搜得到《夜雨》，目錄是第 1 到 10 章。[searches] 記下
/// 搜了哪些書源；[gate] 給了就等它完成才回搜尋結果（模擬搜很久）。
class _Sites extends BookSourceService {
  final List<String> searches = [];
  String? detailHtml;
  String? foundName;
  String foundAuthor = '作者';
  void Function(Book)? onContent;
  final searching = Completer<void>();
  Completer<void>? gate;

  @override
  Future<List<SearchBook>> searchBooks(
    BookSource source,
    String key, {
    int page = 1,
    bool Function(String name, String author)? filter,
    bool Function(int size)? shouldBreak,
    CancelToken? cancelToken,
  }) async {
    searches.add(source.bookSourceUrl);
    if (!searching.isCompleted) searching.complete();
    await gate?.future;
    final name = foundName ?? key;
    if (!(filter?.call(name, foundAuthor) ?? true)) return [];
    return [
      SearchBook(
        bookUrl: '${source.bookSourceUrl}/book',
        name: name,
        author: foundAuthor,
        origin: source.bookSourceUrl,
        originName: source.bookSourceName,
      ),
    ];
  }

  @override
  Future<Book> getBookInfo(
    BookSource source,
    Book book, {
    CancelToken? cancelToken,
  }) async {
    final html = detailHtml;
    if (html == null) return book;
    // 沒有 canReName，顯示沿用搜尋結果。自動換源還要看實際詳情。
    return BookInfoParser.parse(
      source: BookSource.fromJson({
        'bookSourceName': source.bookSourceName,
        'bookSourceUrl': source.bookSourceUrl,
        'ruleBookInfo': {'name': 'tag.h1@text', 'author': 'tag.p@text'},
      }),
      book: book,
      body: html,
      baseUrl: 'https://example.test/book',
    );
  }

  @override
  Future<List<BookChapter>> getChapterList(
    BookSource source,
    Book book, {
    int? chapterLimit,
    int? pageConcurrency,
    CancelToken? cancelToken,
    bool requireComplete = false,
  }) async => _toc(book.bookUrl);

  @override
  Future<String> getContent(
    BookSource source,
    Book book,
    BookChapter chapter, {
    String? nextChapterUrl,
    int? pageConcurrency,
    CancelToken? cancelToken,
  }) async {
    onContent?.call(book);
    return '這是一段足夠長的章節正文內容，用來通過可讀性檢查。';
  }
}

List<BookChapter> _toc(String bookUrl) => [
  for (var i = 0; i < 10; i++)
    BookChapter(
      url: '$bookUrl/c$i',
      title: '第${i + 1}章',
      bookUrl: bookUrl,
      index: i,
    ),
];

/// 等下載收尾拿到的租約：記下最後是換成了還是放回原狀。
class _Lease implements SourceSwitchOperationLease {
  bool didCommit = false;
  bool didRollBack = false;

  @override
  Future<void> retireInTransaction(AppDatabase db) async {}

  @override
  void committed() => didCommit = true;

  @override
  void rolledBack() => didRollBack = true;
}

Book _book(String origin, {String name = '夜雨', bool shelf = true}) => Book(
  bookUrl: '$origin/$name',
  origin: origin,
  originName: origin,
  name: name,
  author: '作者',
  chapterIndex: 5,
  durChapterTitle: '第6章',
  totalChapterNum: 10,
  isInBookshelf: shelf,
);

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  quickJsUnavailableReason();

  late AppDatabase db;
  late _Sites sites;
  late _Platform platform;
  late BackgroundWork work;
  late Set<String> inUse;
  late StreamController<String> released;
  late List<String> downloads;
  late AutoSourceSwitch auto;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = AppDatabase.forTesting(NativeDatabase.memory());
    GetIt.instance.registerSingleton(db.cacheDao);
    GetIt.instance.registerSingleton(db.cookieDao);
    sites = _Sites();
    platform = _Platform();
    work = BackgroundWork(platform: platform);
    inUse = {};
    released = StreamController<String>.broadcast();
    downloads = [];
    auto = AutoSourceSwitch(
      work: work,
      bookDao: db.bookDao,
      sourceDao: db.bookSourceDao,
      chapterDao: db.chapterDao,
      switcher: SourceSwitchService(
        service: sites,
        sourceDao: db.bookSourceDao,
        keepShelfDownloaded: (bookUrl) async => downloads.add(bookUrl),
      ),
      booksInUse: () => inUse,
      releasedBooks: released.stream,
    )..listen();
    await db.bookSourceDao.upsertAll([
      BookSource(bookSourceUrl: 'old', bookSourceName: 'old'),
      BookSource(bookSourceUrl: 'new', bookSourceName: 'new'),
    ]);
  });

  tearDown(() async {
    await auto.dispose();
    work.dispose();
    await released.close();
    await GetIt.instance.reset();
    await db.close();
  });

  Future<void> shelve(Book book) async {
    await db.bookDao.upsert(book);
    await db.chapterDao.insertChapters(_toc(book.bookUrl));
  }

  /// 等這一輪換完（背景工作的位置空出來）。
  Future<void> settled() async {
    for (var i = 0; i < 500; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 2));
      if (!work.isBusy) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        if (!work.isBusy) return;
      }
    }
    fail('自動換源沒有結束');
  }

  Future<void> launched() async =>
      auto.onLaunchSettled(await SharedPreferences.getInstance());

  Future<List<Book>> shelf() => db.bookDao.getInBookshelf();

  for (final html in ['<h1>霧中林</h1><p>作者</p>', '<h1>夜雨</h1><p>作者南</p>']) {
    test('詳情和搜尋的書名或作者矛盾時，不搬書、不清正文、不排下載：$html', () async {
      sites.detailHtml = html;
      final before = _book('old');
      await shelve(before);
      await db.readerChapterContentDao.saveContent(
        contentKey: 'old-text',
        origin: before.origin,
        bookUrl: before.bookUrl,
        chapterUrl: '${before.bookUrl}/c5',
        chapterIndex: 5,
        content: '原本的正文',
        updatedAt: 1,
      );
      await launched();
      await db.bookSourceDao.deleteByUrl('old');
      await settled();
      expect((await shelf()).single.bookUrl, before.bookUrl);
      expect((await db.bookDao.getByUrl(before.bookUrl))?.chapterIndex, 5);
      expect(
        await db.readerChapterContentDao.getContent(contentKey: 'old-text'),
        '原本的正文',
      );
      expect(downloads, isEmpty);
    });
  }

  test('詳情多了網站字樣、沒寫作者，章數相同時依書源管理的先後換', () async {
    sites.detailHtml = '<h1>《夜雨》最新章節</h1>';
    await db.bookSourceDao.upsert(
      BookSource(bookSourceUrl: 'aaa', bookSourceName: '後加入'),
    );
    await shelve(_book('old'));
    await launched();
    await db.bookSourceDao.deleteByUrl('old');
    await settled();
    expect(
      (await db.bookSourceDao.getEnabledPart()).map((s) => s.bookSourceUrl),
      ['new', 'aaa'],
    );
    final after = (await shelf()).single;
    expect((after.origin, after.name, after.author), ('new', '夜雨', '作者'));
    expect(downloads, [after.bookUrl]);
  });

  test('a shelf book whose source is deleted moves to another source, '
      'keeping its place, and downloads from there', () async {
    await shelve(_book('old'));
    await shelve(_book('old', name: '別的書', shelf: false));
    await launched();
    final switched = AppEventBus().onName(AppEventBus.bookSwitched).first;

    await db.bookSourceDao.deleteByUrl('old');
    final event = (await switched).data as BookSwitchedEvent;
    await settled();

    expect(event.fromBookUrl, 'old/夜雨');
    final books = await shelf();
    expect(books.map((b) => (b.origin, b.chapterIndex, b.durChapterTitle)), [
      ('new', 5, '第6章'),
    ]);
    expect(downloads, [books.single.bookUrl]);
    expect(work.isBusy, isFalse);
  });

  test('nothing happens before the launch has settled', () async {
    await shelve(_book('old'));
    await db.bookSourceDao.deleteByUrl('old');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(sites.searches, isEmpty);

    await launched();
    await settled();
    expect((await shelf()).single.origin, 'new');
  });

  test(
    'a source that is back by the time its turn comes is left alone',
    () async {
      await launched();
      await shelve(_book('old'));
      await shelve(_book('gone'));
      sites.gate = Completer<void>();
      await db.bookSourceDao.upsert(
        BookSource(bookSourceUrl: 'gone', bookSourceName: 'gone'),
      );

      // 兩個一起刪，換第一本時把第二本的書源加回來。
      await db.bookSourceDao.deleteByUrls(['old', 'gone']);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await db.bookSourceDao.upsert(
        BookSource(bookSourceUrl: 'gone', bookSourceName: 'gone'),
      );
      sites.gate!.complete();
      await settled();

      final origins = {for (final book in await shelf()) book.origin};
      expect(origins, {'new', 'gone'});
    },
  );

  test('a book open in the reader waits until it is closed', () async {
    // 閱讀器手上還是舊的書，存進度時會把它寫回來。
    await launched();
    await shelve(_book('old'));
    inUse = {'old/夜雨'};

    await db.bookSourceDao.deleteByUrl('old');
    await settled();
    expect((await shelf()).single.origin, 'old');
    expect(sites.searches, isEmpty);

    inUse = {};
    released.add('old/夜雨');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await settled();
    expect((await shelf()).single.origin, 'new');
  });

  test('等關書時已移出又用同網址加回，舊的換源要求到此為止', () async {
    await launched();
    final book = _book('old');
    await shelve(book);
    inUse = {book.bookUrl};
    await db.bookSourceDao.deleteByUrl('old');
    await settled();
    await db.bookDao.deleteByUrl(book.bookUrl);
    await shelve(book);
    inUse = {};
    released.add(book.bookUrl);
    await settled();
    expect((await shelf()).single.origin, 'old');
    expect(sites.searches, isEmpty);
    expect(downloads, isEmpty);
  });

  /// 換源收尾要先等舊的下載收尾（可能等很久）：[duringWait] 是這段時間
  /// 發生的事，只在第一次等的時候發生。
  _Lease waitWith(Future<void> Function(Book oldBook) duringWait) {
    final lease = _Lease();
    var waited = false;
    unawaited(auto.dispose());
    auto = AutoSourceSwitch(
      work: work,
      bookDao: db.bookDao,
      sourceDao: db.bookSourceDao,
      chapterDao: db.chapterDao,
      switcher: SourceSwitchService(
        service: sites,
        sourceDao: db.bookSourceDao,
        operationQuiescer: (oldBook) async {
          if (!waited) {
            waited = true;
            await duringWait(oldBook);
            return lease;
          }
          return _Lease();
        },
        keepShelfDownloaded: (bookUrl) async => downloads.add(bookUrl),
      ),
      booksInUse: () => inUse,
      releasedBooks: released.stream,
    )..listen();
    return lease;
  }

  for (final stage in ['抓正文時改書名', '抓正文時換書源', '搜尋中更正作者', '等下載收尾時更正作者']) {
    test('自動換源$stage，保留原書、目錄與離線正文', () async {
      final before = _book('old');
      final changed = stage.endsWith('更正作者');
      Future<void> edit(Book book) async {
        final opened = await db.bookDao.revisionOf(book.bookUrl);
        expect(
          await db.bookDao.upsertEditedBookInfo(
            book,
            book.copyWith(author: '作者南'),
            opened: opened,
          ),
          isTrue,
        );
      }

      if (stage == '抓正文時改書名') {
        sites.onContent = (book) => book.name = '霧中林';
      } else if (stage == '抓正文時換書源') {
        sites.onContent = (book) => book.origin = 'elsewhere';
      } else if (stage == '搜尋中更正作者') {
        sites.gate = Completer<void>();
      } else {
        waitWith(edit);
      }
      await shelve(before);
      await db.readerChapterContentDao.saveContent(
        contentKey: 'old-text',
        origin: before.origin,
        bookUrl: before.bookUrl,
        chapterUrl: '${before.bookUrl}/c5',
        chapterIndex: 5,
        content: '原本的正文',
        updatedAt: 1,
      );
      await launched();
      await db.bookSourceDao.deleteByUrl('old');
      if (sites.gate != null) {
        await sites.searching.future;
        await edit(before);
        sites.gate!.complete();
      }
      await settled();
      final actual = (await shelf()).single;
      expect(actual.bookUrl, before.bookUrl);
      expect(actual.author, changed ? '作者南' : before.author);
      expect(await db.chapterDao.getByBook(before.bookUrl), hasLength(10));
      expect(
        await db.readerChapterContentDao.getContent(contentKey: 'old-text'),
        '原本的正文',
      );
      if (changed) expect(sites.searches, ['new', 'new']);
      expect(downloads, isEmpty);
    });
  }

  for (final change in ['書名加上精校版', '作者拿掉著字']) {
    for (final stage in ['搜尋前', '搜尋中', '等舊下載收尾時']) {
      test('$stage$change，舊的搜尋結果都不能蓋回書架', () async {
        final title = change.startsWith('書名');
        sites.foundName = '夜雨';
        sites.foundAuthor = title ? '作者' : '作者（著）';
        final before = _book('old')..author = sites.foundAuthor;
        final corrected = before.copyWith(
          name: title ? '夜雨（精校版）' : before.name,
          author: '作者',
        );
        Future<void> edit(Book book) async {
          final opened = await db.bookDao.revisionOf(book.bookUrl);
          expect(
            await db.bookDao.upsertEditedBookInfo(
              book,
              corrected,
              opened: opened,
            ),
            isTrue,
          );
        }

        await shelve(before);
        await db.readerChapterContentDao.saveContent(
          contentKey: 'old-text',
          origin: before.origin,
          bookUrl: before.bookUrl,
          chapterUrl: '${before.bookUrl}/c5',
          chapterIndex: 5,
          content: '原本的正文',
          updatedAt: 1,
        );
        if (stage == '搜尋前') {
          await edit(before);
        } else if (stage == '搜尋中') {
          sites.gate = Completer<void>();
        } else {
          waitWith(edit);
        }
        await launched();
        await db.bookSourceDao.deleteByUrl('old');
        if (sites.gate != null) {
          await sites.searching.future;
          await edit(before);
          sites.gate!.complete();
        }
        await settled();

        final actual = (await shelf()).single;
        expect(
          (actual.bookUrl, actual.name, actual.author),
          (before.bookUrl, corrected.name, corrected.author),
        );
        expect(await db.chapterDao.getByBook(before.bookUrl), hasLength(10));
        expect(
          await db.readerChapterContentDao.getContent(contentKey: 'old-text'),
          '原本的正文',
        );
        expect(downloads, isEmpty);
        expect(sites.searches, hasLength(stage == '搜尋前' ? 1 : 2));
      });
    }
  }

  test('第一個書源正文規則改了作者，繼續找下一個能認出原書的來源', () async {
    await db.bookSourceDao.upsert(
      BookSource(bookSourceUrl: 'spare', bookSourceName: '備用', customOrder: 9),
    );
    sites.onContent = (book) {
      if (book.origin == 'new') book.author = '其他人';
    };
    await shelve(_book('old'));
    await launched();
    await db.bookSourceDao.deleteByUrl('old');
    await settled();
    expect((await shelf()).single.origin, 'spare');
    expect(downloads, ['spare/book']);
  });

  // 等的這段時間讀者打開了這本書：不換、不刪舊資料，放回原狀，等書關掉
  // 再換。
  test('a book opened while the switch waits for its downloads is left '
      'alone until it is closed', () async {
    final lease = waitWith((oldBook) async => inUse = {oldBook.bookUrl});
    await launched();
    await shelve(_book('old'));

    await db.bookSourceDao.deleteByUrl('old');
    await settled();
    expect((await shelf()).single.origin, 'old');
    expect(await db.chapterDao.getByBook('old/夜雨'), hasLength(10));
    expect(lease.didRollBack, isTrue);
    expect(lease.didCommit, isFalse);

    inUse = {};
    released.add('old/夜雨');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await settled();
    expect((await shelf()).single.origin, 'new');
  });

  // 等的這段時間讀者打開這本、讀到別章又關掉：換源照讀到的地方換，不寫回
  // 等之前的進度。
  test('a book read while the switch waits keeps the place it was read '
      'to', () async {
    waitWith((oldBook) async {
      final read = (await db.bookDao.getByUrl(oldBook.bookUrl))!
        ..chapterIndex = 7
        ..durChapterTitle = '第8章';
      await db.bookDao.upsert(read);
    });
    await launched();
    await shelve(_book('old'));

    await db.bookSourceDao.deleteByUrl('old');
    await settled();
    final books = await shelf();
    expect(books.map((b) => (b.origin, b.chapterIndex, b.durChapterTitle)), [
      ('new', 7, '第8章'),
    ]);
  });

  // 找好到寫回的這段時間，換過去的書源也被刪掉、停用或標成異常：不寫進書架，
  // 再找一次。
  for (final (what, change) in <(String, void Function(BookSource))>[
    ('deleted', (_) {}),
    ('disabled', (source) => source.enabled = false),
    ('flagged', (source) => source.bookSourceGroup = '網站失效'),
  ]) {
    test('the new source is $what while the switch waits: the book moves to '
        'one that is still usable', () async {
      final lease = waitWith((_) async {
        if (what == 'deleted') return db.bookSourceDao.deleteByUrl('new');
        final source = (await db.bookSourceDao.getByUrl('new'))!;
        change(source);
        await db.bookSourceDao.upsert(source);
      });
      await db.bookSourceDao.upsert(
        BookSource(
          bookSourceUrl: 'spare',
          bookSourceName: 'spare',
          customOrder: 9,
        ),
      );
      await launched();
      await shelve(_book('old'));

      await db.bookSourceDao.deleteByUrl('old');
      await settled();
      expect(lease.didRollBack, isTrue);
      expect((await shelf()).map((b) => b.origin), ['spare']);
    });
  }

  test(
    'another background job runs first; the switch waits behind it',
    () async {
      await launched();
      await shelve(_book('old'));
      final other = IdleBackgroundJob();
      work.begin(other, const BackgroundWorkStatus(title: '校驗書源', text: ''));

      await db.bookSourceDao.deleteByUrl('old');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(sites.searches, isEmpty);
      expect(work.current, same(other));

      work.end(other);
      await settled();
      expect((await shelf()).single.origin, 'new');
    },
  );

  for (final handover in [false, true]) {
    test('系統在${handover ? '交接時' : '排隊時'}停止，換源不搜尋也不改書架', () async {
      final first = IdleBackgroundJob();
      work.begin(first, const BackgroundWorkStatus(title: '校驗書源', text: ''));
      await shelve(_book('missing'));
      await launched();
      expect(work.current, same(first));
      if (handover) work.end(first);
      platform.onAction!('terminate');
      if (!handover) work.end(first);
      await settled();
      expect(sites.searches, isEmpty);
      expect(downloads, isEmpty);
      expect((await shelf()).single.origin, 'missing');
    });
  }

  test('找書途中停止又回前景，不接舊要求，新刪的書源仍可換', () async {
    await shelve(_book('missing'));
    final prefs = await SharedPreferences.getInstance();
    final loading = auto.onLaunchSettled(prefs);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    platform.onAction!('terminate');
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await loading;
    await settled();
    expect(sites.searches, isEmpty);

    await shelve(_book('old', name: '新加入的書'));
    await db.bookSourceDao.deleteByUrl('old');
    await settled();
    expect(sites.searches, ['new']);
    expect(
      (await shelf()).map((book) => book.origin),
      unorderedEquals(['missing', 'new']),
    );
  });

  test('系統停止也會撤回等讀者關書的換源', () async {
    final book = _book('missing');
    inUse = {book.bookUrl};
    await shelve(book);
    await launched();
    await settled();
    final first = IdleBackgroundJob();
    work.begin(first, const BackgroundWorkStatus(title: '校驗書源', text: ''));
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    platform.onAction!('terminate');
    work.end(first);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    inUse = {};
    released.add(book.bookUrl);
    await settled();
    expect(sites.searches, isEmpty);
    expect((await shelf()).single.origin, 'missing');
  });

  test('舊的搜尋還沒退完就回前景，這時新刪的書源仍會換', () async {
    await shelve(_book('missing'));
    await shelve(_book('old', name: '新要求'));
    final gate = sites.gate = Completer<void>();
    await launched();
    await pumpEventQueue();
    expect(sites.searches, isNotEmpty);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    platform.onAction!('terminate');
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await db.bookSourceDao.deleteByUrl('old');
    await pumpEventQueue();
    gate.complete();
    await settled();
    expect(
      (await shelf()).map((book) => book.origin),
      unorderedEquals(['missing', 'new']),
    );
    expect(downloads, hasLength(1));
  });

  test('等下載收尾時系統停止，還沒換的書留在原處', () async {
    final lease = waitWith((_) async => platform.onAction!('terminate'));
    await launched();
    await shelve(_book('old'));
    await db.bookSourceDao.deleteByUrl('old');
    await settled();
    expect(lease.didRollBack, isTrue);
    expect(lease.didCommit, isFalse);
    expect((await shelf()).single.origin, 'old');
    expect(sites.searches, ['new']);
    expect(downloads, isEmpty);
  });

  test('ending it drops the books not reached yet; they are not searched '
      'again', () async {
    await launched();
    await shelve(_book('old'));
    await shelve(_book('old', name: '第二本'));
    sites.gate = Completer<void>();

    await db.bookSourceDao.deleteByUrl('old');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(work.current, same(auto));
    auto.endFromSystem();
    sites.gate!.complete();
    await settled();

    expect({for (final book in await shelf()) book.origin}, {'old'});
    expect(sites.searches, ['new'], reason: '只搜了第一本');
  });

  test(
    'what changed on the book while its sources were searched is kept',
    () async {
      await launched();
      await shelve(_book('old'));
      sites.gate = Completer<void>();

      await db.bookSourceDao.deleteByUrl('old');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final book = (await db.bookDao.getByUrl('old/夜雨'))!;
      await db.bookDao.upsert(book.copyWith(group: 4, customIntro: '改過的簡介'));
      sites.gate!.complete();
      await settled();

      final switched = (await shelf()).single;
      expect(switched.origin, 'new');
      expect((switched.group, switched.customIntro), (4, '改過的簡介'));
    },
  );

  test('the chapter title changed while searching, at the same index: a new '
      'source without that chapter is not switched to', () async {
    // 搜的時候同步把讀到的那一章改成「番外」（位置還是第 6 章）：新書源
    // 沒有這一章，對不到章名就不換（ADR 0069），不能因為照比例估出同一個
    // 位置就沿用驗證過「第6章」的候選。
    await launched();
    await shelve(_book('old'));
    sites.gate = Completer<void>();

    await db.bookSourceDao.deleteByUrl('old');
    // 等它照「第6章」開始搜了才改，測到的是搜完重對的那一段。
    for (var i = 0; i < 500 && sites.searches.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    expect(sites.searches, isNotEmpty);
    final book = (await db.bookDao.getByUrl('old/夜雨'))!;
    await db.bookDao.upsert(book.copyWith(durChapterTitle: '番外'));
    sites.gate!.complete();
    await settled();

    final kept = (await shelf()).single;
    expect(kept.origin, 'old');
    expect((kept.chapterIndex, kept.durChapterTitle), (5, '番外'));
  });

  test(
    'a book already on the shelf from the new source is not overwritten',
    () async {
      // 換過去會蓋掉那本的進度、書架少一本：兩本都留著。
      await launched();
      await shelve(_book('old'));
      await shelve(_book('new').copyWith(bookUrl: 'new/book', chapterIndex: 8));

      await db.bookSourceDao.deleteByUrl('old');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await settled();

      final books = {for (final b in await shelf()) b.bookUrl: b.chapterIndex};
      expect(books, {'old/夜雨': 5, 'new/book': 8});
    },
  );

  test('books that had no source before this version are searched once, on '
      'the first launch', () async {
    await shelve(_book('missing'));
    await launched();
    await settled();
    expect((await shelf()).single.origin, isNot('missing'));

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(PreferKey.orphanedBooksSwitched), isTrue);

    await shelve(_book('missing', name: '後來的書'));
    sites.searches.clear();
    await launched();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(sites.searches, isEmpty);
  });
}

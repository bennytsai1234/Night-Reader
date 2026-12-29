import 'dart:async';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/ai_find/ai_find_library.dart';
import 'package:night_reader/core/constant/book_type.dart';
import 'package:night_reader/core/constant/source_type.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/read_record_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/source/explore_kind.dart';
import 'package:night_reader/core/models/reading/read_record.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/network/network_service.dart';
import 'package:night_reader/core/source/book_source_service.dart';
import 'package:night_reader/features/search/ai_find/app_ai_find_library.dart';
import 'package:night_reader/features/search/models/search_scope.dart';
import 'package:night_reader/features/search/hidden_books.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../support/pending_searches.dart';

/// 書籍詳情照書源給：[infos] 照書源網址，精確搜尋找回同一本。
class _Sites extends BookSourceService {
  _Sites(this.infos);

  final Map<String, Book> infos;
  final List<String> asked = [];

  @override
  Future<Book> getBookInfo(
    BookSource source,
    Book book, {
    CancelToken? cancelToken,
  }) async {
    asked.add(source.bookSourceUrl);
    return infos[source.bookSourceUrl]!;
  }

  @override
  Future<List<SearchBook>> preciseSearch(
    BookSource source,
    String name,
    String author, {
    CancelToken? cancelToken,
  }) async => [
    SearchBook(
      bookUrl: '${source.bookSourceUrl}/$name',
      name: name,
      author: author,
      origin: source.bookSourceUrl,
      originName: source.bookSourceUrl,
    ),
  ];
}

/// 刻意在兩次連線之間改變來源，確認下一次連線前會重新核對。
class _ChangingSites extends _Sites {
  _ChangingSites(super.infos);

  final searched = <String>[];
  bool requestedContent = false;

  @override
  Future<List<SearchBook>> preciseSearch(
    BookSource source,
    String name,
    String author, {
    CancelToken? cancelToken,
  }) {
    searched.add(source.bookSourceUrl);
    return super.preciseSearch(source, name, author, cancelToken: cancelToken);
  }

  @override
  Future<List<BookChapter>> getChapterList(
    BookSource source,
    Book book, {
    int? chapterLimit,
    int? pageConcurrency,
    CancelToken? cancelToken,
    bool requireComplete = false,
  }) async {
    await getIt<BookSourceDao>().deleteByUrl(source.bookSourceUrl);
    return [
      BookChapter(
        bookUrl: book.bookUrl,
        url: '${book.bookUrl}/1',
        title: '第一章',
      ),
    ];
  }

  @override
  Future<String> getContent(
    BookSource source,
    Book book,
    BookChapter chapter, {
    String? nextChapterUrl,
    int? pageConcurrency,
    CancelToken? cancelToken,
  }) async {
    requestedContent = true;
    return '正文';
  }
}

class _Category extends BookSourceService {
  _Category(this.books);
  final List<SearchBook> books;

  @override
  Future<List<ExploreKind>> exploreKinds(
    String? exploreUrl, {
    BookSource? source,
    CancelToken? cancelToken,
  }) async => [const ExploreKind(title: '精選', url: '/list')];

  @override
  Future<List<SearchBook>> exploreBooks(
    BookSource source,
    String url, {
    int? page,
    CancelToken? cancelToken,
  }) async => books;
}

class _PausedWrites extends BookSourceDao {
  _PausedWrites(super.db);
  final started = Completer<Map<String, int>>();
  final release = Completer<void>();

  @override
  Future<void> updateRespondTimes(Map<String, int> times) async {
    started.complete(times);
    await release.future;
    await super.updateRespondTimes(times);
  }
}

/// 正式書庫接資料庫的那幾段：搜尋的時限與秘密、書架與閱讀紀錄。書源的搜尋
/// 換成記憶體裡的 [SearchBookLoader]，不連網站。
void main() {
  late AppDatabase db;

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    await GetIt.instance.reset();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    registerDatabase(db);
    await NetworkService().init(ephemeral: true);
    GetIt.instance.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
  });

  tearDown(() async {
    await NetworkService().cookieJar.deleteAll();
    await db.close();
    await GetIt.instance.reset();
  });

  Future<BookSource> addSource(String url, {String? header}) async {
    final source = BookSource(
      bookSourceUrl: url,
      bookSourceName: url,
      header: header,
    );
    await getIt<BookSourceDao>().upsertAll([source]);
    return source;
  }

  SearchBook found(String origin, String name, {String? intro}) => SearchBook(
    bookUrl: '$origin/$name',
    name: name,
    author: '作者',
    origin: origin,
    originName: origin,
    intro: intro,
  );

  test('AI 找書搜尋與發現遵守讀者的隱藏和放回', () async {
    final source = await addSource('https://books.test');
    await db.bookSourceDao.upsert(source..exploreUrl = '精選::/list');
    final books = [
      found(source.bookSourceUrl, '夜風'),
      found(source.bookSourceUrl, '夜色'),
    ];
    final searches = PendingSearches();
    addTearDown(searches.wait);
    final library = AppAiFindLibrary(
      onSearchSettled: searches.track,
      scope: SearchScope(),
      service: _Category(books),
      searchLoader: (source, key, {cancelToken, page = 1}) async => books,
    );
    final category = (
      url: source.bookSourceUrl,
      name: '書屋',
      kind: BookSourceKind.novel,
    );
    for (final hide in [true, false]) {
      final choices = HiddenBooks.current;
      await (hide ? choices.hide : choices.restore)(books.first);
      final search = await library.search(
        '夜',
        BookSourceKind.novel,
        CancelToken(),
      );
      final explore = await library.exploreBooks(category, 0, 1, CancelToken());
      final expected = [if (!hide) '夜風', '夜色'];
      expect(search.books.map((b) => b.name), unorderedEquals(expected));
      expect(explore.map((b) => b.name), expected);
    }
  });

  test('secrets of every source in the search results are collected before '
      'the results go to the AI', () async {
    await addSource(
      'https://a.test',
      header: '{"Authorization":"Bearer token-abc-123456"}',
    );
    await NetworkService().saveCookies(
      'https://a.test/',
      'sid=local-cookie-123',
    );
    final searches = PendingSearches();
    addTearDown(searches.wait);
    final library = AppAiFindLibrary(
      onSearchSettled: searches.track,
      scope: SearchScope(),
      searchLoader: (source, key, {cancelToken, page = 1}) async => [
        found(
          source.bookSourceUrl,
          '星海王之劍豪',
          intro: '登入後才看得到 Bearer token-abc-123456',
        ),
      ],
    );
    final result = await library.search(
      '星海王',
      BookSourceKind.novel,
      CancelToken(),
    );
    expect(result.books, hasLength(1));
    expect(library.secrets, contains('local-cookie-123'));
    expect(
      library.secrets,
      contains(contains('token-abc-123456')),
      reason: '只搜尋、還沒看詳情的書源也要收',
    );
  });

  // 同一輪幾個工具一起跑：後到的也要等書源的秘密讀好才交出結果，不然結果
  // 在秘密收進來之前就接進對話、沒遮掉。
  test('已讀取過的備用來源移出分組後，不再拿書名補查或抓詳情', () async {
    final a = await addSource('https://a.test');
    final b = await addSource('https://b.test');
    await db.bookSourceDao.upsertAll([
      a..bookSourceGroup = '選取組',
      b..bookSourceGroup = '選取組',
    ]);
    final first = found(a.bookSourceUrl, '夜風')..origins.add(b.bookSourceUrl);
    final sites = _ChangingSites({
      a.bookSourceUrl: first.toBook(),
      b.bookSourceUrl: found(b.bookSourceUrl, '夜風', intro: '補充').toBook(),
    });
    final library = AppAiFindLibrary(
      scope: SearchScope.fromGroups(['選取組']),
      service: sites,
    );
    await library.learnSecrets([a.bookSourceUrl, b.bookSourceUrl]);
    await db.bookSourceDao.upsert(b..bookSourceGroup = '別組');
    await library.detail(first, CancelToken());
    expect(sites.asked, [a.bookSourceUrl]);
    expect(sites.searched, isEmpty);
    await expectLater(
      library.detail(found(b.bookSourceUrl, '夜風'), CancelToken()),
      throwsA(isA<AiFindUnreadable>()),
    );
    expect(sites.asked, [a.bookSourceUrl]);
  });

  test('目錄回來前書源已被刪除，不再用舊書源查正文', () async {
    final a = await addSource('https://a.test');
    final book = found(a.bookSourceUrl, '夜風');
    final sites = _ChangingSites({a.bookSourceUrl: book.toBook()});
    final library = AppAiFindLibrary(scope: SearchScope(), service: sites);
    await expectLater(
      library.chapter(book, 1, CancelToken()),
      throwsA(isA<AiFindUnreadable>()),
    );
    expect(sites.requestedContent, isFalse);
    await expectLater(
      library.detail(book, CancelToken()),
      throwsA(isA<AiFindUnreadable>()),
    );
    expect(sites.asked, [a.bookSourceUrl]);
  });

  test('a second lookup of a source waits for its secrets', () async {
    await addSource('https://a.test');
    final secretsRead = Completer<Set<String>>();
    final library = AppAiFindLibrary(
      scope: SearchScope(),
      service: _Sites({
        'https://a.test': Book(
          bookUrl: 'https://a.test/x',
          name: '獵影人',
          origin: 'https://a.test',
          kind: '玄幻',
          intro: '簡介',
          wordCount: '10萬字',
        ),
      }),
      secretsOf: (_) => secretsRead.future,
    );
    final book = found('https://a.test', '獵影人');
    final first = library.detail(book, CancelToken());
    await pumpEventQueue();
    Set<String>? secretsWhenSecondDone;
    final second = library
        .detail(book, CancelToken())
        .then((_) => secretsWhenSecondDone = {...library.secrets});
    await pumpEventQueue();
    secretsRead.complete({'token-abc-123456'});
    await Future.wait([first, second]);

    expect(secretsWhenSecondDone, {'token-abc-123456'});
  });

  // 書源的規則看詳情時才寫進新的登入資料或 Cookie：工具的結果交回之前，
  // 讀過的書源的秘密要重讀（#529 第 52 條，AI 找書這邊）。
  test('a secret a rule writes while a tool runs is collected before the '
      'result goes back', () async {
    await addSource('https://a.test');
    var reads = 0;
    final library = AppAiFindLibrary(
      scope: SearchScope(),
      service: _Sites({
        'https://a.test': Book(
          bookUrl: 'https://a.test/x',
          name: '獵影人',
          origin: 'https://a.test',
          kind: '玄幻',
          intro: '簡介',
          wordCount: '10萬字',
        ),
      }),
      secretsOf: (_) async => reads++ == 0 ? const {} : {'fresh-secret-123'},
    );

    await library.detail(found('https://a.test', '獵影人'), CancelToken());

    expect(library.secrets, contains('fresh-secret-123'));
  });

  test('a detail without a word count or intro fills them from the other '
      'sources of the same book, keeping the main one', () async {
    for (final url in ['https://a.test', 'https://b.test', 'https://c.test']) {
      await addSource(url);
    }
    final sites = _Sites({
      'https://a.test': Book(
        bookUrl: 'https://a.test/x',
        name: '獵影人',
        origin: 'https://a.test',
        kind: '玄幻',
      ),
      'https://b.test': Book(
        bookUrl: 'https://b.test/x',
        name: '獵影人',
        origin: 'https://b.test',
        intro: '穿越後獵影',
      ),
      'https://c.test': Book(
        bookUrl: 'https://c.test/x',
        name: '獵影人',
        origin: 'https://c.test',
        intro: '別的簡介',
        wordCount: '120萬字',
      ),
    });
    final library = AppAiFindLibrary(scope: SearchScope(), service: sites);
    final book = found('https://a.test', '獵影人')
      ..origins.addAll(['https://b.test', 'https://c.test']);
    final detail = await library.detail(book, CancelToken());
    expect(detail.origin, 'https://a.test', reason: '還是主要書源那一本');
    expect(detail.kind, '玄幻');
    expect(detail.intro, '穿越後獵影', reason: '先補到的為準');
    expect(detail.wordCount, '120萬字');
    expect(sites.asked, ['https://a.test', 'https://b.test', 'https://c.test']);
  });

  test('a comic with an intro but no word count is not looked up elsewhere: '
      'comic sources rarely give one', () async {
    for (final url in ['https://a.test', 'https://b.test']) {
      await addSource(url);
    }
    final sites = _Sites({
      'https://a.test': Book(
        bookUrl: 'https://a.test/x',
        name: '星海',
        origin: 'https://a.test',
        intro: '航海冒險',
      ),
      'https://b.test': Book(
        bookUrl: 'https://b.test/x',
        name: '星海',
        origin: 'https://b.test',
        wordCount: '300話',
      ),
    });
    final library = AppAiFindLibrary(scope: SearchScope(), service: sites);
    final comic = found('https://a.test', '星海')
      ..type = BookType.image
      ..origins.add('https://b.test');
    final detail = await library.detail(comic, CancelToken());
    expect(detail.intro, '航海冒險');
    expect(sites.asked, ['https://a.test']);
  });

  test('the time limit hands back what has arrived even when a source never '
      'answers', () async {
    await addSource('https://fast.test');
    await addSource('https://stuck.test');
    final writes = _PausedWrites(db);
    await getIt.unregister<BookSourceDao>();
    getIt.registerSingleton<BookSourceDao>(writes);
    final stuck = Completer<List<SearchBook>>();
    late Future<void> settled;
    var done = false;
    final library = AppAiFindLibrary(
      scope: SearchScope(),
      onSearchSettled: (future) {
        settled = future.whenComplete(() => done = true);
      },
      searchLimit: const Duration(milliseconds: 200),
      searchLoader: (source, key, {cancelToken, page = 1}) =>
          source.bookSourceUrl == 'https://stuck.test'
          ? stuck.future
          : Future.value([found(source.bookSourceUrl, '星海王之劍豪')]),
    );
    final result = await library
        .search('星海王', BookSourceKind.novel, CancelToken())
        .timeout(const Duration(seconds: 5));
    expect(result.books.map((b) => b.name), ['星海王之劍豪']);
    expect(result.pending, 1);
    // 放行卡住的書源，等那次搜尋自己收尾（寫回書源回應時間）再關資料庫。
    expect(done, isFalse);
    stuck.complete(const []);
    final times = await writes.started.future;
    expect(times, contains('https://fast.test'));
    await Future<void>(() {});
    expect(done, isFalse);
    writes.release.complete();
    await settled;
    expect(done, isTrue);
    expect(
      (await writes.getByUrl('https://fast.test'))!.respondTime,
      times['https://fast.test'],
    );
  });

  test(
    'a failed response write reaches teardown after results return',
    () async {
      await addSource('https://fast.test');
      final writes = _PausedWrites(db);
      await getIt.unregister<BookSourceDao>();
      getIt.registerSingleton<BookSourceDao>(writes);
      final searches = PendingSearches();
      final library = AppAiFindLibrary(
        scope: SearchScope(),
        onSearchSettled: searches.track,
        searchLoader: (source, key, {cancelToken, page = 1}) async => [
          found(source.bookSourceUrl, '星海王之劍豪'),
        ],
      );
      final result = await library.search(
        '星海王',
        BookSourceKind.novel,
        CancelToken(),
      );
      expect(result.books, hasLength(1));
      await writes.started.future;
      final failure = StateError('寫入失敗');
      writes.release.completeError(failure);
      await Future<void>(() {});
      await expectLater(searches.wait(), throwsA(same(failure)));
    },
  );

  test('reading time of comics and audiobooks is matched by their record '
      'name; one only in the records keeps its kind', () async {
    await getIt<BookDao>().upsertAll([
      Book(
        bookUrl: 'https://a.test/comic',
        name: '漫畫',
        origin: 'https://a.test',
        type: SourceType.image,
        isInBookshelf: true,
      ),
      Book(
        bookUrl: 'https://a.test/novel',
        name: '小說',
        origin: 'https://a.test',
        isInBookshelf: true,
      ),
    ]);
    for (final (name, seconds) in [
      ('comic:漫畫', 3600),
      ('小說', 1800),
      ('audio:有聲', 600),
    ]) {
      await getIt<ReadRecordDao>().upsert(
        ReadRecord(bookName: name, deviceId: 'a', readTime: seconds),
      );
    }
    final shelf = await AppAiFindLibrary(scope: SearchScope()).shelf();
    final byName = {for (final entry in shelf) entry.name: entry};
    expect(byName.keys, unorderedEquals(['漫畫', '小說', '有聲']));
    expect(byName['漫畫']!.readSeconds, 3600);
    expect(byName['漫畫']!.onShelf, isTrue);
    expect(byName['小說']!.readSeconds, 1800);
    expect(byName['有聲']!.onShelf, isFalse);
    expect(byName['有聲']!.kind, BookSourceKind.audio);
  });

  test(
    'a shelf book from a source carries its category, the intro the '
    'source gave and the book to look at, and its source secrets are '
    'collected first; a local book or one whose source is gone has no book',
    () async {
      await addSource(
        'https://a.test',
        header: '{"Authorization":"Bearer token-abc-123456"}',
      );
      await getIt<BookDao>().upsertAll([
        Book(
          bookUrl: 'https://a.test/steal',
          name: '夜行高手',
          author: '小刀',
          origin: 'https://a.test',
          originName: 'A 站',
          kind: '都市,後宮',
          intro: '穿越後的豔遇人生',
          customIntro: '我自己寫的心得',
          isInBookshelf: true,
        ),
        Book(
          bookUrl: 'local://txt',
          name: '本地書',
          origin: BookType.localOrigin,
          isInBookshelf: true,
        ),
        Book(
          bookUrl: 'https://gone.test/x',
          name: '書源刪了',
          origin: 'https://gone.test',
          isInBookshelf: true,
        ),
      ]);
      final library = AppAiFindLibrary(scope: SearchScope());
      final shelf = await library.shelf();
      final byName = {for (final entry in shelf) entry.name: entry};
      final steal = byName['夜行高手']!;
      expect(steal.category, '都市,後宮');
      expect(steal.intro, '穿越後的豔遇人生', reason: '不送使用者自己改寫的簡介');
      expect(steal.book?.bookUrl, 'https://a.test/steal');
      expect(steal.book?.origin, 'https://a.test');
      expect(byName['本地書']!.book, isNull);
      expect(byName['書源刪了']!.book, isNull, reason: '只當口味看');
      expect(
        library.secrets,
        contains(contains('token-abc-123456')),
        reason: '分類與簡介是書源給的，送出前要能遮',
      );
    },
  );
}

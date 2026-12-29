import 'dart:async';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/background_work/background_work.dart';
import 'package:night_reader/core/background_work/reading_fetches.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/ai_find_dao.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/search_book_dao.dart';
import 'package:night_reader/core/database/dao/search_keyword_dao.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source/book_source_service.dart';
import 'package:night_reader/features/book_detail/change_cover_provider.dart';
import 'package:night_reader/features/book_detail/source/book_detail_change_source_provider.dart';
import 'package:night_reader/features/search/background_search.dart';
import 'package:night_reader/features/search/hidden_books.dart';
import 'package:night_reader/features/search/search_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/chinese_dictionary.dart';

/// 記下每次寫進搜尋快取的書；[full] 時像空間滿一樣寫不進去。
class _Cache extends SearchBookDao {
  _Cache(super.db);

  final List<String> written = [];
  bool full = false;
  Completer<void>? writing;

  @override
  Future<void> insertList(List<SearchBook> books) async {
    if (full) throw StateError('空間滿了');
    written.addAll([for (final book in books) _label(book)]);
    if (writing case final gate?) await gate.future;
    await super.insertList(books);
  }
}

String _label(SearchBook book) => '${book.originName}:${book.name}';

/// 換源抓目錄用：每本都有十章；搜尋都沒有結果。
class _Sites extends BookSourceService {
  int searches = 0;

  @override
  Future<List<SearchBook>> searchBooks(
    BookSource source,
    String key, {
    int page = 1,
    bool Function(String name, String author)? filter,
    bool Function(int size)? shouldBreak,
    CancelToken? cancelToken,
  }) {
    searches++;
    return Completer<List<SearchBook>>().future;
  }

  @override
  Future<Book> getBookInfo(
    BookSource source,
    Book book, {
    CancelToken? cancelToken,
  }) async => book;

  @override
  Future<List<BookChapter>> getChapterList(
    BookSource source,
    Book book, {
    int? chapterLimit,
    int? pageConcurrency,
    bool requireComplete = false,
    CancelToken? cancelToken,
  }) async => [
    for (var i = 0; i < 10; i++)
      BookChapter(url: '${book.bookUrl}/$i', title: '第$i章', index: i),
  ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadChineseDictionary);

  late AppDatabase db;
  late _Cache cache;
  late SearchProvider search;
  Completer<void>? late_;
  final requested = <(String, int)>[];

  setUp(() async {
    late_ = null;
    requested.clear();
    SharedPreferences.setMockInitialValues({});
    db = AppDatabase.forTesting(NativeDatabase.memory());
    cache = _Cache(db);
    await db.bookSourceDao.upsertAll([
      for (final (order, name) in ['甲', '乙', '丙'].indexed)
        BookSource(
          bookSourceUrl: 'https://$name.test',
          bookSourceName: name,
          customOrder: order,
        ),
    ]);
    final getIt = GetIt.instance;
    await getIt.reset();
    getIt
      ..registerSingleton<SharedPreferences>(
        await SharedPreferences.getInstance(),
      )
      ..registerSingleton<BookDao>(db.bookDao)
      ..registerSingleton<BookSourceDao>(db.bookSourceDao)
      ..registerSingleton<SearchBookDao>(cache)
      ..registerSingleton<SearchKeywordDao>(SearchKeywordDao(db))
      ..registerSingleton<AiFindDao>(AiFindDao(db));
  });

  tearDown(() async {
    await pumpEventQueue();
    await db.close();
    await GetIt.instance.reset();
  });

  /// 甲、乙、丙都搜得到《長歌》（乙是簡體）與《別的書》；[late_] 有給時丙要
  /// 等它才回來。
  Future<SearchProvider> open() async {
    Future<List<SearchBook>> load(
      BookSource source,
      String key, {
      CancelToken? cancelToken,
      int page = 1,
    }) async {
      final site = source.bookSourceName;
      requested.add((site, page));
      if (site == '丙') await late_?.future;
      return [
        for (final (i, name) in [
          if (site == '乙') '长歌' else '長歌',
          '別的書',
        ].indexed)
          SearchBook(
            bookUrl: '${source.bookSourceUrl}/$i',
            name: name,
            author: '作者',
            coverUrl: '${source.bookSourceUrl}/$i.jpg',
            origin: source.bookSourceUrl,
            originName: site,
          ),
      ];
    }

    final provider = SearchProvider(
      entrance: Future<void>.value(),
      searchLoader: load,
      backgroundSearches: BackgroundSearches(
        work: BackgroundWork(),
        directory: () async => throw StateError('不存檔'),
        loader: load,
        readingFetches: ReadingFetches(),
      ),
    );
    await provider.ready;
    return provider;
  }

  SearchBook card(String name) => search.results.firstWhere(
    (book) => book.name == name || (name == '長歌' && book.name == '长歌'),
  );

  /// 點開這張卡，等快取寫完；回傳這次寫了哪幾本。
  Future<List<String>> tap(String name) async {
    cache.written.clear();
    search.rememberOpenedCard(card(name));
    await pumpEventQueue();
    return cache.written.toList()..sort();
  }

  Future<List<String>> stored() async => [
    for (final book in await cache.getByNames(['長歌', '长歌', '別的書']))
      _label(book),
  ]..sort();

  group('one search', () {
    setUp(() async {
      search = await open();
    });
    tearDown(() => search.dispose());

    test('only opened books are stored, each once', () async {
      await search.search('長歌');
      await pumpEventQueue();
      expect(await stored(), isEmpty, reason: '還沒點開任何一本');

      expect(await tap('長歌'), ['丙:長歌', '乙:长歌', '甲:長歌']);
      expect(await tap('別的書'), ['丙:別的書', '乙:別的書', '甲:別的書']);
      expect(await tap('長歌'), isEmpty, reason: '已經存著的不重寫');
      expect(await stored(), hasLength(6));
    });

    test('下一頁三個來源都回同樣的書，不重寫也不繼續翻頁', () async {
      await search.search('夜');
      expect(await tap('長歌'), ['丙:長歌', '乙:长歌', '甲:長歌']);
      requested.clear();
      cache.written.clear();
      await search.loadMorePages();
      await pumpEventQueue();
      expect(requested, unorderedEquals([('甲', 2), ('乙', 2), ('丙', 2)]));
      expect(search.results, hasLength(2));
      expect(search.hasMorePages, isFalse);
      expect(cache.written, isEmpty);
    });

    test('同一網址的暫存內容過時，再點只更新有變的來源', () async {
      await search.search('夜');
      expect(await tap('長歌'), hasLength(3));
      final old = (await cache.getByNames(['长歌'])).single;
      await cache.upsert(old..intro = '舊簡介');
      expect(await tap('長歌'), ['乙:长歌']);
      expect((await cache.getByNames(['长歌'])).single.intro, isNull);
      expect(await tap('長歌'), isEmpty);
    });

    test('點開還沒寫完就又點了，接著搜也只寫一次', () async {
      await search.search('夜');
      final gate = cache.writing = Completer<void>();
      try {
        expect(await tap('長歌'), hasLength(3));
        search.rememberOpenedCard(card('長歌'));
        await search.loadMorePages();
      } finally {
        gate.complete();
      }
      await pumpEventQueue();
      expect(cache.written..sort(), ['丙:長歌', '乙:长歌', '甲:長歌']);
      expect(await stored(), cache.written);
    });

    test('點開寫失敗，下一頁即使都是舊結果也要補存', () async {
      await search.search('夜');
      cache.full = true;
      expect(await tap('長歌'), isEmpty);
      cache.full = false;
      await search.loadMorePages();
      await pumpEventQueue();
      expect(cache.written..sort(), ['丙:長歌', '乙:长歌', '甲:長歌']);
      expect(await stored(), cache.written);
    });

    test('a source that comes back later is stored for opened books', () async {
      late_ = Completer<void>();
      final searching = search.search('夜');
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(await tap('長歌'), ['乙:长歌', '甲:長歌']);
      cache.written.clear();
      late_!.complete();
      await searching;
      await pumpEventQueue();
      expect(cache.written, ['丙:長歌']);
    });

    test('opening again fills what was not stored or was cleared', () async {
      await search.search('長歌');
      cache.full = true;
      expect(await tap('長歌'), isEmpty);
      cache.full = false;
      expect(await tap('長歌'), hasLength(3), reason: '上次沒寫成功');

      // 另一個搜尋頁關掉時清掉整份快取。
      await cache.clearAll();
      expect(await tap('長歌'), hasLength(3), reason: '被清掉了');
    });

    test('a hidden source is not stored until it is put back', () async {
      await search.search('長歌');
      final hidden = SearchBook(
        bookUrl: 'https://甲.test/0',
        name: '長歌',
        author: '作者',
        origin: 'https://甲.test',
        originName: '甲',
      );
      await HiddenBooks.current.hide(hidden);
      expect(await tap('長歌'), ['丙:長歌', '乙:长歌']);
      cache.written.clear();
      await HiddenBooks.current.restore(hidden);
      await pumpEventQueue();
      expect(cache.written, ['甲:長歌']);
    });

    // 快取寫不進去時，換源與換封面照樣先列剛搜到的來源。
    test('changing source or cover lists what this search found', () async {
      cache.full = true;
      await search.search('長歌');
      await tap('長歌');
      final book = Book(
        bookUrl: 'https://甲.test/0',
        name: '長歌',
        author: '作者',
        origin: 'https://甲.test',
      );
      final sites = _Sites();
      final sources = BookDetailChangeSourceProvider(
        book,
        service: sites,
        autoStart: false,
      );
      unawaited(sources.startSearch());
      await pumpEventQueue();
      expect(
        [for (final result in sources.allResults) _label(result)]..sort(),
        ['丙:長歌', '乙:长歌'],
      );
      sources.dispose();

      final covers = ChangeCoverProvider(service: sites);
      final before = sites.searches;
      await covers.init('長歌', '作者');
      expect(
        [for (final cover in covers.covers.skip(1)) cover.book.originName],
        ['甲', '乙', '丙'],
        reason: '照書源順序',
      );
      expect(sites.searches, before, reason: '有現成的就不再搜');
      covers.dispose();
    });
  });

  test('candidates end with the search page', () async {
    search = await open();
    await search.search('長歌');
    await tap('長歌');
    search.dispose();
    await pumpEventQueue();
    expect(await stored(), isEmpty);

    final covers = ChangeCoverProvider(service: _Sites());
    addTearDown(covers.dispose);
    await covers.init('長歌', '作者');
    expect(covers.covers, hasLength(1), reason: '只剩恢復預設');
  });
}

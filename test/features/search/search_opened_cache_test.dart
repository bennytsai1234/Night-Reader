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
import 'package:night_reader/core/engine/web_book/book_list_entry.dart';
import 'package:night_reader/core/engine/web_book/book_list_parser.dart';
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
  int reads = 0;
  bool full = false;
  Completer<void>? reading;
  Completer<void>? writing;

  @override
  Future<List<SearchBook>> getByNames(Iterable<String> names) async {
    reads++;
    final books = await super.getByNames(names);
    if (reading case final gate?) await gate.future;
    return books;
  }

  @override
  Future<void> insertList(List<SearchBook> books) async {
    if (full) throw StateError('空間滿了');
    written.addAll([for (final book in books) _label(book)]);
    if (writing case final gate?) await gate.future;
    await super.insertList(books);
  }
}

String _label(SearchBook book) => '${book.originName}:${book.name}';

/// 換源抓目錄用：每本都有十章，沒有指定搜尋結果時停在等書源。
class _Sites extends BookSourceService {
  int searches = 0;
  List<SearchBook>? fresh;
  final checked = <String>{};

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
    if (fresh case final books?) {
      return Future.value([
        for (final book in books)
          if (book.origin == source.bookSourceUrl) book,
      ]);
    }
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
  }) async {
    checked.add(source.bookSourceUrl);
    return [
      for (var i = 0; i < 10; i++)
        BookChapter(url: '${book.bookUrl}/$i', title: '第$i章', index: i),
    ];
  }
}

/// 走正式解析，書名和作者相同時要讓書單真正執行提早結束的判斷。
class _ListSite extends _Sites {
  _ListSite({this.reverse = false});
  final bool reverse;

  @override
  Future<List<SearchBook>> searchBooks(
    BookSource source,
    String key, {
    int page = 1,
    bool Function(String name, String author)? filter,
    bool Function(int size)? shouldBreak,
    CancelToken? cancelToken,
  }) async {
    if (source.bookSourceName != '乙') return [];
    return BookListParser.parse(
      source: source
        ..ruleSearch = SearchRule(
          bookList: reverse ? '-class.item' : 'class.item',
          name: 'a@text',
          bookUrl: 'a@href',
          author: 'span@text',
        ),
      baseUrl: 'https://rows.test/results',
      body: [
        for (final url in ['a', 'b', 'c'])
          '<div class="item"><a href="/$url">長歌</a><span>作者</span></div>',
      ].join(),
      isSearch: true,
      filter: filter,
      shouldBreak: shouldBreak,
    );
  }
}

/// 只有搜尋回覆才有詳情和目錄，直接重開網址讀不到。
class _FormSite extends _Sites {
  final requests = <(String?, String?)>[];

  @override
  Future<Book> getBookInfo(
    BookSource source,
    Book book, {
    CancelToken? cancelToken,
  }) async {
    requests.add((book.infoHtml, book.tocHtml));
    if (book.infoHtml == null) throw StateError('缺少搜尋回覆');
    return book;
  }
}

/// 搜尋回覆附上的那一頁寫著幾個「章」，目錄就有幾章；一個都沒有就抓不到。
class _PageSite extends _FormSite {
  @override
  Future<List<BookChapter>> getChapterList(
    BookSource source,
    Book book, {
    int? chapterLimit,
    int? pageConcurrency,
    bool requireComplete = false,
    CancelToken? cancelToken,
  }) async {
    final count = '章'.allMatches(book.infoHtml!).length;
    if (count == 0) throw StateError('這一頁沒有目錄');
    return [
      for (var i = 0; i < count; i++)
        BookChapter(url: '${book.bookUrl}/$i', title: '第$i章', index: i),
    ];
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadChineseDictionary);

  late AppDatabase db;
  late _Cache cache;
  late SearchProvider search;
  Completer<void>? late_;
  final requested = <(String, int)>[];
  List<SearchBook> Function(String site, int page)? resultsFor;

  setUp(() async {
    late_ = null;
    requested.clear();
    resultsFor = null;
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
      if (resultsFor case final results?) return results(site, page);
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

  SearchBook result(
    String site, {
    String? author = '作者',
    int type = 0,
    String? url,
  }) => SearchBook(
    name: '長歌',
    author: author,
    type: type,
    origin: 'https://$site.test',
    originName: site,
    bookUrl: url ?? 'https://$site.test/0',
  );

  /// 點開這張卡，等快取寫完；回傳這次寫了哪幾本。
  Future<List<String>> tapCard(SearchBook selected) async {
    cache.written.clear();
    search.rememberOpenedCard(selected);
    await pumpEventQueue();
    return cache.written.toList()..sort();
  }

  Future<List<String>> tap(String name) => tapCard(card(name));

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
      cache.reads = 0;
      await search.loadMorePages();
      await pumpEventQueue();
      expect(requested, unorderedEquals([('甲', 2), ('乙', 2), ('丙', 2)]));
      expect(search.results, hasLength(2));
      expect(search.hasMorePages, isFalse);
      expect(cache.written, isEmpty);
      expect(cache.reads, lessThanOrEqualTo(1), reason: '整頁都沒變，只需一次核對');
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

    test('下一頁同一筆的簡介有更新，只存該來源，再點也不寫回舊內容', () async {
      resultsFor = (site, page) => [
        result(site)..intro = site == '乙' && page == 2 ? '新簡介' : '原簡介',
      ];
      await search.search('夜');
      expect(await tap('長歌'), hasLength(3));
      cache.written.clear();
      await search.loadMorePages();
      await pumpEventQueue();
      expect(cache.written, ['乙:長歌']);
      expect(await tap('長歌'), isEmpty);
      final books = await cache.getByNames(['長歌']);
      expect(books.singleWhere((b) => b.originName == '乙').intro, '新簡介');
      expect(search.hasMorePages, isFalse);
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

    test('同名不同作者或類別，只存點開那張卡的來源', () async {
      resultsFor = (site, _) => [
        switch (site) {
          '乙' => result(site, author: '另一位'),
          '丙' => result(site, type: 2),
          _ => result(site),
        },
      ];
      await search.search('夜');
      expect(search.results, hasLength(3));
      for (final site in ['甲', '乙', '丙']) {
        final selected = search.results.singleWhere(
          (b) => b.originName == site,
        );
        expect(await tapCard(selected), ['$site:長歌']);
      }
      expect(await stored(), hasLength(3));
    });

    test('同網址不同來源各有作者，改點另一張才換掉暫存的那一筆', () async {
      resultsFor = (site, _) => [
        if (site != '丙') result(site, author: site, url: 'https://book.test/1'),
      ];
      await search.search('夜');
      for (final site in ['甲', '乙']) {
        final selected = search.results.singleWhere((b) => b.author == site);
        expect(await tapCard(selected), ['$site:長歌']);
        expect(await stored(), ['$site:長歌']);
        expect(await tapCard(selected), isEmpty);
      }
    });

    test('兩張卡共用網址，翻頁只多了沒點過的作者，不來回覆寫', () async {
      resultsFor = (site, page) => [
        if (site != '丙')
          result(site, type: site == '甲' ? 0 : 2, url: 'https://book.test/1'),
        if (site == '甲' && page == 2)
          result(site, author: '另一位', url: 'https://甲.test/2'),
      ];
      await search.search('夜');
      for (final site in ['甲', '乙']) {
        final selected = search.results.singleWhere(
          (b) => b.originName == site,
        );
        expect(await tapCard(selected), ['$site:長歌']);
      }
      cache.written.clear();
      await search.loadMorePages();
      await pumpEventQueue();
      expect(search.results, hasLength(3));
      expect(cache.written, isEmpty);
      expect(await stored(), ['乙:長歌']);
    });

    test('放回第二位作者，缺作者的書拆出後不再跟著原卡補存', () async {
      final other = result('丙', author: '另一位');
      await HiddenBooks.current.hide(other);
      resultsFor = (site, _) => [
        switch (site) {
          '甲' => result(site, author: null)..latestChapterTitle = '第10章',
          '乙' => result(site),
          _ => other,
        },
      ];
      await search.search('夜');
      expect(search.results.single.author, '作者');
      expect(search.results.single.originName, '甲');
      expect(await tap('長歌'), ['乙:長歌', '甲:長歌']);
      await cache.clearAll();
      cache.written.clear();
      final gate = cache.reading = Completer<void>();
      try {
        search.rememberOpenedCard(card('長歌'));
        await HiddenBooks.current.restore(other);
      } finally {
        gate.complete();
      }
      await pumpEventQueue();
      expect(search.results, hasLength(3));
      expect(cache.written, ['乙:長歌']);
      cache.written.clear();
      await HiddenBooks.current.hide(other);
      await pumpEventQueue();
      expect(cache.written, ['甲:長歌']);
    });

    test('點開時沒作者，重試補到唯一作者，下一頁的另一位不混入', () async {
      var retry = false;
      resultsFor = (site, page) {
        if (site == '甲') return [result(site, author: '')];
        if (site == '丙') return [];
        if (!retry) throw StateError('稍後再試');
        return [
          if (page == 1)
            result(site)
          else
            result(site, author: '另一位', url: 'https://乙.test/1'),
        ];
      };
      await search.search('夜');
      expect(search.failedSources, 1);
      expect(await tap('長歌'), ['甲:長歌']);
      retry = true;
      cache.written.clear();
      await search.retryFailedSources();
      await pumpEventQueue();
      expect(search.results.single.author, '作者');
      expect(cache.written, ['乙:長歌']);
      cache.written.clear();
      await search.loadMorePages();
      await pumpEventQueue();
      expect(search.results, hasLength(3));
      expect(cache.written, isEmpty);
      expect(await stored(), ['乙:長歌', '甲:長歌']);
    });

    test('暫存被清掉，重試即使沒有新書也只補回點過的卡', () async {
      var retry = false;
      resultsFor = (site, _) {
        if (site != '丙') return [result(site, author: site)];
        if (!retry) throw StateError('稍後再試');
        return [];
      };
      await search.search('夜');
      expect(search.failedSources, 1);
      final opened = search.results.singleWhere((b) => b.author == '甲');
      expect(await tapCard(opened), ['甲:長歌']);
      await cache.clearAll();
      cache.written.clear();
      retry = true;
      await search.retryFailedSources();
      await pumpEventQueue();
      expect(search.failedSources, 0);
      expect(cache.written, ['甲:長歌']);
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

    Future<List<String>> offeredCovers() async {
      final picker = ChangeCoverProvider(service: _Sites());
      try {
        await picker.init('長歌', '作者');
        return [
          for (final choice in picker.covers.skip(1))
            choice.book.coverUrl as String,
        ];
      } finally {
        picker.dispose();
      }
    }

    Future<List<String>> offeredSources() async {
      final picker = BookDetailChangeSourceProvider(
        Book(
          bookUrl: 'https://甲.test/0',
          name: '長歌',
          author: '作者',
          origin: 'https://甲.test',
        ),
        service: _Sites(),
        autoStart: false,
      );
      try {
        unawaited(picker.startSearch());
        await pumpEventQueue();
        return [for (final choice in picker.allResults) choice.originName!]
          ..sort();
      } finally {
        picker.dispose();
      }
    }

    test('缺連結的書在搜尋中可用，隱藏後不會從另一輪搜尋的暫存回來', () async {
      final shared = BookListEntry.restored(
        result('乙', url: 'https://rows.test/list')..coverUrl = '書單圖.jpg',
        missingLink: true,
      );
      var initial = true;
      resultsFor = (site, _) => [
        if (site == '甲') result(site)..coverUrl = '甲.jpg',
        if (initial && site == '乙') shared,
      ];
      await search.search('長歌');
      await tap('長歌');
      expect(await offeredCovers(), contains('書單圖.jpg'));
      expect(await offeredSources(), ['乙']);
      await HiddenBooks.current.hide(shared);
      expect(await offeredSources(), isEmpty);
      initial = false;
      await search.search('另一輪');
      await tap('長歌');
      expect(await offeredCovers(), ['甲.jpg']);
      expect(await offeredSources(), isEmpty);
      expect(await stored(), ['甲:長歌']);
    });

    test('換封面能選沒有獨立連結的圖，不能把整頁網址存成一本書', () async {
      final source = (await db.bookSourceDao.getByUrl('https://乙.test'))!;
      await db.bookSourceDao.upsert(
        source..ruleSearch = SearchRule(coverUrl: 'img@src'),
      );
      final entry = BookListEntry.restored(
        result('乙', url: 'https://rows.test/list')..coverUrl = '書單圖.jpg',
        missingLink: true,
      );
      final sites = _Sites()..fresh = [entry];
      final picker = ChangeCoverProvider(service: sites);
      addTearDown(picker.dispose);
      await picker.init('長歌', '作者');
      expect(picker.covers.skip(1).single.book.coverUrl, entry.coverUrl);
      expect(await stored(), isEmpty);
    });

    for (final reverse in [false, true]) {
      test('同站第一筆藏起來，換源只抓可見的第一本，放回後照原順序（倒序 $reverse）', () async {
        final sites = _ListSite(reverse: reverse);
        final source = (await db.bookSourceDao.getByUrl('https://乙.test'))!;
        final rows = await sites.searchBooks(source, '長歌');
        expect(rows, hasLength(3));
        final picker = BookDetailChangeSourceProvider(
          Book(
            bookUrl: 'https://甲.test/0',
            name: '長歌',
            author: '作者',
            origin: 'https://甲.test',
          ),
          service: sites,
          autoStart: false,
        );
        addTearDown(picker.dispose);
        await picker.startSearch();
        final first = rows.singleWhere((row) => row.bookUrl.endsWith('/a'));
        expect(picker.allResults.single.bookUrl, first.bookUrl);
        await HiddenBooks.current.hide(first);
        await picker.startSearch();
        expect(picker.allResults.map((r) => r.bookUrl), [rows[1].bookUrl]);
        await HiddenBooks.current.restore(first);
        await picker.startSearch();
        expect(picker.allResults.map((r) => r.bookUrl), [first.bookUrl]);
      });
    }

    test('書單連結先回來，補存後面同一筆的有效網址，不改代表也不帶別人', () async {
      final shared = BookListEntry.restored(
        result('乙', url: 'https://rows.test/list')..latestChapterTitle = '第9章',
        missingLink: true,
      );
      final linked = result('乙', url: 'https://rows.test/item')
        ..coverUrl = '乙.jpg';
      var initial = true;
      resultsFor = (site, _) => [
        if (site == '甲') result(site)..coverUrl = '甲.jpg',
        if (initial && site == '乙') ...[
          shared,
          linked,
          result('乙', author: '別人', url: 'https://rows.test/other'),
        ],
      ];
      await search.search('長歌');
      final selected = search.results.singleWhere((b) => b.author == '作者');
      expect(selected.bookUrl, shared.bookUrl);
      await tapCard(selected);
      expect(
        (await cache.getByNames(['長歌'])).map((b) => b.bookUrl),
        unorderedEquals([linked.bookUrl, result('甲').bookUrl]),
      );
      initial = false;
      await search.search('夜');
      await tap('長歌');
      expect(await offeredCovers(), contains('乙.jpg'));
      expect(await offeredSources(), ['乙']);
    });

    for (final current in [false, true]) {
      test('換源用搜尋回覆內的目錄，只有網址的舊暫存不能擋住它（本輪有回覆 $current）', () async {
        final entry = result('乙')
          ..infoHtml = '搜尋表單回覆'
          ..tocHtml = '目錄';
        resultsFor = (site, _) => [
          if (site == '甲') result('甲'),
          if (current && site == '乙') entry,
        ];
        await search.search('長歌');
        if (!current) await cache.upsert(result('乙'));
        final sites = _FormSite()..fresh = [entry];
        final picker = BookDetailChangeSourceProvider(
          result('甲').toBook(),
          service: sites,
          autoStart: false,
        );
        addTearDown(picker.dispose);
        await picker.startSearch();
        expect(picker.allResults.single.originName, '乙');
        expect(picker.tocOf(picker.allResults.single)?.chapters, hasLength(10));
        expect(sites.requests, [if (!current) (null, null), ('搜尋表單回覆', '目錄')]);
      });
    }

    group('搜尋頁留著的那一頁和換源搜到的不同', () {
      late _PageSite sites;
      late BookDetailChangeSourceProvider picker;
      SearchBook page(String text) => result('乙')..infoHtml = text;
      int? chapters() => picker.chapterCountOf(picker.allResults.single);

      Future<void> open({required String kept, required String fresh}) async {
        resultsFor = (site, _) => [
          if (site == '甲') result('甲'),
          if (site == '乙') page(kept),
        ];
        await search.search('長歌');
        sites = _PageSite()..fresh = [page(fresh)];
        picker = BookDetailChangeSourceProvider(
          result('甲').toBook(),
          service: sites,
          autoStart: false,
        );
        addTearDown(picker.dispose);
        await picker.startSearch();
      }

      test('按重新搜尋就照這次的目錄，切換校驗作者也不退回舊的', () async {
        await open(kept: '章', fresh: '章');
        expect(chapters(), 1);
        expect(sites.requests, hasLength(1));

        sites.fresh = [page('章章')];
        await picker.refreshSearch();
        expect(chapters(), 2);
        expect(sites.requests, hasLength(2));
        await picker.startSearch();
        expect(chapters(), 2);
        expect(sites.requests, hasLength(2));
      });

      test('重新搜尋時書源搜不到了，不拿舊的那一頁充數', () async {
        await open(kept: '章', fresh: '章');
        sites.fresh = [];
        await picker.refreshSearch();
        expect(picker.allResults, isEmpty);
        await picker.startSearch();
        expect(picker.allResults, isEmpty);
      });

      test('留著的只有書單、讀不到目錄時，改用這次附上目錄的那一頁', () async {
        await open(kept: '只有書單', fresh: '章章');
        expect(chapters(), 2);
        expect(sites.requests, hasLength(2));
      });
    });

    test('另一頁也找到的書，隱藏後不從舊紀錄補回換封面，放回才列出', () async {
      final other = await open();
      addTearDown(other.dispose);
      await other.search('夜');
      await search.search('長歌');
      await tap('長歌');
      final hidden = result('丙');
      await HiddenBooks.current.hide(hidden);
      expect(await offeredCovers(), [
        'https://甲.test/0.jpg',
        'https://乙.test/0.jpg',
      ]);
      await HiddenBooks.current.restore(hidden);
      expect(await offeredCovers(), hasLength(3));
    });

    test('曾經存過的書，換源不再抓取已隱藏的目錄，放回仍能用', () async {
      await search.search('長歌');
      await tap('長歌');
      final hidden = result('丙');
      await HiddenBooks.current.hide(hidden);
      expect(await offeredSources(), ['乙']);
      await HiddenBooks.current.restore(hidden);
      expect(await offeredSources(), ['丙', '乙']);
    });

    test('兩頁都有這本書，換封面優先採用剛點開那頁，即使暫存寫入失敗', () async {
      await search.search('長歌');
      await tap('長歌');
      final other = await open();
      addTearDown(other.dispose);
      resultsFor = (site, page) => [result(site)..coverUrl = '換過-$site.jpg'];
      cache.full = true;
      await other.search('夜');
      other.rememberOpenedCard(other.results.single);
      await pumpEventQueue();
      expect(await offeredCovers(), ['換過-甲.jpg', '換過-乙.jpg', '換過-丙.jpg']);
      await tap('長歌');
      expect(await offeredCovers(), [
        'https://甲.test/0.jpg',
        'https://乙.test/0.jpg',
        'https://丙.test/0.jpg',
      ]);
    });

    test('下一頁補來新圖時，不把已失效的封面列回候選', () async {
      resultsFor = (site, page) => [result(site)..coverUrl = '$page-$site.jpg'];
      await search.search('長歌');
      await tap('長歌');
      await search.loadMorePages();
      await pumpEventQueue();
      expect(await offeredCovers(), ['2-甲.jpg', '2-乙.jpg', '2-丙.jpg']);
    });

    test('換源重新向網站查詢，隱藏的書不列出也不抓目錄', () async {
      final hidden = result('丙');
      await HiddenBooks.current.hide(hidden);
      final sites = _Sites()..fresh = [hidden, result('乙')];
      final picker = BookDetailChangeSourceProvider(
        Book(
          bookUrl: 'https://甲.test/0',
          name: '長歌',
          author: '作者',
          origin: 'https://甲.test',
        ),
        service: sites,
        autoStart: false,
      );
      addTearDown(picker.dispose);
      await picker.startSearch();
      expect(picker.allResults.single.originName, '乙');
      expect(sites.checked, {'https://乙.test'});
    });

    test('從書架重新找封面，隱藏項目不列出也不再寫回暫存', () async {
      final hidden = result('丙')..coverUrl = '藏起來.jpg';
      await HiddenBooks.current.hide(hidden);
      for (final site in ['乙', '丙']) {
        final source = (await db.bookSourceDao.getByUrl('https://$site.test'))!;
        await db.bookSourceDao.upsert(
          source..ruleSearch = SearchRule(coverUrl: 'img@src'),
        );
      }
      final sites = _Sites()
        ..fresh = [hidden, result('乙')..coverUrl = '可見.jpg'];
      final picker = ChangeCoverProvider(service: sites);
      addTearDown(picker.dispose);
      await picker.init('長歌', '作者');
      expect(picker.covers.skip(1).single.book.coverUrl, '可見.jpg');
      expect(await stored(), ['乙:長歌']);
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

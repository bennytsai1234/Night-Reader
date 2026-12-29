import 'dart:async';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/ai_find_dao.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/search_book_dao.dart';
import 'package:night_reader/core/database/dao/search_keyword_dao.dart';
import 'package:night_reader/core/utils/app_event_bus.dart';
import 'package:night_reader/core/constant/source_type.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/search/search_keyword.dart';
import 'package:night_reader/features/search/search_model.dart';
import 'package:night_reader/features/search/models/search_scope.dart';
import 'package:night_reader/features/search/search_provider.dart';
import 'package:night_reader/core/engine/web_book/book_list_entry.dart';
import 'package:night_reader/features/search/hidden_books.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 用 [loader] 搜的搜尋頁狀態，書源讀好才回來。
Future<SearchProvider> openSearch(
  SearchBookLoader loader, {
  BookSourceKind? initialKind,
}) async {
  final provider = SearchProvider(
    entrance: Future<void>.value(),
    initialKind: initialKind,
    searchLoader: loader,
  );
  // 等離開搜尋頁的清理寫完，才關資料庫。
  addTearDown(() async {
    provider.dispose();
    await pumpEventQueue();
  });
  await provider.ready;
  return provider;
}

void main() {
  late AppDatabase db;

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    final getIt = GetIt.instance;
    await getIt.reset();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    getIt
      ..registerSingleton<SharedPreferences>(
        await SharedPreferences.getInstance(),
      )
      ..registerSingleton<BookDao>(BookDao(db))
      ..registerSingleton<BookSourceDao>(BookSourceDao(db))
      ..registerSingleton<SearchBookDao>(SearchBookDao(db))
      ..registerSingleton<SearchKeywordDao>(SearchKeywordDao(db))
      ..registerSingleton<AiFindDao>(AiFindDao(db));
  });

  tearDown(() async {
    await db.close();
    await GetIt.instance.reset();
  });

  test('deleting a keyword keeps what the next page opens with in step with '
      'the database', () async {
    final dao = GetIt.instance<SearchKeywordDao>();
    // 51 筆：一次列最近 50 筆，刪掉一筆後第 51 筆補上來。
    for (var i = 0; i < 51; i++) {
      await dao.upsert(SearchKeyword(word: '詞$i', usage: 1, lastUseTime: i));
    }
    final provider = SearchProvider(entrance: Future<void>.value());
    addTearDown(provider.dispose);
    await provider.ready;
    expect(provider.history, hasLength(50));

    await provider.deleteHistoryKeyword(provider.historyKeywords.first);
    expect(provider.history, hasLength(50));
    expect(provider.history, contains('詞0'));

    // 下一次推入搜尋頁的第一幀就是資料庫會給的那 50 筆。
    final next = SearchProvider(entrance: Completer<void>().future);
    addTearDown(next.dispose);
    expect(next.historyLoaded, isTrue);
    expect(next.history, provider.history);
  });

  test('a submitted search is in progress before the engine starts', () async {
    final provider = SearchProvider(entrance: Future<void>.value());
    addTearDown(provider.dispose);

    final searching = provider.search('斗數');
    // 存歷史、讀書源清單的空檔裡不能被當成「沒有結果」。
    expect(provider.isSearching, isTrue);
    expect(provider.results, isEmpty);

    await searching;
    expect(provider.isSearching, isFalse);
  });

  group('held result order', () {
    SearchBook book(String name, {int sources = 1}) {
      final card = SearchBook(
        bookUrl: 'https://b.example/$name',
        name: name,
        author: '作者',
        origin: 'https://s0.example',
        originName: '書源0',
      );
      for (var i = 1; i < sources; i++) {
        card.addOrigin('https://s$i.example', name: '書源$i');
      }
      return card;
    }

    List<String> names(SearchProvider provider) =>
        provider.results.map((b) => b.name).toList();

    /// 等建構時的非同步載入跑完，測試結束關掉資料庫後才不會再去讀。
    Future<SearchProvider> settledProvider() async {
      final provider = SearchProvider(entrance: Future<void>.value());
      addTearDown(provider.dispose);
      await pumpEventQueue();
      return provider;
    }

    test(
      'once held, shown books stay put and new books go to the end',
      () async {
        final provider = await settledProvider();
        provider.updateSortMode(SearchResultSortMode.sourceCount);

        provider.onSearchSuccess([book('甲', sources: 2), book('乙')]);
        provider.holdResultOrder();
        // 乙多了來源、新來的丙來源最多：照排序都該往前，但順序已固定。
        provider.onSearchSuccess([
          book('丙', sources: 5),
          book('乙', sources: 3),
          book('甲', sources: 2),
        ]);

        expect(names(provider), ['甲', '乙', '丙']);
        expect(provider.results[1].origins.length, 3);
      },
    );

    test('屏蔽詞：書名或作者含有的不列，記在手機上，「清除」不清它', () async {
      SearchBook by(String name, String author) => SearchBook(
        bookUrl: 'https://b.example/$name',
        name: name,
        author: author,
        origin: 'https://s0.example',
        originName: '書源0',
      );
      final provider = await settledProvider();
      provider.onSearchSuccess([
        by('夜雨聽書', '沈知秋'),
        by('穿越之霸道總裁', '某人'),
        by('山海經異聞錄', '廣告作者'),
      ]);
      await provider.setBlockedWords('霸道、 廣告');
      expect(names(provider), ['夜雨聽書']);

      provider.clearResultFilters();
      expect(names(provider), ['夜雨聽書']);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('search_blocked_words'), '霸道、 廣告');

      final again = await settledProvider();
      expect(again.blockedWords, '霸道、 廣告');
    });

    test('choosing a sort order re-sorts and releases the hold', () async {
      final provider = await settledProvider();
      provider.updateSortMode(SearchResultSortMode.sourceCount);

      provider.onSearchSuccess([book('甲')]);
      provider.holdResultOrder();
      provider.onSearchSuccess([book('甲'), book('乙', sources: 2)]);
      expect(names(provider), ['甲', '乙']);

      provider.updateSortMode(SearchResultSortMode.sourceCount);
      expect(names(provider), ['乙', '甲']);
    });

    test('a cover found on the detail page stays on the card until the next '
        'search', () async {
      final provider = await settledProvider();
      final opened = book('甲');
      provider.onSearchSuccess([opened, book('乙')]);
      provider.rememberOpenedCard(opened);

      // 詳情還沒回報封面，同一本書就換了代表來源（bookUrl 不同）。
      final replaced = book('甲')..bookUrl = 'https://other.example/甲';
      provider.onSearchSuccess([replaced, book('乙')]);
      AppEventBus().fire(
        AppEventBus.bookCover,
        data: const BookCoverEvent(
          bookUrl: 'https://b.example/甲',
          cover: 'local:///covers/甲.jpg',
          origin: 'https://s0.example',
        ),
      );
      await pumpEventQueue();
      expect(provider.covers.of(replaced)?.url, 'local:///covers/甲.jpg');
      expect(provider.covers.of(provider.results.last), isNull);

      await provider.search('另一本');
      expect(provider.covers.of(replaced), isNull);
    });
  });

  test('suggestions list matching history first, then shelf titles, each '
      'word once', () async {
    await GetIt.instance<SearchKeywordDao>().saveKeyword('夜讀');
    await GetIt.instance<BookDao>().upsertAll([
      for (final name in ['夜讀', '夜讀外傳', '白晝'])
        Book(
          bookUrl: 'https://b.example/$name',
          origin: 'https://s.example',
          name: name,
          author: '作者',
          isInBookshelf: true,
        ),
    ]);
    final provider = SearchProvider(entrance: Future<void>.value());
    addTearDown(provider.dispose);
    await pumpEventQueue();

    final suggestions = provider.suggestionsFor('夜');
    expect(suggestions.map((s) => s.word), ['夜讀', '夜讀外傳']);
    expect(suggestions.map((s) => s.fromBookshelf), [false, true]);
    expect(provider.suggestionsFor('  '), isEmpty);
  });

  test('leaving search clears the stored results', () async {
    final dao = GetIt.instance<SearchBookDao>();
    await dao.insertList([
      SearchBook(
        bookUrl: 'https://b.example/夜讀',
        name: '夜讀',
        author: '作者',
        origin: 'https://s.example',
      ),
    ]);
    final provider = SearchProvider(entrance: Future<void>.value());
    await pumpEventQueue();

    provider.dispose();
    await pumpEventQueue();

    expect(await dao.getByNames(['夜讀']), isEmpty);
  });

  test('the chosen search scope is remembered', () async {
    final provider = SearchProvider(entrance: Future<void>.value());
    addTearDown(provider.dispose);

    await provider.updateSearchScope(SearchScope.fromGroups(['精選']));
    await Future<void>.delayed(Duration.zero);

    final restored = SearchScope.fromPrefs(
      await SharedPreferences.getInstance(),
    );
    expect(restored.displayNames, ['精選']);
  });

  group('search by kind', () {
    /// 每個書源搜到一本書，書名是書源名；聚合源搜到的是漫畫。
    final asked = <String>[];
    Future<List<SearchBook>> loader(
      BookSource source,
      String key, {
      CancelToken? cancelToken,
      int page = 1,
    }) async {
      asked.add(source.bookSourceName);
      return [
        SearchBook(
          bookUrl: '${source.bookSourceUrl}/book',
          name: source.bookSourceName,
          author: '作者',
          origin: source.bookSourceUrl,
          originName: source.bookSourceName,
          type: source.isAggregateSource
              ? SourceType.image
              : source.bookSourceType,
        ),
      ];
    }

    BookSource source(String name, int type, {bool aggregate = false}) =>
        BookSource(
          bookSourceUrl: 'https://$name.example',
          bookSourceName: name,
          bookSourceType: type,
          jsLib: aggregate ? 'function m(){ book.type = 64; }' : null,
        );

    Future<SearchProvider> provider({BookSourceKind? initialKind}) async {
      asked.clear();
      return openSearch(loader, initialKind: initialKind);
    }

    List<String> names(SearchProvider provider) =>
        provider.results.map((b) => b.name).toList();

    test('starts with novels: only novel sources and aggregates are asked, '
        'and only novels are listed', () async {
      await GetIt.instance<BookSourceDao>().upsertAll([
        source('小說站', SourceType.book),
        source('漫畫站', SourceType.image),
        source('聽書站', SourceType.audio),
        source('聚合站', SourceType.book, aggregate: true),
      ]);
      final search = await provider();
      expect(search.kinds, [
        BookSourceKind.novel,
        BookSourceKind.comic,
        BookSourceKind.audio,
      ]);
      expect(search.kind, BookSourceKind.novel);

      await search.search('夜');
      expect(asked..sort(), ['小說站', '聚合站']);
      expect(names(search), ['小說站']);

      // 換成漫畫就照新的類別重搜：聚合站搜到的漫畫列出來。
      asked.clear();
      search.setKind(BookSourceKind.comic);
      await pumpEventQueue();
      expect(asked..sort(), ['漫畫站', '聚合站']);
      expect(names(search)..sort(), ['漫畫站', '聚合站']);
    });

    test('a search opened for a comic starts with comics', () async {
      await GetIt.instance<BookSourceDao>().upsertAll([
        source('小說站', SourceType.book),
        source('漫畫站', SourceType.image),
      ]);
      final search = await provider(initialKind: BookSourceKind.comic);
      expect(search.kind, BookSourceKind.comic);
    });

    test('with one kind of source nothing is filtered: an aggregate\'s comic '
        'is still listed', () async {
      await GetIt.instance<BookSourceDao>().upsertAll([
        source('小說站', SourceType.book),
        source('聚合站', SourceType.book, aggregate: true),
      ]);
      final search = await provider();
      expect(search.kinds, [BookSourceKind.novel]);

      await search.search('夜');
      expect(names(search)..sort(), ['小說站', '聚合站']);
    });

    test('單一類別搜尋翻頁時略過改成漫畫的小說源，聚合源照樣搜', () async {
      final dao = GetIt.instance<BookSourceDao>();
      await dao.upsertAll([
        source('甲', SourceType.book),
        source('乙', SourceType.book),
        source('丙', SourceType.book, aggregate: true),
      ]);
      final search = await provider();
      await search.search('夜');
      expect(search.kinds, [BookSourceKind.novel]);
      expect(asked, unorderedEquals(['甲', '乙', '丙']));

      await dao.upsertAll([
        source('甲', SourceType.image),
        source('丙', SourceType.image, aggregate: true),
      ]);
      asked.clear();
      await search.loadMorePages();
      expect(asked, unorderedEquals(['乙', '丙']));
      expect(names(search), unorderedEquals(['甲', '乙', '丙']));
      expect(search.hasMorePages, isFalse);
    });

    test('a chosen kind with no sources falls back to the first kind there '
        'is', () async {
      await GetIt.instance<BookSourceDao>().upsertAll([
        source('漫畫站', SourceType.image),
        source('聽書站', SourceType.audio),
      ]);
      final search = await provider();
      expect(search.kind, BookSourceKind.comic);
    });

    test(
      'the next search page draws the kind capsule on its first frame',
      () async {
        await GetIt.instance<BookSourceDao>().upsertAll([
          source('小說站', SourceType.book),
          source('漫畫站', SourceType.image),
        ]);
        await provider();
        await pumpEventQueue();

        final next = SearchProvider(entrance: Completer<void>().future);
        addTearDown(() async {
          next.dispose();
          await pumpEventQueue();
        });
        expect(next.kinds, [BookSourceKind.novel, BookSourceKind.comic]);
        expect(next.kindCounts[BookSourceKind.comic], 1);
      },
    );
  });

  group('重組後的詳情封面', () {
    const origin = 'https://a.test';
    const detail = (origin: origin, url: '$origin/detail.png');
    const chosen = (origin: origin, url: 'local:///covers/chosen.png');

    SearchBook book(String path, {String author = '甲', int chapter = 1}) =>
        SearchBook(
          name: '試讀',
          origin: origin,
          bookUrl: '$origin/$path',
          author: author,
          latestChapterTitle: '第$chapter章',
        );

    Future<SearchProvider> searchPages(List<List<SearchBook>> pages) async {
      final origins = {
        for (final page in pages)
          for (final b in page) b.origin,
      };
      await GetIt.instance<BookSourceDao>().upsertAll([
        for (final url in origins)
          BookSource(bookSourceUrl: url, bookSourceName: url),
      ]);
      final provider = await openSearch(
        (source, key, {page = 1, cancelToken}) async => [
          for (final b in pages[page - 1])
            if (b.origin == source.bookSourceUrl) b,
        ],
      );
      await provider.search('試讀');
      return provider;
    }

    Future<void> report(
      SearchBook opened,
      CoverRef cover, {
      bool reset = false,
      SearchBook? searchCard,
    }) async {
      AppEventBus().fire(
        AppEventBus.bookCover,
        data: BookCoverEvent(
          bookUrl: opened.bookUrl,
          searchCard: searchCard,
          origin: cover.origin,
          cover: cover.url,
          chosen: cover == chosen,
          changed: reset || cover == chosen,
        ),
      );
      await pumpEventQueue();
    }

    test('同源同名的另一筆還在，已藏那筆晚到的回報連放回後都不採用', () async {
      final first = book('first', chapter: 9);
      final second = book('second');
      final provider = await searchPages([
        [first, second],
      ]);
      provider.rememberOpenedCard(provider.results.single);
      final undo = await HiddenBooks.current.hide(first);
      expect(provider.results.single.bookUrl, second.bookUrl);
      await report(first, detail);
      expect(provider.covers.of(provider.results.single), isNull);
      expect(await undo!(), isTrue);
      expect(provider.covers.of(provider.results.single), isNull);
    });

    test('詳情回報同源另一筆借來的圖，提供它的那筆已隱藏就不再用', () async {
      final first = book('first', chapter: 9);
      final second = book('second')..cover = detail;
      final provider = await searchPages([
        [first, second],
      ]);
      final card = provider.results.single;
      expect(provider.covers.of(card), detail);
      provider.rememberOpenedCard(card);
      await HiddenBooks.current.hide(second);
      await report(first, detail);
      expect(provider.results.single.covers, isEmpty);
      expect(provider.covers.of(provider.results.single), isNull);
    });

    test('書籍網址相同的兩個書源，晚到的詳情圖只回到提供它的那筆', () async {
      final first = book('shared');
      final second = book('shared', author: '乙')..origin = 'https://b.test';
      final provider = await searchPages([
        [first, second],
      ]);
      SearchBook card(SearchBook book) =>
          provider.results.singleWhere((b) => b.origin == book.origin);
      provider.rememberOpenedCard(card(first));
      provider.rememberOpenedCard(card(second));
      await report(first, detail);
      expect(provider.covers.of(card(first)), detail);
      expect(provider.covers.of(card(second)), isNull);
    });

    test('換了代表結果，重新點開恢復預設時能放掉原來那筆的手選圖', () async {
      final first = book('first');
      final second = book('newer', chapter: 5)..cover = detail;
      final provider = await searchPages([
        [first],
        [second],
      ]);
      provider.rememberOpenedCard(provider.results.single);
      await report(first, chosen);
      await provider.loadMorePages();
      final next = provider.results.single;
      expect(next.bookUrl, second.bookUrl);
      expect(provider.covers.of(next), chosen);
      provider.rememberOpenedCard(next);
      await report(second, detail, reset: true);
      expect(provider.covers.of(next), detail);
    });

    BookListEntry row(String author, int chapter) => BookListEntry.restored(
      book('list', author: author, chapter: chapter),
      missingLink: true,
    );

    test('同一書單兩本書各自點開，較早那本的詳情圖晚到仍只回原書', () async {
      final first = row('甲', 9);
      final second = row('乙', 2);
      final provider = await searchPages([
        [first, second],
      ]);
      final a = provider.results.singleWhere((book) => book.author == '甲');
      final b = provider.results.singleWhere((book) => book.author == '乙');
      provider.rememberOpenedCard(a);
      provider.rememberOpenedCard(b);
      // 只有書單網址時不能猜最後點開的那一本。
      await report(a, detail);
      expect(provider.covers.of(a), isNull);
      expect(provider.covers.of(b), isNull);
      await report(a, detail, searchCard: a);
      expect(provider.covers.of(b), isNull);
      expect(provider.covers.of(a), detail);
      await report(b, chosen, searchCard: b);
      expect(provider.covers.of(b), chosen);
      expect(provider.covers.of(a), detail);
    });

    test('同一書單裡的兩筆都缺連結，補作者後長按仍對應章節較新的原書', () async {
      final unknown = row('', 9);
      final known = row('甲', 3);
      final provider = await searchPages([
        [known, unknown],
      ]);
      final card = provider.results.single;
      expect(card.latestChapterTitle, unknown.latestChapterTitle);
      expect(card.author, known.author);
      expect(provider.originalOf(card), same(unknown));
    });

    test('缺獨立連結時，手選封面跟著原始書合卡、拆卡，恢復預設才換回', () async {
      final unknown = row('', 1);
      final known = row('甲', 3);
      final other = row('乙', 5);
      final provider = await searchPages([
        [unknown],
        [known],
        [other],
      ]);
      final opened = provider.results.single;
      provider.rememberOpenedCard(opened);
      await report(unknown, chosen, searchCard: opened);
      await provider.loadMorePages();
      expect(provider.results.single.author, '甲');
      await report(unknown, detail, searchCard: opened);
      expect(provider.covers.of(provider.results.single), chosen);

      await provider.loadMorePages();
      SearchBook by(String author) =>
          provider.results.singleWhere((b) => b.author == author);
      expect(provider.originalOf(by('甲')), same(known));
      expect(provider.covers.of(by('甲')), isNull);
      expect(provider.covers.of(by('乙')), isNull);
      expect(provider.covers.of(by('')), chosen);
      await report(unknown, detail, searchCard: opened, reset: true);
      expect(provider.covers.of(by('')), detail);
    });
  });

  test('隱藏後翻頁、篩選與放回都保留同名書的另一來源', () async {
    await GetIt.instance<BookSourceDao>().upsertAll([
      BookSource(bookSourceUrl: 'https://a.test', bookSourceName: '甲站'),
      BookSource(bookSourceUrl: 'https://b.test', bookSourceName: '乙站'),
    ]);
    final search = await openSearch(
      (source, key, {page = 1, cancelToken}) async => [
        if (page <= 2)
          BookListEntry.restored(
            SearchBook(
              origin: source.bookSourceUrl,
              originName: source.bookSourceName,
              bookUrl: 'https://offer.test/$page',
              name: '夜$page',
              author: '遠山',
            ),
            site: BookSite.outside,
          ),
      ],
    );
    await search.search('夜');
    expect(search.results.single.origins, hasLength(2));
    final original = search.originalOf(search.results.single);
    await HiddenBooks.current.hide(original);
    expect(search.hidden.single.origin, original.origin);
    expect(search.results.single.origins, hasLength(1));
    expect(search.results.single.origin, isNot(original.origin));
    await search.loadMorePages();
    expect(search.results, hasLength(2));
    expect(search.hidden, hasLength(2));
    search.toggleSourceFilter(original.originName!);
    expect(search.results, isEmpty);
    expect(search.hidden, hasLength(2));
    expect(search.availableSourceFilters, contains(original.originName));
    search.setAuthorFilter('別人');
    expect(search.hidden, isEmpty);
    search.clearResultFilters();
    await HiddenBooks.current.restore(original);
    expect(search.results.first.origins, hasLength(2));
    expect(search.hidden.single.name, '夜2');
    await search.loadMorePages();
    expect(search.hasMorePages, isFalse);
  });

  // 同 Legado `SearchModel`：結果捲到底時接著搜下一頁（`{{page}}` 加一），
  // 搜不到新書的書源就不再往下搜。
  group('next page', () {
    final asked = <String>[];
    Completer<void>? gate;

    /// 預設甲站一頁一本、第 3 頁沒了；乙站不理頁碼，每頁都回同一本。
    List<String> defaultPages(String site, int page) =>
        site == '甲站' ? (page < 3 ? ['甲$page'] : []) : ['乙1'];
    var pageBooks_ = defaultPages;

    Future<List<SearchBook>> loader(
      BookSource source,
      String key, {
      CancelToken? cancelToken,
      int page = 1,
    }) async {
      asked.add('${source.bookSourceName}$page');
      if (page > 1) await gate?.future;
      return [
        for (final name in pageBooks_(source.bookSourceName, page))
          SearchBook(
            bookUrl: '${source.bookSourceUrl}/$name',
            name: name,
            author: '作者',
            origin: source.bookSourceUrl,
            originName: source.bookSourceName,
          ),
      ];
    }

    Future<SearchProvider> provider({
      List<String> Function(String site, int page)? pageBooks,
    }) async {
      asked.clear();
      gate = null;
      pageBooks_ = pageBooks ?? defaultPages;
      await GetIt.instance<BookSourceDao>().upsertAll([
        BookSource(bookSourceUrl: 'https://a.example', bookSourceName: '甲站'),
        BookSource(bookSourceUrl: 'https://b.example', bookSourceName: '乙站'),
      ]);
      return openSearch(loader);
    }

    List<String> names(SearchProvider provider) =>
        provider.results.map((b) => b.name).toList()..sort();

    test('loads the next page from the sources that found new books', () async {
      final search = await provider();
      await search.search('夜');
      expect(names(search), ['乙1', '甲1']);
      expect(search.hasMorePages, isTrue);
      // 不論怎麼捲到底（滾輪、觸控板沒有拖曳），接著搜的書都接在尾端。
      expect(search.resultOrderHeld, isFalse);

      asked.clear();
      await search.loadMorePages();
      expect(asked..sort(), ['乙站2', '甲站2']);
      expect(search.resultOrderHeld, isTrue);
      expect(names(search), ['乙1', '甲1', '甲2']);

      // 乙站第 2 頁沒有新書，不再搜；甲站第 3 頁沒了，之後就沒有下一頁。
      asked.clear();
      await search.loadMorePages();
      expect(asked, ['甲站3']);
      expect(search.hasMorePages, isFalse);

      asked.clear();
      await search.loadMorePages();
      expect(asked, isEmpty);
    });

    // 兩站第 1 頁搜到同一本（網址不同）、合成一張卡；乙站不理頁碼，之後每頁
    // 都回同一本，不能被當成新書一直搜下去。
    test('a source repeating a merged book stops paging', () async {
      final search = await provider(
        pageBooks: (site, page) => switch ((site, page)) {
          ('甲站', 1) => ['同'],
          ('甲站', _) => [],
          _ => ['同'],
        },
      );
      await search.search('夜');
      expect(names(search), ['同']);

      await search.loadMorePages();
      expect(search.hasMorePages, isFalse);
      asked.clear();
      await search.loadMorePages();
      expect(asked, isEmpty);
    });

    // 精準搜尋濾掉第 1 頁的書，仍要接著搜第 2 頁：有沒有下一頁照過濾前的書。
    test('precision search still pages past a filtered first page', () async {
      final search = await provider(
        pageBooks: (site, page) => switch ((site, page)) {
          ('甲站', 1) => ['無關'],
          ('甲站', 2) => ['夜行'],
          _ => [],
        },
      );
      await search.togglePrecisionSearch();
      await search.search('夜');
      expect(names(search), isEmpty);
      expect(search.hasMorePages, isTrue);

      await search.loadMorePages();
      expect(names(search), ['夜行']);
    });

    // 停用、刪掉、換了類別的書源不再往下搜，改過規則的照新的搜；這段時間
    // 才加入的書源沒搜過第 1 頁，不從第 2 頁插進來。
    test(
      'the next page goes only to sources that can still be searched',
      () async {
        final dao = GetIt.instance<BookSourceDao>();
        final searchUrls = <String?>[];
        asked.clear();
        gate = null;
        pageBooks_ = (site, page) => ['$site$page'];
        await dao.upsertAll([
          for (final name in ['留', '停', '刪', '換', '改'])
            BookSource(
              bookSourceUrl: 'https://$name.example',
              bookSourceName: name,
              searchUrl: '/old?q={{key}}&page={{page}}',
            ),
          // 書源不只一類時才照類別送；有聲的這次不搜。
          BookSource(
            bookSourceUrl: 'https://聽.example',
            bookSourceName: '聽',
            bookSourceType: 1,
          ),
        ]);
        final search = await openSearch((source, key, {cancelToken, page = 1}) {
          if (page > 1) searchUrls.add(source.searchUrl);
          return loader(source, key, cancelToken: cancelToken, page: page);
        });
        await search.search('夜');
        expect(names(search), hasLength(5));

        Future<void> change(String name, void Function(BookSource) edit) async {
          final source = (await dao.getByUrl('https://$name.example'))!;
          edit(source);
          await dao.upsert(source);
        }

        await change('停', (source) => source.enabled = false);
        await dao.deleteByUrl('https://刪.example');
        await change('換', (source) => source.bookSourceType = 1);
        await change('改', (source) => source.searchUrl = '/new');
        await dao.upsert(
          BookSource(bookSourceUrl: 'https://新.example', bookSourceName: '新'),
        );

        asked.clear();
        await search.loadMorePages();
        expect(asked..sort(), ['改2', '留2']);
        expect(searchUrls, contains('/new'));
        expect(names(search), [
          '停1',
          '刪1',
          '換1',
          '改1',
          '改2',
          '留1',
          '留2',
        ], reason: '已經搜到的書留著');

        // 剩下的也都停用：不再送，也沒有下一頁了。
        await change('留', (source) => source.enabled = false);
        await change('改', (source) => source.enabled = false);
        asked.clear();
        await search.loadMorePages();
        expect(asked, isEmpty);
        expect(search.hasMorePages, isFalse);
        expect(search.isSearching, isFalse);
      },
    );

    // 同 Legado `isManualStopSearch`：讀者按了結束，捲到底不再自己搜下去。
    test('pressing stop while loading more stops loading pages', () async {
      final search = await provider();
      await search.search('夜');
      gate = Completer<void>();
      final more = search.loadMorePages();
      await pumpEventQueue();
      expect(search.isSearching, isTrue);
      search.stopSearch();
      gate!.complete();
      await more;
      expect(search.hasMorePages, isFalse);

      asked.clear();
      await search.loadMorePages();
      expect(asked, isEmpty);
    });
  });
}

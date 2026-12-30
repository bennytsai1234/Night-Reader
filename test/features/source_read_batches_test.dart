import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show ApplyInterceptor;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/backup/bookshelf_exchange_service.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/database/dao/search_book_dao.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/network/network_service.dart';
import 'package:night_reader/core/source/book_link_service.dart';
import 'package:night_reader/core/source/book_source_service.dart';
import 'package:night_reader/core/source_switch/source_switch_service.dart';
import 'package:night_reader/features/book_detail/change_cover_provider.dart';
import 'package:night_reader/features/book_detail/source/book_detail_change_source_provider.dart';
import 'package:night_reader/features/search/models/search_scope.dart';
import 'package:night_reader/features/search/search_model.dart';
import 'package:night_reader/features/search/search_run.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/chinese_dictionary.dart';
import '../support/source_read_spy.dart';

/// 什麼都搜不到的網站，記下被問了哪些書源。
class _EmptySites extends BookSourceService {
  final Set<String> asked = {};

  @override
  Future<List<SearchBook>> searchBooks(
    BookSource source,
    String key, {
    int page = 1,
    bool Function(String name, String author)? filter,
    bool Function(int size)? shouldBreak,
    CancelToken? cancelToken,
  }) async {
    asked.add(source.bookSourceUrl);
    return const [];
  }

  @override
  Future<List<SearchBook>> preciseSearch(
    BookSource source,
    String name,
    String author, {
    CancelToken? cancelToken,
  }) async {
    asked.add(source.bookSourceUrl);
    return const [];
  }

  @override
  Future<Book> getBookInfo(
    BookSource source,
    Book book, {
    CancelToken? cancelToken,
  }) async {
    asked.add(source.bookSourceUrl);
    throw const FormatException('沒有這本書');
  }
}

class _Silent implements SearchModelCallback {
  const _Silent();

  @override
  void onSearchProgress({
    required List<String> waitingSources,
    required int completed,
    required int total,
    required int failed,
  }) {}
  @override
  void onSearchStart() {}
  @override
  void onSearchSuccess(List<SearchBook> searchBooks) {}
  @override
  void onSearchFailure(SearchFailure failure) {}
  @override
  void onSearchFinish({required bool isEmpty}) {}
}

String _url(int i) => 'https://s$i.example';

/// 書源很多時，要用整份規則的地方都分批讀（[BookSourceDao.readEnabled]），
/// 一次讀完幾百個會讓畫面停住；讀到一半不要了就停，不送出請求。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const count = 60;

  late AppDatabase db;
  late SourceReadSpy reads;
  late _EmptySites sites;
  final book = Book(
    bookUrl: 'https://mine.example/book',
    origin: 'https://mine.example',
    name: '夜雨聽書',
    author: '沈知秋',
  );

  setUpAll(loadChineseDictionary);
  setUp(() async {
    SharedPreferences.setMockInitialValues({PreferKey.threadCount: 4});
    await GetIt.instance.reset();
    reads = SourceReadSpy();
    sites = _EmptySites();
    db = AppDatabase.forTesting(NativeDatabase.memory().interceptWith(reads));
    await NetworkService().init(ephemeral: true);
    GetIt.instance
      ..registerSingleton<NetworkService>(NetworkService())
      ..registerSingleton<SharedPreferences>(
        await SharedPreferences.getInstance(),
      )
      ..registerSingleton<BookDao>(BookDao(db))
      ..registerSingleton<ChapterDao>(ChapterDao(db))
      ..registerSingleton<ReaderChapterContentDao>(ReaderChapterContentDao(db))
      ..registerSingleton<SearchBookDao>(SearchBookDao(db))
      ..registerSingleton<BookSourceDao>(BookSourceDao(db));
    await db.bookSourceDao.upsertAll([
      for (var i = 0; i < count; i++)
        BookSource.fromJson({
          'bookSourceUrl': _url(i),
          'bookSourceName': '書源$i',
          'bookSourceGroup': i.isEven ? '常用' : '備用',
          'customOrder': i,
          'ruleSearch': {'name': 'a@text', 'coverUrl': 'img@src'},
        }),
    ]);
  });
  tearDown(() async {
    await db.close();
    await GetIt.instance.reset();
  });

  final everySource = {for (var i = 0; i < count; i++) _url(i)};

  void expectBatched() {
    expect(reads.fullReads, isNotEmpty);
    expect(
      reads.fullReads,
      everyElement(lessThanOrEqualTo(BookSourceDao.fullReadSize)),
    );
  }

  BookDetailChangeSourceProvider changeSource() =>
      BookDetailChangeSourceProvider(
        book,
        service: sites,
        sourceDao: db.bookSourceDao,
        searchBookDao: SearchBookDao(db),
        bookDao: BookDao(db),
        autoStart: false,
      );

  group('換源', () {
    test('分批讀，每個書源都問到', () async {
      final provider = changeSource();
      addTearDown(provider.dispose);
      await provider.startSearch();
      expect(sites.asked, everySource);
      expectBatched();
    });

    test('分組與數量不讀規則', () async {
      final provider = changeSource();
      addTearDown(provider.dispose);
      await provider.loadGroups();
      expect(provider.enabledSourceCount, count);
      expect(provider.groupCounts, {'常用': 30, '備用': 30});
      expect(reads.fullReads, isEmpty);
    });

    test('讀到一半關掉面板：不再讀、不送出', () async {
      final provider = changeSource();
      reads.beforeFullRead = (nth) async {
        if (nth == 2) provider.dispose();
      };
      await provider.startSearch();
      expect(reads.fullReads, hasLength(2));
      expect(sites.asked, isEmpty);
    });

    test('讀到一半換了分組：舊的那次停下，只搜新的', () async {
      final provider = changeSource();
      addTearDown(provider.dispose);
      reads.beforeFullRead = (nth) async {
        if (nth == 2) provider.updateSelectedGroup('常用');
      };
      await provider.startSearch();
      while (provider.isSearching || sites.asked.isEmpty) {
        await pumpEventQueue();
      }
      expect(sites.asked, {for (var i = 0; i < count; i += 2) _url(i)});
      // 舊的兩批；新的一組 30 個也是兩批。
      expect(reads.fullReads, hasLength(4));
    });
  });

  group('換封面', () {
    test('分批讀，每個有封面規則的書源都問到', () async {
      final provider = ChangeCoverProvider(service: sites);
      addTearDown(provider.dispose);
      await provider.search(book.name, book.author);
      expect(sites.asked, everySource);
      expectBatched();
    });

    test('讀到一半按停止：不再讀、不送出', () async {
      final provider = ChangeCoverProvider(service: sites);
      addTearDown(provider.dispose);
      reads.beforeFullRead = (nth) async {
        if (nth == 2) provider.stopSearch();
      };
      await provider.search(book.name, book.author);
      expect(reads.fullReads, hasLength(2));
      expect(sites.asked, isEmpty);
      expect(provider.isSearching, isFalse);
      expect(provider.errorMessage, isNull);
    });
  });

  group('自動換源', () {
    SourceSwitchService switcher() =>
        SourceSwitchService(service: sites, sourceDao: db.bookSourceDao);

    test('分批讀，每個書源都問到', () async {
      expect(
        await switcher().prepareAutomaticSwitch(book, chapterTitle: '第一章'),
        isNull,
      );
      expect(sites.asked, everySource);
      expectBatched();
    });

    test('讀到一半取消：不再讀、不送出', () async {
      final cancel = CancelToken();
      reads.beforeFullRead = (nth) async {
        if (nth == 2) cancel.cancel();
      };
      expect(
        await switcher().prepareAutomaticSwitch(
          book,
          chapterTitle: '第一章',
          cancelToken: cancel,
        ),
        isNull,
      );
      expect(reads.fullReads, hasLength(2));
      expect(sites.asked, isEmpty);
    });
  });

  group('匯入只有書名的書架', () {
    Future<BookshelfImportResult> import([CancelToken? cancel]) async =>
        BookshelfExchangeService(sourceService: sites).importFile(
          await BookshelfExchangeService.parse(
            jsonEncode([
              {'name': '夜雨聽書', 'author': '沈知秋'},
            ]),
          ),
          cancelToken: cancel,
        );

    test('分批讀，每個書源都問到', () async {
      expect((await import()).notFound, ['夜雨聽書']);
      expect(sites.asked, everySource);
      expectBatched();
    });

    test('讀到一半取消：不再讀、不送出，也不說找不到', () async {
      final cancel = CancelToken();
      reads.beforeFullRead = (nth) async {
        if (nth == 2) cancel.cancel();
      };
      expect((await import(cancel)).notFound, isEmpty);
      expect(reads.fullReads, hasLength(2));
      expect(sites.asked, isEmpty);
    });
  });

  test('照網址加書：只讀對得上的書源，一次一個', () async {
    await expectLater(
      BookLinkService(
        sourceDao: db.bookSourceDao,
        bookDao: BookDao(db),
        service: sites,
      ).findBook('${_url(7)}/book/1'),
      throwsA(isA<AppException>()),
    );
    expect(sites.asked, {_url(7)});
    expect(reads.fullReads, [1]);
  });

  group('搜尋', () {
    late Set<String> sent;
    late List<Future<void>> writes;
    setUp(() {
      sent = {};
      writes = [];
    });

    SearchModel model() => SearchModel(
      callback: const _Silent(),
      onResponseWrite: writes.add,
      loader: (source, _, {cancelToken, page = 1}) async {
        sent.add(source.bookSourceUrl);
        return const [];
      },
    );

    test('分批讀，每個書源都送出', () async {
      await model().search(
        key: '夜雨',
        scope: SearchScope(),
        precisionSearch: false,
      );
      await Future.wait(writes);
      expect(sent, everySource);
      expectBatched();
    });

    for (final (label, scope) in [('全部書源', ''), ('一個分組', '常用')]) {
      test('$label讀到一半按停止：不再讀、不送出，範圍不變', () async {
        final search = model();
        final asked = SearchScope(scope);
        reads.beforeFullRead = (nth) async {
          if (nth == 2) search.cancelSearch();
        };
        await search.search(key: '夜雨', scope: asked, precisionSearch: false);
        expect(reads.fullReads, hasLength(2));
        expect(sent, isEmpty);
        expect(asked.toString(), scope);
      });
    }
  });

  group('搜完之後', () {
    late List<(String, int)> sent;
    late SearchRun run;
    var disposed = false;

    /// 下一頁的網站回得慢：放行才回。
    Completer<void>? nextPage;

    Future<List<SearchBook>> answer(
      BookSource source,
      String key, {
      CancelToken? cancelToken,
      int page = 1,
    }) async {
      final url = source.bookSourceUrl;
      sent.add((url, page));
      if (page > 1) await nextPage?.future;
      // 單號的書源搜不到，雙號的每一頁都有一本新書。
      if (source.customOrder.isOdd) throw const FormatException('網站壞了');
      return [
        SearchBook(
          bookUrl: '$url/$page',
          name: '夜雨$page',
          origin: url,
          originName: source.bookSourceName,
        ),
      ];
    }

    const SearchConditions conditions = (
      scope: '',
      precision: false,
      kind: BookSourceKind.novel,
      byKind: true,
    );

    void close() {
      if (disposed) return;
      disposed = true;
      run.dispose();
    }

    /// 搜完一次：單號 30 個失敗可以重試，雙號 30 個還有下一頁。
    setUp(() async {
      sent = [];
      disposed = false;
      nextPage = null;
      run = SearchRun(loader: answer);
      addTearDown(close);
      await run.start(run.begin('夜雨', conditions));
      expect(run.failures, hasLength(30));
      expect(run.hasMorePages, isTrue);
      sent.clear();
      reads.fullReads.clear();
    });

    final odd = {for (var i = 1; i < count; i += 2) (_url(i), 1)};
    final next = {for (var i = 0; i < count; i += 2) (_url(i), 2)};

    test('重試與下一頁都分批讀', () async {
      await run.retryFailed();
      expect(sent.toSet(), odd);
      expectBatched();
      sent.clear();
      await run.loadMore();
      expect(sent.toSet(), next);
      expectBatched();
    });

    for (final (label, work) in <(String, Future<void> Function())>[
      ('重試', () => run.retryFailed()),
      ('下一頁', () => run.loadMore()),
    ]) {
      test('$label讀到一半開始新的搜尋：不再讀、不送出', () async {
        reads.beforeFullRead = (nth) async {
          if (nth == 2) run.begin('別本', conditions);
        };
        await work();
        expect(reads.fullReads, [24, 6]);
        expect(sent, isEmpty);
        expect(run.key, '別本');
        expect(run.isSearching, isTrue);
      });

      test('$label讀到一半關掉：不再讀、不送出', () async {
        reads.beforeFullRead = (nth) async {
          if (nth == 1) close();
        };
        await work();
        expect(reads.fullReads, [24]);
        expect(sent, isEmpty);
      });
    }

    test('接著搜暫停的，讀到一半關掉：不再讀', () async {
      close();
      disposed = false;
      run = SearchRun.restored(
        loader: answer,
        key: '夜雨',
        conditions: conditions,
        sourceUrls: everySource.toList(),
        searched: {_url(0): const []},
        failed: const {},
      );
      expect(await run.remainingSources(), hasLength(count - 1));
      expect(reads.fullReads, [24, 24, 11]);
      reads.fullReads.clear();
      reads.beforeFullRead = (nth) async {
        if (nth == 2) close();
      };
      expect(await run.remainingSources(), isEmpty);
      expect(reads.fullReads, [24, 24]);
    });

    test('按了重試馬上捲到底，下一頁先讀完：重試照樣送出', () async {
      final slow = Completer<void>();
      nextPage = Completer<void>();
      reads.beforeFullRead = (nth) async {
        if (nth == 1) await slow.future;
      };
      final retry = run.retryFailed();
      await pumpEventQueue();
      final more = run.loadMore();
      await pumpEventQueue();
      slow.complete();
      await pumpEventQueue();
      nextPage!.complete();
      await Future.wait([retry, more]);
      expect(sent.toSet(), containsAll(odd));
    });

    test('捲到底還在讀時按了重試，下一頁先讀完：重試照樣送出', () async {
      final slow = [Completer<void>(), Completer<void>()];
      nextPage = Completer<void>();
      reads.beforeFullRead = (nth) async {
        if (nth <= 2) await slow[nth - 1].future;
      };
      final more = run.loadMore();
      await pumpEventQueue();
      final retry = run.retryFailed();
      await pumpEventQueue();
      slow[0].complete();
      await pumpEventQueue();
      slow[1].complete();
      await pumpEventQueue();
      nextPage!.complete();
      await Future.wait([retry, more]);
      expect(sent.toSet(), containsAll(odd));
    });
  });
}

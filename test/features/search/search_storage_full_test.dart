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
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/features/search/background_search.dart';
import 'package:night_reader/features/search/search_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/chinese_dictionary.dart';

/// 手機空間滿了：把測試用的資料庫鎖在現在的大小，不真的佔滿磁碟。
Future<void> _lockSize(AppDatabase db) async {
  final pages = (await db.customSelect('PRAGMA page_count').getSingle())
      .data
      .values
      .single;
  await db.customSelect('PRAGMA max_page_count = $pages').get();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadChineseDictionary);

  late AppDatabase db;
  late SearchProvider provider;
  late List<String> logged;
  final asked = <String>[];

  setUp(() async {
    asked.clear();
    logged = [];
    AppLog.delegate = (message, error, stackTrace, isError) =>
        logged.add('$message $error');
    SharedPreferences.setMockInitialValues({});
    db = AppDatabase.forTesting(NativeDatabase.memory());
    await db.bookSourceDao.upsertAll([
      for (final name in ['甲', '乙'])
        BookSource(
          bookSourceUrl: 'https://$name.test',
          bookSourceName: name,
          searchUrl: '/s?q={{key}}',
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
      ..registerSingleton<SearchBookDao>(SearchBookDao(db))
      ..registerSingleton<SearchKeywordDao>(SearchKeywordDao(db))
      ..registerSingleton<AiFindDao>(AiFindDao(db));
    Future<List<SearchBook>> load(
      BookSource source,
      String key, {
      CancelToken? cancelToken,
      int page = 1,
    }) async {
      asked.add(source.bookSourceName);
      return [
        SearchBook(
          bookUrl: '${source.bookSourceUrl}/book',
          name: '夜雨${source.bookSourceName}',
          author: '作者',
          intro: '很長的簡介' * 2000,
          origin: source.bookSourceUrl,
          originName: source.bookSourceName,
        ),
      ];
    }

    provider = SearchProvider(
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
  });

  tearDown(() async {
    provider.dispose();
    await pumpEventQueue();
    AppLog.delegate = null;
    await db.close();
    await GetIt.instance.reset();
  });

  void expectSearched() {
    expect(asked, unorderedEquals(['甲', '乙']));
    expect(provider.isSearching, isFalse);
    expect(
      provider.results.map((b) => b.name),
      unorderedEquals(['夜雨甲', '夜雨乙']),
    );
    expect(provider.sourceFailures, isEmpty);
    expect(logged.join('\n'), isNot(contains('很長的簡介')));
  }

  test('空間滿、連搜尋紀錄都存不進去時照樣搜，搜到的都列', () async {
    await _lockSize(db);
    // 把剩下的頁塞滿，直到連一筆紀錄都存不進去。用字的繁簡寫法相同，每個
    // 書源只搜一次。
    var word = '';
    for (var i = 0; i < 3000 && word.isEmpty; i++) {
      final next = '夜雨$i'.padRight(60, '夜');
      try {
        await SearchKeywordDao(db).saveKeyword(next);
      } on SqliteException catch (error) {
        expect(error.resultCode, 13);
        word = next;
      }
    }
    expect(word, isNotEmpty, reason: '要先真的塞滿');

    await provider.search(word);
    await pumpEventQueue();
    expectSearched();
  });

  test('資料庫只能讀時照樣搜：紀錄、回應時間與快取存不下來都不擋', () async {
    await db.customStatement('PRAGMA query_only = 1');
    await provider.search('夜雨');
    await pumpEventQueue();
    expectSearched();
  });

  test('只有搜尋快取存不進去：書源不算失敗', () async {
    await _lockSize(db);
    await provider.search('夜雨');
    await pumpEventQueue();
    expectSearched();
  });
}

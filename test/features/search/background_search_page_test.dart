import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/ai_find_dao.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/search_book_dao.dart';
import 'package:night_reader/core/database/dao/search_keyword_dao.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/background_work/background_work.dart';
import 'package:night_reader/core/chinese/chinese_utils.dart';
import 'package:night_reader/features/search/background_search.dart';
import 'package:night_reader/features/search/search_page.dart';
import 'package:night_reader/features/search/search_provider.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/background_jobs.dart';

/// 記下搜尋收尾時寫回的書源回應時間，[written] 是寫完（或寫失敗）了：這是
/// 搜尋最後碰資料庫的一步。
class _RecordedTimes extends BookSourceDao {
  _RecordedTimes(super.db);

  bool written = false;
  final List<Set<String>> writes = [];

  @override
  Future<void> updateRespondTimes(Map<String, int> respondTimes) async {
    writes.add(respondTimes.keys.toSet());
    try {
      await super.updateRespondTimes(respondTimes);
    } finally {
      written = true;
    }
  }
}

/// 搜尋、寫檔與寫資料庫一半在測試的時鐘、一半真的在跑：兩邊輪流往前，直到
/// [done]。
Future<void> _until(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 200 && !done(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
  expect(done(), isTrue);
}

void main() {
  late AppDatabase db;
  late Directory dir;

  setUp(() async {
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
    dir = Directory.systemTemp.createTempSync('background-search-page');
    ChineseUtils.initializeFromDictionaryData([
      for (final path in ChineseUtils.dictionaryAssetPaths)
        File(path).readAsStringSync(),
    ]);
  });

  tearDown(() async {
    await db.close();
    await GetIt.instance.reset();
    try {
      dir.deleteSync(recursive: true);
    } on FileSystemException {
      // 還在寫的結果檔：留給系統清。
    }
  });

  PlainTextAction action(WidgetTester tester, String label) => tester
      .widget<PlainTextAction>(find.widgetWithText(PlainTextAction, label));

  testWidgets('the progress row moves a search to the background, then '
      'pauses it and offers to resume', (tester) async {
    await tester.runAsync(
      () => GetIt.instance<BookSourceDao>().upsert(
        BookSource(bookSourceUrl: 'https://s.example', bookSourceName: '書源'),
      ),
    );
    final sent = <String>[];
    Future<List<SearchBook>> loader(
      BookSource source,
      String key, {
      CancelToken? cancelToken,
      int page = 1,
    }) {
      sent.add(source.bookSourceName);
      final completer = Completer<List<SearchBook>>();
      cancelToken?.whenCancel.then(completer.completeError);
      return completer.future;
    }

    final work = BackgroundWork();
    final searches = BackgroundSearches(work: work, directory: () async => dir);
    late SearchProvider provider;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: ChangeNotifierProvider(
          create: (_) => provider = SearchProvider(
            entrance: Future<void>.value(),
            searchLoader: loader,
            backgroundSearches: searches,
          ),
          child: const SearchView(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      unawaited(provider.search('夜讀'));
      for (var i = 0; i < 100 && sent.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('放到背景'), findsOneWidget);

    // 別的背景工作在跑時灰掉。
    final other = IdleBackgroundJob();
    work.begin(other, const BackgroundWorkStatus(title: '校驗書源', text: ''));
    await tester.pump();
    expect(action(tester, '放到背景').onPressed, isNull);
    work.end(other);
    await tester.pump();

    await tester.tap(find.text('放到背景'));
    await tester.pump();
    expect(find.text('放到背景'), findsNothing);
    expect(find.text('暫停'), findsOneWidget);

    final pause = find.widgetWithText(PlainTextAction, '暫停');
    await tester.tapAt(tester.getCenter(pause) + const Offset(21.9, -22.9));
    // 停好要等結果檔寫完（真的寫檔）。
    for (var i = 0; i < 200 && find.text('已暫停 0/1').evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.text('已暫停 0/1'), findsOneWidget);
    expect(action(tester, '繼續').onPressed, isNotNull);
    // 還沒搜完：頁首照樣是「結束」。
    expect(find.byTooltip('結束搜尋'), findsOneWidget);

    work.begin(other, const BackgroundWorkStatus(title: '校驗書源', text: ''));
    await tester.pump();
    expect(action(tester, '繼續').onPressed, isNull);
    work.end(other);

    await tester.tap(find.byTooltip('結束搜尋'));
    for (
      var i = 0;
      i < 200 && find.text('已暫停 0/1').evaluate().isNotEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
    expect(find.text('已暫停 0/1'), findsNothing);
  });
  group('while a background search settles', () {
    late Completer<void> hold;
    late bool holding;
    late bool rejectWrite;
    late Map<String, Completer<List<SearchBook>>> pending;
    late SearchProvider provider;
    late BackgroundWork work;
    late BackgroundSearches searches;
    late List<String> asked;
    late List<String> cancelled;

    /// 搜尋頁搜「night」（只有一種寫法，每個書源送一次）、放到背景；結果檔的寫入在 [holding] 時卡住，按了暫停
    /// 或結束之後停在還沒停好的那一刻。
    Future<void> openInBackground(
      WidgetTester tester, {
      bool denyWrite = false,
    }) async {
      hold = Completer<void>();
      holding = false;
      rejectWrite = denyWrite;
      pending = {};
      work = BackgroundWork();
      asked = [];
      cancelled = [];
      await tester.runAsync(
        () => GetIt.instance<BookSourceDao>().upsertAll([
          BookSource(bookSourceUrl: 'https://甲.example', bookSourceName: '甲'),
          BookSource(bookSourceUrl: 'https://乙.example', bookSourceName: '乙'),
        ]),
      );
      Future<List<SearchBook>> loader(
        BookSource source,
        String key, {
        CancelToken? cancelToken,
        int page = 1,
      }) {
        final completer = Completer<List<SearchBook>>();
        pending[source.bookSourceName] = completer;
        asked.add(source.bookSourceName);
        cancelToken?.whenCancel.then((error) {
          cancelled.add(source.bookSourceName);
          if (!completer.isCompleted) completer.completeError(error);
        });
        return completer.future;
      }

      searches = BackgroundSearches(
        work: work,
        directory: () async {
          if (holding) await hold.future;
          if (rejectWrite) throw const FileSystemException('寫入被拒');
          return dir;
        },
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: ChangeNotifierProvider(
            create: (_) => provider = SearchProvider(
              entrance: Future<void>.value(),
              searchLoader: loader,
              backgroundSearches: searches,
            ),
            child: const SearchView(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      tester.widget<EditableText>(find.byType(EditableText)).controller.text =
          'night';
      await tester.runAsync(() async {
        unawaited(provider.search('night'));
        for (var i = 0; i < 100 && pending.length < 2; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      });
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.text('放到背景'));
      // 結果檔的第一行寫好。
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump();
    }

    /// 放開卡住的寫入，等 [done] 出現在畫面上。
    Future<void> release(WidgetTester tester, Finder done) async {
      holding = false;
      if (!hold.isCompleted) hold.complete();
      for (var i = 0; i < 200 && done.evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(done, findsOneWidget);
    }

    /// 甲回來一本「甲書」，等它併進結果、結果檔記下它。
    Future<void> answerFirst(WidgetTester tester) async {
      pending.remove('甲')!.complete([
        SearchBook(
          bookUrl: 'https://甲.example/book',
          name: '甲書',
          author: '作者',
          origin: 'https://甲.example',
          originName: '甲',
        ),
      ]);
      for (
        var i = 0;
        i < 200 &&
            (provider.unfilteredResultCount == 0 ||
                provider.completedSources == 0);
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(provider.completedSources, 1);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump(const Duration(milliseconds: 200));
    }

    testWidgets('a source that comes back during the return changes the page '
        'only after it', (tester) async {
      await openInBackground(tester);
      final navigator = Navigator.of(tester.element(find.byType(SearchView)));
      unawaited(
        navigator.push(
          MaterialPageRoute<void>(builder: (_) => const Scaffold()),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> answer(String source) async {
        pending.remove(source)!.complete([
          SearchBook(
            bookUrl: 'https://$source.example/book',
            name: '$source書',
            author: '作者',
            origin: 'https://$source.example',
            originName: source,
          ),
        ]);
        await tester.runAsync(() => pumpEventQueue());
        await tester.pump();
      }

      await answer('甲');
      navigator.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      // 最後一個書源在返回途中回來，搜尋跟著結束。
      await answer('乙');
      final run = searches.current!;
      for (var i = 0; i < 200 && run.search.isSearching; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        // 動畫停在原處。
        await tester.pump();
      }
      expect(run.search.isSearching, isFalse);
      expect(run.search.results, hasLength(2));
      await tester.pump(const Duration(milliseconds: 35));
      expect(provider.completedSources, 0);
      expect(provider.results, isEmpty);
      expect(provider.stage, SearchStage.inBackground);
      expect(find.text('甲書'), findsNothing);

      await tester.pumpAndSettle();
      expect(provider.completedSources, 2);
      expect(provider.stage, SearchStage.idle);
      expect(find.text('甲書'), findsOneWidget);
      expect(find.text('乙書'), findsOneWidget);
      await _until(tester, () => !work.isBusy);
    });

    testWidgets('pausing says so at once and takes the action away', (
      tester,
    ) async {
      await openInBackground(tester);
      // 甲那一行卡在寫檔：暫停要等它寫完才算停好。
      holding = true;
      await answerFirst(tester);
      await tester.tap(find.text('暫停'));
      await tester.pump();
      expect(find.text('正在暫停…'), findsOneWidget);
      expect(find.byType(PlainTextAction), findsNothing);
      expect(find.byTooltip('結束搜尋'), findsOneWidget);
      await release(tester, find.text('已暫停 1/2'));
    });

    testWidgets('storage failure is visible while running and paused, and '
        'retry saves the results without searching again', (tester) async {
      await openInBackground(tester, denyWrite: true);
      await answerFirst(tester);
      expect(find.text('搜尋進度未儲存'), findsOneWidget);
      await tester.tap(find.text('暫停'));
      await release(tester, find.text('已暫停 1/2'));
      expect(find.text('搜尋進度未儲存'), findsOneWidget);
      expect(action(tester, '繼續').onPressed, isNotNull);
      expect(dir.listSync(), isEmpty);

      rejectWrite = false;
      holding = true;
      hold = Completer<void>();
      await tester.tap(find.text('重試儲存'));
      await tester.pump();
      expect(action(tester, '重試儲存').onPressed, isNull);
      hold.complete();
      for (var i = 0; i < 200 && find.text('重試儲存').evaluate().isNotEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(find.text('搜尋進度未儲存'), findsNothing);
      expect(find.text('重試儲存'), findsNothing);
      expect(find.text('已暫停 1/2'), findsOneWidget);
      expect(pending.keys, ['乙']);
      final restarted = BackgroundSearches(
        work: BackgroundWork(),
        directory: () async => dir,
      );
      await tester.runAsync(restarted.restore);
      expect(restarted.current?.isPaused, isTrue);
      expect(
        restarted.current?.search.searched.values.single.single.name,
        '甲書',
      );

      rejectWrite = true;
      await tester.tap(find.byTooltip('結束搜尋'));
      await release(tester, find.text('排序：相關度'));
      expect(find.text('搜尋結果未儲存'), findsOneWidget);
      expect(action(tester, '重試儲存').onPressed, isNotNull);
    });

    testWidgets('ending a paused search', (tester) async {
      await openInBackground(tester);
      await answerFirst(tester);
      await tester.pump();
      await tester.tap(find.text('暫停'));
      hold.complete();
      await release(tester, find.text('已暫停 1/2'));
      expect(find.byTooltip('結束搜尋'), findsOneWidget);

      hold = Completer<void>();
      holding = true;
      await tester.tap(find.byTooltip('結束搜尋'));
      await tester.pump();
      expect(find.text('正在結束…'), findsOneWidget);
      expect(find.byType(PlainTextAction), findsNothing);
      expect(find.byTooltip('結束搜尋'), findsOneWidget);

      await release(tester, find.text('排序：相關度'));
      expect(find.byTooltip('結束搜尋'), findsNothing);
      expect(find.byTooltip('清除'), findsOneWidget);
    });

    testWidgets('ending while it runs', (tester) async {
      final sources = _RecordedTimes(db);
      await GetIt.instance.unregister<BookSourceDao>();
      GetIt.instance.registerSingleton<BookSourceDao>(sources);
      await openInBackground(tester);
      await answerFirst(tester);
      holding = true;
      await tester.tap(find.byTooltip('結束搜尋'));
      await tester.pump();
      // 搜尋本身已經停下：結果工具列馬上淡入、頁首的「結束」換回清除鈕；背景那件還在
      // 寫結束那一行（通知欄寫「正在結束…」）。
      expect(find.text('排序：相關度'), findsOneWidget);
      expect(find.byTooltip('結束搜尋'), findsNothing);
      expect(find.byTooltip('清除'), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('正在結束…'), findsNothing);
      expect(find.text('排序：相關度'), findsOneWidget);
      await release(tester, find.text('排序：相關度'));
      // 畫面先回應，搜尋與背景那件之後才收完：等它們真的寫完再關資料庫。
      await _until(tester, () => sources.written && !work.isBusy);
      expect(cancelled, contains('乙'));
      expect(asked, ['甲', '乙']);
      expect(sources.writes, [
        {'https://甲.example'},
      ]);
      expect(provider.results.map((book) => book.name), ['甲書']);
    });
  });
}

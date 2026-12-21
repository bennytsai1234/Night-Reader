// 搜尋頁：進頁、送出搜尋後幾十個書源、幾百筆結果陸續到達（合併同一本書、
// 重排、建卡）、搜尋結束時進度與工具列交叉淡換、改排序與篩選整個清單重建、
// 建議清單蓋上與收起、捲動後固定順序再接尾端、放到背景後關頁再打開接回
// （結果第一幀就在，ADR 0070），每一幀的成本（ADR 0018、0029）。用法見 `test/support/frame_budget.dart`；帶 `frame_budget` 標籤，
// 平常的全套測試跳過。
//
// 書源的回應直接從記憶體給（App 裡在書源 isolate 解析，主執行緒只收結果），
// 每個書源晚 0.1–0.6 秒回來，同時最多 16 個（`SearchModel.threadCount`），60 個
// 書源約 1.3 秒搜完；書名從 150 個裡取，同一本書會從好幾個書源回來，合併成一張卡。
@Tags(['frame_budget'])
library;

import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/search_book_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/chinese/chinese_utils.dart';
import 'package:night_reader/core/background_work/background_work.dart';
import 'package:night_reader/features/search/background_search.dart';
import 'package:night_reader/features/search/search_page.dart';
import 'package:night_reader/features/search/search_provider.dart';
import 'package:night_reader/features/search/widgets/search_app_bar.dart';
import 'package:night_reader/features/search/widgets/search_suggestion_view.dart';
import 'package:night_reader/shared/navigation/transition_settled.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:provider/provider.dart';

import '../support/app_harness.dart';
import '../support/navigation_budget.dart';
import '../support/screenshot.dart';

const _sourceCount = 60;
const _booksPerSource = 8;
const _nameCount = 150;

BookSource _source(int i) => BookSource.fromJson({
  'bookSourceUrl': 'https://s$i.example',
  'bookSourceName': '書源 $i',
  'customOrder': i,
  'searchUrl': '/search?q={{key}}',
  'ruleSearch': {'bookList': 'class.item', 'name': 'class.name@text'},
});

/// 關鍵字「夜」：完全相符、部分相符與其他結果，三段都有。
String _bookName(int n) => switch (n % 3) {
  _ when n == 0 => '夜',
  0 => '夜讀第$n卷',
  1 => '長夜$n書',
  _ => '第$n本書的書名',
};

List<SearchBook> _answer(BookSource source) {
  final i = source.customOrder;
  return [
    for (var b = 0; b < _booksPerSource; b++)
      SearchBook(
        bookUrl: '${source.bookSourceUrl}/book/${(i * 5 + b * 7) % _nameCount}',
        name: _bookName((i * 5 + b * 7) % _nameCount),
        author: '作者${(i * 5 + b * 7) % _nameCount % 40}',
        kind: '仙俠,連載',
        wordCount: '${120 + b}.6萬字',
        latestChapterTitle: '第${300 + i + b}章 夜深了',
        origin: source.bookSourceUrl,
        originName: source.bookSourceName,
        originOrder: i,
      ),
  ];
}

Future<List<SearchBook>> _loader(
  BookSource source,
  String key, {
  CancelToken? cancelToken,
  int page = 1,
}) => Future.delayed(
  Duration(milliseconds: 100 + (source.customOrder * 37) % 500),
  () => _answer(source),
);

/// 搜到的書存進搜尋快取（`SearchModel.persist`）：App 等寫庫回來才把這批結果
/// 交給頁面，寫庫在另一個 isolate、走真實時間。測試的書源回應走假時間，若照樣
/// 等，每批結果到頁面的那一幀就跟著跑測試那台機器的寫庫快慢（CI 上忽快忽慢）
/// 挪動，最後一批有時剛好和搜尋結束落在同一幀，那一幀多排版近 100 個。這裡照樣
/// 把批次送去寫（主執行緒送出的成本照算），但不等它回來，讓結果到達只跟假時間走。
class _UnawaitedWriteSearchBookDao extends SearchBookDao {
  _UnawaitedWriteSearchBookDao(super.db);

  @override
  Future<void> insertList(List<SearchBook> books) {
    unawaited(super.insertList(books).catchError((Object _) {}));
    return Future.value();
  }
}

/// 搜尋量每個書源回得多快（`Stopwatch`，真實時間）存回書源，下一次搜尋照它排
/// 送出的順序。假時間裡每個書源都「晚 0.1–0.6 秒回來」，量到的只是跑測試那台
/// 機器的真實快慢，排出來的順序每次不同，結果到達的幀跟著挪。不存，順序就照
/// 使用者排的（`customOrder`），每次一樣。
class _FixedOrderBookSourceDao extends BookSourceDao {
  _FixedOrderBookSourceDao(super.db);

  @override
  Future<void> updateRespondTimes(Map<String, int> respondTimes) async {}
}

void main() {
  setUpAll(loadScreenshotFonts);

  testWidgets('searching 60 sources while results stream in', (tester) async {
    setUpScreenshot(tester);
    await tester.runAsync(() async {
      await setUpApp(databaseInIsolate: true);
      await seedLibrary();
      await getIt.unregister<BookSourceDao>();
      getIt.registerSingleton<BookSourceDao>(
        _FixedOrderBookSourceDao(getIt<AppDatabase>()),
      );
      await getIt.unregister<SearchBookDao>();
      getIt.registerSingleton<SearchBookDao>(
        _UnawaitedWriteSearchBookDao(getIt<AppDatabase>()),
      );
      await getIt<BookSourceDao>().deleteByUrls([
        kOrigin,
        'https://www.sample.example',
      ]);
      await getIt<BookSourceDao>().upsertAll([
        for (var i = 0; i < _sourceCount; i++) _source(i),
      ]);
      // 繁簡字典在開 App 時背景載入；這裡先載好，不算進搜尋的那幾幀。
      try {
        await ChineseUtils.initialize();
      } catch (_) {}
    });

    final resultsDir = Directory.systemTemp.createTempSync('search-budget');
    final searches = BackgroundSearches(
      work: BackgroundWork(),
      directory: () async => resultsDir,
    );
    Widget opener(String label, {required bool resume}) => Builder(
      builder: (context) => TextButton(
        onPressed: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => ChangeNotifierProvider(
              create: (context) => SearchProvider(
                entrance: TransitionSettled.entered(context),
                searchLoader: _loader,
                backgroundSearches: searches,
                resumeBackground: resume,
              ),
              child: const SearchView(),
            ),
          ),
        ),
        child: Text(label),
      ),
    );

    // 第一輪含 debug 模式第一次執行程式的編譯成本，只暖機；看第二輪。
    for (final round in ['第一輪', '第二輪']) {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: Scaffold(
            body: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  opener('打開搜尋', resume: false),
                  opener('接回搜尋', resume: true),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await measureNavigation(
        tester,
        '$round 進搜尋頁',
        action: () => tester.tap(find.text('打開搜尋')),
        page: find.byType(SearchView),
      );
      await rest(tester);
      final provider = Provider.of<SearchProvider>(
        tester.element(find.byType(SearchView)),
        listen: false,
      );
      await tester.runAsync(() => provider.ready);

      String? progress() => provider.isSearching
          ? '搜尋中 ${provider.completedSources}/${provider.totalSources}，'
                '${provider.results.length} 本'
          : '結束，${provider.results.length} 本';
      final searchButton = find.descendant(
        of: find.byType(SearchAppBar),
        matching: find.text('搜尋'),
      );

      await tester.enterText(find.byType(TextField), '夜');
      await tester.pump();
      await measureActivity(
        tester,
        '$round 搜尋「夜」到結束',
        action: () => tester.tap(searchButton),
        until: () => !provider.isSearching && provider.totalSources > 0,
        note: progress,
      );
      expect(provider.results.length, greaterThan(100));
      expect(provider.completedSources, _sourceCount);
      expect(provider.totalSources, _sourceCount);
      expect(provider.failedSources, 0);
      await rest(tester);

      await measureActivity(
        tester,
        '$round 改排序為書名',
        action: () => provider.updateSortMode(SearchResultSortMode.name),
        tailFrames: 40,
      );
      expect(provider.sortMode, SearchResultSortMode.name);
      await measureActivity(
        tester,
        '$round 改回相關度',
        action: () => provider.updateSortMode(SearchResultSortMode.relevance),
        tailFrames: 40,
      );
      expect(provider.sortMode, SearchResultSortMode.relevance);
      await measureActivity(
        tester,
        '$round 只看已加入書架',
        action: () => provider.setOnlyInBookshelf(true),
        tailFrames: 40,
      );
      expect(provider.results, isEmpty);
      await measureActivity(
        tester,
        '$round 清除篩選',
        action: provider.clearResultFilters,
        tailFrames: 40,
      );
      expect(provider.results.length, greaterThan(100));

      // 建議清單：打一個還沒搜過的詞蓋上，收起鍵盤後收起。
      await measureActivity(
        tester,
        '$round 打字叫出建議',
        action: () async {
          await tester.tap(find.byType(TextField));
          await tester.enterText(find.byType(TextField), '夜雨');
        },
        tailFrames: 40,
      );
      expect(find.byType(SearchSuggestionView), findsOneWidget);
      await measureActivity(
        tester,
        '$round 收起建議',
        action: () => FocusManager.instance.primaryFocus?.unfocus(),
        tailFrames: 40,
      );
      expect(find.byType(SearchSuggestionView), findsNothing);

      // 再搜一次：結果開始進來後捲一下，順序固定，之後的結果接在尾端。
      await tester.enterText(find.byType(TextField), '夜');
      await tester.pump();
      await measureActivity(
        tester,
        '$round 再搜尋到首批結果',
        action: () => tester.tap(searchButton),
        until: () => provider.results.length > 10,
        note: progress,
        tailFrames: 0,
      );
      await measureActivity(
        tester,
        '$round 搜尋途中捲動固定順序',
        action: () => tester.drag(find.byType(ListView), const Offset(0, -300)),
        until: () => !provider.isSearching && provider.totalSources > 0,
        note: progress,
      );
      expect(provider.resultOrderHeld, isTrue);
      expect(provider.completedSources, _sourceCount);
      expect(provider.results.length, greaterThan(100));
      await rest(tester);

      await measureNavigation(
        tester,
        '$round 搜尋頁返回',
        action: () => goBack(tester),
        settled: () => find.text('打開搜尋').evaluate().isNotEmpty,
      );
      await rest(tester);

      // 放到背景：搜到一半關頁，搜完後再打開，結果第一幀就在（ADR 0070）。
      // 資料庫在另一個 isolate，等待都要讓出真實時間（rest、settle）。
      await tester.tap(find.text('打開搜尋'));
      await rest(tester);
      final searching = Provider.of<SearchProvider>(
        tester.element(find.byType(SearchView)),
        listen: false,
      );
      await tester.runAsync(() => searching.ready);
      await tester.enterText(find.byType(TextField), '夜');
      await tester.pump();
      await tester.tap(searchButton);
      for (var i = 0; i < 100 && searching.results.length <= 10; i++) {
        await settle(tester, const Duration(milliseconds: 50));
      }
      searching.moveToBackground();
      await goBack(tester);
      await rest(tester);
      final background = searches.current!;
      // 結果一批一批寫進檔案（真的檔案讀寫），每一步讓出幾毫秒真實時間。
      for (var i = 0; i < 600 && !background.isFinished; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(background.isFinished, isTrue);
      await rest(tester);
      await measureNavigation(
        tester,
        '$round 接回放到背景的搜尋',
        action: () => tester.tap(find.text('接回搜尋')),
        page: find.byType(SearchView),
      );
      final resumed = Provider.of<SearchProvider>(
        tester.element(find.byType(SearchView)),
        listen: false,
      );
      await tester.runAsync(() => resumed.ready);
      await rest(tester);
      expect(resumed.results.length, greaterThan(100));
      await rest(tester);
      await goBack(tester);
      await rest(tester);
      expect(searches.current, isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    }
    await tearDownApp(tester);
  });
}

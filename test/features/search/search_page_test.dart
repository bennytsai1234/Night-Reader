import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:night_reader/shared/widgets/lists/later_row.dart';
import 'package:night_reader/shared/widgets/lists/search_field.dart';
import 'package:night_reader/shared/widgets/text/drag_overflow_text.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/ai_find_dao.dart';
import 'package:night_reader/core/engine/web_book/book_list_entry.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/search_book_dao.dart';
import 'package:night_reader/core/database/dao/search_keyword_dao.dart';
import 'package:night_reader/core/models/search/ai_find_record.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/chinese/chinese_utils.dart';
import 'package:night_reader/shared/widgets/book/book_cover_widget.dart';
import 'package:night_reader/features/book_detail/book_detail_page.dart';
import 'package:night_reader/features/search/search_page.dart';
import 'package:night_reader/features/search/search_provider.dart';
import 'package:night_reader/features/search/widgets/search_app_bar.dart';
import 'package:night_reader/features/search/widgets/search_history_view.dart';
import 'package:night_reader/features/search/widgets/search_suggestion_view.dart';
import 'package:night_reader/features/search/widgets/search_result_item.dart';
import 'package:night_reader/shared/navigation/app_page_transition.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';
import 'package:provider/provider.dart';
import 'package:night_reader/shared/widgets/book/toc_volume_row.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/tap_reach.dart';

/// 焦點測試只走畫面的送出回呼，不啟動書源與搜尋紀錄的非同步工作。
class _IdleSearchProvider extends SearchProvider {
  _IdleSearchProvider() : super(entrance: Future<void>.value());

  @override
  Future<void> search(String keyword) async {}
}

/// 捲到底的測試：一直有下一頁，記下被叫了幾次。
class _MorePagesProvider extends _IdleSearchProvider {
  int loads = 0;

  @override
  bool get hasMorePages => true;

  @override
  Future<void> loadMorePages() async => loads++;
}

class _PushedRouteObserver extends NavigatorObserver {
  Route<dynamic>? pushed;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    pushed = route;
  }
}

/// [element] 是搜尋頁首或它裡面的元件。
bool inAppBar(Element element) =>
    element.widget is SearchAppBar ||
    element.findAncestorWidgetOfExactType<SearchAppBar>() != null;

void main() {
  late AppDatabase db;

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
  });

  tearDown(() async {
    await db.close();
    await GetIt.instance.reset();
  });

  SearchBook book(String name) => SearchBook(
    bookUrl: 'https://b.example/$name',
    name: name,
    author: '作者',
    origin: 'https://s.example',
    originName: '書源',
  );

  /// 這本書的列上還在淡入（透明度未滿）。
  bool fadingIn(WidgetTester tester, String name) => tester
      .widgetList<FadeTransition>(
        find.ancestor(
          of: find.text(name),
          matching: find.byType(FadeTransition),
        ),
      )
      .any((fade) => fade.opacity.value < 1);

  Future<SearchProvider Function()> pushSearch(WidgetTester tester) async {
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: const SizedBox(),
      ),
    );
    unawaited(
      navigator.currentState!.push(
        MaterialPageRoute<void>(builder: (_) => const SearchPage()),
      ),
    );
    return () => Provider.of<SearchProvider>(
      tester.element(find.byType(SearchAppBar)),
      listen: false,
    );
  }

  testWidgets('the database is read only after the page has slid in; '
      'preferences show from the first frame', (tester) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('search_scope', '精選');
    await prefs.setBool('precision_search', true);
    final provider = await pushSearch(tester);

    // 預設的平移換頁是 0.5 秒：播到一半，書架、分組與紀錄都還沒讀，範圍與
    // 精準搜尋已經照偏好設定畫。推入的第一幀 Hero 先把新頁放在畫面外量
    // 位置，第二幀才在畫面上。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    final capsule = tester.widget<GlassCapsule>(
      find.descendant(
        of: find.byType(SearchAppBar),
        matching: find.byType(GlassCapsule),
      ),
    );
    expect(capsule.selected, isTrue);
    expect(capsule.tooltip, contains('範圍：精選'));
    expect(provider().precisionSearch, isTrue);
    await tester.pump(const Duration(milliseconds: 250));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    expect(provider().historyLoaded, isFalse);

    await tester.pumpAndSettle();
    await tester.runAsync(() => provider().ready);
    await tester.pump();
    expect(provider().historyLoaded, isTrue);
    // 沒有紀錄時就是空頁，不另外畫裝飾；放大鏡只有搜尋框裡那一顆。
    expect(find.byIcon(Icons.search_rounded), findsOneWidget);
  });

  testWidgets('search history read before shows from the first frame', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await GetIt.instance<SearchKeywordDao>().saveKeyword('夜雨');
      await SearchProvider.prefetchHistory();
    });
    final provider = await pushSearch(tester);

    // 換頁一開始就是紀錄，不先畫空頁、播完才一次換掉。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(find.text('夜雨'), findsOneWidget);

    await tester.pumpAndSettle();
    await tester.runAsync(() => provider().ready);
    await tester.pump();
    expect(find.text('夜雨'), findsOneWidget);
  });

  testWidgets('長按一筆搜尋紀錄直接刪、不先問，提示的「復原」放回原本的次數', (tester) async {
    final keywords = GetIt.instance<SearchKeywordDao>();
    await tester.runAsync(() async {
      await keywords.saveKeyword('夜雨');
      await keywords.saveKeyword('夜雨');
      await keywords.saveKeyword('星河');
      await SearchProvider.prefetchHistory();
    });
    final provider = await pushSearch(tester);
    await tester.pumpAndSettle();
    await tester.runAsync(() => provider().ready);
    await tester.pump();

    await tester.longPress(find.text('夜雨'));
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    // 沒有確認框，列已經沒了，提示給「復原」。
    expect(find.text('刪除'), findsNothing);
    expect(find.text('夜雨'), findsNothing);
    expect(find.text('已刪除搜尋紀錄'), findsOneWidget);
    expect(await tester.runAsync(() => keywords.getByWord('夜雨')), isNull);

    await tester.tap(find.text('復原'));
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
    expect(find.text('夜雨'), findsOneWidget);
    final restored = await tester.runAsync(() => keywords.getByWord('夜雨'));
    expect(restored?.usage, 2);
    await tester.pumpAndSettle();
  });

  /// 資料表寫入提交後，資料層在背景重讀；等它讀到這一筆。
  Future<void> refreshed(AiFindDao dao, String id) async {
    for (var i = 0; i < 200; i++) {
      if (dao.latestNewestFirst?.any((find) => find.id == id) ?? false) return;
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    fail('資料層沒有重讀過去的找書');
  }

  AiFindRecord pastFind(String description, {int day = 19}) => AiFindRecord(
    id: description,
    description: description,
    depth: 'normal',
    createdAt: DateTime(2026, 11, day).millisecondsSinceEpoch,
    outcome: AiFindOutcome.found,
  );

  testWidgets('過去的找書和搜尋紀錄從推入的第一幀就在各自的位置，播完不再移動', (tester) async {
    await tester.runAsync(() async {
      await GetIt.instance<SearchKeywordDao>().saveKeyword('夜雨');
      await SearchProvider.prefetchHistory();
      // 開 App 讀過之後，搜尋頁關著時背景的找書才存下一筆。
      final finds = GetIt.instance<AiFindDao>();
      await finds.upsert(pastFind('想看很刺激的'));
      await refreshed(finds, '想看很刺激的');
    });
    final provider = await pushSearch(tester);

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(find.text('想看很刺激的'), findsOneWidget);
    final keywordTop = tester.getTopLeft(find.text('夜雨')).dy;

    await tester.pumpAndSettle();
    await tester.runAsync(() => provider().ready);
    await tester.pump();
    expect(tester.getTopLeft(find.text('夜雨')).dy, keywordTop);
  });

  testWidgets('沒有搜尋紀錄、只有過去的找書時，推入時不先畫「沒有紀錄」的空頁', (tester) async {
    await tester.runAsync(() async {
      await GetIt.instance<AiFindDao>().upsert(pastFind('想看很刺激的'));
      await SearchProvider.prefetchHistory();
    });
    await pushSearch(tester);

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(find.text('想看很刺激的'), findsOneWidget);
    await tester.pumpAndSettle();
  });

  testWidgets('推入後同一筆找書更新了內容、列的字沒變：點列拿到的是新的報告', (tester) async {
    final finds = GetIt.instance<AiFindDao>();
    await tester.runAsync(() async {
      await finds.upsert(pastFind('想看很刺激的'));
      await SearchProvider.prefetchHistory();
    });
    final provider = await pushSearch(tester);
    await tester.pump();
    await tester.runAsync(() async {
      final updated = pastFind('想看很刺激的');
      await finds.upsert(
        AiFindRecord(
          id: updated.id,
          description: updated.description,
          depth: updated.depth,
          createdAt: updated.createdAt,
          outcome: updated.outcome,
          summary: '同步來的新報告',
        ),
      );
    });

    await tester.pumpAndSettle();
    await tester.runAsync(() => provider().ready);
    expect(provider().pastFindById('想看很刺激的')!.summary, '同步來的新報告');
  });

  testWidgets('還沒讀到過去的找書時，搜尋紀錄不先單獨畫出來', (tester) async {
    await tester.runAsync(() async {
      await GetIt.instance<AiFindDao>().upsert(pastFind('想看很刺激的'));
      final keywords = GetIt.instance<SearchKeywordDao>();
      await keywords.saveKeyword('夜雨');
      await keywords.getByTime();
    });
    final provider = await pushSearch(tester);

    // 只讀過紀錄：兩段都等頁面讀好一起出現。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(find.text('夜雨'), findsNothing);

    await tester.pumpAndSettle();
    await tester.runAsync(() => provider().ready);
    await tester.pump();
    expect(find.text('想看很刺激的'), findsOneWidget);
    expect(find.text('夜雨'), findsOneWidget);
  });

  testWidgets('書卡長按可以取消、隱藏並從清單底下放回', (tester) async {
    final source = BookSource(
      bookSourceUrl: 'https://books.test',
      bookSourceName: '書屋',
    );
    await tester.runAsync(
      () => GetIt.instance<BookSourceDao>().upsertAll([source]),
    );
    final provider = SearchProvider(
      entrance: Future<void>.value(),
      searchLoader: (source, key, {page = 1, cancelToken}) async => [
        for (final name in ['夜風', '夜色'])
          BookListEntry.restored(
            SearchBook(
              origin: source.bookSourceUrl,
              bookUrl: 'https://offer.test/$name',
              name: name,
              author: '小山',
            ),
            site: BookSite.outside,
          ),
      ],
    );
    await tester.runAsync(() async {
      await provider.ready;
      await provider.search('夜');
    });
    await tester.pumpWidget(
      ChangeNotifierProvider(
        create: (_) => provider,
        child: MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.dark),
          home: const SearchView(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.longPress(find.text('夜風'));
    await tester.pumpAndSettle();
    expect(find.text('隱藏'), findsOneWidget);
    await tester.tapAt(const Offset(2, 2));
    await tester.pumpAndSettle();
    expect(find.text('隱藏'), findsNothing);
    expect(provider.results, hasLength(2));
    await tester.longPress(find.text('夜風'));
    await tester.pumpAndSettle();
    // 選單開著時結果還在進來，那張卡不在畫面上了，按下去照樣藏。
    provider.setAuthorFilter('別人');
    await tester.pump();
    expect(find.byType(SearchResultItem), findsOneWidget, reason: '只剩預覽');
    await tester.tap(find.text('隱藏'));
    await tester.pumpAndSettle();
    provider.clearResultFilters();
    await tester.pumpAndSettle();
    expect(provider.results, isEmpty);
    await tester.tap(find.text('復原'));
    await tester.pumpAndSettle();
    expect(provider.results, hasLength(2), reason: '一起藏的一起回來');
    await tester.longPress(find.text('夜風'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('隱藏'));
    await tester.pumpAndSettle();
    expect(find.byType(SearchResultItem), findsNothing);
    expect(find.text('2 筆'), findsOneWidget);
    await tester.tap(find.byType(TocVolumeRow));
    await tester.pumpAndSettle();
    expect(find.text('放回'), findsNWidgets(2));
    await tester.tap(find.text('放回').first);
    await tester.pumpAndSettle();
    expect(find.byType(SearchResultItem), findsOneWidget);
    expect(find.text('1 筆'), findsOneWidget);
    // 點別處收起的「復原」還會留一段時間等著合併。
    await tester.pump(AppNotice.duration);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() => pumpEventQueue());
  });

  testWidgets('streamed results fade in once; reordering does not replay it', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: const SearchPage(),
      ),
    );
    await tester.pumpAndSettle();
    final provider = Provider.of<SearchProvider>(
      tester.element(find.byType(SearchAppBar)),
      listen: false,
    );

    provider.onSearchStart();
    provider.onSearchSuccess([book('甲書')]);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(fadingIn(tester, '甲書'), isTrue);
    await tester.pumpAndSettle();
    expect(fadingIn(tester, '甲書'), isFalse);

    // 新的一本串流進來：只有它淡入。
    provider.onSearchSuccess([book('甲書'), book('乙書')]);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(fadingIn(tester, '甲書'), isFalse);
    expect(fadingIn(tester, '乙書'), isTrue);
    await tester.pumpAndSettle();

    // 重新排序後兩列都重建，但不再淡入。
    provider.onSearchSuccess([book('乙書'), book('甲書')]);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(fadingIn(tester, '甲書'), isFalse);
    expect(fadingIn(tester, '乙書'), isFalse);

    provider.onSearchFinish(isEmpty: false);
    await tester.pumpAndSettle();
  });

  Future<SearchProvider> searchPage(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: const SearchPage(),
      ),
    );
    await tester.pumpAndSettle();
    return Provider.of<SearchProvider>(
      tester.element(find.byType(SearchAppBar)),
      listen: false,
    );
  }

  testWidgets(
    'a batch arriving during the result fade waits for it to finish',
    (tester) async {
      final provider = await searchPage(tester);
      provider.onSearchStart();
      final shown = [for (var i = 0; i < 3; i++) book('書$i')];
      provider.onSearchSuccess(shown);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(fadingIn(tester, '書0'), isTrue);

      final rebuilt = <Widget>[];
      final header = <Widget>[];
      final previous = debugOnRebuildDirtyWidget;
      // 只看已經存在的元件重建；新加入的列第一次建不算。
      final built = tester.allElements.toSet();
      debugOnRebuildDirtyWidget = (element, _) {
        if (built.add(element)) return;
        // Selector 每次通知都會重新比對一次，值沒變時底下不重建。
        if (element.widget is Selector0) return;
        rebuilt.add(element.widget);
        if (inAppBar(element)) header.add(element.widget);
      };
      addTearDown(() => debugOnRebuildDirtyWidget = previous);

      provider.onSearchSuccess([...shown, book('淡入中到的書')]);
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(header, isEmpty, reason: '淡入途中不重建頁首');
      expect(
        rebuilt.whereType<SearchResultItem>(),
        isEmpty,
        reason: '淡入途中不重建結果列',
      );
      expect(find.text('淡入中到的書'), findsNothing);

      await tester.pumpAndSettle();
      expect(find.text('淡入中到的書'), findsOneWidget);
      debugOnRebuildDirtyWidget = previous;

      provider.onSearchFinish(isEmpty: false);
      await tester.pumpAndSettle();
    },
  );

  testWidgets('finishing the search releases every queued batch', (
    tester,
  ) async {
    final provider = await searchPage(tester);
    provider.onSearchStart();
    final shown = [for (var i = 0; i < 3; i++) book('書$i')];
    provider.onSearchSuccess(shown);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(fadingIn(tester, '書0'), isTrue);

    // 上一批還在淡入時又到一批，接著就搜完了：排隊的兩批都不能漏。
    provider.onSearchSuccess([...shown, book('第二批')]);
    provider.onSearchSuccess([...shown, book('第二批'), book('最後一批')]);
    provider.onSearchFinish(isEmpty: false);
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('第二批'), findsNothing);
    expect(find.text('最後一批'), findsNothing);

    await tester.pumpAndSettle();
    expect(find.text('第二批'), findsOneWidget);
    expect(find.text('最後一批'), findsOneWidget);
    expect(find.text('正在搜尋'), findsNothing);
  });

  testWidgets('a queued batch the filter now excludes never shows', (
    tester,
  ) async {
    final provider = await searchPage(tester);
    provider.onSearchStart();
    final shown = [for (var i = 0; i < 3; i++) book('書$i')];
    provider.onSearchSuccess(shown);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(fadingIn(tester, '書0'), isTrue);

    // 淡入途中到一本別人寫的書（排隊），接著篩選作者：結果又和畫面上一樣，
    // 排隊的那一批已經過時，播完也不能放出來。
    provider.onSearchSuccess([
      ...shown,
      SearchBook(
        bookUrl: 'https://b.example/other',
        name: '別人寫的',
        author: '他人',
        origin: 'https://s.example',
        originName: '書源',
      ),
    ]);
    provider.setAuthorFilter('作者');
    await tester.pumpAndSettle();
    expect(find.text('別人寫的'), findsNothing);

    provider.onSearchFinish(isEmpty: false);
    await tester.pumpAndSettle();
  });

  testWidgets('the toolbar count waits for the queued batch', (tester) async {
    final provider = await searchPage(tester);
    provider.onSearchStart();
    final shown = [book('書0')];
    provider.onSearchSuccess(shown);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(fadingIn(tester, '書0'), isTrue);

    // 最後一批還在排隊時搜完：工具列的數量和畫面上的結果一起換。
    provider.onSearchSuccess([...shown, book('最後一批')]);
    provider.onSearchFinish(isEmpty: false);
    await tester.pump(const Duration(milliseconds: 16));
    expect(find.text('最後一批'), findsNothing);
    expect(find.text('2/2'), findsNothing);

    await tester.pumpAndSettle();
    expect(find.text('最後一批'), findsOneWidget);
    expect(find.text('2/2'), findsOneWidget);
  });

  for (final transition in AppPageTransition.values) {
    testWidgets(
      '推入（${transition.label}）時紀錄分三格建好：每一格都不多，新頁一露出來就補滿畫面，畫面外的列等進場播完',
      (tester) async {
        AppPageTransition.current.value = transition;
        addTearDown(
          () => AppPageTransition.current.value = AppPageTransition.slide,
        );
        await tester.runAsync(() async {
          final keywords = GetIt.instance<SearchKeywordDao>();
          for (var i = 0; i < 40; i++) {
            await keywords.saveKeyword('紀錄$i');
          }
          await SearchProvider.prefetchHistory();
        });
        final page = find.byType(SearchHistoryView, skipOffstage: false);
        final rows = find.descendant(
          of: page,
          matching: find.byType(GroupedRow, skipOffstage: false),
          skipOffstage: false,
        );
        int built() => rows.evaluate().length;
        // 列在頁面裡排到多低，不算換頁把整頁移到哪裡。
        double lowest() {
          final box = tester.renderObject<RenderBox>(page);
          return tester
              .renderObjectList<RenderBox>(rows)
              .map(
                (row) => row
                    .localToGlobal(Offset(0, row.size.height), ancestor: box)
                    .dy,
              )
              .reduce((a, b) => a > b ? a : b);
        }

        bool shown() {
          final box = tester.renderObject<RenderBox>(page);
          if (find.byType(SearchHistoryView).evaluate().isEmpty) return false;
          final clear = find
              .ancestor(
                of: page,
                matching: find.byWidgetPredicate(
                  (widget) => widget is Opacity && widget.opacity == 0,
                ),
              )
              .evaluate();
          return clear.isEmpty &&
              (Offset.zero & const Size(800, 600)).overlaps(
                MatrixUtils.transformRect(
                  box.getTransformTo(null),
                  Offset.zero & box.size,
                ),
              );
        }

        await pushSearch(tester);
        await tester.pump();
        var before = built();
        expect(before, 1, reason: '這一格還要建頁首');
        final hidden = [shown()];
        while (!shown()) {
          await tester.pump(const Duration(milliseconds: 8));
          final now = built();
          expect(now - before, lessThanOrEqualTo(6));
          before = now;
          hidden.add(shown());
          // 縮放前三成時間都是全透明。
          expect(hidden.length, lessThan(20));
        }
        expect(hidden.take(2), [false, false]);
        expect(lowest(), greaterThanOrEqualTo(600));

        // 換頁途中不多建；播完才建畫面外的列。
        await tester.pump(const Duration(milliseconds: 60));
        expect(built(), before);
        await tester.pumpAndSettle();
        expect(built(), greaterThan(before));
      },
    );
  }

  testWidgets('系統關閉動畫時，紀錄在新頁露出來的那一格就到齊', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.runAsync(() async {
      final keywords = GetIt.instance<SearchKeywordDao>();
      for (var i = 0; i < 40; i++) {
        await keywords.saveKeyword('紀錄$i');
      }
      await SearchProvider.prefetchHistory();
    });
    await pushSearch(tester);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 8));
    expect(
      tester
          .renderObjectList<RenderBox>(find.byType(GroupedRow))
          .map((row) => row.localToGlobal(Offset(0, row.size.height)).dy)
          .reduce((a, b) => a > b ? a : b),
      greaterThanOrEqualTo(600),
    );
    await tester.pumpAndSettle();
  });

  testWidgets('紀錄很多時只建畫面附近的列，紀錄沒變時通知不重建，捲到底仍是完整的卡片', (tester) async {
    await tester.runAsync(() async {
      final keywords = GetIt.instance<SearchKeywordDao>();
      for (var i = 0; i < 50; i++) {
        await keywords.saveKeyword('關鍵字 $i');
      }
      final finds = GetIt.instance<AiFindDao>();
      for (var i = 0; i < 60; i++) {
        await finds.upsert(pastFind('想看的書 $i'));
      }
      await finds.getNewestFirst();
      await keywords.getByTime();
    });
    final provider = await pushSearch(tester);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    final rows = find.byType(GroupedRow, skipOffstage: false);
    expect(rows, findsAtLeastNWidgets(5));
    expect(rows.evaluate().length, lessThan(40));

    await tester.pumpAndSettle();
    await tester.runAsync(() => provider().ready);
    await tester.pump();
    var rebuilt = 0;
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, _) {
      if (element.widget is GroupedRow) rebuilt++;
    };
    addTearDown(() => debugOnRebuildDirtyWidget = previous);
    // 紀錄沒變的通知（書源數、書架讀好、從找書頁回來重讀），列都不重建。
    provider().setOnlyInBookshelf(true);
    await tester.pump();
    expect(rebuilt, 0);
    var notified = 0;
    void count() => notified++;
    provider().addListener(count);
    await tester.runAsync(() => provider().loadPastFinds());
    expect(notified, 0);
    await tester.runAsync(() async {
      await GetIt.instance<AiFindDao>().upsert(pastFind('剛找完的書', day: 20));
      await provider().loadPastFinds();
    });
    provider().removeListener(count);
    expect(notified, 1);
    rebuilt = 0;
    await tester.pump();
    expect(find.text('剛找完的書'), findsOneWidget);
    // 找書頁蓋在上面時常這樣多一筆：只建新的那一列，和不再是第一列的那一列。
    expect(rebuilt, 2);
    rebuilt = 0;
    await tester.runAsync(
      () => provider().deletePastFind(pastFind('剛找完的書', day: 20)),
    );
    await tester.pump();
    expect(find.text('剛找完的書'), findsNothing);
    // 刪掉後補回第一列，畫面底下多露一列。
    expect(rebuilt, lessThanOrEqualTo(2));
    debugOnRebuildDirtyWidget = previous;

    await tester.scrollUntilVisible(
      find.text('清除搜尋紀錄'),
      600,
      maxScrolls: 100,
      scrollable: find
          .descendant(
            of: find.byType(SearchHistoryView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('清除搜尋紀錄'));
    await tester.pumpAndSettle();
    expect(find.text('清除所有搜尋紀錄？'), findsOneWidget);
  });

  testWidgets('被別頁蓋著時多一筆找書：等那一頁換完結果才更新，往回時馬上是最新的', (tester) async {
    await tester.runAsync(() async {
      final finds = GetIt.instance<AiFindDao>();
      await finds.upsert(pastFind('想看很刺激的'));
      await finds.getNewestFirst();
    });
    final provider = await pushSearch(tester);
    await tester.pumpAndSettle();
    await tester.runAsync(() => provider().ready);
    await tester.pumpAndSettle();
    final search = provider();
    Finder row(String text) => find.text(text, skipOffstage: false);
    Future<void> addWhileCovered(String text, int day) async {
      unawaited(
        Navigator.of(tester.element(find.byType(SearchHistoryView)))
            .push(MaterialPageRoute<void>(builder: (_) => const Scaffold())),
      );
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await GetIt.instance<AiFindDao>().upsert(pastFind(text, day: day));
        await search.loadPastFinds();
      });
      await tester.pump();
      await tester.pump(AppMotion.fade);
      expect(row(text), findsNothing, reason: '上面那一頁還在淡入');
    }

    await addWhileCovered('放著等的', 20);
    await tester.pump(AppMotion.fade);
    await tester.pump();
    expect(row('放著等的'), findsOneWidget, reason: '不等往回也會換上');
    Navigator.of(tester.element(find.byType(Scaffold).last)).pop();
    await tester.pumpAndSettle();
    expect(find.text('放著等的'), findsOneWidget);

    await addWhileCovered('馬上往回的', 21);
    Navigator.of(tester.element(find.byType(Scaffold).last)).pop();
    await tester.pump();
    expect(row('馬上往回的'), findsOneWidget, reason: '露出來的第一格就有');
    await tester.pumpAndSettle();
    expect(find.text('馬上往回的'), findsOneWidget);
  });

  testWidgets('頁首跟著搜尋狀態變的只有搜尋框，左右兩顆鈕不重建', (tester) async {
    final provider = await searchPage(tester);
    final rebuilt = <Element>[];
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, _) {
      if (inAppBar(element)) rebuilt.add(element);
    };
    addTearDown(() => debugOnRebuildDirtyWidget = previous);

    provider.onSearchStart();
    await tester.pump();
    expect(find.byTooltip('結束搜尋'), findsOneWidget);
    final widgets = rebuilt.map((e) => e.widget);
    expect(widgets.whereType<SearchField>(), isNotEmpty);
    expect(widgets.whereType<GlassNavHeader>(), isEmpty);
    expect(widgets.whereType<GlassIconButton>(), isEmpty);
    debugOnRebuildDirtyWidget = previous;
    provider.onSearchFinish(isEmpty: true);
    await tester.pumpAndSettle();
  });

  testWidgets('只有搜尋進度改變時，結果卡與頁首不跟著重建', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: const SearchPage(),
      ),
    );
    final provider = Provider.of<SearchProvider>(
      tester.element(find.byType(SearchAppBar)),
      listen: false,
    );
    await tester.runAsync(() => provider.ready);
    provider.onSearchStart();
    provider.onSearchSuccess([book('已經顯示的書')]);
    await tester.pumpAndSettle();
    final rebuilt = <Widget>[];
    final header = <Widget>[];
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, _) {
      rebuilt.add(element.widget);
      if (inAppBar(element)) header.add(element.widget);
    };
    addTearDown(() => debugOnRebuildDirtyWidget = previous);

    provider.onSearchProgress(
      waitingSources: ['書源'],
      completed: 1,
      total: 60,
      failed: 0,
    );
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpAndSettle();

    expect(find.text('正在搜尋 1/60'), findsOneWidget);
    expect(rebuilt.whereType<SearchResultItem>(), isEmpty);
    expect(header, isEmpty);
    debugOnRebuildDirtyWidget = previous;
    provider.onSearchFinish(isEmpty: false);
    await tester.pumpAndSettle();
  });

  testWidgets('一批結果進來時一格只建三張書卡，位置一開始就是最後的位置', (tester) async {
    final provider = await searchPage(tester);
    provider.onSearchStart();
    await tester.pump();
    final cards = find.byType(SearchResultItem, skipOffstage: false);
    provider.onSearchSuccess([for (var i = 0; i < 40; i++) book('書$i')]);
    var built = 0;
    double? second;
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 8));
      final now = cards.evaluate().length;
      expect(now - built, lessThanOrEqualTo(3));
      built = now;
      if (i == 0) second = tester.getTopLeft(find.text('書1')).dy;
    }
    expect(built, greaterThan(6));
    final placed = {
      for (var i = 0; i < 5; i++) i: tester.getTopLeft(find.text('書$i')).dy,
    };
    expect(placed[1], second);
    // 佔位和真的書卡一樣高。
    expect(
      tester.getSize(cards.first).height,
      moreOrLessEquals(
        SearchResultItem.heightOf(tester.element(cards.first)),
        epsilon: 0.5,
      ),
    );
    provider.onSearchFinish(isEmpty: false);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  // 淡入照時間走、書卡照格數補：手機忙時每格隔得久，還沒補到就看得見了。
  final arrivals = <String, (int, void Function(SearchProvider))>{
    '第一批結果': (
      0,
      (provider) =>
          provider.onSearchSuccess([for (var i = 0; i < 40; i++) book('書$i')]),
    ),
    '換排序': (
      40,
      (provider) => provider.updateSortMode(SearchResultSortMode.name),
    ),
    '整批倒序': (
      40,
      (provider) =>
          provider.onSearchSuccess([for (var i = 39; i >= 0; i--) book('書$i')]),
    ),
    '上面插進一批': (
      12,
      (provider) => provider.onSearchSuccess([
        for (var i = 100; i < 120; i++) book('書$i'),
        for (var i = 0; i < 12; i++) book('書$i'),
      ]),
    ),
  };
  for (final MapEntry(key: name, value: (before, arrive)) in arrivals.entries) {
    for (final gap in [8, 16, 33, 50, 85, 120, 200]) {
      testWidgets('$name，每格 $gap 毫秒：看得見時該有的書卡都已畫好', (tester) async {
        tester.view
          ..physicalSize = const Size(392, 872)
          ..devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final provider = await searchPage(tester);
        provider.onSearchStart();
        await tester.pump();
        if (before > 0) {
          provider.onSearchSuccess([
            for (var i = 0; i < before; i++) book('書$i'),
          ]);
          await tester.pumpAndSettle();
        }
        final cards = find.byType(SearchResultItem, skipOffstage: false);
        final known = Set<Element>.identity()..addAll(cards.evaluate());
        final rows = find.byType(LaterRow);

        /// 畫面上還空著的書卡，各自露出多少。
        List<double> missing() => [
          for (final row in rows.evaluate())
            if ((row.renderObject! as RenderBox).localToGlobal(Offset.zero).dy <
                    872 &&
                find
                    .descendant(
                      of: find.byElementPredicate((e) => identical(e, row)),
                      matching: find.byType(SearchResultItem),
                    )
                    .evaluate()
                    .isEmpty)
              row
                  .findAncestorWidgetOfExactType<FadeTransition>()!
                  .opacity
                  .value,
        ];

        arrive(provider);
        await tester.pump();
        expect(missing(), isNotEmpty, reason: '第一格分批建');
        final built = <int>[];
        for (var at = 0; at < 600; at += gap) {
          built.add(cards.evaluate().where(known.add).length);
          expect(missing(), everyElement(lessThan(0.05)), reason: '第 $at 毫秒');
          await tester.pump(Duration(milliseconds: gap));
        }
        if (gap <= 33) {
          // 照格數補：每格正好三張，最後一格是剩下的。
          final paced = built.takeWhile((count) => count > 0).toList();
          expect(paced.length, greaterThan(2), reason: '$built');
          expect(paced.take(paced.length - 1), everyElement(3));
          expect(paced.last, lessThanOrEqualTo(3));
          expect(built.skip(paced.length), everyElement(0));
        }
        expect(missing(), isEmpty);
        provider.onSearchFinish(isEmpty: false);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      });
    }
  }

  for (final gap in [16, 50, 120]) {
    testWidgets('每格 $gap 毫秒：書卡還在補時又到一批、拖動清單，都補得齊；還在補時離開也沒事', (tester) async {
      tester.view
        ..physicalSize = const Size(392, 872)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final provider = await searchPage(tester);
      final rows = find.byType(LaterRow, skipOffstage: false);
      final cards = find.byType(SearchResultItem, skipOffstage: false);
      List<SearchBook> batch(int from) => [
        for (var i = from; i < from + 20; i++) book('書$i'),
      ];
      provider.onSearchStart();
      await tester.pump();
      provider.onSearchSuccess(batch(0));
      await tester.pump();
      expect(cards.evaluate().length, lessThan(rows.evaluate().length));
      provider.onSearchSuccess([...batch(20), ...batch(0)]);
      await tester.pump(Duration(milliseconds: gap));
      final finger = await tester.startGesture(const Offset(196, 600));
      for (var i = 0; i < 4; i++) {
        await finger.moveBy(const Offset(0, -60));
        await tester.pump(Duration(milliseconds: gap));
      }
      await finger.up();
      await tester.pumpAndSettle();
      expect(cards.evaluate().length, rows.evaluate().length);
      provider.onSearchFinish(isEmpty: false);
      await tester.pumpAndSettle();

      await tester.pumpWidget(const SizedBox());
      final next = await searchPage(tester);
      next.onSearchStart();
      await tester.pump();
      next.onSearchSuccess(batch(0));
      await tester.pump();
      expect(cards.evaluate().length, lessThan(rows.evaluate().length));
      next.onSearchFinish(isEmpty: false);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(Duration(milliseconds: gap));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('捲得很深時換排序、換篩選：位置照舊，看得到的書卡幾格內就到齊', (tester) async {
    final provider = await searchPage(tester);
    provider.onSearchStart();
    provider.onSearchSuccess([
      for (var i = 0; i < 300; i++) book('書${(i * 7919) % 1000}號$i'),
    ]);
    provider.onSearchFinish(isEmpty: false);
    await tester.pumpAndSettle();
    final cards = find.byType(SearchResultItem);
    // 用手捲過，順序固定住。
    await tester.drag(find.byType(ListView).last, const Offset(0, -200));
    await tester.pumpAndSettle();
    final position = Scrollable.of(tester.element(cards.first)).position;
    while (position.pixels < 12000) {
      position.jumpTo(position.pixels + 600);
      await tester.pump();
    }
    await tester.pumpAndSettle();
    final deep = position.pixels;
    final screenful = cards.evaluate().length;

    // 新的列還在淡入，分幾格建；前面捲過的幾百本不排進隊伍。
    provider.updateSortMode(SearchResultSortMode.name);
    for (var i = 0; i < 4; i++) {
      await tester.pump(i == 0 ? null : const Duration(milliseconds: 8));
      expect(position.pixels, deep);
    }
    expect(cards.evaluate().length, greaterThanOrEqualTo(screenful - 1));
    await tester.pumpAndSettle();
    expect(position.pixels, deep);

    // 結果變少：同一格就停在底部，書卡都在，之後不再移動。
    await tester.drag(find.byType(ListView).last, const Offset(0, -50));
    await tester.pumpAndSettle();
    provider.setAuthorFilter('沒有這個人');
    await tester.pumpAndSettle();
    expect(cards, findsNothing);
    provider.clearResultFilters();
    await tester.pump();
    expect(cards, findsWidgets, reason: '由空變有，當格就有書卡');
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('又到一批結果時，畫面上沒變的書卡不重建', (tester) async {
    final provider = await searchPage(tester);
    provider.onSearchStart();
    final shown = [book('甲書'), book('乙書')];
    provider.onSearchSuccess(shown);
    await tester.pumpAndSettle();
    List<Widget> cards() => [
      for (final card in find.byType(SearchResultItem).evaluate()) card.widget,
    ];
    final before = cards();
    provider.onSearchSuccess([...shown, book('丙書')]);
    await tester.pumpAndSettle();
    expect(cards().take(2), before);
    expect(cards(), hasLength(3));
    provider.onSearchFinish(isEmpty: false);
    await tester.pumpAndSettle();
  });

  testWidgets('換深色、放大字級後，沿用的書卡跟著換色、變高', (tester) async {
    Widget app(Brightness brightness, double scale) => MaterialApp(
      theme: buildAppTheme(AppStyle.paper, brightness),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: const SearchPage(),
    );
    await tester.pumpWidget(app(Brightness.light, 1));
    await tester.pumpAndSettle();
    final provider = Provider.of<SearchProvider>(
      tester.element(find.byType(SearchAppBar)),
      listen: false,
    );
    provider.onSearchStart();
    provider.onSearchSuccess([book('甲書'), book('乙書')]);
    provider.onSearchFinish(isEmpty: false);
    await tester.pumpAndSettle();
    Color? color() => tester
        .widget<RichText>(
          find.descendant(of: find.text('甲書'), matching: find.byType(RichText)),
        )
        .text
        .style!
        .color;
    double height() =>
        tester.getSize(find.byType(SearchResultItem).first).height;
    final light = color();
    final small = height();

    await tester.pumpWidget(app(Brightness.dark, 1));
    await tester.pumpAndSettle();
    expect(color(), isNot(light));

    await tester.pumpWidget(app(Brightness.dark, 2));
    await tester.pumpAndSettle();
    expect(height(), greaterThan(small));
    expect(tester.takeException(), isNull);
  });

  testWidgets('送出搜尋後收起輸入焦點不會再重建整頁', (tester) async {
    late _IdleSearchProvider provider;
    await tester.runAsync(() async {
      provider = _IdleSearchProvider();
      await provider.ready;
    });
    await tester.pumpWidget(
      ChangeNotifierProvider<SearchProvider>(
        create: (_) => provider,
        child: MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: const SearchView(),
        ),
      ),
    );
    tester.widget<SearchAppBar>(find.byType(SearchAppBar)).onSearch('夜');
    provider.onSearchSuccess([book('已經顯示的書')]);
    await tester.pumpAndSettle();
    await tester.tap(find.byType(TextField));
    await tester.pumpAndSettle();
    final rebuilt = <Widget>[];
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, _) => rebuilt.add(element.widget);
    addTearDown(() => debugOnRebuildDirtyWidget = previous);

    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();

    expect(rebuilt.whereType<SearchView>(), isEmpty);
    expect(rebuilt.whereType<SearchResultItem>(), isEmpty);
    debugOnRebuildDirtyWidget = previous;
  });

  testWidgets('同一本書只增加書源時只更新標記，章名改變才重建內容', (tester) async {
    final observer = _PushedRouteObserver();
    await tester.pumpWidget(
      MaterialApp(
        navigatorObservers: [observer],
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: const SearchPage(),
      ),
    );
    final provider = Provider.of<SearchProvider>(
      tester.element(find.byType(SearchAppBar)),
      listen: false,
    );
    await tester.runAsync(() => provider.ready);
    provider.onSearchSuccess([book('未變的書名')]);
    provider.holdResultOrder();
    await tester.pumpAndSettle();
    final rebuilt = <Widget>[];
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, _) => rebuilt.add(element.widget);
    addTearDown(() => debugOnRebuildDirtyWidget = previous);

    final moreSources = book('未變的書名')
      ..addOrigin('https://s2.example', name: '第二書源');
    provider.onSearchSuccess([moreSources]);
    await tester.pumpAndSettle();

    expect(find.text('2 個書源'), findsOneWidget);
    expect(
      rebuilt.whereType<Text>().where((text) => text.data == '未變的書名'),
      isEmpty,
    );
    expect(rebuilt.whereType<BookCoverWidget>(), isEmpty);
    debugOnRebuildDirtyWidget = previous;

    await tester.tap(find.text('未變的書名'));
    final route = observer.pushed! as MaterialPageRoute<dynamic>;
    final detail = route.builder(
      tester.element(find.byType(SearchResultItem)),
    ) as BookDetailPage;
    expect(detail.searchBook!.book, same(moreSources));
    expect(detail.searchBook!.sources.length, 2);
    // 只核對點擊交出的資料；不啟動詳情頁的書源工作。
    tester
        .state<NavigatorState>(find.byType(Navigator).first)
        .removeRoute(route);
    await tester.pumpAndSettle();
    rebuilt.clear();
    debugOnRebuildDirtyWidget = (element, _) => rebuilt.add(element.widget);

    final newerChapter = book('未變的書名')
      ..addOrigin('https://s2.example', name: '第二書源')
      ..latestChapterTitle = '第 9 章';
    provider.onSearchSuccess([newerChapter]);
    await tester.pumpAndSettle();
    expect(find.text('最新：第 9 章'), findsOneWidget);
    expect(rebuilt.whereType<BookCoverWidget>(), isNotEmpty);
    debugOnRebuildDirtyWidget = previous;
  });

  testWidgets('after the user scrolls, new books join at the end', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: const SearchPage(),
      ),
    );
    await tester.pumpAndSettle();
    final provider = Provider.of<SearchProvider>(
      tester.element(find.byType(SearchAppBar)),
      listen: false,
    );
    provider.updateSortMode(SearchResultSortMode.sourceCount);

    final shown = [for (var i = 0; i < 20; i++) book('書$i')];
    provider.onSearchStart();
    provider.onSearchSuccess(shown);
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView), const Offset(0, -300));
    await tester.pumpAndSettle();

    // 來源最多的新書照排序該排第一，但使用者已經在捲了。
    final popular = book('熱門')..addOrigin('https://s2.example', name: '書源2');
    provider.onSearchSuccess([popular, ...shown]);
    await tester.pumpAndSettle();
    expect(provider.results.first.name, '書0');
    expect(provider.results.last.name, '熱門');

    provider.onSearchFinish(isEmpty: false);
    await tester.pumpAndSettle();
  });

  // 同 Legado `SearchActivity.scrollToBottom`：結果捲到底接著搜下一頁。
  testWidgets('scrolling to the end of the results loads the next page', (
    tester,
  ) async {
    late _MorePagesProvider provider;
    await tester.runAsync(() async {
      provider = _MorePagesProvider();
      await provider.ready;
    });
    await tester.pumpWidget(
      ChangeNotifierProvider<SearchProvider>(
        create: (_) => provider,
        child: MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: const SearchView(),
        ),
      ),
    );
    tester.widget<SearchAppBar>(find.byType(SearchAppBar)).onSearch('夜');
    provider.onSearchSuccess([for (var i = 0; i < 30; i++) book('書$i')]);
    provider.onSearchFinish(isEmpty: false);
    await tester.pumpAndSettle();

    await tester.drag(find.byType(ListView), const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(provider.loads, 0);

    await tester.fling(find.byType(ListView), const Offset(0, -20000), 5000);
    await tester.pumpAndSettle();
    expect(provider.loads, greaterThan(0));
  });

  // 用真的搜尋：第 2 頁以後的書都併進原本的卡、清單不變長，回彈中第 2 頁
  // 就回來了。一次捲到底只接著搜一頁，讀者再拖一次才搜下一頁。
  testWidgets('one scroll to the end loads one page, even when the list '
      'does not grow', (tester) async {
    final pages = <int>[];
    Future<List<SearchBook>> loader(
      BookSource source,
      String key, {
      CancelToken? cancelToken,
      int page = 1,
    }) async {
      pages.add(page);
      return [
        for (var i = 0; i < (page == 1 ? 30 : 1); i++)
          SearchBook(
            bookUrl: 'https://s.example/p$page/$i',
            name: '書$i',
            author: '作者',
            origin: 'https://s.example',
            originName: '書源',
          ),
      ];
    }

    late SearchProvider provider;
    await tester.runAsync(() async {
      await GetIt.instance<BookSourceDao>().upsert(
        BookSource(bookSourceUrl: 'https://s.example', bookSourceName: '書源'),
      );
      provider = SearchProvider(
        entrance: Future<void>.value(),
        searchLoader: loader,
      );
      await provider.ready;
      await provider.search('夜');
    });
    await tester.pumpWidget(
      ChangeNotifierProvider<SearchProvider>(
        create: (_) => provider,
        child: MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: const SearchView(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(provider.hasMorePages, isTrue);

    pages.clear();
    await tester.fling(find.byType(ListView), const Offset(0, -20000), 8000);
    for (var i = 0; i < 60; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.pumpAndSettle();
    expect(pages, [2]);

    // 再拖一次才接著搜下一頁。
    await tester.drag(find.byType(ListView), const Offset(0, -200));
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.pumpAndSettle();
    expect(pages, [2, 3]);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  /// 用真的搜尋搜 [sources]（網址到 loader 的對照：回書單或丟錯），畫出
  /// 搜尋頁並等結果出來。
  Future<void> searchWith(
    WidgetTester tester,
    Map<String, List<SearchBook>?> sources,
  ) async {
    Future<List<SearchBook>> loader(
      BookSource source,
      String key, {
      CancelToken? cancelToken,
      int page = 1,
    }) async => sources[source.bookSourceUrl] ?? (throw Exception('連不上'));

    late SearchProvider provider;
    await tester.runAsync(() async {
      for (final url in sources.keys) {
        await GetIt.instance<BookSourceDao>().upsert(
          BookSource(bookSourceUrl: url, bookSourceName: url),
        );
      }
      provider = SearchProvider(
        entrance: Future<void>.value(),
        searchLoader: loader,
      );
      await provider.ready;
      await provider.search('夜');
    });
    await tester.pumpWidget(
      ChangeNotifierProvider<SearchProvider>(
        create: (_) => provider,
        child: MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: const SearchView(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('提示條的查看與重試是 15 號字，各自點得到 44 見方，點兩顆之間分得清', (tester) async {
    await searchWith(tester, {'https://a.example': null});
    final view = find.widgetWithText(PlainTextAction, '查看');
    final retry = find.widgetWithText(PlainTextAction, '重試');
    for (final target in [view, retry]) {
      final label = tester.widget<RichText>(
        find.descendant(of: target, matching: find.byType(RichText)),
      );
      expect(label.text.style?.fontSize, 15);
      final rect = tester.getRect(target);
      expect(rect.height, greaterThanOrEqualTo(44));
      expect(rect.width, greaterThanOrEqualTo(44));
    }
    // 上緣和別頁的第一張卡在同一條線上。
    final panel = find
        .ancestor(of: view, matching: find.byType(DecoratedBox))
        .first;
    expect(tester.getTopLeft(panel).dy, AppGlass.headerBottomOf(0));
    final viewRect = tester.getRect(view);
    final retryRect = tester.getRect(retry);
    // 兩顆之間只隔一條短豎線，各自的點擊範圍不重疊。
    expect(retryRect.left - viewRect.right, lessThanOrEqualTo(1));
    expect(
      tapReaches(tester, viewRect.centerRight - const Offset(0.5, 0), retry),
      isFalse,
    );
    expect(
      tapReaches(tester, retryRect.centerLeft + const Offset(0.5, 0), view),
      isFalse,
    );
    // 條上方的留白也算點在「查看」上。
    final above = viewRect.topCenter - const Offset(0, 4);
    expect(tapReaches(tester, above, view), isTrue);
    await tester.tapAt(above);
    await tester.pumpAndSettle();
    expect(find.text('失敗書源'), findsOneWidget);
  });

  testWidgets('失敗書源面板：重試後沒有失敗的書源時「重試」留在原位灰著', (tester) async {
    final results = <String, List<SearchBook>?>{'https://a.example': null};
    await searchWith(tester, results);
    await tester.tap(find.widgetWithText(PlainTextAction, '查看'));
    await tester.pumpAndSettle();
    final header = find.ancestor(
      of: find.text('失敗書源'),
      matching: find.byType(SheetHeader),
    );
    final retry = find.descendant(
      of: header,
      matching: find.widgetWithText(GlassTextButton, '重試'),
    );
    expect(tester.widget<GlassTextButton>(retry).onPressed, isNotNull);

    results['https://a.example'] = const [];
    await tester.tap(retry);
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.text('沒有可查看的失敗明細'), findsOneWidget);
    expect(retry, findsOneWidget);
    expect(tester.widget<GlassTextButton>(retry).onPressed, isNull);
  });

  testWidgets('提示條只排一行：字放不下時那一行可以拖，不出現刪節號', (tester) async {
    tester.view
      ..physicalSize = const Size(320, 700)
      ..devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await searchWith(tester, {'https://a.example': null});

    final label = find.ancestor(
      of: find.text('1 個書源搜尋失敗'),
      matching: find.byType(DragOverflowText),
    );
    expect(label, findsOneWidget);
    expect(
      find.descendant(of: label, matching: find.byType(SingleChildScrollView)),
      findsOneWidget,
    );
    final paragraph = tester.renderObject<RenderParagraph>(
      find.descendant(of: label, matching: find.byType(RichText)),
    );
    expect(paragraph.text.toPlainText(), isNot(contains('…')));
    final text = paragraph.text.toPlainText();
    final lineTops = paragraph
        .getBoxesForSelection(
          TextSelection(baseOffset: 0, extentOffset: text.length),
        )
        .map((box) => box.top)
        .toSet();
    expect(lineTops, hasLength(1));
    // 提示條那一列的字、圖示與按鈕不超出卡片。頁首膠囊列在這個字級擠不下
    // 是另一個問題，這裡不看。
    tester.takeException();
    final row = tester.renderObject<RenderFlex>(
      find.ancestor(of: label, matching: find.byType(Row)).first,
    );
    var used = 0.0;
    row.visitChildren((child) => used += (child as RenderBox).size.width);
    expect(used, lessThanOrEqualTo(row.size.width));
  });

  testWidgets('搜尋結束換成失敗提示條時，卡片上緣對齊進度那一列', (tester) async {
    // 在真實的非同步環境裡建：在測試本體建的話，完成通知排在假時間的佇列，
    // 等 [done] 時送不到，這個書源會逾時被算成失敗。
    late Completer<List<SearchBook>> slow;
    Future<List<SearchBook>> loader(
      BookSource source,
      String key, {
      CancelToken? cancelToken,
      int page = 1,
    }) => source.bookSourceUrl == 'https://b.example'
        ? slow.future
        : Future.error(Exception('連不上'));
    late SearchProvider provider;
    late Future<void> done;
    await tester.runAsync(() async {
      slow = Completer<List<SearchBook>>();
      for (final url in ['https://a.example', 'https://b.example']) {
        await GetIt.instance<BookSourceDao>().upsert(
          BookSource(bookSourceUrl: url, bookSourceName: url),
        );
      }
      provider = SearchProvider(
        entrance: Future<void>.value(),
        searchLoader: loader,
      );
      await provider.ready;
      done = provider.search('夜');
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pumpWidget(
      ChangeNotifierProvider<SearchProvider>(
        create: (_) => provider,
        child: MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: const SearchView(),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    final progress = tester.getRect(
      find
          .descendant(
            of: find.byKey(const ValueKey('progress')),
            matching: find.byType(Row),
          )
          .first,
    );

    await tester.runAsync(() async {
      slow.complete(const []);
      await done;
    });
    await tester.pumpAndSettle();
    final bar = tester.getRect(
      find
          .ancestor(
            of: find.textContaining('個書源搜尋失敗'),
            matching: find.byType(DecoratedBox),
          )
          .first,
    );
    expect(find.text('1 個書源搜尋失敗'), findsOneWidget);
    expect(bar.top, progress.top);
    expect(bar.height, greaterThanOrEqualTo(44));
  });

  testWidgets('every source failed: only the failure bar says so', (
    tester,
  ) async {
    await searchWith(tester, {
      'https://a.example': null,
      'https://b.example': null,
    });

    expect(find.text('2 個書源搜尋失敗'), findsOneWidget);
    expect(find.widgetWithText(PlainTextAction, '重試'), findsOneWidget);
    expect(find.text('找不到相關書籍'), findsNothing);
    expect(find.text('放寬搜尋條件或搜尋範圍後再試一次。'), findsNothing);
  });

  testWidgets('some sources failed and the rest found nothing: both lines '
      'stay', (tester) async {
    await searchWith(tester, {
      'https://a.example': null,
      'https://b.example': const [],
    });

    expect(find.text('1 個書源搜尋失敗'), findsOneWidget);
    expect(find.text('找不到相關書籍'), findsOneWidget);
  });

  testWidgets('no source failed and nothing found says so without the bar', (
    tester,
  ) async {
    await searchWith(tester, {'https://a.example': const []});

    expect(find.textContaining('個書源搜尋失敗'), findsNothing);
    expect(find.text('找不到相關書籍'), findsOneWidget);
  });

  testWidgets('鍵盤的搜尋鍵送出：只有空白不搜，有字才搜', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: const SearchPage(),
      ),
    );
    await tester.pumpAndSettle();
    final provider = Provider.of<SearchProvider>(
      tester.element(find.byType(SearchAppBar)),
      listen: false,
    );

    Future<void> submit(String text) async {
      await tester.enterText(find.byType(TextField), text);
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump();
    }

    await submit('   ');
    expect(provider.lastSearchKey, isEmpty);
    await submit('夜航');
    expect(provider.lastSearchKey, '夜航');
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();
  });

  testWidgets('typing suggests matching history in either script', (
    tester,
  ) async {
    await tester.runAsync(
      () => GetIt.instance<SearchKeywordDao>().saveKeyword('鬥數星盤'),
    );
    ChineseUtils.initializeFromDictionaryData([
      for (final path in ChineseUtils.dictionaryAssetPaths)
        File(path).readAsStringSync(),
    ]);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: const SearchPage(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), '斗数');
    await tester.pump();
    final suggestion = find.descendant(
      of: find.byType(SearchSuggestionView),
      matching: find.text('鬥數星盤'),
    );
    expect(suggestion, findsOneWidget);

    final press = await tester.startGesture(tester.getCenter(suggestion));
    await tester.pump(const Duration(milliseconds: 100));
    expect(suggestion, findsOneWidget);
    await press.up();
    await tester.pump();
    expect(
      Provider.of<SearchProvider>(
        tester.element(find.byType(SearchAppBar)),
        listen: false,
      ).lastSearchKey,
      '鬥數星盤',
    );
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
  });

  testWidgets('the last few sources are named; stop keeps the results', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: const SearchPage(),
      ),
    );
    await tester.pumpAndSettle();
    final provider = Provider.of<SearchProvider>(
      tester.element(find.byType(SearchAppBar)),
      listen: false,
    );

    provider.onSearchStart();
    provider.onSearchSuccess([book('甲書')]);
    provider.onSearchProgress(
      waitingSources: const ['甲源', '乙源', '丙源', '丁源'],
      completed: 6,
      total: 10,
      failed: 0,
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('正在搜尋 6/10'), findsOneWidget);

    provider.onSearchProgress(
      waitingSources: const ['甲源', '乙源'],
      completed: 8,
      total: 10,
      failed: 0,
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('還在等：甲源、乙源'), findsOneWidget);

    // 不想等了按頁首的「結束」，已找到的結果留著。
    await tester.tap(find.byTooltip('結束搜尋'));
    await tester.pumpAndSettle();
    expect(provider.isSearching, isFalse);
    expect(find.text('甲書'), findsOneWidget);
  });

  testWidgets('the filter sheet updates as filters are toggled', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: const SearchPage(),
      ),
    );
    await tester.pumpAndSettle();
    final provider = Provider.of<SearchProvider>(
      tester.element(find.byType(SearchAppBar)),
      listen: false,
    );
    provider.onSearchStart();
    provider.onSearchSuccess([
      SearchBook(
        bookUrl: 'https://b.example/甲書',
        name: '甲書',
        author: '作者',
        origin: 'https://s.example',
        originName: '甲源',
      ),
    ]);
    provider.onSearchFinish(isEmpty: false);
    await tester.pumpAndSettle();

    await tester.tap(find.text('篩選'));
    await tester.pumpAndSettle();
    final sheet = find
        .ancestor(
          of: find.text('篩選搜尋結果'),
          matching: find.byType(AppBottomSheet),
        )
        .first;
    Finder check() =>
        find.descendant(of: sheet, matching: find.byIcon(Icons.check_rounded));
    expect(check(), findsNothing);

    await tester.tap(find.descendant(of: sheet, matching: find.text('甲源')));
    await tester.pumpAndSettle();
    expect(provider.sourceFilters, contains('甲源'));
    expect(check(), findsOneWidget);
  });

  testWidgets('書源很多時篩選面板只建畫面附近的書源，最後一個捲到就能勾', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: const SearchPage(),
      ),
    );
    await tester.pumpAndSettle();
    final provider = Provider.of<SearchProvider>(
      tester.element(find.byType(SearchAppBar)),
      listen: false,
    );
    String label(int i) => '書源 ${'$i'.padLeft(3, '0')}';
    provider.onSearchStart();
    provider.onSearchSuccess([
      for (var i = 0; i < 200; i++)
        SearchBook(
          bookUrl: 'https://b.example/$i',
          name: '書 $i',
          author: '作者 $i',
          origin: 'https://s$i.example',
          originName: label(i),
        ),
    ]);
    provider.onSearchFinish(isEmpty: false);
    await tester.pumpAndSettle();

    await tester.tap(find.text('篩選'));
    await tester.pump();
    final sheet = find
        .ancestor(
          of: find.text('篩選搜尋結果', skipOffstage: false),
          matching: find.byType(SafeArea, skipOffstage: false),
        )
        .first;
    final rows = find.descendant(
      of: sheet,
      matching: find.byType(GroupedRow, skipOffstage: false),
      skipOffstage: false,
    );
    // 第一格面板還在畫面外，書源列一列都不建；從下一格起一格補三列。
    expect(
      rows.evaluate().where(
        (row) => (row.widget as GroupedRow).title.startsWith('書源 '),
      ),
      isEmpty,
    );
    final hidden = rows.evaluate().length;
    var built = hidden;
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 8));
      final now = rows.evaluate().length;
      expect(now - built, lessThanOrEqualTo(3));
      built = now;
    }
    expect(built, greaterThan(hidden + 6));
    await tester.pumpAndSettle();
    expect(rows.evaluate().length, built);

    // 改一個和書源無關的篩選，書源列不重建。
    List<Widget> sourceRows() => [
      for (final row in rows.evaluate())
        if (row.widget case GroupedRow(:final title) && final widget)
          if (title.startsWith('書源 ')) widget,
    ];
    final before = sourceRows();
    provider.setOnlyInBookshelf(true);
    await tester.pump();
    provider.setOnlyInBookshelf(false);
    await tester.pumpAndSettle();
    expect(sourceRows(), before);
    expect(rows.evaluate().length, inInclusiveRange(3, 40));

    // 打到一半捲走再回來，字還在。
    final author = find.descendant(of: sheet, matching: find.byType(TextField));
    await tester.enterText(author.first, '作者');
    await tester.pumpAndSettle();
    final list = find
        .descendant(of: sheet, matching: find.byType(Scrollable))
        .first;
    await tester.scrollUntilVisible(
      find.descendant(of: sheet, matching: find.text(label(199))),
      600,
      maxScrolls: 100,
      scrollable: list,
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(of: sheet, matching: find.text(label(199))),
    );
    await tester.pumpAndSettle();
    expect(provider.sourceFilters, {label(199)});
    tester.state<ScrollableState>(list).position.jumpTo(0);
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: sheet, matching: find.text('作者')),
      findsOneWidget,
    );
    expect(provider.authorFilter, '作者');
  });

  testWidgets('relevance order names each tier above its first book', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: const SearchPage(),
      ),
    );
    await tester.pumpAndSettle();
    final provider = Provider.of<SearchProvider>(
      tester.element(find.byType(SearchAppBar)),
      listen: false,
    );
    await tester.runAsync(() => provider.search('夜讀'));

    provider.onSearchStart();
    provider.onSearchSuccess([book('夜讀'), book('夜讀外傳'), book('別的書')]);
    provider.onSearchFinish(isEmpty: false);
    await tester.pumpAndSettle();
    expect(find.text('完全相符'), findsOneWidget);
    expect(find.text('部分相符'), findsOneWidget);
    expect(find.text('其他結果'), findsOneWidget);

    provider.updateSortMode(SearchResultSortMode.name);
    await tester.pumpAndSettle();
    expect(find.text('完全相符'), findsNothing);
  });

  testWidgets('results that arrive in the same frame as the finish still fade '
      'in', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: const SearchPage(),
      ),
    );
    await tester.pumpAndSettle();
    final provider = Provider.of<SearchProvider>(
      tester.element(find.byType(SearchAppBar)),
      listen: false,
    );

    provider.onSearchStart();
    provider.onSearchSuccess([book('甲書')]);
    provider.onSearchFinish(isEmpty: false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(fadingIn(tester, '甲書'), isTrue);
    await tester.pumpAndSettle();
  });

  testWidgets('search pauses under a full page, not under a dialog', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: const SearchPage(),
      ),
    );
    await tester.pumpAndSettle();
    final pageContext = tester.element(find.byType(SearchAppBar));
    final provider = Provider.of<SearchProvider>(pageContext, listen: false);
    expect(provider.isSearchPaused, isFalse);

    // 例如點進書籍詳情。
    Navigator.of(pageContext)
        .push(MaterialPageRoute<void>(builder: (_) => const Scaffold()));
    await tester.pumpAndSettle();
    expect(provider.isSearchPaused, isTrue);

    Navigator.of(pageContext).pop();
    await tester.pumpAndSettle();
    expect(provider.isSearchPaused, isFalse);

    unawaited(
      showDialog<void>(
        context: pageContext,
        builder: (_) => const AlertDialog(content: Text('排序')),
      ),
    );
    await tester.pumpAndSettle();
    expect(provider.isSearchPaused, isFalse);
    Navigator.of(pageContext).pop();
    await tester.pumpAndSettle();
  });

  Future<SearchProvider> pumpSearch(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: const SearchPage(),
      ),
    );
    await tester.pumpAndSettle();
    return Provider.of<SearchProvider>(
      tester.element(find.byType(SearchAppBar)),
      listen: false,
    );
  }

  double top(WidgetTester tester, String text) =>
      tester.getTopLeft(find.text(text)).dy;

  /// 之後每一幀（16ms）這些書名所在的高度，直到動畫播完。
  Future<Map<String, List<double>>> trace(
    WidgetTester tester,
    List<String> names,
  ) async {
    final frames = {for (final name in names) name: <double>[]};
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      for (final name in names) {
        frames[name]!.add(top(tester, name));
      }
    }
    return frames;
  }

  /// 每一幀只移動一小段（不跳），途中經過兩端之間，最後停在 [end]。
  void expectGlide(
    List<double> frames, {
    required double start,
    required double end,
  }) {
    var previous = start;
    for (final y in frames) {
      expect((y - previous).abs(), lessThan((end - start).abs() / 4));
      previous = y;
    }
    expect(
      frames.any((y) => (y - start).abs() > 1 && (y - end).abs() > 1),
      isTrue,
    );
    expect(frames.last, moreOrLessEquals(end, epsilon: 1));
  }

  testWidgets('reordered rows slide to their new places', (tester) async {
    final provider = await pumpSearch(tester);
    provider.onSearchStart();
    provider.onSearchSuccess([book('甲書'), book('乙書')]);
    await tester.pumpAndSettle();
    final first = top(tester, '甲書');
    final second = top(tester, '乙書');
    expect(second, greaterThan(first));

    provider.onSearchSuccess([book('乙書'), book('甲書')]);
    await tester.pump();
    // 重排的第一幀：兩列都還畫在原本的位置。
    expect(top(tester, '甲書'), moreOrLessEquals(first, epsilon: 1));
    expect(top(tester, '乙書'), moreOrLessEquals(second, epsilon: 1));

    final frames = await trace(tester, ['甲書', '乙書']);
    expectGlide(frames['甲書']!, start: first, end: second);
    expectGlide(frames['乙書']!, start: second, end: first);

    provider.onSearchFinish(isEmpty: false);
    await tester.pumpAndSettle();
  });

  testWidgets('a new book above pushes the rows below down gradually', (
    tester,
  ) async {
    final provider = await pumpSearch(tester);
    provider.onSearchStart();
    provider.onSearchSuccess([book('甲書')]);
    await tester.pumpAndSettle();
    final before = top(tester, '甲書');

    provider.onSearchSuccess([book('乙書'), book('甲書')]);
    await tester.pump();
    expect(top(tester, '甲書'), moreOrLessEquals(before, epsilon: 1));
    final frames = await trace(tester, ['甲書']);
    await tester.pumpAndSettle();
    final after = top(tester, '甲書');
    expect(after, greaterThan(before + 10));
    expectGlide(frames['甲書']!, start: before, end: after);

    provider.onSearchFinish(isEmpty: false);
    await tester.pumpAndSettle();
  });

  testWidgets('進度動作和可橫滑的膠囊補到 44，邊上能點也能橫拖', (tester) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final provider = await pumpSearch(tester);
    provider.onSearchStart();
    provider.onSearchSuccess([book('甲書')]);
    await tester.pumpAndSettle();
    final progress = find.widgetWithText(PlainTextAction, '放到背景');
    final button = tester.getRect(progress);
    final far = reach(tester, button, progress);
    expect(button.height, 28);
    // 進度列和換上來的膠囊佔同一格：都是 34 高，上緣在第一張卡那條線上。
    expect(
      button.center.dy,
      AppGlass.headerBottomOf(0) + GlassCapsule.height / 2,
    );
    expect(button.height + far.top + far.bottom, closeTo(44, 0.5));
    provider.onSearchFinish(isEmpty: false);
    await tester.pumpAndSettle();

    final sort = find.widgetWithText(GlassCapsule, '排序：相關度');
    final rect = tester.getRect(sort);
    expect(rect.height, 34);
    expect(rect.top, AppGlass.headerBottomOf(0));
    final extent = reach(tester, rect, sort);
    expect(extent.top, closeTo(6, 0.5));
    expect(extent.bottom, closeTo(4, 0.5));
    await tester.tapAt(rect.topCenter - const Offset(0, 5.9));
    await tester.pumpAndSettle();
    expect(find.text('相關度'), findsOneWidget);
    await tester.tapAt(const Offset(5, 500));
    await tester.pumpAndSettle();
    await tester.dragFrom(
      rect.bottomCenter + const Offset(0, 3.9),
      const Offset(-100, 0),
    );
    await tester.pumpAndSettle();
    expect(tester.getRect(sort).left, lessThan(rect.left));
    expect(find.text('相關度'), findsNothing);
  });

  testWidgets('finishing fades the progress out and the toolbar in', (
    tester,
  ) async {
    final provider = await pumpSearch(tester);
    provider.onSearchStart();
    provider.onSearchSuccess([book('甲書')]);
    await tester.pumpAndSettle();
    expect(find.text('正在搜尋'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    final resultTop = top(tester, '甲書');

    double opacityOf(Finder finder) => tester
        .widget<FadeTransition>(
          find
              .ancestor(of: finder, matching: find.byType(FadeTransition))
              .first,
        )
        .opacity
        .value;

    provider.onSearchFinish(isEmpty: false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    // 途中進度條與進度字樣還在、淡出中，工具列淡入中；結果沒有被推動。
    final bar = opacityOf(find.byType(LinearProgressIndicator));
    final progress = opacityOf(find.text('正在搜尋'));
    final toolbar = opacityOf(find.textContaining('排序'));
    for (final value in [bar, progress, toolbar]) {
      expect(value, greaterThan(0));
      expect(value, lessThan(1));
    }
    expect(top(tester, '甲書'), resultTop);

    await tester.pumpAndSettle();
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.text('正在搜尋'), findsNothing);
    expect(opacityOf(find.textContaining('排序')), 1);
    expect(top(tester, '甲書'), resultTop);
  });
}

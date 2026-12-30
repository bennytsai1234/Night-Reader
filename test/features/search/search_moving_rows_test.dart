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
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/features/book_detail/book_detail_page.dart';
import 'package:night_reader/features/search/search_page.dart';
import 'package:night_reader/features/search/search_provider.dart';
import 'package:night_reader/features/search/widgets/search_app_bar.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/lists/later_row.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 收下點書卡、長按書卡推出來的頁面。
class _Opened extends NavigatorObserver {
  final routes = <Route<dynamic>>[];

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (previousRoute != null) routes.add(route);
  }
}

/// 搜尋結果換位、淡入途中，清單依版面位置分派點擊：畫在別格的書卡收不到
/// 自己的點擊，那一格排著的是另一本。
void main() {
  late AppDatabase db;
  late _Opened opened;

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
    opened = _Opened();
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

  List<SearchBook> books(String names) => [
    for (final name in names.split('')) book('$name書'),
  ];

  Future<SearchProvider> pumpSearch(WidgetTester tester) async {
    tester.view.physicalSize = const Size(392, 872);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        navigatorObservers: [opened],
        home: const SearchPage(),
      ),
    );
    await tester.pumpAndSettle();
    final provider = Provider.of<SearchProvider>(
      tester.element(find.byType(SearchAppBar)),
      listen: false,
    );
    provider.onSearchStart();
    return provider;
  }

  Future<void> show(
    WidgetTester tester,
    SearchProvider provider,
    String names,
  ) async {
    provider.onSearchSuccess(books(names));
    await tester.pumpAndSettle();
  }

  /// 換上新的一批，停在換位開始後 [ms] 毫秒那一幀。
  Future<void> moveFor(
    WidgetTester tester,
    SearchProvider provider,
    String names,
    int ms,
  ) async {
    provider.onSearchSuccess(books(names));
    await tester.pump();
    if (ms == 0) return;
    // 動畫從下一幀起算。
    await tester.pump(const Duration(milliseconds: 1));
    await tester.pump(Duration(milliseconds: ms));
  }

  /// 書名現在畫在哪裡。
  Offset drawnAt(WidgetTester tester, String name) =>
      tester.getCenter(find.text(name));

  /// 上一次點擊打開的書名（沒打開是 null）。打開的詳情頁不建出來，直接拿掉。
  String? takeOpened(WidgetTester tester) {
    if (opened.routes.isEmpty) return null;
    final route = opened.routes.removeLast() as MaterialPageRoute<dynamic>;
    final navigator = route.navigator!;
    final page = route.builder(navigator.context) as BookDetailPage;
    navigator.removeRoute(route);
    return page.searchBook!.book.name;
  }

  Future<String?> tapAt(WidgetTester tester, Offset position) async {
    await tester.tapAt(position);
    final name = takeOpened(tester);
    // 換頁中導覽器不收點擊；這一幀不讓時間往前，動畫停在原地。
    await tester.pump();
    return name;
  }

  Future<void> finish(WidgetTester tester, SearchProvider provider) async {
    provider.onSearchFinish(isEmpty: false);
    await tester.pumpAndSettle();
  }

  testWidgets('上面插入一本時，途中點原本那本不會打開別本，停穩後立刻點得到', (tester) async {
    final provider = await pumpSearch(tester);
    for (final at in [0, 16, 48, 96, 128, 200]) {
      await show(tester, provider, '甲丙');
      await moveFor(tester, provider, '乙甲丙', at);
      expect(
        await tapAt(tester, drawnAt(tester, '甲書')),
        isNull,
        reason: '換位第 $at 毫秒',
      );
    }
    // 最後一輪停在第 200 毫秒，換位 250 毫秒走完。
    await tester.pump(const Duration(milliseconds: 51));
    expect(await tapAt(tester, drawnAt(tester, '甲書')), '甲書');
    expect(await tapAt(tester, drawnAt(tester, '乙書')), '乙書');
    await finish(tester, provider);
  });

  testWidgets('兩本越過中間那本交換時，途中畫面上哪一本都不接，停穩後照畫面打開', (tester) async {
    final provider = await pumpSearch(tester);
    for (final at in [16, 64, 125, 190]) {
      await show(tester, provider, '甲乙丙');
      final slots = [for (final n in '甲乙丙'.split('')) drawnAt(tester, '$n書')];
      await moveFor(tester, provider, '丙乙甲', at);
      for (final name in ['甲書', '丙書']) {
        expect(
          await tapAt(tester, drawnAt(tester, name)),
          isNull,
          reason: '換位第 $at 毫秒點 $name',
        );
      }
      // 中間那本沒動，但兩本正從它上面經過。
      if (at == 125) {
        expect(await tapAt(tester, slots[1]), isNull, reason: '蓋著時不接');
      }
    }
    await tester.pumpAndSettle();
    for (final name in ['甲書', '乙書', '丙書']) {
      expect(await tapAt(tester, drawnAt(tester, name)), name);
    }
    await finish(tester, provider);
  });

  testWidgets('途中長按不會跳出別本的選單，停穩後照樣能長按', (tester) async {
    final provider = await pumpSearch(tester);
    await show(tester, provider, '甲丙');
    await moveFor(tester, provider, '乙甲丙', 48);
    final gesture = await tester.startGesture(drawnAt(tester, '甲書'));
    await tester.pump(const Duration(milliseconds: 600));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.text('隱藏'), findsNothing);
    expect(opened.routes, isEmpty);

    await tester.longPressAt(drawnAt(tester, '甲書'));
    await tester.pumpAndSettle();
    expect(find.text('隱藏'), findsOneWidget);
    expect(find.text('甲書'), findsNWidgets(2), reason: '選單裡的預覽是它');
    await tester.tapAt(const Offset(2, 2));
    await tester.pumpAndSettle();
    opened.routes.clear();
    await finish(tester, provider);
  });

  testWidgets('途中清單照樣能捲', (tester) async {
    final provider = await pumpSearch(tester);
    await show(tester, provider, '甲丙丁戊己庚辛壬癸');
    await moveFor(tester, provider, '乙甲丙丁戊己庚辛壬癸', 48);
    final position = tester
        .state<ScrollableState>(
          find
              .descendant(
                of: find.byType(ListView),
                matching: find.byType(Scrollable),
              )
              .first,
        )
        .position;
    expect(position.pixels, 0);
    await tester.dragFrom(drawnAt(tester, '丙書'), const Offset(0, -200));
    expect(position.pixels, greaterThan(100));
    expect(opened.routes, isEmpty);
    await tester.pumpAndSettle();
    await finish(tester, provider);
  });

  testWidgets('下面的書連續進來時，停著的書一直點得到', (tester) async {
    final provider = await pumpSearch(tester);
    var names = '甲';
    await show(tester, provider, names);
    for (final next in '乙丙丁戊'.split('')) {
      names += next;
      await moveFor(tester, provider, names, 32);
      expect(await tapAt(tester, drawnAt(tester, '甲書')), '甲書');
      await tester.pump(const Duration(milliseconds: 68));
    }
    await tester.pumpAndSettle();
    await finish(tester, provider);
  });

  for (final gap in [33, 50, 85, 120, 200]) {
    testWidgets('每格 $gap 毫秒：換位途中看得見的書卡都已畫好，點了只會打開那一本', (tester) async {
      final provider = await pumpSearch(tester);
      // 十本都放得下。
      tester.view.physicalSize = const Size(392, 1200);
      await show(tester, provider, '甲乙丙');
      const after = '甲丁戊己庚辛壬癸乙丙';
      provider.onSearchSuccess(books(after));
      await tester.pump();
      final rows = find.byType(LaterRow);
      for (var at = 0; at < 400; at += gap) {
        await tester.pump(Duration(milliseconds: gap));
        // 新的書卡至少露出一點時，畫面上每一格都有書。
        final fade = tester
            .widget<FadeTransition>(
              find
                  .ancestor(
                    of: rows.at(1),
                    matching: find.byType(FadeTransition),
                  )
                  .first,
            )
            .opacity
            .value;
        // 先看完整個畫面再點：每點一次多畫一格，沒補完的會跟著補上。
        if (fade > 0.05) {
          for (final name in after.split('')) {
            expect(find.text('$name書'), findsOneWidget, reason: '第 $at 毫秒');
          }
        }
        for (final name in after.split('')) {
          final text = find.text('$name書').hitTestable(at: Alignment.center);
          final drawn = find.text('$name書');
          if (drawn.evaluate().isEmpty) continue;
          final position = drawnAt(tester, '$name書');
          final reachable = text.evaluate().isNotEmpty;
          final result = await tapAt(tester, position);
          expect(
            result,
            reachable ? '$name書' : isNull,
            reason: '第 $at 毫秒點 $name書',
          );
          if (name == '甲') expect(result, '甲書', reason: '沒動的那本一直點得到');
        }
      }
      await tester.pumpAndSettle();
      for (final name in after.split('')) {
        expect(await tapAt(tester, drawnAt(tester, '$name書')), '$name書');
      }
      await finish(tester, provider);
    });
  }

  testWidgets('系統關閉動畫時結果一換就能點', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final provider = await pumpSearch(tester);
    await show(tester, provider, '甲丙');
    provider.onSearchSuccess(books('乙甲丙'));
    await tester.pump();
    expect(await tapAt(tester, drawnAt(tester, '甲書')), '甲書');
    expect(await tapAt(tester, drawnAt(tester, '乙書')), '乙書');
    await finish(tester, provider);
  });

  testWidgets('途中讀屏的點擊照樣打開那一本', (tester) async {
    final semantics = tester.ensureSemantics();
    final provider = await pumpSearch(tester);
    await show(tester, provider, '甲丙');
    await moveFor(tester, provider, '乙甲丙', 48);
    tester.semantics.tap(find.semantics.byLabel(RegExp('甲書')));
    expect(takeOpened(tester), '甲書');
    await tester.pumpAndSettle();
    await finish(tester, provider);
    semantics.dispose();
  });
}

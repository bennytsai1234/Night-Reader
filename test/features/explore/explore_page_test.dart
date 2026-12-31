import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/source/explore_kind.dart';
import 'package:night_reader/features/explore/explore_page.dart';
import 'package:night_reader/features/explore/explore_provider.dart';
import 'package:night_reader/features/explore/widgets/explore_skeletons.dart';
import 'package:night_reader/features/explore/widgets/legado_explore_kind_flow.dart';
import 'package:night_reader/features/explore/widgets/lazy_legado_explore_kind_flow.dart';
import 'package:night_reader/features/source_login/source_login_page.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/expandable_rows.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/lists/press_ink.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/tap_reach.dart';

class _FakeSourceDao extends Fake implements BookSourceDao {
  _FakeSourceDao(List<BookSource> sources)
    : _all = sources,
      _sources = Stream.value(sources);

  _FakeSourceDao.stream(this._sources) : _all = const [];

  final Stream<List<BookSource>> _sources;
  final List<BookSource> _all;

  @override
  Stream<List<BookSource>> watchDiscoveryPart() => _sources;

  @override
  Future<BookSource?> getByUrl(String url) async =>
      _all.where((source) => source.bookSourceUrl == url).firstOrNull;

  final deleted = <String>[];

  @override
  Future<void> deleteByUrl(String url) async => deleted.add(url);

  bool hasAny = true;

  /// 有值時改由它決定有沒有書源，用來觀察還不知道的那段時間。
  Stream<bool>? hasAnyStream;

  @override
  Stream<bool> watchHasAny() => hasAnyStream ?? Stream.value(hasAny);
}

/// 偏好設定：寫入要等 [finishAll] 才完成，照送出的順序寫進 [values]。
class _SlowPrefs extends Fake implements SharedPreferences {
  final Map<String, Object> values = {};
  final List<(String, String, Completer<bool>)> _pending = [];

  @override
  Object? get(String key) => values[key];

  @override
  Future<bool> setString(String key, String value) {
    final done = Completer<bool>();
    _pending.add((key, value, done));
    return done.future;
  }

  void finishAll() {
    for (final (key, value, done) in _pending) {
      values[key] = value;
      done.complete(true);
    }
    _pending.clear();
  }
}

void main() {
  /// 書源分類常見的字數與數量，一屏放得下。
  const labels = [
    '全 部',
    '男点击',
    '女点击',
    '收藏榜',
    '推荐榜',
    '玄幻奇幻',
    '武侠仙侠',
    '都市生活',
    '历史军事',
    '网游竞技',
    '科幻未来',
    '恐怖悬疑',
    '二次元',
    '古代言情',
    '现代言情',
    '幻想奇缘',
    '浪漫青春',
    '网络情缘',
    '科幻空间',
    '鬼怪灵异',
    'N次元',
    '言情美女',
    '其他类型',
  ];

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    getIt.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
  });

  tearDown(() => getIt.unregister<SharedPreferences>());

  group('展開中的書源換到清單的別的位置', () {
    BookSource source(int i, {String? group}) => BookSource(
      bookSourceUrl: 'https://s$i.example',
      bookSourceName: '書源$i',
      bookSourceGroup: group,
      exploreUrl: 'https://s$i.example/explore',
      customOrder: i,
    );
    late StreamController<List<BookSource>> updates;
    late ExploreProvider provider;

    Future<void> open(WidgetTester tester, List<BookSource> sources) async {
      updates = StreamController<List<BookSource>>();
      addTearDown(updates.close);
      provider = ExploreProvider(
        sourceDao: _FakeSourceDao.stream(updates.stream),
        kindsLoader: (_, {source}) async => [
          for (var i = 0; i < 300; i++)
            ExploreKind(title: '分類$i', url: 'https://k$i.example'),
        ],
      );
      addTearDown(provider.dispose);
      updates.add(sources);
      await tester.pumpWidget(
        ChangeNotifierProvider<ExploreProvider>.value(
          value: provider,
          child: MaterialApp(
            theme: buildAppTheme(AppStyle.paper, Brightness.light),
            home: const ExplorePage(),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('離開分組、清單退回「全部」：分類照樣畫好', (tester) async {
      await open(tester, [
        for (var i = 0; i < 30; i++) source(i, group: i == 3 ? '甲' : null),
      ]);
      provider.setGroupFilter('甲');
      await tester.pumpAndSettle();
      await tester.tap(find.text('書源3'));
      await tester.pumpAndSettle();
      expect(find.text('分類0'), findsOneWidget);

      updates.add([for (var i = 0; i < 30; i++) source(i)]);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(provider.selectedGroup, isNull);
      expect(find.text('書源0').hitTestable(), findsOneWidget);
      expect(find.text('書源3').hitTestable(), findsOneWidget);
      expect(find.text('分類0').hitTestable(), findsOneWidget);
    });

    /// 點開 [name]，把清單捲到它的分類後段。
    Future<void> scrollDeepInto(WidgetTester tester, String name) async {
      await tester.tap(find.text(name));
      await tester.pumpAndSettle();
      final list = Scrollable.of(tester.element(find.text('分類0'))).position;
      while (list.pixels < 2200) {
        list.jumpTo(list.pixels + 200);
        await tester.pump();
      }
      await tester.pumpAndSettle();
    }

    /// 清單看得到的地方（頁首以下）沒有整塊空著。
    void expectFilled(WidgetTester tester) {
      expect(tester.takeException(), isNull);
      final names = find.textContaining(RegExp(r'^(分類|書源)\d+$')).hitTestable();
      final rows = [
        for (final name in names.evaluate())
          tester.getCenter(find.byWidget(name.widget)).dy,
      ]..sort();
      expect(rows, isNotEmpty);
      expect(rows.first, lessThan(150));
      expect(rows.last, greaterThan(500));
      for (var i = 1; i < rows.length; i++) {
        expect(rows[i] - rows[i - 1], lessThan(110));
      }
    }

    testWidgets('正捲在分類後段時被排到最後：看得到的地方不留空白', (tester) async {
      await open(tester, [for (var i = 0; i < 30; i++) source(i)]);
      await scrollDeepInto(tester, '書源3');
      updates.add([
        for (var i = 0; i < 30; i++)
          if (i != 3) source(i),
        source(3),
      ]);
      await tester.pumpAndSettle();
      expectFilled(tester);
    });

    testWidgets('正捲在分類後段時，上方多出一批書源：看得到的地方不留空白', (tester) async {
      await open(tester, [for (var i = 20; i < 50; i++) source(i)]);
      await scrollDeepInto(tester, '書源23');
      updates.add([for (var i = 0; i < 50; i++) source(i)]);
      await tester.pumpAndSettle();
      expectFilled(tester);
    });

    testWidgets('正捲在分類後段時整份清單換了順序：看得到的地方不留空白', (tester) async {
      await open(tester, [for (var i = 0; i < 40; i++) source(i)]);
      await scrollDeepInto(tester, '書源9');
      updates.add([for (var i = 39; i >= 0; i--) source(i)]);
      await tester.pumpAndSettle();
      expectFilled(tester);
    });
  });

  testWidgets('expanding the next source without collapsing keeps it in view', (
    tester,
  ) async {
    final sources = [
      for (var i = 0; i < 30; i++)
        BookSource(
          bookSourceUrl: 'https://s$i.example',
          bookSourceName: '書源$i',
          exploreUrl: 'https://s$i.example/explore',
          customOrder: i,
        ),
    ];
    final provider = ExploreProvider(
      sourceDao: _FakeSourceDao(sources),
      // 足夠多的分類，讓展開區高過半個畫面。
      kindsLoader: (_, {source}) async => [
        for (var i = 0; i < 40; i++)
          ExploreKind(title: '分類$i', url: 'https://k$i.example'),
      ],
    );
    addTearDown(provider.dispose);

    await tester.pumpWidget(
      ChangeNotifierProvider<ExploreProvider>.value(
        value: provider,
        child: MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.dark),
          home: const ExplorePage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final headerBottom = tester.getBottomLeft(find.byType(GlassNavHeader)).dy;
    Future<void> expectRowBelowHeader(String name) async {
      final top = tester.getTopLeft(find.text(name)).dy;
      expect(top, greaterThanOrEqualTo(headerBottom - 1), reason: name);
      expect(
        top,
        lessThan(
          tester.view.physicalSize.height / tester.view.devicePixelRatio,
        ),
        reason: name,
      );
    }

    await tester.tap(find.text('書源2'));
    await tester.pumpAndSettle();
    await expectRowBelowHeader('書源2');

    // 不收起書源2，直接展開下方的書源3。
    await tester.tap(find.text('書源3'));
    await tester.pumpAndSettle();
    await expectRowBelowHeader('書源3');
    expect(find.text('分類0'), findsOneWidget);
  });

  testWidgets('展開分類：膠囊和書源名同一條左緣，途中書源名與箭頭不左右動', (tester) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final provider = ExploreProvider(
      sourceDao: _FakeSourceDao([
        for (final name in ['Source A', '書源乙'])
          BookSource(
            bookSourceUrl: 'https://$name.example',
            bookSourceName: name,
            exploreUrl: 'https://s.example/explore',
          ),
      ]),
      kindsLoader: (_, {source}) async => [
        for (var i = 0; i < 12; i++)
          ExploreKind(title: '分類$i', url: 'https://k$i.example'),
      ],
    );
    addTearDown(provider.dispose);
    await tester.pumpWidget(
      ChangeNotifierProvider<ExploreProvider>.value(
        value: provider,
        child: MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: const ExplorePage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final name = find.text('Source A');
    final box = tester.getRect(name);
    final chevron = tester.getRect(find.byType(ExpandChevron).first);
    expect(chevron.right, 393 - AppGrouped.margin - AppGrouped.rowPadding);

    void expectStill(String at) {
      final now = tester.getRect(name);
      expect((now.left, now.width), (box.left, box.width), reason: at);
      final arrow = tester.getRect(find.byType(ExpandChevron).first);
      expect((arrow.left, arrow.right), (chevron.left, chevron.right));
      // 下一個書源一直在分類下面，不疊上來。
      expect(
        tester.getRect(find.text('書源乙')).top,
        greaterThanOrEqualTo(now.bottom),
        reason: at,
      );
    }

    for (final opening in [true, false]) {
      await tester.tap(name);
      for (var i = 0; i < 24; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        expectStill('${opening ? '展開' : '收起'}第 $i 格');
      }
      await tester.pumpAndSettle();
      if (!opening) break;
      final capsules = [
        for (final element in find.byType(GlassCapsule).evaluate())
          if ((element.widget as GlassCapsule).label.startsWith('分類'))
            tester.getRect(find.byWidget(element.widget)),
      ];
      expect(capsules, hasLength(12));
      expect(
        capsules.map((r) => r.left).reduce(math.min),
        moreOrLessEquals(box.left),
      );
      expect(
        capsules.map((r) => r.right).reduce(math.max),
        lessThanOrEqualTo(chevron.right + 0.01),
      );
    }
  });

  testWidgets('展開中的書源換深色、放大字級時，分類膠囊照樣跟著換', (tester) async {
    final provider = ExploreProvider(
      sourceDao: _FakeSourceDao([
        BookSource(
          bookSourceUrl: 'https://a.example',
          bookSourceName: '書源甲',
          exploreUrl: 'https://s.example/explore',
        ),
      ]),
      kindsLoader: (_, {source}) async => [
        ExploreKind(title: '分類', url: 'https://k.example'),
      ],
    );
    addTearDown(provider.dispose);
    Future<void> pumpPage(Brightness brightness, double scale) async {
      await tester.pumpWidget(
        ChangeNotifierProvider<ExploreProvider>.value(
          value: provider,
          child: MaterialApp(
            theme: buildAppTheme(AppStyle.paper, brightness),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: const ExplorePage(),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await pumpPage(Brightness.light, 1);
    await tester.tap(find.text('書源甲'));
    await tester.pumpAndSettle();
    final capsule = find.widgetWithText(GlassCapsule, '分類');
    Color fill() => AppChrome.of(tester.element(capsule)).groupedBackground;
    expect(tester.widget<GlassCapsule>(capsule).tint, fill());
    final width = tester.getSize(capsule).width;

    await pumpPage(Brightness.dark, 1);
    expect(tester.widget<GlassCapsule>(capsule).tint, fill());

    await pumpPage(Brightness.dark, 1.5);
    expect(tester.getSize(capsule).width, greaterThan(width * 1.2));
  });

  testWidgets('刪除書源後提示已刪除', (tester) async {
    final dao = _FakeSourceDao([
      BookSource(
        bookSourceUrl: 'https://s.example',
        bookSourceName: '書源甲',
        exploreUrl: 'https://s.example/explore',
      ),
    ]);
    final provider = ExploreProvider(sourceDao: dao);
    addTearDown(provider.dispose);
    await tester.pumpWidget(
      ChangeNotifierProvider<ExploreProvider>.value(
        value: provider,
        child: MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: const ExplorePage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.longPress(find.text('書源甲'));
    await tester.pumpAndSettle();
    for (var i = 0; i < 2; i++) {
      await tester.tap(find.text('刪除').last);
      await tester.pumpAndSettle();
    }
    expect(dao.deleted, ['https://s.example']);
    expect(find.text('已刪除書源'), findsOneWidget);
  });

  testWidgets('the reveal waits for category data, builds them, then starts '
      'from zero', (tester) async {
    final result = Completer<List<ExploreKind>>();
    final provider = ExploreProvider(
      sourceDao: _FakeSourceDao([
        BookSource(
          bookSourceUrl: 'https://s.example',
          bookSourceName: '書源甲',
          exploreUrl: 'https://s.example/explore',
        ),
      ]),
      kindsLoader: (_, {source}) => result.future,
    );
    addTearDown(provider.dispose);

    await tester.pumpWidget(
      ChangeNotifierProvider<ExploreProvider>.value(
        value: provider,
        child: MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: const ExplorePage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('書源甲'));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('分類甲'), findsNothing);

    result.complete([
      const ExploreKind(title: '分類甲', url: 'https://k.example'),
    ]);
    await tester.pump();
    final flow = find.byType(LazyLegadoExploreKindFlow);
    final reveal = find
        .ancestor(of: flow, matching: find.byType(SizeTransition))
        .first;
    final firstFrameProgress = tester
        .widget<SizeTransition>(reveal)
        .sizeFactor
        .value;
    expect(firstFrameProgress, 0);
    // 分類在零高度時就建好，播的時候只是露出來。
    expect(find.text('分類甲'), findsOneWidget);

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    final chip = find.text('分類甲');
    expect(chip, findsOneWidget);
    final startedProgress = tester
        .widget<SizeTransition>(reveal)
        .sizeFactor
        .value;
    expect(startedProgress, inExclusiveRange(0.7, 0.9));
  });

  testWidgets('the scroll and reveal use the same progress', (tester) async {
    final provider = ExploreProvider(
      sourceDao: _FakeSourceDao([
        for (var i = 0; i < 24; i++)
          BookSource(
            bookSourceUrl: 'https://s$i.example',
            bookSourceName: '書源$i',
            exploreUrl: 'https://s$i.example/explore',
            customOrder: i,
          ),
      ]),
      kindsLoader: (_, {source}) async => [
        for (var i = 0; i < 32; i++)
          ExploreKind(title: '分類$i', url: 'https://k$i.example'),
      ],
    );
    addTearDown(provider.dispose);

    var starts = 0;
    var ends = 0;
    await tester.pumpWidget(
      ChangeNotifierProvider<ExploreProvider>.value(
        value: provider,
        child: MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: NotificationListener<ScrollNotification>(
            onNotification: (n) {
              if (n.depth == 0 && n.metrics.axis == Axis.vertical) {
                if (n is ScrollStartNotification) starts++;
                if (n is ScrollEndNotification) ends++;
              }
              return false;
            },
            child: const ExplorePage(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final list = find.bySubtype<ListView>().first;
    final listScrollable = find
        .descendant(of: list, matching: find.byType(Scrollable))
        .first;
    final source = find.widgetWithText(PressInk, '書源10');
    await tester.scrollUntilVisible(source, 140, scrollable: listScrollable);
    final headerBottom = tester.getBottomLeft(find.byType(GlassNavHeader)).dy;
    expect(source, findsOneWidget);
    await Scrollable.ensureVisible(tester.element(source), alignment: 0.5);
    await tester.pumpAndSettle();

    starts = ends = 0;
    await tester.tap(source);
    await tester.pump();
    final startTop = tester.getTopLeft(source).dy;
    expect(startTop, greaterThan(headerBottom + 24));

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 160));
    final middleTop = tester.getTopLeft(source).dy;
    final chip = find.text('分類0');
    final reveal = find
        .ancestor(of: chip, matching: find.byType(SizeTransition))
        .first;
    final sharedProgress = tester
        .widget<SizeTransition>(reveal)
        .sizeFactor
        .value;
    expect(sharedProgress, greaterThan(0));
    expect(sharedProgress, inExclusiveRange(0.7, 0.9));

    await tester.pumpAndSettle();
    final endTop = tester.getTopLeft(source).dy;
    final scrollProgress = (startTop - middleTop) / (startTop - endTop);
    expect(scrollProgress, closeTo(sharedProgress, 0.08));
    expect(starts, 1);
    expect(ends, 1);

    await tester.tap(source);
    await tester.pumpAndSettle();
    await tester.drag(listScrollable, const Offset(0, 220));
    await tester.pumpAndSettle();
    await tester.tap(source);
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    final drag = await tester.startGesture(const Offset(300, 300));
    await drag.moveBy(const Offset(0, 90));
    await tester.pump();
    final draggedTop = tester.getTopLeft(source).dy;
    await tester.pump(const Duration(milliseconds: 450));
    expect(tester.getTopLeft(source).dy, closeTo(draggedTop, 1));
    await drag.up();
    await tester.pumpAndSettle();
  });

  testWidgets(
    'the last source and its categories stay visible when pinning is limited',
    (tester) async {
      final provider = ExploreProvider(
        sourceDao: _FakeSourceDao([
          for (var i = 0; i < 12; i++)
            BookSource(
              bookSourceUrl: 'https://s$i.example',
              bookSourceName: '書源$i',
              exploreUrl: 'https://s$i.example/explore',
              customOrder: i,
            ),
        ]),
        kindsLoader: (_, {source}) async => [
          const ExploreKind(title: '末列分類', url: 'https://last.example'),
        ],
      );
      addTearDown(provider.dispose);

      await tester.pumpWidget(
        ChangeNotifierProvider<ExploreProvider>.value(
          value: provider,
          child: MaterialApp(
            theme: buildAppTheme(AppStyle.paper, Brightness.light),
            home: const ExplorePage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final scrollable = tester.state<ScrollableState>(
        find.byType(Scrollable).first,
      );
      scrollable.position.jumpTo(scrollable.position.maxScrollExtent);
      await tester.pumpAndSettle();

      await tester.tap(find.text('書源11'));
      await tester.pumpAndSettle();
      final height =
          tester.view.physicalSize.height / tester.view.devicePixelRatio;
      final headerBottom = tester.getBottomLeft(find.byType(GlassNavHeader)).dy;
      final sourceTop = tester.getTopLeft(find.text('書源11')).dy;
      final categoryTop = tester.getTopLeft(find.text('末列分類')).dy;
      expect(sourceTop, greaterThanOrEqualTo(headerBottom - 1));
      expect(sourceTop, lessThan(height));
      expect(categoryTop, lessThan(height));
    },
  );

  testWidgets('a late result from an earlier tap cannot take over the reveal', (
    tester,
  ) async {
    final firstResult = Completer<List<ExploreKind>>();
    final secondResult = Completer<List<ExploreKind>>();
    final provider = ExploreProvider(
      sourceDao: _FakeSourceDao([
        for (var i = 0; i < 12; i++)
          BookSource(
            bookSourceUrl: 'https://s$i.example',
            bookSourceName: '書源$i',
            exploreUrl: 'https://s$i.example/explore',
            customOrder: i,
          ),
      ]),
      kindsLoader: (_, {source}) =>
          source?.bookSourceUrl == 'https://s0.example'
          ? firstResult.future
          : secondResult.future,
    );
    addTearDown(provider.dispose);

    await tester.pumpWidget(
      ChangeNotifierProvider<ExploreProvider>.value(
        value: provider,
        child: MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: const ExplorePage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('書源0'));
    await tester.pump();
    await tester.tap(find.text('書源1'));
    await tester.pump();
    expect(provider.expandedIndex, 1);

    firstResult.complete([
      const ExploreKind(title: '舊分類', url: 'https://old.example'),
    ]);
    await tester.pump();
    expect(find.text('舊分類'), findsNothing);
    expect(provider.expandedIndex, 1);

    secondResult.complete([
      const ExploreKind(title: '新分類', url: 'https://new.example'),
    ]);
    await tester.pumpAndSettle();
    expect(find.text('舊分類'), findsNothing);
    expect(find.text('新分類'), findsOneWidget);
    expect(provider.expandedIndex, 1);
  });

  testWidgets('closing during the shared reveal keeps visible categories', (
    tester,
  ) async {
    final provider = ExploreProvider(
      sourceDao: _FakeSourceDao([
        for (var i = 0; i < 16; i++)
          BookSource(
            bookSourceUrl: 'https://s$i.example',
            bookSourceName: '書源$i',
            exploreUrl: 'https://s$i.example/explore',
            customOrder: i,
          ),
      ]),
      kindsLoader: (_, {source}) async => [
        for (var i = 0; i < 24; i++)
          ExploreKind(title: '分類$i', url: 'https://k$i.example'),
      ],
    );
    addTearDown(provider.dispose);

    await tester.pumpWidget(
      ChangeNotifierProvider<ExploreProvider>.value(
        value: provider,
        child: MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: const ExplorePage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.text('書源8'),
      140,
      scrollable: find.byType(Scrollable).first,
    );
    final source = find.text('書源8');
    await tester.tap(source);
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final chip = find.text('分類0');
    expect(chip, findsOneWidget);
    final reveal = find
        .ancestor(of: chip, matching: find.byType(SizeTransition))
        .first;
    final beforeClose = tester.widget<SizeTransition>(reveal).sizeFactor.value;
    expect(beforeClose, greaterThan(0));
    expect(beforeClose, lessThan(1));

    await tester.tap(source);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    expect(chip, findsOneWidget);
    final closingProgress = tester
        .widget<SizeTransition>(reveal)
        .sizeFactor
        .value;
    expect(closingProgress, greaterThan(0));
    expect(closingProgress, lessThan(beforeClose));

    await tester.pumpAndSettle();
    expect(chip, findsNothing);
  });

  testWidgets('category rows are built as scrolling approaches them', (
    tester,
  ) async {
    final provider = ExploreProvider(
      sourceDao: _FakeSourceDao([
        BookSource(
          bookSourceUrl: 'https://s.example',
          bookSourceName: '書源甲',
          exploreUrl: 'https://s.example/explore',
        ),
      ]),
      kindsLoader: (_, {source}) async => [
        for (var i = 0; i < 500; i++)
          ExploreKind(title: '分類$i', url: 'https://k$i.example'),
      ],
    );
    addTearDown(provider.dispose);
    await tester.pumpWidget(
      ChangeNotifierProvider<ExploreProvider>.value(
        value: provider,
        child: MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: const ExplorePage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    Set<int> builtCategoryIndices() => {
      for (var i = 0; i < 500; i++)
        if (find.text('分類$i').evaluate().isNotEmpty) i,
    };

    await tester.tap(find.text('書源甲'));
    await tester.pump();
    await tester.pump();
    // 展開前只建展開完看得到的那一屏，不是五百個全建。
    final builtBeforeReveal = builtCategoryIndices().length;
    expect(builtBeforeReveal, greaterThan(0));
    expect(builtBeforeReveal, lessThan(200));
    expect(find.text('分類0'), findsOneWidget);
    await tester.pumpAndSettle();

    final builtBeforeScroll = builtCategoryIndices();
    expect(builtBeforeScroll.length, greaterThan(0));
    expect(builtBeforeScroll.length, lessThan(500));
    expect(find.text('分類499'), findsNothing);

    Set<int> visibleCategoryIndices() {
      final viewport = tester.getRect(find.bySubtype<ListView>());
      return {
        for (final index in builtCategoryIndices())
          if (tester.getRect(find.text('分類$index')).overlaps(viewport)) index,
      };
    }

    final scrollable = tester.state<ScrollableState>(
      find.byType(Scrollable).first,
    );
    final visibleHeight =
        tester.view.physicalSize.height / tester.view.devicePixelRatio;
    final gesture = await tester.startGesture(Offset(330, visibleHeight - 50));
    for (int step = 0; step < 6; step++) {
      await gesture.moveBy(const Offset(0, -78));
      await tester.pump(const Duration(milliseconds: 10));
      final boxes =
          tester
              .elementList(find.byType(GlassCapsule))
              .where((e) => (e.widget as GlassCapsule).label.startsWith('分類'))
              .map((e) {
                final render = e.findRenderObject()! as RenderBox;
                return render.localToGlobal(Offset(0, render.size.height)).dy;
              })
              .toList()
            ..sort();
      expect(boxes, isNotEmpty);
      expect(
        boxes.last,
        greaterThanOrEqualTo(visibleHeight - 42),
        reason: '手指快速滑動第 $step 張，捲到 ${scrollable.position.pixels}，畫面下方尚有未畫分類',
      );
    }
    await gesture.up();
    await tester.pumpAndSettle();
    final visibleBeforeFling = visibleCategoryIndices();
    await tester.fling(find.bySubtype<ListView>(), const Offset(0, -900), 8000);
    await tester.pump();
    final visibleOnFirstFlingFrame = visibleCategoryIndices();
    expect(visibleOnFirstFlingFrame, isNotEmpty);
    expect(visibleOnFirstFlingFrame.difference(visibleBeforeFling), isNotEmpty);
    await tester.pumpAndSettle();
    final builtAfterScroll = builtCategoryIndices();
    expect(builtAfterScroll.difference(builtBeforeScroll), isNotEmpty);
    expect(builtAfterScroll.length, lessThan(500));
    expect(find.text('分類499'), findsNothing);
  });

  testWidgets('the first screen of categories is built before the reveal; '
      'none while it plays', (tester) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final provider = ExploreProvider(
      sourceDao: _FakeSourceDao([
        BookSource(
          bookSourceUrl: 'https://s.example',
          bookSourceName: '書源甲',
          exploreUrl: 'https://s.example/explore',
        ),
      ]),
      kindsLoader: (_, {source}) async => [
        for (final label in labels)
          ExploreKind(title: label, url: 'https://k.example/$label'),
      ],
    );
    addTearDown(provider.dispose);

    await tester.pumpWidget(
      ChangeNotifierProvider<ExploreProvider>.value(
        value: provider,
        child: MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: const ExplorePage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    Set<Element> capsules() => {
      for (final element in find.byType(GlassCapsule).evaluate())
        if (labels.contains((element.widget as GlassCapsule).label)) element,
    };

    await tester.tap(find.text('書源甲'));
    await tester.pump();
    final flow = find.byType(LazyLegadoExploreKindFlow);
    final reveal = find
        .ancestor(of: flow, matching: find.byType(SizeTransition))
        .first;
    // 分類一回來、還是零高度時，展開完露出的那一屏（這裡是全部）就建好。
    expect(tester.getSize(reveal).height, 0);
    final built = capsules();
    expect(built, hasLength(labels.length));

    final frames = <String>[];
    double? firstVisibleExtent;
    var previousHeight = 0.0;
    var played = false;
    for (var frame = 0; frame < 30; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
      final height = tester.getSize(reveal).height;
      final factor = tester.widget<SizeTransition>(reveal).sizeFactor.value;
      frames.add(
        'frame=$frame height=${height.toStringAsFixed(2)} '
        'factor=${factor.toStringAsFixed(3)}',
      );
      // 播的每一幀都是同一批膠囊，沒有新建、沒有拿掉。
      expect(capsules(), built, reason: frames.join('\n'));
      expect(height, greaterThanOrEqualTo(previousHeight - 0.1));
      previousHeight = height;
      if (height <= 0.1) continue;
      played = true;
      firstVisibleExtent ??= tester.getSize(flow).height;
      if (factor < 1) {
        expect(
          tester.getSize(flow).height,
          closeTo(firstVisibleExtent, 0.5),
          reason: frames.join('\n'),
        );
      }
    }
    expect(played, isTrue, reason: frames.join('\n'));
    await tester.pumpAndSettle();
    expect(capsules(), built);
  });

  testWidgets('categories read again while expanded are built before the '
      'reveal plays again', (tester) async {
    final sources = StreamController<List<BookSource>>();
    addTearDown(sources.close);
    BookSource source(String explore) => BookSource(
      bookSourceUrl: 'https://s.example',
      bookSourceName: '書源甲',
      exploreUrl: explore,
    );
    final provider = ExploreProvider(
      sourceDao: _FakeSourceDao.stream(sources.stream),
      kindsLoader: (url, {source}) async => [
        for (var i = 0; i < 12; i++)
          ExploreKind(
            title: url == 'https://s.example/new' ? '新分類$i' : '分類$i',
            url: '$url/$i',
          ),
      ],
    );
    addTearDown(provider.dispose);
    sources.add([source('https://s.example/explore')]);
    await tester.pumpWidget(
      ChangeNotifierProvider<ExploreProvider>.value(
        value: provider,
        child: MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: const ExplorePage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('書源甲'));
    await tester.pumpAndSettle();
    expect(find.text('分類0'), findsOneWidget);

    // 書源的發現網址改了：分類重新讀，新的一份第一屏建好才從頭播。
    sources.add([source('https://s.example/new')]);
    Set<Element> capsules() => {
      for (final element in find.byType(GlassCapsule).evaluate())
        if ((element.widget as GlassCapsule).label.startsWith('新分類')) element,
    };
    final frames = <String>[];
    Set<Element>? built;
    for (var frame = 0; frame < 40; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
      final now = capsules();
      if (now.isEmpty) continue;
      final reveal = find
          .ancestor(
            of: find.byType(LazyLegadoExploreKindFlow),
            matching: find.byType(SizeTransition),
          )
          .first;
      final factor = tester.widget<SizeTransition>(reveal).sizeFactor.value;
      frames.add('frame=$frame factor=$factor built=${now.length}');
      if (built == null) {
        expect(factor, 0, reason: frames.join('\n'));
        built = now;
      }
      expect(now, built, reason: frames.join('\n'));
    }
    expect(built, hasLength(12), reason: frames.join('\n'));
    await tester.pumpAndSettle();
    expect(find.text('新分類0'), findsOneWidget);
    expect(find.text('分類0'), findsNothing);
  });

  testWidgets('lazy category rows keep the measured Legado line breaks', (
    tester,
  ) async {
    final kinds = [
      for (var index = 0; index < labels.length; index++)
        ExploreKind(title: labels[index], url: 'https://k$index.example'),
    ];

    Future<({List<double> positions, double height, double initialHeight})>
    categoryLayout({required bool lazy}) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      final Widget categories = lazy
          ? Builder(
              builder: (context) => LazyLegadoExploreKindFlow(
                kinds: kinds,
                scrollController: controller,
                tint: Colors.black,
                errorColor: Colors.red,
                measureLabelWidth: (label) =>
                    GlassCapsule.measuredLabelWidth(context, label),
                onOpen: (_) {},
                onError: (_) {},
              ),
            )
          : LegadoExploreKindFlow(
              styles: [for (final _ in kinds) FlexChildStyle.defaultStyle],
              children: [
                for (final kind in kinds)
                  GlassCapsule(
                    label: kind.title,
                    maxLines: kind.title.characters.length == 2 ? 1 : 2,
                    translate: false,
                    blur: false,
                    tint: Colors.black,
                  ),
              ],
            );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: Scaffold(
            body: SingleChildScrollView(
              controller: controller,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: SizedBox(width: 398, child: categories),
              ),
            ),
          ),
        ),
      );
      final initialHeight = lazy
          ? tester.getSize(find.byType(LazyLegadoExploreKindFlow)).height
          : 0.0;
      await tester.pumpAndSettle();
      final firstTop = tester.getTopLeft(find.text(labels.first)).dy;
      final positions = [
        for (final label in labels)
          tester.getTopLeft(find.text(label)).dy - firstTop,
      ];
      final height = tester
          .getSize(
            lazy
                ? find.byType(LazyLegadoExploreKindFlow)
                : find.byType(LegadoExploreKindFlow),
          )
          .height;
      await tester.pumpWidget(const SizedBox.shrink());
      return (
        positions: positions,
        height: height,
        initialHeight: initialHeight,
      );
    }

    final baseline = await categoryLayout(lazy: false);
    final lazy = await categoryLayout(lazy: true);
    final baselineRows = <int>[];
    var previousRowTop = double.negativeInfinity;
    for (final top in baseline.positions) {
      if ((top - previousRowTop).abs() > 0.5) {
        baselineRows.add(1);
        previousRowTop = top;
      } else {
        baselineRows[baselineRows.length - 1]++;
      }
    }
    expect(baselineRows, [5, 4, 4, 4, 4, 2]);
    expect(baseline.positions.take(5), everyElement(0));
    expect(baseline.positions[5], greaterThan(0));
    expect(lazy.height, closeTo(baseline.height, 0.5));
    expect(lazy.initialHeight, greaterThan(GlassCapsule.height * 4));
    for (var index = 0; index < labels.length; index++) {
      expect(
        lazy.positions[index],
        closeTo(baseline.positions[index], 0.5),
        reason: labels[index],
      );
    }
  });

  testWidgets(
    'lazy rows preserve percentage widths and reflow at system scale',
    (tester) async {
      const percentStyle = FlexChildStyle(
        layoutFlexGrow: 1,
        layoutFlexBasisPercent: 0.4,
      );
      final kinds = [
        const ExploreKind(title: '全部', style: percentStyle),
        const ExploreKind(title: '男点击', style: percentStyle),
        const ExploreKind(title: '女点击'),
        const ExploreKind(title: '收藏榜'),
        const ExploreKind(title: '推荐榜'),
        const ExploreKind(title: '玄幻奇幻'),
        const ExploreKind(title: '武侠仙侠'),
        const ExploreKind(title: '都市生活'),
      ];
      final controller = ScrollController();
      addTearDown(controller.dispose);
      final measuredLabels = <String>[];

      Widget buildFlow({
        required bool lazy,
        required double textScale,
      }) => MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: Builder(
              builder: (scaledContext) => Scaffold(
                body: SingleChildScrollView(
                  controller: controller,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: SizedBox(
                      width: 398,
                      child: lazy
                          ? LazyLegadoExploreKindFlow(
                              kinds: kinds,
                              scrollController: controller,
                              tint: Colors.black,
                              errorColor: Colors.red,
                              measureLabelWidth: (label) {
                                measuredLabels.add(label);
                                return GlassCapsule.measuredLabelWidth(
                                  scaledContext,
                                  label,
                                );
                              },
                              onOpen: (_) {},
                              onError: (_) {},
                            )
                          : LegadoExploreKindFlow(
                              styles: [
                                for (final kind in kinds) kind.effectiveStyle,
                              ],
                              minimumWidths: [
                                for (final kind in kinds)
                                  if (kind.title.characters.length == 2)
                                    GlassCapsule.preferredLabelWidth(
                                      scaledContext,
                                      kind.title,
                                    )
                                  else
                                    null,
                              ],
                              children: [
                                for (final kind in kinds)
                                  GlassCapsule(
                                    label: kind.title,
                                    maxLines: kind.title.characters.length == 2
                                        ? 1
                                        : 2,
                                    contentRise:
                                        RegExp(
                                          r'^\p{Script=Han}{2}$',
                                          unicode: true,
                                        ).hasMatch(kind.title)
                                        ? (MediaQuery.textScalerOf(
                                                    scaledContext,
                                                  ).scale(
                                                    AppTextStyles
                                                        .uiSm
                                                        .fontSize!,
                                                  ) /
                                                  16)
                                              .clamp(
                                                0.0,
                                                GlassCapsule.verticalPadding,
                                              )
                                        : 0,
                                    translate: false,
                                    blur: false,
                                    tint: Colors.black,
                                  ),
                              ],
                            ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      Future<List<double>> positions() async {
        final firstTop = tester.getTopLeft(find.text(kinds.first.title)).dy;
        return [
          for (final kind in kinds)
            tester.getTopLeft(find.text(kind.title)).dy - firstTop,
        ];
      }

      await tester.pumpWidget(buildFlow(lazy: true, textScale: 1));
      await tester.pumpAndSettle();
      final regularScale = await positions();
      expect(measuredLabels, contains('全部'));
      expect(measuredLabels, isNot(contains('男点击')));

      measuredLabels.clear();
      await tester.pumpWidget(buildFlow(lazy: true, textScale: 1.6));
      await tester.pumpAndSettle();
      final scaledLazy = await positions();
      expect(
        List.generate(
          kinds.length,
          (index) => index,
        ).any((index) => (scaledLazy[index] - regularScale[index]).abs() > 1),
        isTrue,
      );
      expect(measuredLabels, contains('全部'));
      expect(measuredLabels, isNot(contains('男点击')));

      await tester.pumpWidget(buildFlow(lazy: false, textScale: 1.6));
      await tester.pumpAndSettle();
      final scaledBaseline = await positions();
      for (var index = 0; index < kinds.length; index++) {
        expect(
          scaledLazy[index],
          closeTo(scaledBaseline[index], 0.5),
          reason: kinds[index].title,
        );
      }
    },
  );

  testWidgets('without a record the source list is blank, then fades in', (
    tester,
  ) async {
    final sources = StreamController<List<BookSource>>();
    addTearDown(sources.close);
    final provider = ExploreProvider(
      sourceDao: _FakeSourceDao.stream(sources.stream),
      kindsLoader: (_, {source}) async => const [],
    );
    addTearDown(provider.dispose);

    await tester.pumpWidget(
      ChangeNotifierProvider<ExploreProvider>.value(
        value: provider,
        child: MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: const ExplorePage(),
        ),
      ),
    );
    await tester.pump();
    // 沒有上次的紀錄：不知道有幾個書源，不畫列。
    expect(
      find.descendant(
        of: find.byType(ExploreSourceListSkeleton),
        matching: find.byType(GroupedSliceItem),
      ),
      findsNothing,
    );
    expect(find.byType(CircularProgressIndicator), findsNothing);

    sources.add([
      BookSource(
        bookSourceUrl: 'https://s.example',
        bookSourceName: '書源甲',
        exploreUrl: 'https://s.example/explore',
      ),
    ]);
    await tester.pumpAndSettle();
    expect(find.text('書源甲'), findsOneWidget);
    expect(find.byType(ExploreSourceListSkeleton), findsNothing);
  });

  testWidgets('發現照上次書源數畫列，資料回來不變形直接換成內容', (tester) async {
    await getIt<SharedPreferences>().setString(
      'explore_filter_bar',
      '{"all":2,"groups":[]}',
    );
    final sources = StreamController<List<BookSource>>();
    addTearDown(sources.close);
    final provider = ExploreProvider(
      sourceDao: _FakeSourceDao.stream(sources.stream),
      kindsLoader: (_, {source}) async => const [],
    );
    addTearDown(provider.dispose);
    await tester.pumpWidget(
      ChangeNotifierProvider<ExploreProvider>.value(
        value: provider,
        child: MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: const ExplorePage(),
        ),
      ),
    );
    await tester.pump();
    final skeleton = find.byType(ExploreSourceListSkeleton);
    expect(
      find.descendant(of: skeleton, matching: find.byType(GroupedSliceItem)),
      findsNWidgets(2),
    );
    expect(
      find.descendant(
        of: skeleton,
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is SkeletonBox &&
              widget.width == 22 &&
              widget.height == 22,
        ),
      ),
      findsNWidgets(2),
    );

    sources.add([
      for (var i = 0; i < 3; i++)
        BookSource(
          bookSourceUrl: 'https://s$i.example',
          bookSourceName: '書源$i',
          exploreUrl: '/explore',
        ),
    ]);
    // 換場播完前骨架一直是上次的兩列，名稱留白。
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      if (skeleton.evaluate().isEmpty) break;
      expect(
        find.descendant(of: skeleton, matching: find.byType(GroupedSliceItem)),
        findsNWidgets(2),
      );
      expect(
        find.descendant(of: skeleton, matching: find.byType(SkeletonShapes)),
        findsNothing,
      );
    }
    await tester.pumpAndSettle();
    expect(find.text('書源0'), findsOneWidget);
    expect(find.text('書源2'), findsOneWidget);
  });

  for (final hasAny in [false, true]) {
    testWidgets(
      hasAny
          ? 'sources without explore point to the source manager'
          : 'with no source at all the empty page offers an import',
      (tester) async {
        final dao = _FakeSourceDao(const [])..hasAny = hasAny;
        getIt.registerSingleton<BookSourceDao>(dao);
        addTearDown(() => getIt.unregister<BookSourceDao>());
        final provider = ExploreProvider(
          sourceDao: dao,
          kindsLoader: (_, {source}) async => const [],
        );
        addTearDown(provider.dispose);

        await tester.pumpWidget(
          ChangeNotifierProvider<ExploreProvider>.value(
            value: provider,
            child: MaterialApp(
              theme: buildAppTheme(AppStyle.paper, Brightness.light),
              home: const ExplorePage(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('匯入書源'), hasAny ? findsNothing : findsOneWidget);
        expect(find.text('沒有支援發現的書源'), hasAny ? findsOneWidget : findsNothing);
      },
    );
  }

  Future<ExploreProvider> pumpExplore(
    WidgetTester tester,
    _FakeSourceDao dao, {
    List<ExploreKind> kinds = const [],
  }) async {
    final provider = ExploreProvider(
      sourceDao: dao,
      kindsLoader: (_, {source}) async => kinds,
    );
    addTearDown(provider.dispose);
    await tester.pumpWidget(
      ChangeNotifierProvider<ExploreProvider>.value(
        value: provider,
        child: MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: const ExplorePage(),
        ),
      ),
    );
    return provider;
  }

  List<BookSource> groupedSources() => [
    for (var i = 0; i < 3; i++)
      BookSource(
        bookSourceUrl: 'https://s$i.example',
        bookSourceName: '書源$i',
        bookSourceGroup: '甲',
        exploreUrl: 'https://s$i.example/explore',
        customOrder: i,
      ),
  ];

  double headerHeight(WidgetTester tester) =>
      tester.getSize(find.byType(GlassNavHeader)).height;

  final groupButton = find.byTooltip('分組');

  /// 頁首的鈕一直在，沒有東西可選時灰掉（ADR 0059）。
  bool enabled(WidgetTester tester, Finder button) =>
      tester
          .widget<GlassIconButton>(
            find.ancestor(of: button, matching: find.byType(GlassIconButton)),
          )
          .onPressed !=
      null;

  group('group button', () {
    testWidgets('is in place from the first frame when groups were seen', (
      tester,
    ) async {
      await getIt<SharedPreferences>().setString(
        'explore_filter_bar',
        '{"all": 3, "groups": [["甲", 3]]}',
      );
      final sources = StreamController<List<BookSource>>();
      addTearDown(sources.close);
      await pumpExplore(tester, _FakeSourceDao.stream(sources.stream));
      await tester.pump();

      expect(groupButton, findsOneWidget);
      final before = headerHeight(tester);
      final skeletonTop = tester
          .getTopLeft(find.byType(GroupedSliceItem).first)
          .dy;

      sources.add(groupedSources());
      await tester.pump();
      // 換場第一幀：清單與淡出中的骨架都沒被往下推。
      expect(headerHeight(tester), before);
      expect(
        tester.getTopLeft(find.byType(GroupedSliceItem).first).dy,
        skeletonTop,
      );
      await tester.pumpAndSettle();
      expect(headerHeight(tester), before);
    });

    for (final (label, record) in [
      ('a wrong type', 1),
      ('broken JSON', '{"all": 3, "groups": ['),
      ('negative counts', '{"all": -1, "groups": [["甲", -2]]}'),
    ]) {
      testWidgets('a damaged record ($label) counts as no record', (
        tester,
      ) async {
        final prefs = getIt<SharedPreferences>();
        if (record is String) {
          await prefs.setString('explore_filter_bar', record);
        } else {
          await prefs.setInt('explore_filter_bar', record as int);
        }
        final sources = StreamController<List<BookSource>>();
        // 建立失敗時沒有人聽，等 close 會卡住。
        addTearDown(() => unawaited(sources.close()));
        await pumpExplore(tester, _FakeSourceDao.stream(sources.stream));
        await tester.pump();

        // 和沒有紀錄一樣：分組鈕先灰著，讀到書源才能按並重新記下。
        expect(enabled(tester, groupButton), isFalse);
        // 骨架也照沒有紀錄的樣子鋪滿（null），不是畫 0 列。
        final pending = StreamController<List<BookSource>>();
        addTearDown(() => unawaited(pending.close()));
        final fresh = ExploreProvider(
          sourceDao: _FakeSourceDao.stream(pending.stream),
        );
        addTearDown(fresh.dispose);
        expect(fresh.skeletonSourceCount, isNull);
        sources.add(groupedSources());
        await tester.pumpAndSettle();
        expect(enabled(tester, groupButton), isTrue);
        expect(
          prefs.get('explore_filter_bar'),
          '{"all":3,"groups":[["甲",3]],"kinds":[["novel",3]]}',
        );
      });
    }

    testWidgets('turns on when the record had no groups', (tester) async {
      final sources = StreamController<List<BookSource>>();
      addTearDown(sources.close);
      await pumpExplore(tester, _FakeSourceDao.stream(sources.stream));
      await tester.pump();
      expect(enabled(tester, groupButton), isFalse);
      final before = headerHeight(tester);

      sources.add(groupedSources());
      await tester.pumpAndSettle();

      // 鈕一直在原位，頁首不變高，清單不讓位。
      expect(enabled(tester, groupButton), isTrue);
      expect(headerHeight(tester), before);
      // 記下這次的分組，下次開 App 從第一幀就留好。
      expect(
        getIt<SharedPreferences>().getString('explore_filter_bar'),
        '{"all":3,"groups":[["甲",3]],"kinds":[["novel",3]]}',
      );
    });

    testWidgets('picks a group from the menu; picking it again keeps it', (
      tester,
    ) async {
      final provider = await pumpExplore(
        tester,
        _FakeSourceDao([
          ...groupedSources(),
          BookSource(
            bookSourceUrl: 'https://t.example',
            bookSourceName: '書源乙',
            bookSourceGroup: '乙',
            exploreUrl: 'https://t.example/explore',
            customOrder: 3,
          ),
        ]),
      );
      await tester.pumpAndSettle();

      Future<void> pick(String label) async {
        await tester.tap(groupButton);
        await tester.pumpAndSettle();
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }

      await pick('乙');
      expect(provider.selectedGroup, '乙');
      expect(find.text('書源乙'), findsOneWidget);
      expect(find.text('書源0'), findsNothing);

      // 面板再點一次已選的分組後關閉，篩選仍保留。
      await pick('乙');
      expect(provider.selectedGroup, '乙');

      await pick('全部・小說源');
      expect(provider.selectedGroup, isNull);
      expect(find.text('書源0'), findsOneWidget);
    });

    testWidgets('a group gone while the menu is open is ignored', (
      tester,
    ) async {
      final sources = StreamController<List<BookSource>>();
      addTearDown(sources.close);
      final provider = await pumpExplore(
        tester,
        _FakeSourceDao.stream(sources.stream),
      );
      sources.add([
        ...groupedSources(),
        BookSource(
          bookSourceUrl: 'https://t.example',
          bookSourceName: '書源乙',
          bookSourceGroup: '乙',
          exploreUrl: 'https://t.example/explore',
          customOrder: 3,
        ),
      ]);
      await tester.pumpAndSettle();

      await tester.tap(groupButton);
      await tester.pumpAndSettle();
      // 面板開著時書源讀完，「乙」已經沒有了；面板跟著最新資料更新。
      sources.add(groupedSources());
      await tester.pumpAndSettle();

      expect(find.text('乙'), findsNothing);
      expect(provider.selectedGroup, isNull);
      expect(find.text('書源0'), findsOneWidget);
    });
  });

  group('source kind button', () {
    final kindButton = find.byTooltip('書源類型');

    BookSource source(String name, int type, {String? group, int order = 0}) =>
        BookSource(
          bookSourceUrl: 'https://$name.example',
          bookSourceName: name,
          bookSourceType: type,
          bookSourceGroup: group,
          exploreUrl: 'https://$name.example/explore',
          customOrder: order,
        );

    // 型別值：小說 0、有聲 1、漫畫 2。
    List<BookSource> mixedSources() => [
      source('小說甲', 0, group: '甲'),
      source('漫畫甲', 2, group: '乙', order: 1),
      source('漫畫乙', 2, order: 2),
      source('小說乙', 0, order: 3),
      source('有聲甲', 1, order: 4),
    ];

    Future<void> pick(WidgetTester tester, String label) async {
      await tester.tap(kindButton);
      await tester.pumpAndSettle();
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    testWidgets('greys out the other kinds when only one has explore '
        'sources', (tester) async {
      await pumpExplore(tester, _FakeSourceDao(groupedSources()));
      await tester.pumpAndSettle();

      expect(find.text('書源0'), findsOneWidget);
      await tester.tap(kindButton);
      await tester.pumpAndSettle();
      bool row(String label) =>
          tester
              .widget<PressInk>(
                find.ancestor(
                  of: find.textContaining(label),
                  matching: find.byType(PressInk),
                ),
              )
              .onTap !=
          null;
      expect(row('小說源'), isTrue);
      expect(row('漫畫源'), isFalse);
      expect(row('有聲源'), isFalse);
    });

    testWidgets('lists one kind at a time and remembers the pick', (
      tester,
    ) async {
      final provider = await pumpExplore(
        tester,
        _FakeSourceDao(mixedSources()),
      );
      await tester.pumpAndSettle();

      // 預設是小說源；漫畫、有聲不混進來。
      expect(kindButton, findsOneWidget);
      expect(find.byIcon(Icons.article_outlined), findsOneWidget);
      expect(find.text('小說甲'), findsOneWidget);
      expect(find.text('小說乙'), findsOneWidget);
      expect(find.text('漫畫甲'), findsNothing);
      expect(find.text('有聲甲'), findsNothing);

      // 選單寫每一類的書源數。
      await tester.tap(kindButton);
      await tester.pumpAndSettle();
      expect(find.text('小說源　2'), findsOneWidget);
      expect(find.text('漫畫源　2'), findsOneWidget);
      expect(find.text('有聲源　1'), findsOneWidget);
      await tester.tap(find.text('漫畫源　2'));
      await tester.pumpAndSettle();

      expect(provider.kind, BookSourceKind.comic);
      expect(find.byIcon(Icons.auto_stories_outlined), findsOneWidget);
      expect(find.text('漫畫甲'), findsOneWidget);
      expect(find.text('漫畫乙'), findsOneWidget);
      expect(find.text('小說甲'), findsNothing);
      expect(
        getIt<SharedPreferences>().getString('explore_source_kind'),
        'comic',
      );
      expect(
        getIt<SharedPreferences>().getString('explore_filter_bar'),
        '{"all":2,"groups":[["乙",1]],"kinds":'
        '[["novel",2],["comic",2],["audio",1]]}',
      );

      // 下次開 App 照記下的類別列。
      final next = ExploreProvider(
        sourceDao: _FakeSourceDao(mixedSources()),
        kindsLoader: (_, {source}) async => const [],
      );
      addTearDown(next.dispose);
      await tester.pumpAndSettle();
      expect(next.kind, BookSourceKind.comic);
      expect(next.sources.map((s) => s.bookSourceName), ['漫畫甲', '漫畫乙']);
    });

    testWidgets('groups count only the listed kind; a missing one resets', (
      tester,
    ) async {
      final provider = await pumpExplore(
        tester,
        _FakeSourceDao(mixedSources()),
      );
      await tester.pumpAndSettle();
      provider.setGroupFilter('甲');
      await tester.pumpAndSettle();
      expect(provider.groups, ['甲']);

      await pick(tester, '漫畫源　2');

      // 「甲」只在小說源裡，換到漫畫源就回到全部。
      expect(provider.selectedGroup, isNull);
      expect(provider.groups, ['乙']);
      expect(provider.allGroupCount, 2);
    });

    testWidgets('a remembered kind with no sources left falls back', (
      tester,
    ) async {
      await getIt<SharedPreferences>().setString(
        'explore_source_kind',
        'audio',
      );
      final provider = await pumpExplore(
        tester,
        _FakeSourceDao([source('小說甲', 0), source('漫畫甲', 2, order: 1)]),
      );
      await tester.pumpAndSettle();

      expect(provider.kind, BookSourceKind.novel);
      expect(find.text('小說甲'), findsOneWidget);
      // 記下的選擇不改，有聲源回來時照它列。
      expect(
        getIt<SharedPreferences>().getString('explore_source_kind'),
        'audio',
      );
    });

    testWidgets('switching back before the record is written keeps the '
        'listed kind\'s record', (tester) async {
      final prefs = _SlowPrefs();
      getIt.unregister<SharedPreferences>();
      getIt.registerSingleton<SharedPreferences>(prefs);
      final provider = ExploreProvider(
        sourceDao: _FakeSourceDao([
          source('小說甲', 0, group: '甲'),
          source('小說乙', 0, order: 1),
          source('漫畫甲', 2, order: 2),
        ]),
        kindsLoader: (_, {source}) async => const [],
      );
      addTearDown(provider.dispose);
      await tester.pump();
      prefs.finishAll();

      // 漫畫的版面還沒寫完就切回小說：小說的版面要再送一次。
      provider.setKind(BookSourceKind.comic);
      provider.setKind(BookSourceKind.novel);
      prefs.finishAll();
      await tester.pump();

      expect(
        prefs.values['explore_filter_bar'],
        '{"all":2,"groups":[["甲",1]],"kinds":[["novel",2],["comic",1]]}',
      );
      expect(prefs.values['explore_source_kind'], 'novel');
    });

    testWidgets('switching before sources arrive drops the other kind\'s '
        'groups', (tester) async {
      await getIt<SharedPreferences>().setString(
        'explore_filter_bar',
        '{"all": 3, "groups": [["甲", 3]], '
            '"kinds": [["novel", 3], ["comic", 1]]}',
      );
      final sources = StreamController<List<BookSource>>();
      addTearDown(sources.close);
      final provider = await pumpExplore(
        tester,
        _FakeSourceDao.stream(sources.stream),
      );
      await tester.pump();
      expect(provider.groups, ['甲']);

      provider.setKind(BookSourceKind.comic);
      // 骨架一直在呼吸，不能等 settle。
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      expect(provider.kind, BookSourceKind.comic);
      expect(provider.groups, isEmpty);
      expect(provider.allGroupCount, 1);
      expect(provider.skeletonSourceCount, 1);
      expect(enabled(tester, groupButton), isFalse);
    });

    testWidgets(
      'a kind change from the sources collapses and goes to the top',
      (tester) async {
        List<BookSource> many(int novelType) => [
          for (var i = 0; i < 30; i++) source('小說$i', novelType, order: i),
          for (var i = 0; i < 30; i++) source('漫畫$i', 2, order: 30 + i),
        ];
        final sources = StreamController<List<BookSource>>();
        addTearDown(sources.close);
        final provider = await pumpExplore(
          tester,
          _FakeSourceDao.stream(sources.stream),
          kinds: [ExploreKind(title: '分類', url: 'https://k.example')],
        );
        sources.add(many(0));
        await tester.pumpAndSettle();
        await tester.tap(find.text('小說0'));
        await tester.pumpAndSettle();
        expect(provider.expandedIndex, 0);
        await tester.drag(find.bySubtype<ListView>(), const Offset(0, -600));
        await tester.pumpAndSettle();
        final list = find.byType(Scrollable).first;
        expect(
          tester.state<ScrollableState>(list).position.pixels,
          greaterThan(500),
        );

        // 小說源全都改成漫畫：清單換成漫畫源，展開的那一個也收起。
        sources.add(many(2));
        await tester.pumpAndSettle();

        expect(provider.kind, BookSourceKind.comic);
        expect(provider.expandedIndex, -1);
        expect(tester.state<ScrollableState>(list).position.pixels, 0);
      },
    );

    testWidgets('is in place from the first frame when kinds were seen', (
      tester,
    ) async {
      await getIt<SharedPreferences>().setString(
        'explore_filter_bar',
        '{"all": 2, "groups": [], "kinds": [["novel", 2], ["comic", 2]]}',
      );
      final sources = StreamController<List<BookSource>>();
      addTearDown(sources.close);
      await pumpExplore(tester, _FakeSourceDao.stream(sources.stream));
      await tester.pump();

      expect(kindButton, findsOneWidget);
      final before = headerHeight(tester);
      sources.add(mixedSources());
      await tester.pumpAndSettle();
      expect(kindButton, findsOneWidget);
      expect(headerHeight(tester), before);
    });
  });

  testWidgets('collapsing keeps the categories until the last frame', (
    tester,
  ) async {
    await pumpExplore(
      tester,
      _FakeSourceDao(groupedSources()),
      kinds: [
        for (var i = 0; i < 6; i++)
          ExploreKind(title: '分類$i', url: 'https://k$i.example'),
      ],
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('書源0'));
    await tester.pumpAndSettle();
    final chip = find.text('分類0');
    expect(chip, findsOneWidget);
    final rowBelow = tester.getTopLeft(find.text('書源1')).dy;

    await tester.tap(find.text('書源0'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    // 收合途中分類還在，跟著淡出；下一列連續往上收。
    expect(chip, findsOneWidget);
    final opacity = tester
        .widget<FadeTransition>(
          find.ancestor(of: chip, matching: find.byType(FadeTransition)).first,
        )
        .opacity
        .value;
    expect(opacity, greaterThan(0));
    expect(opacity, lessThan(1));
    final midBelow = tester.getTopLeft(find.text('書源1')).dy;
    expect(midBelow, lessThan(rowBelow));

    await tester.pumpAndSettle();
    expect(chip, findsNothing);
    expect(tester.getTopLeft(find.text('書源1')).dy, lessThan(midBelow));
  });

  testWidgets('the empty page waits to know whether any source exists', (
    tester,
  ) async {
    final hasAny = StreamController<bool>();
    addTearDown(hasAny.close);
    final dao = _FakeSourceDao(const [])..hasAnyStream = hasAny.stream;
    getIt.registerSingleton<BookSourceDao>(dao);
    addTearDown(() => getIt.unregister<BookSourceDao>());
    await pumpExplore(tester, dao);
    await tester.pumpAndSettle();

    expect(find.text('匯入書源'), findsNothing);
    expect(find.text('沒有支援發現的書源'), findsNothing);

    hasAny.add(false);
    // 第一幀收到事件、開始淡入，再過一段才量。
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final opacity = tester
        .widget<FadeTransition>(
          find
              .ancestor(
                of: find.text('還沒有書源'),
                matching: find.byType(FadeTransition),
              )
              .first,
        )
        .opacity
        .value;
    expect(opacity, greaterThan(0));
    expect(opacity, lessThan(1));
    await tester.pumpAndSettle();
    expect(find.text('匯入書源'), findsOneWidget);
    expect(find.text('沒有支援發現的書源'), findsNothing);
  });

  group('長按選單', () {
    BookSource source({String? loginUrl, String? loginUi}) => BookSource(
      bookSourceUrl: 'https://s.example',
      bookSourceName: '書源甲',
      exploreUrl: 'https://s.example/explore',
      loginUrl: loginUrl,
      loginUi: loginUi,
    );

    Future<void> longPress(WidgetTester tester) async {
      await tester.longPress(find.text('書源甲'));
      await tester.pumpAndSettle();
    }

    bool enabled(WidgetTester tester, String label) =>
        tester
            .widget<PressInk>(
              find.ancestor(
                of: find.text(label),
                matching: find.byType(PressInk),
              ),
            )
            .onTap !=
        null;

    testWidgets('沒有登入網址的書源，登入灰掉', (tester) async {
      await pumpExplore(tester, _FakeSourceDao([source()]));
      await tester.pumpAndSettle();
      await longPress(tester);

      expect(find.text('登入'), findsOneWidget);
      expect(enabled(tester, '登入'), isFalse);
    });

    testWidgets('有登入網址的書源，登入開書源管理的同一個登入頁', (tester) async {
      await pumpExplore(
        tester,
        _FakeSourceDao([
          source(
            loginUrl: '@js: function login() {}',
            loginUi: '[{name: "帳號", type: "text"}]',
          ),
        ]),
      );
      await tester.pumpAndSettle();
      await longPress(tester);

      expect(enabled(tester, '登入'), isTrue);
      await tester.tap(find.text('登入'));
      for (
        var i = 0;
        i < 80 && find.byType(SourceLoginPage).evaluate().isEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }

      expect(find.byType(SourceLoginPage), findsOneWidget);
      expect(find.text('登入 · 書源甲'), findsOneWidget);
    });
  });

  for (final width in [320.0, 390.0]) {
    testWidgets('寬 $width：展開的分類每一列點得到的範圍都不搶隔壁列、也不蓋掉書源列', (tester) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = Size(width, 844);
      addTearDown(tester.view.reset);
      final provider = ExploreProvider(
        sourceDao: _FakeSourceDao([
          BookSource(
            bookSourceUrl: 'https://s.example',
            bookSourceName: '書源甲',
            exploreUrl: 'https://s.example/explore',
          ),
        ]),
        kindsLoader: (_, {source}) async => [
          for (var i = 0; i < 4; i++)
            ExploreKind(title: '第$i個很長的分類排行榜', url: 'https://k$i.example'),
        ],
      );
      addTearDown(provider.dispose);
      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: provider,
          child: MaterialApp(
            theme: buildAppTheme(AppStyle.paper, Brightness.light),
            home: const ExplorePage(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('書源甲'));
      await tester.pumpAndSettle();

      final capsules = find.byType(GlassCapsule);
      final rects = [
        for (var i = 0; i < 4; i++) tester.getRect(capsules.at(i)),
      ];
      // 一列一顆。
      for (var i = 1; i < 4; i++) {
        expect(rects[i].top, greaterThan(rects[i - 1].bottom));
      }
      // 窄螢幕每一列都補到 44；寬的畫面列距不變，中間的列照舊 42。
      final gap = rects[1].top - rects[0].bottom;
      expect(gap, width < 360 ? 10 : 8);
      for (final (i, rect) in rects.indexed) {
        expect(rect.height, GlassCapsule.height, reason: '看得到的高度不動');
        final far = reach(tester, rect, capsules.at(i), max: 12, step: 0.25);
        final tall = far.top + rect.height + far.bottom;
        expect(
          tall,
          closeTo(width < 360 || i == 3 ? 44 : 42, 0.5),
          reason: '第 $i 列',
        );
        if (i > 0) {
          final above = reach(
            tester,
            rects[i - 1],
            capsules.at(i - 1),
            max: 12,
          );
          expect(above.bottom + far.top, lessThanOrEqualTo(gap + 0.5));
        }
      }
      // 書源列往下讓出 4，還有 44。
      final row = tester.getRect(
        find.ancestor(of: find.text('書源甲'), matching: find.byType(PressInk)),
      );
      final first = reach(tester, rects.first, capsules.first, max: 12);
      expect(
        row.height - (first.top - (rects.first.top - row.bottom)),
        greaterThanOrEqualTo(43.5),
      );
    });
  }

  testWidgets('category capsules stay 34 tall and reach 42, half the gap '
      'between two rows each', (tester) async {
    final kinds = [
      for (var index = 0; index < 40; index++)
        ExploreKind(title: '分類${index + 10}', url: 'https://k$index.example'),
    ];
    final opened = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: Scaffold(
          body: SingleChildScrollView(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Builder(
                builder: (context) => LazyLegadoExploreKindFlow(
                  kinds: kinds,
                  scrollController: ScrollController(),
                  tint: Colors.black,
                  errorColor: Colors.red,
                  measureLabelWidth: (label) =>
                      GlassCapsule.measuredLabelWidth(context, label),
                  onOpen: (kind) => opened.add(kind.title),
                  onError: (_) {},
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    // 第二列的第一顆：上面隔 8、下面也隔 8（有第三列）。
    final capsules = find.byType(GlassCapsule);
    final rows = <double>{
      for (final element in capsules.evaluate())
        tester.getTopLeft(find.byWidget(element.widget)).dy,
    }.toList()..sort();
    expect(rows.length, greaterThan(2));
    final second = capsules.evaluate().firstWhere(
      (e) => tester.getTopLeft(find.byWidget(e.widget)).dy == rows[1],
    );
    final capsule = find.byWidget(second.widget);
    final rect = tester.getRect(capsule);
    expect(rect.height, GlassCapsule.height, reason: '看得到的高度不動');

    final far = reach(tester, rect, capsule, max: 8);
    expect(far.top, closeTo(4, 0.5));
    expect(far.bottom, closeTo(4, 0.5));
  });

  testWidgets('expanding the same categories again reuses their rows', (
    tester,
  ) async {
    final kinds = [
      for (var index = 0; index < 40; index++)
        ExploreKind(title: '分類${index + 10}', url: 'https://k$index.example'),
    ];
    final layouts = ExploreKindLayouts();
    var measured = 0;
    Future<void> expand(List<ExploreKind> kinds, {double width = 360}) async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: Scaffold(
            body: SingleChildScrollView(
              child: Center(
                child: SizedBox(
                  width: width,
                  child: Builder(
                    builder: (context) => LazyLegadoExploreKindFlow(
                      kinds: kinds,
                      scrollController: ScrollController(),
                      layouts: layouts,
                      layoutKey: 'https://s.example',
                      tint: Colors.black,
                      errorColor: Colors.red,
                      measureLabelWidth: (label) {
                        measured++;
                        return GlassCapsule.measuredLabelWidth(context, label);
                      },
                      onOpen: (_) {},
                      onError: (_) {},
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await expand(kinds);
    final first = measured;
    expect(first, greaterThan(0));
    final rows = <double>{
      for (final element in find.byType(GlassCapsule).evaluate())
        tester.getTopLeft(find.byWidget(element.widget)).dy,
    };

    // 同一份分類、同樣的寬度：直接用排好的列，不再量字、分列。
    await expand(kinds);
    expect(measured, first);
    expect({
      for (final element in find.byType(GlassCapsule).evaluate())
        tester.getTopLeft(find.byWidget(element.widget)).dy,
    }, rows);

    // 寬度變了、或分類重新整理成另一份清單，就重排。
    await expand(kinds, width: 300);
    final narrower = measured;
    expect(narrower, greaterThan(first));
    await expand([...kinds], width: 300);
    expect(measured, greaterThan(narrower));
  });
}

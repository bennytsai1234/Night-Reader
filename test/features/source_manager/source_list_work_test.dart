import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source_check/check_source_service.dart';
import 'package:night_reader/features/source_manager/source_manager_page.dart';
import 'package:night_reader/features/source_manager/source_manager_provider.dart';
import 'package:night_reader/features/source_manager/widgets/source_item_tile.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/lists/drag_reorder.dart';
import 'package:night_reader/shared/widgets/lists/grouped_row.dart';
import 'package:night_reader/shared/widgets/lists/list_swap.dart';
import 'package:night_reader/shared/widgets/lists/selection_circle.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/painted_rows.dart';
import '../../support/settle_io.dart';

/// 書源管理換排序、篩選、搜尋與進出多選時，每一幀做多少事（ADR 0037）。
void main() {
  late AppDatabase db;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await GetIt.instance.reset();
    GetIt.instance.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
    db = AppDatabase.forTesting(NativeDatabase.memory());
    GetIt.instance.registerSingleton<BookSourceDao>(BookSourceDao(db));
    GetIt.instance.registerLazySingleton<BookDao>(() => BookDao(db));
    GetIt.instance.registerLazySingleton<CheckSourceService>(
      CheckSourceService.new,
    );
  });

  tearDown(() async {
    await db.close();
    await GetIt.instance.reset();
  });

  String name(int i) => '書源${i.toString().padLeft(2, '0')}';

  Future<SourceManagerProvider> pumpPage(
    WidgetTester tester, {
    int count = 40,
  }) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      for (var i = 0; i < count; i++) {
        await GetIt.instance<BookSourceDao>().upsert(
          BookSource(
            bookSourceUrl: 'https://s$i.example',
            bookSourceName: name(i),
            searchUrl: '/s?q={{key}}',
            customOrder: i,
          ),
        );
      }
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.dark),
        home: const SourceManagerPage(),
      ),
    );
    await settleIo(tester);
    await tester.pumpAndSettle();
    return Provider.of<SourceManagerProvider>(
      tester.element(find.text(name(0))),
      listen: false,
    );
  }

  /// 做 [change]，一幀一幀推到停下，傳回每一幀重建了幾列書源的內容。
  Future<List<int>> rowsPerFrame(
    WidgetTester tester,
    VoidCallback change, {
    void Function()? onFrame,
  }) async {
    final frames = <int>[];
    var rows = 0;
    debugOnRebuildDirtyWidget = (element, _) {
      if (element.widget is SourceRowContent) rows++;
    };
    try {
      change();
      do {
        rows = 0;
        await tester.pump(const Duration(milliseconds: 8));
        frames.add(rows);
        onFrame?.call();
      } while (tester.binding.hasScheduledFrame && frames.length < 200);
    } finally {
      debugOnRebuildDirtyWidget = null;
    }
    return frames;
  }

  Finder onScreen(String text) => find.text(text).hitTestable();

  testWidgets('換排序、篩選、搜尋時一幀最多建一列，建好前畫面留著原本的清單', (tester) async {
    final provider = await pumpPage(tester);
    Future<void> check(
      VoidCallback change, {
      required String before,
      required String after,
    }) async {
      expect(onScreen(before), findsOneWidget);
      final shown = <bool>[];
      final rows = await rowsPerFrame(
        tester,
        change,
        onFrame: () {
          final old = onScreen(before).evaluate().isNotEmpty;
          final now = onScreen(after).evaluate().isNotEmpty;
          expect(old || now, isTrue, reason: '中間沒有空白的一幀');
          shown.add(now);
        },
      );
      expect(rows.reduce((a, b) => a > b ? a : b), lessThanOrEqualTo(1));
      expect(rows.where((n) => n > 0), isNotEmpty);
      expect(shown.last, isTrue);
      // 換過去就不再換回來。
      expect(shown.skipWhile((now) => !now), everyElement(isTrue));
    }

    await check(provider.toggleSortDesc, before: name(0), after: name(39));
    await check(
      () => provider.setSearchQuery('s1'),
      before: name(39),
      after: name(19),
    );
    expect(find.text(name(39)), findsNothing);
    await check(
      () => provider.setSearchQuery(''),
      before: name(19),
      after: name(39),
    );
  });

  testWidgets('建到一半又改搜尋字，只換成最後要看的；捲到的位置照舊', (tester) async {
    final provider = await pumpPage(tester);
    await tester.drag(find.text(name(3)), const Offset(0, -500));
    await tester.pumpAndSettle();
    double offset() => tester
        .state<ScrollableState>(
          find
              .ancestor(
                of: find.byType(SourceItemTile).hitTestable().first,
                matching: find.byType(Scrollable),
              )
              .first,
        )
        .position
        .pixels;
    final scrolled = offset();
    expect(scrolled, greaterThan(300));

    provider.toggleSortDesc();
    await tester.pumpAndSettle();
    expect(offset(), scrolled);

    provider.setSearchQuery('s1');
    await tester.pump(const Duration(milliseconds: 8));
    await tester.pump(const Duration(milliseconds: 8));
    provider.setSearchQuery('s20');
    await tester.pumpAndSettle();
    expect(find.byType(SourceItemTile), findsOneWidget);
    expect(onScreen(name(20)), findsOneWidget);

    // 看法沒變時照舊馬上更新。
    provider.setSearchQuery('');
    await tester.pumpAndSettle();
    expect(find.byType(SourceItemTile), findsWidgets);
  });

  testWidgets('進出多選時列裡的字不重建、不重排，只往右平移', (tester) async {
    final provider = await pumpPage(tester);
    final url = find.text('https://s3.example');
    final rest = tester.getRect(url);
    final sizes = <Size>{};
    final lefts = <double>[];
    void record() {
      final rect = tester.getRect(url);
      sizes.add(rect.size);
      lefts.add(rect.left);
    }

    final enter = await rowsPerFrame(
      tester,
      () => provider.toggleSelect('https://s0.example'),
      onFrame: record,
    );
    expect(enter, everyElement(0));
    expect(sizes, {rest.size});
    expect(lefts.last - rest.left, closeTo(SelectionCircle.size + 14, 0.5));
    for (var i = 1; i < lefts.length; i++) {
      expect((lefts[i] - lefts[i - 1]).abs(), lessThan(8));
    }

    lefts.clear();
    final leave = await rowsPerFrame(
      tester,
      provider.clearSelection,
      onFrame: record,
    );
    expect(leave, everyElement(0));
    expect(sizes, {rest.size});
    expect(tester.getRect(url), rest);

    // 全選只換底色與勾選圈。
    expect(await rowsPerFrame(tester, provider.selectAll), everyElement(0));
    expect(
      tester
          .widgetList<SelectionCircle>(find.byType(SelectionCircle))
          .map((circle) => circle.selected),
      everyElement(isTrue),
    );
  });

  testWidgets('進出多選的第一格：正要淡出的開關、把手是原本那一個，不重建一份', (tester) async {
    final provider = await pumpPage(tester);
    Set<Element> shown(Type type) => find.byType(type).evaluate().toSet();
    for (final (leaving, change) in [
      (GroupedSwitch, () => provider.toggleSelect('https://s0.example')),
      (DragReorderHandle, provider.clearSelection),
    ]) {
      final before = shown(leaving);
      expect(before, isNotEmpty);
      change();
      await tester.pump();
      expect(shown(leaving), before);
      await tester.pumpAndSettle();
      expect(shown(leaving), isEmpty);
    }
  });

  testWidgets('很快地進出多選好幾次：每一格都正常，最後開關都在', (tester) async {
    final provider = await pumpPage(tester);
    final switches = find.byType(GroupedSwitch).evaluate().length;
    for (var i = 0; i < 4; i++) {
      if (i.isEven) {
        provider.toggleSelect('https://s0.example');
      } else {
        provider.clearSelection();
      }
      await tester.pump();
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(milliseconds: 40));
      expect(tester.takeException(), isNull);
    }
    await tester.pumpAndSettle();
    expect(find.byType(GroupedSwitch), findsNWidgets(switches));
    expect(find.byType(DragReorderHandle), findsNothing);
  });

  testWidgets('清單停住後分幾格先拆好網址的主機，按域名分組時不必一次拆完', (tester) async {
    final provider = await pumpPage(tester);
    // 只在畫面靜止時做，要自己往前推。
    final warmed = <int>{provider.warmedHosts};
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      warmed.add(provider.warmedHosts);
    }
    expect(warmed.last, 40);
    expect(warmed.length, greaterThan(2), reason: '不是一次拆完');
  });

  testWidgets('捲到深處換排序、搜尋：很快換上，位置照舊；變少時那一幀就停在新的底', (tester) async {
    final provider = await pumpPage(tester, count: 300);
    ScrollPosition position() => tester
        .state<ScrollableState>(
          find
              .ancestor(
                of: find.byType(SourceItemTile).hitTestable().first,
                matching: find.byType(Scrollable),
              )
              .first,
        )
        .position;
    position().jumpTo(10000);
    await tester.pumpAndSettle();
    List<String> shown() => [
      for (final tile in tester.widgetList<SourceItemTile>(
        find.byType(SourceItemTile).hitTestable(),
      ))
        tile.source.bookSourceName,
    ];
    final before = shown();

    provider.toggleSortDesc();
    await tester.pump();
    var waited = Duration.zero;
    const step = Duration(milliseconds: 16);
    while (listEquals(shown(), before)) {
      expect(position().pixels, 10000);
      await tester.pump(step);
      waited += step;
    }
    expect(waited, lessThanOrEqualTo(ListSwap.longestWait + step * 3));
    final after = shown();
    expect(after, isNot(before));
    expect(position().pixels, 10000);
    await tester.pumpAndSettle();
    expect(shown(), after, reason: '之後不再換');

    provider.setSearchQuery('書源29');
    final offsets = <double>[];
    for (var i = 0; i < 30; i++) {
      await tester.pump(step);
      final at = position().pixels;
      expect(shown(), isNotEmpty);
      if (offsets.lastOrNull != at) offsets.add(at);
    }
    // 途中只有原本的位置與新的底，不往回滑。
    expect(offsets, [10000, position().maxScrollExtent]);
    expect(shown(), isNotEmpty);
    expect(shown(), everyElement(startsWith('書源29')));
  });

  for (final coasting in [false, true]) {
    for (final ms in [8, 16, 33, 50]) {
      testWidgets('捲到深處搜尋、結果變短，備著時${coasting ? '還在滑' : '手指拖著'}'
          '（一格 $ms 毫秒）：每一格都有書源，手指照樣拖得動', (tester) async {
        final provider = await pumpPage(tester, count: 300);
        final tiles = find.byType(SourceItemTile);
        List<Element> shown() => paintedRows(tester, tiles);
        ScrollPosition position() => tester
            .state<ScrollableState>(
              find
                  .ancestor(
                    of: find.byWidget(shown().first.widget),
                    matching: find.byType(Scrollable),
                  )
                  .first,
            )
            .position;
        for (final word in ['書源2', '書源29']) {
          provider.setSearchQuery('');
          await tester.pumpAndSettle();
          position().jumpTo(10000);
          await tester.pumpAndSettle();
          final finger = await tester.startGesture(const Offset(200, 600));
          var time = Duration.zero;
          Future<void> move(double by) async {
            time += Duration(milliseconds: ms);
            await finger.moveBy(Offset(0, by), timeStamp: time);
            await tester.pump(Duration(milliseconds: ms));
          }

          if (coasting) {
            for (var i = 0; i < 6; i++) {
              time += const Duration(milliseconds: 8);
              await finger.moveBy(const Offset(0, -16), timeStamp: time);
              await tester.pump(const Duration(milliseconds: 8));
            }
            await finger.up(timeStamp: time);
            await tester.pump(Duration(milliseconds: ms));
            expect(position().isScrollingNotifier.value, isTrue);
          }
          provider.setSearchQuery(word);
          for (var i = 0; i < 40; i++) {
            if (coasting) {
              await tester.pump(Duration(milliseconds: ms));
            } else {
              await move(-15);
            }
            expect(shown(), isNotEmpty, reason: '「$word」第 $i 格');
          }
          expect(
            shown().map(
              (row) => (row.widget as SourceItemTile).source.bookSourceName,
            ),
            everyElement(startsWith(word)),
          );
          if (!coasting) {
            final from = position().pixels;
            await move(20);
            expect(from - position().pixels, moreOrLessEquals(20));
            await finger.up(timeStamp: time);
          }
          await tester.pumpAndSettle();
          expect(position().outOfRange, isFalse);
          expect(shown(), isNotEmpty);
        }
      });
    }
  }

  for (final (depth, motion) in [
    for (final depth in [300.0, 900.0, 2500.0])
      for (final motion in ['停著', '手指按著拖', '放手後還在滑']) (depth, motion),
  ]) {
    testWidgets('捲到 ${depth.toInt()}、$motion時一次刪到剩幾個：不空白，換上的那一格就停好', (
      tester,
    ) async {
      for (final left in [
        [0, 1, 2, 3, 4],
        [35, 36, 37, 38, 39, 100],
        [115, 116, 117, 118, 119],
        [7, 67],
      ]) {
        final provider = await pumpPage(tester, count: 120);
        final position = tester
            .state<ScrollableState>(
              find.descendant(
                of: find.byType(ListSwap),
                matching: find.byType(Scrollable),
              ),
            )
            .position;
        position.jumpTo(depth);
        await tester.pumpAndSettle();
        for (var i = 0; i < 120; i++) {
          if (!left.contains(i)) provider.toggleSelect('https://s$i.example');
        }
        await tester.pumpAndSettle();
        TestGesture? finger;
        var time = Duration.zero;
        Future<void> frame() async {
          time += const Duration(milliseconds: 8);
          await finger?.moveBy(const Offset(0, -4), timeStamp: time);
          await tester.pump(const Duration(milliseconds: 8));
        }

        if (motion != '停著') {
          finger = await tester.startGesture(const Offset(200, 600));
          for (var i = 0; i < 6; i++) {
            time += const Duration(milliseconds: 8);
            await finger.moveBy(const Offset(0, -24), timeStamp: time);
            await tester.pump(const Duration(milliseconds: 8));
          }
          if (motion == '放手後還在滑') {
            await finger.up(timeStamp: time);
            finger = null;
          }
        }
        unawaited(provider.deleteSelected());
        for (var i = 0; provider.totalSourceCount > left.length; i++) {
          expect(i, lessThan(200));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 1)),
          );
          if (provider.totalSourceCount == left.length) break;
          await frame();
        }
        expect(position.isScrollingNotifier.value, motion != '停著');
        for (var i = 0; i < 60; i++) {
          await frame();
          expect(tester.takeException(), isNull);
          expect(
            position.pixels,
            lessThanOrEqualTo(position.maxScrollExtent),
            reason: '第 $i 格',
          );
          expect(
            tester
                .renderObject<RenderSliver>(find.byType(DragReorderSliverList))
                .geometry!
                .paintExtent,
            greaterThan(0),
            reason: '第 $i 格',
          );
        }
        await finger?.up(timeStamp: time);
        await settleIo(tester);
        await tester.pumpAndSettle();
        for (final i in left) {
          expect(onScreen(name(i)), findsOneWidget);
        }
        await tester.pumpWidget(const SizedBox());
        for (final i in left) {
          await tester.runAsync(
            () => GetIt.instance<BookSourceDao>().deleteByUrl(
              'https://s$i.example',
            ),
          );
        }
      }
    });
  }

  testWidgets('新的清單還在備的時候按開關：作用的是看到的那一列', (tester) async {
    final provider = await pumpPage(tester, count: 300);
    final list = find.byType(CustomScrollView).hitTestable();
    tester
        .state<ScrollableState>(
          find.ancestor(
            of: find.byType(SourceItemTile).hitTestable().first,
            matching: find.byType(Scrollable),
          ),
        )
        .position
        .jumpTo(10000);
    await tester.pumpAndSettle();
    expect(list, findsOneWidget);
    final switches = find.byType(GroupedSwitch).hitTestable();
    final seen = tester
        .widgetList<SourceItemTile>(find.byType(SourceItemTile).hitTestable())
        .toList()[2]
        .source;
    provider.toggleSortDesc();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 8));
    expect(onScreen(seen.bookSourceName), findsOneWidget, reason: '還沒換上');
    await tester.tap(
      find.descendant(
        of: find.ancestor(
          of: onScreen(seen.bookSourceName),
          matching: find.byType(SourceItemTile),
        ),
        matching: switches,
      ),
    );
    await settleIo(tester);
    await tester.pumpAndSettle();
    expect(
      [
        for (final source in provider.allSources)
          if (!source.enabled) source.bookSourceUrl,
      ],
      [seen.bookSourceUrl],
    );
  });

  testWidgets('重讀清單時只重建真的變了的那一列，之後按下去改的是新讀到的', (tester) async {
    final provider = await pumpPage(tester);
    final dao = GetIt.instance<BookSourceDao>();
    var tiles = 0;
    debugOnRebuildDirtyWidget = (element, _) {
      if (element.widget is SourceItemTile) tiles++;
    };
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    await tester.runAsync(() async {
      final changed = (await dao.getAllPart())[2]..bookSourceName = '改過名字';
      await dao.upsert(changed);
      // 接在最後面的新書源不影響畫面上的列。
      await dao.upsert(
        BookSource(
          bookSourceUrl: 'https://new.example',
          bookSourceName: '新的',
          customOrder: 99,
        ),
      );
      await provider.loadSources();
    });
    await tester.pumpAndSettle();
    expect(tiles, 1);
    expect(onScreen('改過名字'), findsOneWidget);
    debugOnRebuildDirtyWidget = null;

    await tester.tap(find.byType(GroupedSwitch).first);
    await settleIo(tester);
    await tester.pumpAndSettle();
    expect(provider.allSources.first.enabled, isFalse);
    expect(
      tester.widget<GroupedSwitch>(find.byType(GroupedSwitch).first).value,
      isFalse,
    );
  });

  testWidgets('匯入途中列不能按，匯入結束就按得到', (tester) async {
    final provider = await pumpPage(tester);
    final clipboard = Completer<Map<String, Object?>?>();
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async =>
          call.method == 'Clipboard.getData' ? await clipboard.future : null,
    );
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await tester.tap(find.bySemanticsLabel('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('加入書源'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('剪貼簿匯入'));
    await tester.pump(const Duration(milliseconds: 600));
    // 途中清單重讀，每一列都重新看過能不能按。
    await tester.runAsync(() => provider.loadSources(showLoading: false));
    await tester.pump(const Duration(milliseconds: 100));
    Future<void> tapFirst() async {
      await tester.tap(find.byType(GroupedSwitch).first, warnIfMissed: false);
      await settleIo(tester);
      await tester.pump(const Duration(milliseconds: 300));
    }

    await tapFirst();
    expect(provider.allSources.first.enabled, isTrue);
    clipboard.complete(null);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tapFirst();
    expect(provider.allSources.first.enabled, isFalse);
    await tester.pumpAndSettle();
  });
}

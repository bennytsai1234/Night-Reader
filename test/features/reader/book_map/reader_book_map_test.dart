import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/features/reader/features/menu/reader_tap_action.dart';
import 'package:night_reader/features/reader/screen/reader_chapters_drawer.dart';
import 'package:night_reader/features/reader/screen/reader_page.dart';
import 'package:night_reader/features/reader/session/reader_read_time_scope.dart';
import 'package:night_reader/features/reader/text_view/overlay/reader_text_selection_layer.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';

import '../../../support/app_harness.dart';
import '../../../support/device_network.dart';
import '../../../support/navigation_budget.dart' show tearDownApp;
import '../../../support/reader_menu.dart';
import 'book_map_book.dart';

(int, int) _reading(WidgetTester tester) {
  final at = readerRuntimeOf(tester).state.visibleLocation;
  return (at.chapterIndex, at.charOffset);
}

void main() {
  tearDown(() async => closeAppDatabase());

  testWidgets('捏合縮成整本書，點另一處跳過去，再點原處回到同一行', (tester) async {
    await openMapBook(tester);
    final start = _reading(tester);
    final pixels = readerTextPosition(tester).pixels;
    expect(bookMap, findsNothing);

    await pinch(tester);
    expect(bookMap, findsOneWidget);
    await settle(tester, const Duration(milliseconds: 900));
    expect(readerTextPosition(tester).pixels, pixels, reason: '捏合不能捲動正文');

    await tester.tapAt(const Offset(330, 700));
    await waitForText(tester);
    expect(bookMap, findsNothing);
    final landed = _reading(tester);
    expect(landed.$1, greaterThan(start.$1 + 5));

    await pinch(tester);
    await settle(tester, const Duration(milliseconds: 900));
    expect(bookMap, findsOneWidget);
    final home = await findPainted(
      tester,
      StylePalette.of(tester.element(find.byType(ReaderPage))).highlight,
    );
    expect(home, isNotNull, reason: '跳走後要標出原本在讀的地方');
    await tester.tapAt(home!);
    await waitForText(tester);
    expect(_reading(tester), start);
    await tearDownApp(tester);
  });

  testWidgets('地圖蓋住正文時閱讀時間暫停，收起後繼續', (tester) async {
    await openMapBook(tester);
    final reading = ReaderReadTimeScope.maybeOf(
      tester.element(find.byType(ReaderPage)),
    )!;
    expect(reading.currentPeriod, isNotNull);
    await pinch(tester);
    await settle(tester);
    expect(reading.currentPeriod, isNull);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(reading.currentPeriod, isNotNull);
    await tearDownApp(tester);
  });

  testWidgets('跳章動畫途中旋轉，完成後進度與原處都對得上', (tester) async {
    await openMapBook(tester);
    final start = _reading(tester);
    await pinch(tester);
    await settle(tester);
    await tester.tapAt(const Offset(330, 700));
    await tester.pump(const Duration(milliseconds: 48));
    final runtime = readerRuntimeOf(tester);
    final target = runtime.pendingLocation!.chapterIndex;
    final size = tester.view.physicalSize;
    tester.view.physicalSize = Size(size.height, size.width);
    await settle(tester, const Duration(seconds: 4));
    expect(bookMap, findsNothing);
    expect(runtime.pendingLocation, isNull);
    expect(_reading(tester).$1, target);
    expect((await returnPlace(tester))?.chapterIndex, start.$1);
    expect(runtime.book.chapterIndex, target);
    await tearDownApp(tester);
  });

  testWidgets('往回跳之後，原處也遵守隱藏未讀章名', (tester) async {
    await openMapBook(
      tester,
      prefs: {PreferKey.hideUnreadChapterTitles: true},
      title: (index) => index == 12 ? '未讀的祕密' : '第 ${index + 1} 章',
    );
    await pinch(tester);
    await settle(tester);
    await tester.tapAt(const Offset(38, 160));
    await waitForText(tester);
    expect(_reading(tester).$1, lessThan(12));
    await pinch(tester);
    await settle(tester);
    final map = tester.widget<Semantics>(bookMap);
    expect(map.properties.value, '原本在讀：第 13 章');
    await tearDownApp(tester);
  });

  testWidgets('高解析度直向畫面縮小時，單張快照不會吃完地圖的記憶體額度', (tester) async {
    await openMapBook(tester);
    tester.view.devicePixelRatio = 4;
    tester.view.physicalSize = const Size(1600, 3600);
    await settle(tester);
    final created = ui.Image.onCreate;
    var bytes = 0;
    ui.Image.onCreate = (image) {
      final size = image.width * image.height * 4;
      if (size > bytes) bytes = size;
      created?.call(image);
    };
    addTearDown(() => ui.Image.onCreate = created);
    await pinch(tester);
    expect(bookMap, findsOneWidget);
    expect(bytes, greaterThan(0));
    expect(bytes, lessThanOrEqualTo(12 * 1024 * 1024));
    await tearDownApp(tester);
  });

  testWidgets('捏一點就放手彈回原頁，按返回也收起地圖不離開閱讀器', (tester) async {
    await openMapBook(tester);
    final start = _reading(tester);
    await pinch(tester, to: 250);
    expect(bookMap, findsOneWidget);
    await settle(tester, const Duration(milliseconds: 900));
    expect(bookMap, findsNothing);
    expect(_reading(tester), start);

    await pinch(tester);
    await settle(tester, const Duration(milliseconds: 900));
    expect(bookMap, findsOneWidget);
    await tester.binding.handlePopRoute();
    await settle(tester, const Duration(milliseconds: 900));
    expect(bookMap, findsNothing);
    expect(find.byType(ReaderPage), findsOneWidget);
    expect(_reading(tester), start);
    expect(readerRuntimeOf(tester).stateMachine.currentOperation, isNull);
    await tearDownApp(tester);
  });

  testWidgets('捏合不翻頁、不選字、不拉出左緣目錄；單指照舊捲動', (tester) async {
    await openMapBook(tester);
    final pixels = readerTextPosition(tester).pixels;
    // 橫著捏，一指從左緣開始。
    await pinch(
      tester,
      from: 360,
      to: 120,
      center: const Offset(184, 420),
      axis: const Offset(1, 0),
    );
    expect(bookMap, findsOneWidget);
    await settle(tester, const Duration(milliseconds: 900));
    expect(find.byType(ReaderChaptersDrawer).hitTestable(), findsNothing);
    await tester.binding.handlePopRoute();
    await settle(tester, const Duration(milliseconds: 900));
    expect(readerTextPosition(tester).pixels, pixels);
    final selection = tester.widget<ReaderTextSelectionLayer>(
      find.byType(ReaderTextSelectionLayer),
    );
    expect(selection.selection.active, isFalse);

    // 往外張開不打開地圖。
    await pinch(tester, from: 100, to: 300);
    await settle(tester, const Duration(milliseconds: 900));
    expect(bookMap, findsNothing);

    // 長按選字之後第二指再靠近，仍是選字。
    final held = await tester.startGesture(const Offset(180, 300));
    await tester.pump(const Duration(milliseconds: 700));
    expect(selection.selection.active, isTrue);
    final second = await tester.startGesture(const Offset(180, 560));
    for (var i = 0; i < 10; i++) {
      await second.moveBy(const Offset(0, -20));
      await tester.pump(const Duration(milliseconds: 8));
    }
    expect(bookMap, findsNothing);
    await second.up();
    await held.up();
    await settle(tester);
    if (selection.selection.active) {
      await tester.binding.handlePopRoute();
      await settle(tester);
    }

    final before = readerTextPosition(tester).pixels;
    await tester.dragFrom(const Offset(196, 600), const Offset(0, -200));
    await settle(tester);
    expect(readerTextPosition(tester).pixels, greaterThan(before + 100));
    await tearDownApp(tester);
  });

  testWidgets('縮到整本後反悔張開或按返回，還沒收起就已經看得見原頁', (tester) async {
    await openMapBook(
      tester,
      prefs: {
        PreferKey.readerClickActions: List.filled(
          9,
          ReaderTapAction.nextPage.code,
        ).join(','),
      },
    );
    final start = _reading(tester);
    bool showsPage() =>
        mapPainting(tester).invocations
            .any((call) => call.invocation.memberName == #drawImageRect);
    const center = Offset(196, 420);
    Offset span(double half) => Offset(0, half);
    final a = await tester.startGesture(center - span(150), pointer: 51);
    final b = await tester.startGesture(center + span(150), pointer: 52);
    for (final end in [140.0, 90.0, 50.0, 30.0, 70.0, 130.0, 149.0]) {
      await a.moveTo(center - span(end));
      await b.moveTo(center + span(end));
      await tester.pump(const Duration(milliseconds: 16));
      if (end == 30) expect(mapCamera(tester).zoom, lessThan(.11));
      if (bookMap.evaluate().isNotEmpty) {
        expect(
          mapPainting(tester).invocations
              .where((call) => call.invocation.memberName == #drawParagraph),
          isEmpty,
          reason: '手指還在縮放正文時，章名不能閃一下',
        );
      }
    }
    expect(showsPage(), isTrue, reason: '手指還沒放開就看得見');
    await a.up();
    await b.up();
    await settle(tester);
    expect(bookMap, findsNothing);
    expect(_reading(tester), start);

    await pinch(tester);
    await settle(tester);
    await tester.binding.handlePopRoute();
    for (var i = 0; i < 24; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(bookMap, findsOneWidget);
    expect(mapCamera(tester).zoom, greaterThan(.8));
    expect(showsPage(), isTrue, reason: '按返回時最後一段不能先空白再突然跳成正文');
    await settle(tester);
    expect(bookMap, findsNothing);
    expect(_reading(tester), start);
    await tester.tapAt(center);
    await settle(tester);
    expect(_reading(tester), isNot(start), reason: '回到正文後照樣能點一下翻頁');
    await tearDownApp(tester);
  });

  testWidgets('正在捲動時第二指靠近也能接手，正文停在接手的地方', (tester) async {
    await openMapBook(tester);
    final first = await tester.startGesture(const Offset(196, 650), pointer: 5);
    for (var i = 0; i < 8; i++) {
      await first.moveBy(const Offset(0, -10));
      await tester.pump(const Duration(milliseconds: 8));
    }
    final second = await tester.startGesture(
      const Offset(196, 200),
      pointer: 6,
    );
    for (var i = 0; i < 12; i++) {
      await second.moveBy(const Offset(0, 20));
      await tester.pump(const Duration(milliseconds: 8));
    }
    expect(bookMap, findsOneWidget);
    final stopped = readerTextPosition(tester).pixels;
    for (var i = 0; i < 6; i++) {
      await first.moveBy(const Offset(0, -10));
      await tester.pump(const Duration(milliseconds: 8));
    }
    expect(readerTextPosition(tester).pixels, stopped);
    await first.up();
    await second.up();
    await settle(tester, const Duration(milliseconds: 900));
    await tearDownApp(tester);
  });

  testWidgets('選單的「讀過的地圖」不用捏合也打得開，返回鈕收起', (tester) async {
    await openMapBook(tester);
    final start = _reading(tester);
    await _openFromMenu(tester);
    expect(bookMap, findsOneWidget);
    final label = tester
        .widget<RichText>(
          find.descendant(of: find.text('重刷'), matching: find.byType(RichText)),
        )
        .text
        .style!;
    expect(label.decoration, TextDecoration.none, reason: '文字照介面的樣式');
    await tester.tap(find.byTooltip('返回').hitTestable());
    await settle(tester, const Duration(milliseconds: 900));
    expect(bookMap, findsNothing);
    expect(find.byType(ReaderPage), findsOneWidget);
    expect(_reading(tester), start);
    await tearDownApp(tester);
  });

  testWidgets('系統關閉動畫時直接到位，按鈕出得來，點章、返回都有效', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await openMapBook(tester);
    await settle(tester, const Duration(seconds: 4));
    final start = _reading(tester);
    await pinch(tester);
    await settle(tester);
    expect(find.text('重刷').hitTestable(), findsOneWidget);
    await tester.tap(find.text('重刷').hitTestable());
    await settle(tester);
    expect(find.text('重刷這本書？'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await settle(tester);
    expect(bookMap, findsOneWidget);
    await tester.tap(find.byTooltip('返回').hitTestable());
    await settle(tester);
    expect(bookMap, findsNothing);
    expect(_reading(tester), start);

    await pinch(tester);
    await settle(tester);
    await tester.tapAt(const Offset(330, 700));
    await waitForText(tester);
    expect(bookMap, findsNothing);
    expect(_reading(tester).$1, greaterThan(start.$1 + 5));

    // 拖著看時放手就停在那裡，不順勢滑。
    await pinch(tester);
    await settle(tester);
    await pinch(tester, from: 100, to: 250);
    final finger = await _drag(tester);
    final held = mapCamera(tester);
    await _lift(finger);
    await settle(tester);
    expect(mapCamera(tester).center, held.center);
    await tearDownApp(tester);
  });

  testWidgets('拖著地圖放手後順勢滑一段再停；滑動時碰一下只停住，不跳章', (tester) async {
    await openMapBook(tester, chapters: 200, at: 80);
    await pinch(tester);
    await settle(tester);
    // 放大到上下都還有路，否則拖到書首就會停住。
    await pinch(tester, from: 100, to: 250);
    await settle(tester);

    final drag = await _drag(tester);
    final released = mapCamera(tester);
    await _lift(drag);
    await settle(tester, const Duration(milliseconds: 1200));
    final rested = mapCamera(tester);
    expect(
      (released.center - rested.center).dy * rested.zoom,
      greaterThan(30),
      reason: '往下拖，放手後畫面還要往下滑一段',
    );
    await settle(tester, const Duration(milliseconds: 200));
    expect(mapCamera(tester).center, rested.center);

    for (final ms in [40, 710]) {
      await _lift(await _drag(tester, by: const Offset(0, -12)));
      await tester.pump();
      await tester.pump(Duration(milliseconds: ms));
      final finger = await tester.startGesture(const Offset(200, 500));
      await tester.pump(const Duration(milliseconds: 16));
      final caught = mapCamera(tester);
      await tester.pump(const Duration(milliseconds: 60));
      expect(mapCamera(tester).center, caught.center, reason: '碰到就停');
      await finger.up();
      await settle(tester, const Duration(milliseconds: 900));
      expect(bookMap, findsOneWidget, reason: '滑了 $ms 毫秒後停住的那一下不能當成點章');
      expect(mapCamera(tester).center, caught.center);
    }

    // 停穩之後再點才是跳過去。
    await tester.tapAt(const Offset(200, 500));
    await waitForText(tester);
    expect(bookMap, findsNothing);
    await tearDownApp(tester);
  });

  testWidgets('手還拖著地圖時按返回，放手後也要回到原頁', (tester) async {
    await openMapBook(tester);
    final start = _reading(tester);
    for (final zoomed in [false, true]) {
      await pinch(tester);
      await settle(tester);
      if (zoomed) {
        await pinch(tester, from: 100, to: 180);
        await settle(tester);
      }
      final finger = await _drag(tester);
      await tester.binding.handlePopRoute();
      await tester.pump(const Duration(milliseconds: 16));
      await finger.moveBy(
        const Offset(0, 12),
        timeStamp: const Duration(milliseconds: 112),
      );
      await finger.up(timeStamp: const Duration(milliseconds: 120));
      await settle(tester, const Duration(milliseconds: 900));
      expect(bookMap, findsNothing);
      expect(_reading(tester), start);
    }
    await tearDownApp(tester);
  });

  testWidgets('跳到還沒下載的章，選中的是那一章，地圖能正常收起', (tester) async {
    const last = 39;
    await openMapBook(tester, missing: {last});
    final site = FakeWebsite(reachable: false);
    await tester.runAsync(site.install);
    await pinch(tester);
    await settle(tester);
    expect(site.requests, 0);
    await tester.tapAt(const Offset(370, 790));
    await tester.pump(const Duration(milliseconds: 48));
    expect(readerRuntimeOf(tester).pendingLocation?.chapterIndex, last);
    await settle(tester, const Duration(seconds: 2));
    expect(bookMap, findsNothing);
    expect(find.byType(ReaderPage), findsOneWidget);
    await tearDownApp(tester);
  });

  testWidgets('還在縮小時再捏一次、按返回，都接得下去', (tester) async {
    await openMapBook(tester);
    final start = _reading(tester);
    await pinch(tester);
    await tester.pump(const Duration(milliseconds: 60));
    await pinch(tester, from: 100, to: 170);
    await settle(tester);
    expect(bookMap, findsOneWidget);
    expect(find.text('重刷').hitTestable(), findsOneWidget);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(bookMap, findsNothing);

    await pinch(tester);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(bookMap, findsNothing);
    expect(_reading(tester), start);
    await tearDownApp(tester);
  });

  testWidgets('讀屏聽得到返回、重刷與回到原處，兩顆按鈕都有 44 寬高', (tester) async {
    final semantics = tester.ensureSemantics();
    await openMapBook(tester);
    final start = _reading(tester);
    await pinch(tester);
    await settle(tester);
    await tester.tapAt(const Offset(330, 700));
    await waitForText(tester);
    await pinch(tester);
    await settle(tester);
    for (final label in ['返回', '重刷']) {
      final button = find.bySemanticsLabel(label).hitTestable();
      final node = tester.getSemantics(button);
      final size = node.rect.size;
      expect(size.width, greaterThanOrEqualTo(44));
      expect(size.height, greaterThanOrEqualTo(44));
      expect(
        node,
        isSemantics(isButton: true, isEnabled: true, hasTapAction: true),
      );
    }
    expect(find.bySemanticsLabel('返回'), findsOneWidget);
    final map = tester.widget<Semantics>(bookMap).properties;
    expect(map.value, '原本在讀：第 ${start.$1 + 1} 章');
    map.customSemanticsActions!.entries.single.value();
    await waitForText(tester);
    expect(_reading(tester), start);
    semantics.dispose();
    await tearDownApp(tester);
  });

  testWidgets('還在縮小時就用手指拖著看，返回與重刷照樣出現', (tester) async {
    await openMapBook(tester);
    await pinch(tester);
    await tester.pump(const Duration(milliseconds: 60));
    final finger = await tester.startGesture(const Offset(200, 500));
    for (var i = 0; i < 8; i++) {
      await finger.moveBy(const Offset(0, 8));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await finger.up();
    await settle(tester);
    expect(bookMap, findsOneWidget);
    expect(find.byTooltip('返回').hitTestable(), findsOneWidget);
    expect(find.text('重刷').hitTestable(), findsOneWidget);
    await tearDownApp(tester);
  });

  testWidgets('重刷先問過，確定後看過的併進以前看過，沒有這一遍的就不能再按', (tester) async {
    await openMapBook(tester);
    await settle(tester, const Duration(seconds: 4));
    final read = (await traceRows(tester)).single;
    expect(read.seen.isEmpty, isFalse);

    await _openFromMenu(tester);
    final button = find.widgetWithText(GlassTextButton, '重刷');
    await tester.tap(button);
    await settle(tester, const Duration(milliseconds: 600));
    await tester.tap(find.text('取消'));
    await settle(tester, const Duration(milliseconds: 600));
    expect((await traceRows(tester)).single.seen, read.seen);

    await tester.tap(button);
    await settle(tester, const Duration(milliseconds: 600));
    await tester.tap(find.text('重刷').last);
    await settle(tester, const Duration(milliseconds: 600));
    final again = (await traceRows(tester)).single;
    expect(again.seen.isEmpty, isTrue);
    expect(again.before, read.seen);
    expect(bookMap, findsOneWidget);
    expect(tester.widget<GlassTextButton>(button).onPressed, isNull);
    await tearDownApp(tester);
  });
}

/// 一根手指在地圖上每幀拖 [by]，拖十二幀，先不放手。
Future<TestGesture> _drag(
  WidgetTester tester, {
  Offset by = const Offset(0, 12),
}) async {
  final finger = await tester.startGesture(const Offset(200, 420));
  for (var i = 1; i <= 12; i++) {
    await finger.moveBy(by, timeStamp: Duration(milliseconds: i * 8));
    await tester.pump(const Duration(milliseconds: 8));
  }
  return finger;
}

Future<void> _lift(TestGesture finger) =>
    finger.up(timeStamp: const Duration(milliseconds: 100));

Future<void> _openFromMenu(WidgetTester tester) async {
  await showReaderMenu(tester);
  await openReaderAdvanced(tester);
  await tester.tap(find.text('讀過的地圖'));
  await settle(tester, const Duration(milliseconds: 1600));
}

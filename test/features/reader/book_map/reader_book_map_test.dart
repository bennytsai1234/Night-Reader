import 'dart:ui' as ui;

import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/features/reader/session/reader_read_time_scope.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/screen/reader_chapters_drawer.dart';
import 'package:night_reader/features/reader/screen/reader_page.dart';
import 'package:night_reader/features/reader/text_view/overlay/reader_text_selection_layer.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';

import '../../../support/app_harness.dart';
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
    final start = _reading(tester);
    await pinch(tester);
    await settle(tester);
    expect(find.text('重刷').hitTestable(), findsOneWidget);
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

Future<void> _openFromMenu(WidgetTester tester) async {
  await showReaderMenu(tester);
  await openReaderAdvanced(tester);
  await tester.tap(find.text('讀過的地圖'));
  await settle(tester, const Duration(milliseconds: 1600));
}

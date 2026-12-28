import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/features/reader/features/brightness/reader_brightness_bar.dart';
import 'package:night_reader/features/reader/features/menu/reader_bottom_menu.dart';
import 'package:night_reader/features/reader/features/menu/reader_top_menu.dart';
import 'package:night_reader/features/reader/text_view/reader_text_view.dart';
import 'package:night_reader/features/reader/screen/reader_page.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';
import 'package:night_reader/shared/widgets/screen_dim.dart';

import '../../support/app_harness.dart';
import '../../support/glass_motion.dart';
import '../../support/navigation_budget.dart';

void main() {
  testWidgets('看詳情前進度寫不進去，選單回來後收起就接著自動翻頁', (tester) async {
    setUpPhone(tester);
    await tester.runAsync(() async {
      await setUpApp();
      await seedLibrary();
    });
    await pumpApp(tester);
    await openReader(tester);
    await rest(tester);
    const centre = Offset(196, 420);
    Future<void> controls() async {
      await tester.tapAt(centre);
      await rest(tester);
    }

    await controls();
    await tester.tap(find.byTooltip('開始自動翻頁'));
    await rest(tester);
    await controls();
    expect(find.byTooltip('結束自動翻頁'), findsOneWidget);
    await tester.tap(find.text('進階'));
    await rest(tester);
    expect(find.text('書籤'), findsNothing);
    expect(find.text('閱讀偏好'), findsOneWidget);
    expect(find.text('換源'), findsOneWidget);
    final db = GetIt.instance<AppDatabase>();
    await tester.runAsync(() => db.customStatement('PRAGMA query_only = ON'));
    try {
      await tester.tap(find.text('書籍詳情'));
      await rest(tester);
      expect(find.textContaining('儲存閱讀進度失敗'), findsOneWidget);
      expect(find.byTooltip('結束自動翻頁'), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      await tester.runAsync(
        () => db.customStatement('PRAGMA query_only = OFF'),
      );
    }
    final runtime = tester
        .widget<ReaderTextView>(find.byType(ReaderTextView))
        .runtime;
    final before = runtime.viewportBridge.captureVisibleLocation();
    await controls();
    for (var i = 0; i < 70; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(runtime.viewportBridge.captureVisibleLocation(), isNot(before));
    await controls();
    await tester.tap(find.byTooltip('結束自動翻頁'));
    await tearDownApp(tester);
  });

  testWidgets('拖動章內進度只更新拖動條與提示，玻璃選單和正文不重建', (tester) async {
    setUpPhone(tester);
    await tester.runAsync(() async {
      await setUpApp();
      await seedLibrary();
    });
    await pumpApp(tester);
    await openReader(tester);
    await rest(tester);

    const centre = Offset(196, 420);
    await tester.tapAt(centre);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 128));
    expectNoGlassUnderFade(tester);
    await rest(tester);

    final slider = find.descendant(
      of: find.byType(ReaderBottomMenu),
      matching: find.byType(Slider),
    );
    final rect = tester.getRect(slider);
    final before = tester.widget<Slider>(slider).value;
    final runtime = tester
        .widget<ReaderTextView>(find.byType(ReaderTextView))
        .runtime;
    final beforeLocation = runtime.state.visibleLocation;
    final content = (await tester.runAsync(
      () => runtime.loadContentAt(beforeLocation.chapterIndex),
    ))!;
    final targets = <ReaderLocation>[];
    void captureTarget() {
      if (runtime.pendingLocation case final location?) targets.add(location);
    }

    runtime.addListener(captureTarget);
    addTearDown(() => runtime.removeListener(captureTarget));
    late double selected;
    final rebuilds = <Type, int>{};
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      previous?.call(element, builtOnce);
      final type = element.widget.runtimeType;
      rebuilds[type] = (rebuilds[type] ?? 0) + 1;
    };
    final gesture = await tester.startGesture(
      Offset(rect.left + 24, rect.center.dy),
    );
    try {
      await tester.pump(const Duration(milliseconds: 16));
      await gesture.moveTo(
        Offset(rect.center.dx, rect.center.dy),
        timeStamp: const Duration(milliseconds: 16),
      );
      await tester.pump(const Duration(milliseconds: 16));
      await gesture.moveTo(
        Offset(rect.left + rect.width * 0.75, rect.center.dy),
        timeStamp: const Duration(milliseconds: 32),
      );
      await tester.pump(const Duration(milliseconds: 16));
      // Page 把重建排在幀後；多推一幀才能看見這一條無關的通知。
      await tester.pump(const Duration(milliseconds: 16));

      selected = tester.widget<Slider>(slider).value;
      expect(selected, greaterThan(before));
      expect(
        find.descendant(
          of: find.byType(ReaderBottomMenu),
          matching: find.text('本章 ${(selected / 10).round()}/10'),
        ),
        findsOneWidget,
      );
      expectNoGlassUnderFade(tester);
      for (final type in [
        ReaderPage,
        ReaderTopMenu,
        ReaderBottomMenu,
        ReaderBrightnessBar,
        ReaderTextView,
      ]) {
        expect(rebuilds[type] ?? 0, 0, reason: '拖動中的數值不應重建 $type');
      }
    } finally {
      debugOnRebuildDirtyWidget = previous;
      await gesture.up(timeStamp: const Duration(milliseconds: 64));
    }
    // 跳到選定的位置：紙蓋上、呼吸收住、正文排好掀開。這段期間拖動條每
    // 一幀都停在放開的那一格，不先彈回原本的進度再跳過去。
    final releasedTenths = <int>{};
    await waitForVeilClear(() async {
      for (var frame = 0; frame < 6; frame++) {
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump(const Duration(milliseconds: 16));
        releasedTenths.add((tester.widget<Slider>(slider).value / 10).round());
      }
    });
    expect(releasedTenths, {
      (selected / 10).round(),
    }, reason: '放開後拖動條要停在選定的位置，不能先回到原本的 $before');
    expect(
      tester
          .widget<ReaderBottomMenu>(find.byType(ReaderBottomMenu))
          .navigation
          .scrub
          .value
          .holdsSlider,
      isFalse,
      reason: '跳轉做完後拖動條改回跟著閱讀進度',
    );
    expect(
      targets,
      contains(
        ReaderLocation(
          chapterIndex: beforeLocation.chapterIndex,
          charOffset: (content.displayText.length * selected / 100).round(),
        ),
      ),
      reason: '放開後仍須把選定的章內位置交給閱讀器跳轉',
    );
    expect(runtime.stateMachine.currentOperation, isNull);
    expect(runtime.state.visibleLocation, isNot(beforeLocation));

    // 面板和上下玻璃同時進出時，模糊也必須持續取樣底下的正文。
    for (final label in ['排版', '朗讀', '替換規則']) {
      await tester.tap(
        label == '替換規則' ? find.byTooltip(label) : find.text(label),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 128));
      expectNoGlassUnderFade(tester);
      await rest(tester);
      await goBack(tester);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 128));
      expectNoGlassUnderFade(tester);
      await rest(tester);
    }
    await tester.tapAt(centre);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 128));
    expectNoGlassUnderFade(tester);
    await tearDownApp(tester);
  });

  testWidgets('亮度條拖進加暗段時整個 App 蓋上一層黑，正文不重掛', (tester) async {
    setUpPhone(tester);
    await tester.runAsync(() async {
      await setUpApp();
      await seedLibrary();
    });
    await pumpApp(tester);
    await openReader(tester);
    await rest(tester);
    await tester.tapAt(const Offset(196, 420));
    await rest(tester);

    // 黑色畫在 Navigator 外面，面板、選單與提示都在它底下。
    final dim = find.ancestor(
      of: find.byType(Navigator).first,
      matching: find.byType(ScreenDim),
    );
    expect(dim, findsOneWidget);
    final dimLayer = find
        .descendant(of: dim, matching: find.byType(CustomPaint))
        .last;
    expect(dimLayer, paintsNothing);

    final rect = tester.getRect(find.byType(ReaderBrightnessBar));
    final text = tester.state(find.byType(ReaderTextView));
    final gesture = await tester.startGesture(
      Offset(rect.center.dx, rect.top + rect.height * 0.6),
    );
    for (var i = 1; i <= 8; i++) {
      await gesture.moveTo(
        Offset(rect.center.dx, rect.top + rect.height * (0.6 + 0.05 * i)),
      );
      await tester.pump(const Duration(milliseconds: 16));
    }
    await gesture.up();
    await tester.pump();
    expect(dimLayer, paints..rect(), reason: '拉到加暗段疊上一層黑');
    expect(
      identical(tester.state(find.byType(ReaderTextView)), text),
      isTrue,
      reason: '跨過加暗段那條線時正文不重掛',
    );

    await tester.tap(find.text('排版'));
    await rest(tester);
    expect(find.text('更多排版設定'), findsOneWidget);
    expect(dimLayer, paints..rect(), reason: '打開面板時黑色還在');
    await tearDownApp(tester);
  });
}

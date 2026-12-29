import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/features/menu/reader_bottom_menu.dart';
import 'package:night_reader/features/reader/features/menu/reader_menu_controller.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';

void main() {
  Future<ReaderMenuController> pumpMenu(WidgetTester tester) async {
    final menu = ReaderMenuController()
      ..showControls()
      ..onScrubEnd(70);
    addTearDown(menu.dispose);
    void noop() {}
    void noopPercent(double _) {}
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: ReaderBottomMenu(
              controlsVisible: menu.controlsVisible,
              navigation: ReaderChapterNavigationState(
                chapterCount: 3,
                current: const AlwaysStoppedAnimation(1),
                scrub: menu.scrub,
                titleFor: (_) => '',
              ),
              isAutoPaging: false,
              dayNightIcon: Icons.dark_mode_rounded,
              dayNightTooltip: '切換深色模式',
              onOpenDrawer: noop,
              onTts: noop,
              onTimedTts: noop,
              onStopTts: noop,
              onInterface: noop,
              onAdvanced: noop,
              onAutoPage: noop,
              onToggleDayNight: noop,
              onReplaceRule: noop,
              onPrevChapter: noop,
              onNextChapter: noop,
              onScrubStart: noopPercent,
              onScrubbing: noopPercent,
              onScrubEnd: noopPercent,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return menu;
  }

  double labelOpacity(WidgetTester tester) => tester
      .widget<AnimatedOpacity>(
        find.ancestor(
          of: find.text('本章 7/10'),
          matching: find.byType(AnimatedOpacity),
        ),
      )
      .opacity;

  double shownOpacity(WidgetTester tester) => tester
      .renderObject<RenderAnimatedOpacity>(
        find.ancestor(
          of: find.text('本章 7/10'),
          matching: find.byType(AnimatedOpacity),
        ),
      )
      .opacity
      .value;

  testWidgets('dragging the slider shows its label without moving the panel', (
    tester,
  ) async {
    final menu = await pumpMenu(tester);
    Rect panel() => tester.getRect(find.byType(GlassSurface).last);
    Rect button() => tester.getRect(find.byTooltip('切換深色模式'));
    Rect slider() => tester.getRect(find.byType(Slider));
    final restPanel = panel();
    final restButton = button();
    final restSlider = slider();
    expect(labelOpacity(tester), 0);

    menu.onScrubStart(70);
    await tester.pump();
    await tester.pump(AppMotion.fade ~/ 2);
    expect(shownOpacity(tester), inExclusiveRange(0, 1));
    expect(panel(), restPanel);
    expect(button(), restButton);
    expect(slider(), restSlider);

    await tester.pumpAndSettle();
    expect(shownOpacity(tester), 1);
    expect(panel(), restPanel);
    // 字在膠囊上緣與圓鈕之間，不蓋到圓鈕。
    final label = tester.getRect(find.text('本章 7/10'));
    expect(label.top, greaterThanOrEqualTo(restPanel.top));
    expect(label.bottom, lessThanOrEqualTo(restSlider.center.dy - 13));

    // 放開時淡出，留著最後的數字，版面一樣不動。
    menu.onScrubEnd(70);
    await tester.pump();
    await tester.pump(AppMotion.fade ~/ 2);
    expect(shownOpacity(tester), inExclusiveRange(0, 1));
    await tester.pumpAndSettle();
    expect(shownOpacity(tester), 0);
    expect(panel(), restPanel);
    expect(button(), restButton);
  });

  testWidgets('the four actions line up under the chapter buttons', (
    tester,
  ) async {
    for (final (width, scale) in [(393.0, 1.0), (320.0, 1.0), (320.0, 2.0)]) {
      tester.view.physicalSize = Size(width, 852);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await pumpMenu(tester);
      expect(tester.takeException(), isNull);

      double at(String label) => tester.getCenter(find.text(label)).dx;
      final centers = [
        for (final label in ['目錄', '朗讀', '排版', '進階']) at(label),
      ];
      // 左右對稱、彼此等距。
      final panel = tester.getRect(find.byType(GlassSurface).last);
      expect(
        centers.first - panel.left,
        closeTo(panel.right - centers.last, 0.5),
      );
      for (var i = 1; i < centers.length; i++) {
        expect(
          centers[i] - centers[i - 1],
          closeTo((centers.last - centers.first) / 3, 0.5),
        );
      }
      if (scale == 1) {
        expect(centers.first, closeTo(at('上一章'), 0.5));
        expect(centers.last, closeTo(at('下一章'), 0.5));
      }
      // 兩個之間的正中間也點得到，沒有空隙。
      final hits = [
        for (final element in find.byType(ReaderMenuIcon).evaluate())
          tester.getRect(find.byWidget(element.widget)),
      ];
      for (var i = 1; i < hits.length; i++) {
        expect(hits[i].left, closeTo(hits[i - 1].right, 0.01));
      }
    }
  });
}

// 點分頁換頁（書架、發現、我的）的每一幀成本，從點下去到換頁播完、骨架
// 換成內容後再觀察 60 幀（ADR 0018）。用法見 `test/support/frame_budget.dart`；帶
// `frame_budget` 標籤，平常的全套測試跳過。
@Tags(['frame_budget'])
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/widgets/glass/floating_tab_bar.dart';

import '../support/app_harness.dart';
import '../support/navigation_budget.dart';
import '../support/screenshot.dart';

void main() {
  setUpAll(loadScreenshotFonts);

  testWidgets('switching tabs', (tester) async {
    setUpPhone(tester);
    await tester.runAsync(() async {
      await setUpApp(databaseInIsolate: true);
      await seedLibrary();
      await seedSiteSource();
      await installFakeSite();
    });
    await pumpApp(tester);
    await rest(tester);

    Finder tab(String label) => find.descendant(
      of: find.byType(FloatingTabBar),
      matching: find.text(label),
    );
    Future<void> tapTab(String label) => tester.tap(tab(label));
    // 發現在開 App 的進場播完就預先建好，我的第一次到時才建起來；來回兩輪，
    // 第二輪是建好之後的樣子。
    for (final round in ['第一輪', '第二輪']) {
      for (final (from, to) in [
        ('書架', '發現'),
        ('發現', '書架'),
        ('書架', '我的'),
        ('我的', '發現'),
        ('發現', '書架'),
      ]) {
        expect(tabSettled(tester, from), isTrue, reason: '應從$from 出發');
        await measureNavigation(
          tester,
          '$round $from→$to',
          action: () => tapTab(to),
          settled: () => tabSettled(tester, to),
        );
        await rest(tester);
      }
    }

    // 先到「我的」，從點「發現」起量，換頁還沒播完就點回書架。
    await tapTab('我的');
    await rest(tester);
    expect(selectedTab(tester), '我的');
    var returned = false;
    var switching = false;
    await measureNavigation(
      tester,
      '我的→發現後立刻→書架',
      action: () => tapTab('發現'),
      onFrame: (frame) async {
        if (frame != 12) return;
        await tapTab('書架');
        returned = true;
      },
      settled: () {
        if (returned) return tabSettled(tester, '書架');
        switching = selectedTab(tester) == '發現' && !tabSettled(tester, '發現');
        return false;
      },
    );
    expect(switching, isTrue, reason: '切回書架前應仍在切換到發現');

    // 每格送一次移動，一路拖過中間的分頁不放手，量到放手後停妥。
    double page() =>
        tester.widget<PageView>(find.byType(PageView)).controller!.page!;
    Future<void> dragAlong(List<String> labels) async {
      await rest(tester);
      final stops = [for (final label in labels) tester.getCenter(tab(label))];
      const framesPerTab = 24;
      final frames = framesPerTab * (stops.length - 1);
      late TestGesture gesture;
      final passed = <int>{};
      var released = false;
      await measureNavigation(
        tester,
        '拖著膠囊 ${labels.join('→')}',
        action: () async {
          gesture = await tester.startGesture(stops.first);
        },
        onFrame: (frame) async {
          if (frame < frames) {
            final leg = frame ~/ framesPerTab;
            await gesture.moveTo(
              Offset.lerp(
                stops[leg],
                stops[leg + 1],
                (frame % framesPerTab + 1) / framesPerTab,
              )!,
              timeStamp: const Duration(milliseconds: 16) * frame,
            );
          } else if (frame == frames) {
            await gesture.up(
              timeStamp: const Duration(milliseconds: 16) * frame,
            );
            released = true;
          }
        },
        settled: () {
          passed.add(page().round());
          return released &&
              tabSettled(tester, labels.last) &&
              page() == page().roundToDouble();
        },
      );
      expect(passed, contains(1), reason: '拖曳途中應經過發現');
    }

    await dragAlong(['書架', '發現', '我的']);
    await dragAlong(['我的', '發現', '書架', '發現']);

    await tearDownApp(tester);
  });
}

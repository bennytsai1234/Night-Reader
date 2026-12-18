// 點分頁換頁（書架、發現、我的）的每一幀成本，從點下去到換頁播完、骨架
// 換成內容後再觀察 60 幀（ADR 0018）。用法見 `test/support/frame_budget.dart`；帶
// `frame_budget` 標籤，平常的全套測試跳過。
@Tags(['frame_budget'])
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/navigation/app_transition_switch.dart';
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
    String selected() {
      final bar = tester.widget<FloatingTabBar>(find.byType(FloatingTabBar));
      return bar.items[bar.currentIndex].label;
    }

    bool switched(String target) =>
        selected() == target &&
        tester
                .widget<AppTransitionSwitch>(find.byType(AppTransitionSwitch))
                .outgoing ==
            null;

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
        await measureNavigation(
          tester,
          '$round $from→$to',
          action: () => tapTab(to),
          settled: () => switched(to),
        );
        await rest(tester);
      }
    }

    // 先到「我的」，從點「發現」起量，換頁還沒播完就點回書架。
    await tapTab('我的');
    await rest(tester);
    expect(selected(), '我的');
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
        if (returned) return switched('書架');
        switching = selected() == '發現' && !switched('發現');
        return false;
      },
    );
    expect(switching, isTrue, reason: '切回書架前應仍在切換到發現');

    // 每格送一次移動，量到中途切進發現和放手後的換頁。
    await rest(tester);
    final from = tester.getCenter(tab('書架'));
    final to = tester.getCenter(tab('我的'));
    late TestGesture gesture;
    var visited = false;
    var released = false;
    await measureNavigation(
      tester,
      '拖著膠囊 書架→發現→我的',
      action: () async {
        gesture = await tester.startGesture(from);
      },
      onFrame: (frame) async {
        if (frame < 24) {
          await gesture.moveTo(Offset.lerp(from, to, (frame + 1) / 24)!);
        } else if (frame == 24) {
          await gesture.up();
          released = true;
        }
      },
      settled: () {
        if (!released) visited |= selected() == '發現';
        return released && switched('我的');
      },
    );
    expect(visited, isTrue, reason: '拖曳途中應切進發現');

    await tearDownApp(tester);
  });
}

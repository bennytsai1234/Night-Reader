// 開 App 的進場播完、還沒點「發現」，發現頁就在畫面靜止時建好、畫過一幀；
// 第一次切過去和第二次一樣畫完第一幀就開始換，不停 0.1 秒。整個 App
// （記憶體資料庫）跑一次。

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/explore/explore_page.dart';
import 'package:night_reader/shared/navigation/app_transition_switch.dart';
import 'package:night_reader/shared/widgets/glass/floating_tab_bar.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton_shapes.dart';

import '../../support/app_harness.dart';
import '../../support/navigation_budget.dart';

void main() {
  testWidgets('the explore tab is built and drawn after the launch, before it '
      'is tapped, and the first switch to it does not rest', (tester) async {
    setUpPhone(tester);
    await tester.runAsync(() async {
      await setUpApp();
      await seedLibrary(withContent: false);
      await seedSiteSource();
    });
    await pumpApp(tester);

    // 建好了、不在畫面上；是書源清單，不是骨架；動畫停著。
    final explore = find.byType(ExplorePage, skipOffstage: false);
    expect(explore, findsOneWidget);
    expect(find.byType(ExplorePage), findsNothing);
    expect(
      find.descendant(
        of: explore,
        matching: find.text(kSiteName, skipOffstage: false),
        skipOffstage: false,
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: explore,
        matching: find.byType(SkeletonBox, skipOffstage: false),
        skipOffstage: false,
      ),
      findsNothing,
    );
    expect(TickerMode.valuesOf(tester.element(explore)).enabled, isFalse);

    AppTransitionSwitch transition() =>
        tester.widget<AppTransitionSwitch>(find.byType(AppTransitionSwitch));
    await tester.tap(
      find.descendant(
        of: find.byType(FloatingTabBar),
        matching: find.text('發現'),
      ),
    );
    await tester.pump();
    expect(transition().held, isTrue);
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 16));
    expect(transition().held, isFalse, reason: '第一次切到發現不再停 0.1 秒');
    expect(TickerMode.valuesOf(tester.element(explore)).enabled, isTrue);
    await settle(tester);
    expect(transition().outgoing, isNull);

    await tearDownApp(tester);
  });
}

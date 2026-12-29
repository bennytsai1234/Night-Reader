// 開 App 的進場播完、還沒點「發現」與「我的」，兩頁就在畫面靜止時建好、畫過
// 一幀；第一次切過去和第二次一樣畫完第一幀就開始換，不停 0.1 秒，拖著切換
// 第一次經過也不必當場建整頁。整個 App
// （記憶體資料庫）跑一次。

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/bookshelf/bookshelf_page.dart';
import 'package:night_reader/features/bookshelf/bookshelf_provider.dart';
import 'package:night_reader/features/explore/explore_page.dart';
import 'package:night_reader/features/reader/screen/reader_page.dart';
import 'package:night_reader/features/settings/settings_page.dart';
import 'package:night_reader/shared/navigation/book_open_route.dart';
import 'package:night_reader/shared/navigation/app_transition_switch.dart';
import 'package:night_reader/shared/widgets/glass/floating_tab_bar.dart';
import 'package:night_reader/shared/widgets/skeleton/launch_entrance.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton_shapes.dart';
import 'package:provider/provider.dart';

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
    final settings = find.byType(SettingsPage, skipOffstage: false);
    expect(settings, findsOneWidget);
    expect(find.byType(SettingsPage), findsNothing);
    expect(TickerMode.valuesOf(tester.element(settings)).enabled, isFalse);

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

  testWidgets('a book opened right after the launch: the explore tab is built '
      'after coming back from reading', (tester) async {
    setUpPhone(tester);
    await tester.runAsync(() async {
      await setUpApp();
      await seedLibrary();
      await seedSiteSource();
    });
    await startApp(tester);
    final explore = find.byType(ExplorePage, skipOffstage: false);
    // 進場播完的那一刻就推入閱讀頁，不等發現頁先建好。
    var entered = false;
    var watching = false;
    for (var i = 0; i < 1000 && !entered; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      final shelf = find.byType(BookshelfPage).evaluate();
      if (!watching && shelf.isNotEmpty) {
        watching = true;
        unawaited(
          LaunchEntrance.maybeOf(shelf.first)!.finished.then((_) {
            entered = true;
            unawaited(
              Navigator.of(shelf.first).push(
                BookOpenRoute(
                  book: shelf.first.read<BookshelfProvider>().books.first,
                ),
              ),
            );
          }),
        );
      }
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(entered, isTrue);
    await settle(tester, const Duration(seconds: 30));
    expect(find.byType(ReaderPage), findsOneWidget);
    expect(explore, findsNothing, reason: '讀書時不建');

    await goBack(tester);
    await settle(tester, const Duration(seconds: 3));
    expect(find.byType(ReaderPage), findsNothing);
    expect(find.byType(BookshelfPage), findsOneWidget);
    expect(explore, findsOneWidget, reason: '返回書架、畫面停下後自己建好');
    expect(find.byType(ExplorePage), findsNothing, reason: '不在畫面上');
    await tearDownApp(tester);
  });
}

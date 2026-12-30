// 開 App 的進場播完、還沒點「發現」與「我的」，兩頁就在畫面靜止時建好、
// 畫過一幀；第一次切過去和第二次一樣畫完第一幀就開始換，不停 0.1 秒，拖著
// 切換第一次經過也不必當場建整頁。整個 App（記憶體資料庫）跑一次。

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/bookshelf/bookshelf_page.dart';
import 'package:night_reader/features/bookshelf/bookshelf_provider.dart';
import 'package:night_reader/features/explore/explore_page.dart';
import 'package:night_reader/features/home/tab_pages.dart';
import 'package:night_reader/features/reader/screen/reader_page.dart';
import 'package:night_reader/features/settings/settings_page.dart';
import 'package:night_reader/features/settings/settings_provider.dart';
import 'package:night_reader/shared/navigation/book_open_route.dart';
import 'package:night_reader/shared/navigation/app_transition_switch.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/widgets/glass/floating_tab_bar.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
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
    double page() =>
        tester.widget<TabPages>(find.byType(TabPages)).controller.page!;
    await tester.tap(
      find.descendant(
        of: find.byType(FloatingTabBar),
        matching: find.text('發現'),
      ),
    );
    await tester.pump();
    expect(transition().outgoing, isNull);
    await tester.pump(const Duration(milliseconds: 16));
    expect(page(), greaterThan(0), reason: '第一次切到發現馬上就滑，不停 0.1 秒');
    expect(TickerMode.valuesOf(tester.element(explore)).enabled, isTrue);
    await settle(tester);
    expect(transition().outgoing, isNull);

    await tearDownApp(tester);
  });

  testWidgets('「我的」開 App 後就建好，第一次點不重建也不停，內容照常更新', (tester) async {
    setUpPhone(tester);
    await tester.runAsync(() async {
      await setUpApp();
      await seedLibrary(withContent: false);
      await seedSiteSource();
    });
    await pumpApp(tester);

    final mine = find.byType(SettingsPage, skipOffstage: false);
    expect(mine, findsOneWidget, reason: '進場播完就建好');
    expect(find.byType(SettingsPage), findsNothing, reason: '不在畫面上');
    expect(find.byType(BookshelfPage), findsOneWidget);
    expect(TickerMode.valuesOf(tester.element(mine)).enabled, isFalse);

    // 建好之後才換成淺色：點過去看到的是新的樣子。
    final built = tester.element(mine);
    expect(Theme.of(built).brightness, Brightness.dark);
    built.read<SettingsProvider>().setThemeMode(ThemeMode.light);
    await settle(tester);
    Color surface() => tester
        .widget<Material>(
          find
              .descendant(
                of: find.descendant(
                  of: mine,
                  matching: find.byType(GroupedSection, skipOffstage: false),
                  skipOffstage: false,
                ),
                matching: find.byType(Material, skipOffstage: false),
                skipOffstage: false,
              )
              .first,
        )
        .color!;

    // 點下去那一格不再把每一列建一次。
    final rows = <Element>{
      ...find
          .descendant(
            of: mine,
            matching: find.byType(GroupedRow, skipOffstage: false),
            skipOffstage: false,
          )
          .evaluate(),
    };
    expect(rows, isNotEmpty);
    AppTransitionSwitch transition() =>
        tester.widget<AppTransitionSwitch>(find.byType(AppTransitionSwitch));
    double page() =>
        tester.widget<TabPages>(find.byType(TabPages)).controller.page!;
    await tester.tap(
      find.descendant(
        of: find.byType(FloatingTabBar),
        matching: find.text('我的'),
      ),
    );
    await tester.pump();
    expect(transition().outgoing, isNull);
    await tester.pump(const Duration(milliseconds: 16));
    expect(page(), greaterThan(0), reason: '第一次切到我的馬上就滑，不停 0.1 秒');
    await settle(tester);
    expect(transition().outgoing, isNull);
    expect(find.byType(SettingsPage), findsOneWidget);
    expect(tester.element(mine), same(built));
    expect(
      find.byType(GroupedRow).evaluate().toSet().difference(rows),
      isEmpty,
      reason: '畫面上的列都是先建好的那些',
    );
    expect(surface(), AppChrome.of(built).groupedSurface);
    expect(Theme.of(built).brightness, Brightness.light);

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
    expect(find.byType(SettingsPage, skipOffstage: false), findsNothing);

    await goBack(tester);
    await settle(tester, const Duration(seconds: 3));
    expect(find.byType(ReaderPage), findsNothing);
    expect(find.byType(BookshelfPage), findsOneWidget);
    expect(explore, findsOneWidget, reason: '返回書架、畫面停下後自己建好');
    expect(find.byType(ExplorePage), findsNothing, reason: '不在畫面上');
    expect(find.byType(SettingsPage, skipOffstage: false), findsOneWidget);
    expect(find.byType(SettingsPage), findsNothing);
    await tearDownApp(tester);
  });
}

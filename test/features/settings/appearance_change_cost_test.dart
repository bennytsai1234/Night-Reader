import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/bookshelf/bookshelf_page.dart';
import 'package:night_reader/features/explore/explore_page.dart';
import 'package:night_reader/features/settings/appearance_settings_page.dart';
import 'package:night_reader/features/settings/settings_page.dart';
import 'package:night_reader/features/settings/settings_provider.dart';
import 'package:night_reader/features/settings/theme_settings_provider.dart';
import 'package:night_reader/shared/navigation/app_page_transition.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/widgets/glass/floating_tab_bar.dart';
import 'package:night_reader/shared/widgets/lists/grouped_row.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:provider/provider.dart';

import '../../support/app_harness.dart';
import '../../support/navigation_budget.dart';

/// 「外觀與主題」每一項只動到跟著變的地方：選下去的那一幀重建整個 App
/// 的話，手機上要停好幾幀才開始反應（ADR 0018）。
void main() {
  /// 做 [change] 後的下一幀，每一頁（與設定的列）裡各重建了多少元件。
  Future<Map<Type, int>> rebuiltBy(
    WidgetTester tester,
    VoidCallback change,
  ) async {
    const pages = {
      BookshelfPage,
      ExplorePage,
      SettingsPage,
      AppearanceSettingsPage,
      GroupedRow,
    };
    final counts = <Type, int>{for (final page in pages) page: 0};
    debugOnRebuildDirtyWidget = (element, _) {
      void count(Element at) {
        final type = at.widget.runtimeType;
        if (pages.contains(type)) counts[type] = counts[type]! + 1;
      }

      count(element);
      element.visitAncestorElements((ancestor) {
        count(ancestor);
        return true;
      });
    };
    try {
      change();
      await tester.pump(const Duration(milliseconds: 8));
    } finally {
      debugOnRebuildDirtyWidget = null;
    }
    return counts;
  }

  testWidgets('換「換頁動畫」不重建底下的頁面，開著的頁面返回就用新的那一種', (tester) async {
    setUpPhone(tester);
    await tester.runAsync(() async {
      await setUpApp(prefs: {'page_transition': AppPageTransition.slide.name});
      await seedLibrary(withContent: false);
      await seedSiteSource();
    });
    await pumpApp(tester);
    final home = tester.element(find.byType(BookshelfPage));
    unawaited(
      Navigator.of(home).push(
        MaterialPageRoute<void>(builder: (_) => const AppearanceSettingsPage()),
      ),
    );
    await settle(tester);
    final page = find.byType(AppearanceSettingsPage);
    final route = ModalRoute.of(tester.element(page))! as PageRoute<void>;
    expect(route.transitionDuration, AppPageTransition.slide.duration);

    final theme = tester.element(page).read<ThemeSettingsProvider>();
    final counts = await rebuiltBy(
      tester,
      () => theme.setPageTransition(AppPageTransition.glide),
    );
    expect(counts[BookshelfPage], 0);
    expect(counts[ExplorePage], 0);
    expect(counts[SettingsPage], 0);
    expect(counts[AppearanceSettingsPage], greaterThan(0), reason: '那一列換成新選的');
    expect(find.text(AppPageTransition.glide.label), findsOneWidget);

    await settle(tester);
    expect(route.transitionDuration, AppPageTransition.glide.duration);
    Navigator.of(home).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    // 「滑入」的返回只退 48，「平移」這時已經退了大半個畫面。
    expect(tester.getTopLeft(page).dx, lessThan(60));
    await settle(tester);
    expect(page, findsNothing);

    await tearDownApp(tester);
  });

  testWidgets('換配色的那一幀就是最後的顏色，之後每一幀不再重建', (tester) async {
    setUpPhone(tester);
    await tester.runAsync(() async {
      await setUpApp();
      await seedLibrary(withContent: false);
    });
    await pumpApp(tester);
    unawaited(
      Navigator.of(tester.element(find.byType(BookshelfPage))).push(
        MaterialPageRoute<void>(builder: (_) => const AppearanceSettingsPage()),
      ),
    );
    await settle(tester);
    final page = find.byType(AppearanceSettingsPage);
    final theme = tester.element(page).read<ThemeSettingsProvider>();
    final brightness = Theme.of(tester.element(page)).brightness;

    /// 頁面底色、每張卡片的底色，與每段字的顏色。
    List<Color?> colors() => [
      for (final model in tester.widgetList<PhysicalModel>(
        find.descendant(of: page, matching: find.byType(PhysicalModel)),
      ))
        model.color,
      for (final text in tester.widgetList<RichText>(
        find.descendant(of: page, matching: find.byType(RichText)),
      ))
        text.text.style?.color,
    ];

    final before = colors();
    final changed = await rebuiltBy(
      tester,
      () => theme.setStyle(
        brightness,
        AppStyle.values.firstWhere((s) => s != theme.styleFor(brightness)),
      ),
    );
    final first = colors();
    expect(first, isNot(before));
    // 被這一頁蓋住的主頁與分頁看不見，等靜止再補換，不擠在點下去的這一幀。
    // 頁首兩顆玻璃鈕的底跟著共用的模糊層重建，和配色無關。
    expect(changed[BookshelfPage], lessThanOrEqualTo(2));
    expect(changed[ExplorePage], lessThanOrEqualTo(2));
    expect(changed[SettingsPage], lessThanOrEqualTo(2));
    final next = await rebuiltBy(tester, () {});
    await tester.pump(const Duration(milliseconds: 100));
    expect(colors(), first, reason: '沒有半新半舊的顏色');
    final later = await rebuiltBy(tester, () {});
    await settle(tester);
    expect(colors(), first);
    // 選取框換位置是動畫，那幾個元件照動；每一列設定不再跟著逐幀重建。
    expect(next[GroupedRow], 0);
    expect(later[GroupedRow], 0);

    await tearDownApp(tester);
  });

  testWidgets('改不影響目前畫面的一項，只重建那一列', (tester) async {
    setUpPhone(tester);
    await tester.runAsync(() async {
      await setUpApp();
      await seedLibrary(withContent: false);
    });
    await pumpApp(tester);
    final home = tester.element(find.byType(BookshelfPage));
    home.read<SettingsProvider>().setThemeMode(ThemeMode.light);
    await settle(tester);
    unawaited(
      Navigator.of(home).push(
        MaterialPageRoute<void>(builder: (_) => const AppearanceSettingsPage()),
      ),
    );
    await settle(tester);
    final theme = home.read<ThemeSettingsProvider>();
    for (final (name, change, rows) in [
      (
        '深色用的風格',
        () => theme.setStyle(
          Brightness.dark,
          AppStyle.values.firstWhere((s) => s != theme.darkStyle),
        ),
        0,
      ),
      ('深色用純黑', () => theme.setPureBlack(!theme.pureBlack), 1),
      (
        '換頁動畫',
        () => theme.setPageTransition(
          AppPageTransition.values.firstWhere((t) => t != theme.pageTransition),
        ),
        1,
      ),
    ]) {
      final built = <String>{};
      debugOnRebuildDirtyWidget = (element, _) {
        if (element.widget case GroupedRow(:final title)) built.add(title);
      };
      try {
        change();
        await tester.pump(const Duration(milliseconds: 8));
      } finally {
        debugOnRebuildDirtyWidget = null;
      }
      expect(built.length, lessThanOrEqualTo(rows), reason: '$name：$built');
      await settle(tester);
    }
    await tearDownApp(tester);
  });

  testWidgets('淺色下切「深色用純黑」、換強調色：兩排風格卡的紙色、字色與摺角跟著設定', (tester) async {
    setUpPhone(tester);
    await tester.runAsync(() async {
      await setUpApp();
      await seedLibrary(withContent: false);
    });
    await pumpApp(tester);
    final home = tester.element(find.byType(BookshelfPage));
    home.read<SettingsProvider>().setThemeMode(ThemeMode.light);
    await settle(tester);
    unawaited(
      Navigator.of(home).push(
        MaterialPageRoute<void>(builder: (_) => const AppearanceSettingsPage()),
      ),
    );
    await settle(tester);
    final theme = home.read<ThemeSettingsProvider>();

    /// 每張卡畫出來的（紙色、字色、摺角），先淺色一排、再深色一排。
    List<(Color, Color, Color)> painted() => [
      for (final paint in tester.widgetList<CustomPaint>(
        find.descendant(
          of: find.byType(AppearanceSettingsPage),
          matching: find.byType(CustomPaint),
        ),
      ))
        if (paint.painter case final dynamic painter
            when '${painter.runtimeType}' == '_FoldedPagePainter')
          (painter.paper as Color, painter.ink as Color, painter.fold as Color),
    ];
    List<(Color, Color, Color)> chosen() => [
      for (final brightness in [Brightness.light, Brightness.dark])
        for (final style in AppStyle.values)
          if (style.paletteFor(
                brightness,
                theme.accent,
                pureBlack: theme.pureBlack,
              )
              case final palette)
            (palette.readerBackground, palette.readerText, palette.primary),
    ];

    expect(painted(), chosen());
    for (final (name, change) in [
      ('開純黑', () => theme.setPureBlack(!theme.pureBlack)),
      (
        '換強調色',
        () => theme.setAccent(
          AppAccent.values.firstWhere((accent) => accent != theme.accent),
        ),
      ),
      ('關純黑', () => theme.setPureBlack(!theme.pureBlack)),
    ]) {
      final before = painted();
      change();
      await settle(tester);
      expect(painted(), chosen(), reason: name);
      expect(painted(), isNot(before), reason: name);
    }
    await tearDownApp(tester);
  });

  testWidgets('從選單換強調色：第一格只換骨幹，選單、卡片、被蓋住的頁面都還沒輪到', (tester) async {
    setUpPhone(tester);
    await tester.runAsync(() async {
      await setUpApp();
      await seedLibrary(withContent: false);
      await seedSiteSource();
    });
    await pumpApp(tester);
    unawaited(
      Navigator.of(tester.element(find.byType(BookshelfPage))).push(
        MaterialPageRoute<void>(builder: (_) => const AppearanceSettingsPage()),
      ),
    );
    await settle(tester);
    await tester.tap(find.text('強調色'));
    await settle(tester);

    /// 這一格重建了幾段選單裡的字、幾段介面文字、幾塊玻璃。
    Future<({int menu, int texts, int glass})> frame() async {
      var (menu, texts, glass) = (0, 0, 0);
      debugOnRebuildDirtyWidget = (element, _) {
        if (element.widget is BackdropFilter) glass++;
        if (element.widget is! UiText) return;
        texts++;
        element.visitAncestorElements((ancestor) {
          final inMenu = '${ancestor.widget.runtimeType}' == '_MenuList';
          if (inMenu) menu++;
          return !inMenu;
        });
      };
      try {
        await tester.pump(const Duration(milliseconds: 8));
      } finally {
        debugOnRebuildDirtyWidget = null;
      }
      return (menu: menu, texts: texts, glass: glass);
    }

    await tester.tap(find.text('朱紅'));
    final first = await frame();
    expect(first.menu, 0);
    expect(first.glass, lessThanOrEqualTo(2), reason: '這一頁自己的頁首');
    // 只有這一頁的標題。
    expect(first.texts, lessThanOrEqualTo(2));
    // 卡片分三格、選單再一格；都換完圓才開始暈開。
    final later = [for (var i = 0; i < 4; i++) await frame()];
    expect(later.map((f) => f.menu).toList(), [0, 0, 0, greaterThan(0)]);
    expect(later.map((f) => f.texts), everyElement(lessThan(40)));
    await settle(tester);
    await tearDownApp(tester);
  });

  /// 一幀一幀推 [frames] 幀，看得到的每一頁都已經是 [brightness]；傳回看過哪些頁。
  Future<Set<Type>> watch(
    WidgetTester tester,
    Brightness brightness, [
    int frames = 80,
  ]) async {
    final seen = <Type>{};
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 8));
      for (final type in [BookshelfPage, ExplorePage, SettingsPage]) {
        for (final page in find.byType(type).evaluate()) {
          seen.add(type);
          expect(
            Theme.of(page).brightness,
            brightness,
            reason: '第 $i 幀的 $type 還是舊配色',
          );
        }
      }
    }
    return seen;
  }

  /// 沒露出來的頁面現在用的配色。
  Brightness hidden(WidgetTester tester, Type type) {
    expect(find.byType(type), findsNothing);
    return Theme.of(tester.element(find.byType(type, skipOffstage: false)))
        .brightness;
  }

  testWidgets('系統換深淺後切分頁、左右滑動分頁，露出來就是新配色', (tester) async {
    setUpPhone(tester);
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    await tester.runAsync(() async {
      await setUpApp();
      await seedLibrary(withContent: false);
      await seedSiteSource();
    });
    await pumpApp(tester);
    await settle(tester, const Duration(seconds: 2));
    final theme = tester
        .element(find.byType(BookshelfPage))
        .read<SettingsProvider>();
    theme.setThemeMode(ThemeMode.system);
    await settle(tester);
    Finder tab(String label) => find.descendant(
      of: find.byType(FloatingTabBar),
      matching: find.text(label),
    );

    final counts = await rebuiltBy(
      tester,
      () => tester.platformDispatcher.platformBrightnessTestValue =
          Brightness.dark,
    );
    expect(counts[BookshelfPage], greaterThan(0));
    expect(hidden(tester, ExplorePage), Brightness.light);
    expect(hidden(tester, SettingsPage), Brightness.light);
    await tester.tap(tab('我的'));
    expect(await watch(tester, Brightness.dark), contains(SettingsPage));

    // 從「我的」往回滑：發現、書架剛露出一點就是新的。
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    await tester.pump();
    final finger = await tester.startGesture(const Offset(60, 400));
    for (var i = 0; i < 20; i++) {
      await finger.moveBy(const Offset(12, 0));
      expect(
        await watch(tester, Brightness.light, 1),
        containsAll([if (i > 4) ExplorePage]),
      );
    }
    await finger.up();
    await watch(tester, Brightness.light);
    await tester.tap(tab('書架'));
    expect(await watch(tester, Brightness.light), contains(BookshelfPage));

    await tearDownApp(tester);
  });

  testWidgets('在閱讀器換深淺，馬上返回看到的書架就是新配色', (tester) async {
    setUpPhone(tester);
    await tester.runAsync(() async {
      await setUpApp();
      await seedLibrary();
    });
    await pumpAppAtSeedChapter(tester);
    final shelf = tester.element(find.byType(BookshelfPage));
    final settings = shelf.read<SettingsProvider>();
    settings.setThemeMode(ThemeMode.light);
    await settle(tester);
    await openReader(tester);

    settings.setThemeMode(ThemeMode.dark);
    await tester.pump();
    expect(hidden(tester, BookshelfPage), Brightness.light);
    expect(hidden(tester, SettingsPage), Brightness.light);
    unawaited(Navigator.of(shelf).maybePop());
    expect(await watch(tester, Brightness.dark), contains(BookshelfPage));

    await tearDownApp(tester);
  });
}

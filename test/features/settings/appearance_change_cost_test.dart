import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/bookshelf/bookshelf_page.dart';
import 'package:night_reader/features/explore/explore_page.dart';
import 'package:night_reader/features/settings/appearance_settings_page.dart';
import 'package:night_reader/features/settings/settings_page.dart';
import 'package:night_reader/features/settings/theme_settings_provider.dart';
import 'package:night_reader/shared/navigation/app_page_transition.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/widgets/lists/grouped_row.dart';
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
    await rebuiltBy(
      tester,
      () => theme.setStyle(
        brightness,
        AppStyle.values.firstWhere((s) => s != theme.styleFor(brightness)),
      ),
    );
    final first = colors();
    expect(first, isNot(before));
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
}

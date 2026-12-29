import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/bookshelf/bookshelf_page.dart';
import 'package:night_reader/features/explore/explore_page.dart';
import 'package:night_reader/features/settings/appearance_settings_page.dart';
import 'package:night_reader/features/settings/settings_page.dart';
import 'package:night_reader/features/settings/theme_settings_provider.dart';
import 'package:night_reader/shared/navigation/app_page_transition.dart';
import 'package:provider/provider.dart';

import '../../support/app_harness.dart';
import '../../support/navigation_budget.dart';

/// 「外觀與主題」每一項只動到跟著變的地方：選下去的那一幀重建整個 App
/// 的話，手機上要停好幾幀才開始反應（ADR 0018）。
void main() {
  /// 做 [change] 後的下一幀，每一頁各重建了多少元件。
  Future<Map<Type, int>> rebuiltBy(
    WidgetTester tester,
    VoidCallback change,
  ) async {
    const pages = {
      BookshelfPage,
      ExplorePage,
      SettingsPage,
      AppearanceSettingsPage,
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
}

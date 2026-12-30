import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/features/bookshelf/bookshelf_page.dart';
import 'package:night_reader/features/settings/appearance_settings_page.dart';
import 'package:night_reader/features/settings/settings_provider.dart';
import 'package:night_reader/features/settings/theme_settings_provider.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/theme_cover.dart';
import 'package:night_reader/shared/widgets/glass/glass_segmented.dart';
import 'package:night_reader/shared/widgets/lists/grouped_row.dart';
import 'package:provider/provider.dart';

import '../../support/app_harness.dart';
import '../../support/navigation_budget.dart';

/// 換配色時卡片分幾格才換顏色，但剛點、剛拖的那一個控件當格就要是新的值：
/// 選取塊放手後不彈回舊的那一段，緊接著的下一次點擊照新的值算。
void main() {
  /// 真的 App 裡推入「外觀與主題」，深淺先固定成 [mode]。
  Future<void> open(WidgetTester tester, ThemeMode mode) async {
    setUpPhone(tester);
    await tester.runAsync(() async {
      // 「樸素」的深色本來就是純黑，換了開關配色也不變。
      await setUpApp(
        prefs: {
          PreferKey.themeMode: mode.name,
          PreferKey.darkStyle: AppStyle.paper.name,
        },
      );
      await seedLibrary(withContent: false);
    });
    await pumpApp(tester);
    final home = tester.element(find.byType(BookshelfPage));
    expect(home.read<SettingsProvider>().themeMode, mode);
    unawaited(
      Navigator.of(home).push(
        MaterialPageRoute<void>(builder: (_) => const AppearanceSettingsPage()),
      ),
    );
    await settle(tester);
  }

  T read<T>(WidgetTester tester) =>
      tester.element(find.byType(AppearanceSettingsPage)).read<T>();

  /// 蓋圖正蓋著，卡片在分格換配色。
  void expectChanging(WidgetTester tester) => expect(
    tester
        .widgetList<ThemeCoverScope>(find.byType(ThemeCoverScope))
        .any((scope) => scope.released != null),
    isTrue,
    reason: '真的換了配色',
  );

  /// 選取塊現在停在第幾段（可為小數）。
  double thumbAt(WidgetTester tester, Finder control) {
    final track = tester
        .widgetList<CustomPaint>(
          find.descendant(of: control, matching: find.byType(CustomPaint)),
        )
        .firstWhere(
          (paint) => '${paint.painter.runtimeType}' == '_TrackPainter',
        )
        .painter!;
    return (track as dynamic).lens.position as double;
  }

  for (final (name, control, from, to) in [
    ('深淺', find.byType(GlassSegmented<ThemeMode>), '淺色', '深色'),
    (
      '對比',
      find.byType(GlassSegmented<AppContrast>),
      AppContrast.values[AppContrast.values.length - 2].label,
      AppContrast.values.last.label,
    ),
  ]) {
    for (final ms in [8, 16]) {
      testWidgets('把「$name」拖到「$to」放手，選取塊留在那一段（每格 $ms 毫秒）', (tester) async {
        final frame = Duration(milliseconds: ms);
        await open(tester, ThemeMode.light);
        final start = find.descendant(of: control, matching: find.text(from));
        final end = find.descendant(of: control, matching: find.text(to));
        await tester.tap(start);
        await settle(tester);
        final target = thumbAt(tester, control) + 1;
        final distance = tester.getCenter(end).dx - tester.getCenter(start).dx;

        final finger = await tester.startGesture(tester.getCenter(start));
        for (var i = 0; i < 20; i++) {
          await finger.moveBy(Offset(distance / 20, 0));
          await tester.pump(frame);
        }
        // 停一下再放手：選取塊已經到了那一段。
        for (var i = 0; i < 40; i++) {
          await tester.pump(frame);
        }
        expect(thumbAt(tester, control), closeTo(target, 0.02));
        await finger.up();
        final positions = <double>[];
        for (var i = 0; i < 400 ~/ ms; i++) {
          await tester.pump(frame);
          positions.add(thumbAt(tester, control));
        }
        expect(positions, everyElement(closeTo(target, 0.02)));
        await settle(tester);
        await tearDownApp(tester);
      });
    }
  }

  for (final frames in [1, 2, 6]) {
    testWidgets('點「深色」隔 $frames 格點回「淺色」，停在淺色', (tester) async {
      await open(tester, ThemeMode.light);
      final control = find.byType(GlassSegmented<ThemeMode>);
      Finder segment(String label) =>
          find.descendant(of: control, matching: find.text(label));
      await tester.tap(segment('深色'));
      for (var i = 0; i < frames; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(read<SettingsProvider>(tester).themeMode, ThemeMode.dark);
      await tester.tap(segment('淺色'));
      await settle(tester, const Duration(seconds: 2));
      expect(read<SettingsProvider>(tester).themeMode, ThemeMode.light);
      expect(thumbAt(tester, control), closeTo(1, 0.001));
      await tearDownApp(tester);
    });

    testWidgets('「深色用純黑」隔 $frames 格連點兩下，回到原本那樣', (tester) async {
      await open(tester, ThemeMode.dark);
      final theme = read<ThemeSettingsProvider>(tester);
      final before = theme.pureBlack;
      final row = find.widgetWithText(GroupedSwitchRow, '深色用純黑');
      await tester.tap(row);
      for (var i = 0; i < frames; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        if (i == 0) expectChanging(tester);
      }
      expect(theme.pureBlack, !before);
      expect(tester.widget<GroupedSwitchRow>(row).value, !before);
      await tester.tap(row);
      await settle(tester, const Duration(seconds: 2));
      expect(theme.pureBlack, before);
      await tearDownApp(tester);
    });
  }

  testWidgets('沒有按下的位置（讀屏）時，那一列也是當格就換成新的值', (tester) async {
    await open(tester, ThemeMode.dark);
    final theme = read<ThemeSettingsProvider>(tester);
    final before = theme.pureBlack;
    final row = find.widgetWithText(GroupedSwitchRow, '深色用純黑');
    tester.widget<GroupedSwitchRow>(row).onChanged!(!before);
    await tester.pump(const Duration(milliseconds: 8));
    expectChanging(tester);
    expect(tester.widget<GroupedSwitchRow>(row).value, !before);
    await settle(tester, const Duration(seconds: 2));
    await tearDownApp(tester);
  });
}

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/features/settings/appearance_settings_page.dart';
import 'package:night_reader/features/settings/settings_provider.dart';
import 'package:night_reader/features/settings/theme_settings_provider.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/glass/tab_bar_look.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton_reveal.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late SharedPreferences prefs;
  late ThemeSettingsProvider themeSettings;

  /// 預設是一般手機的大小（393×852）。
  Future<void> pumpPage(
    WidgetTester tester, {
    Size size = const Size(393, 852),
  }) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    prefs = await SharedPreferences.getInstance();
    GetIt.instance.registerSingleton<SharedPreferences>(prefs);
    addTearDown(GetIt.instance.reset);
    themeSettings = ThemeSettingsProvider();
    final settings = SettingsProvider();
    tester.view.physicalSize = size * 3;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: themeSettings),
          ChangeNotifierProvider.value(value: settings),
        ],
        child: Consumer<ThemeSettingsProvider>(
          builder: (context, theme, _) => MaterialApp(
            theme: buildAppTheme(
              theme.darkStyle,
              Brightness.dark,
              accent: theme.accent,
              pureBlack: theme.pureBlack,
            ),
            home: const AppearanceSettingsPage(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('淺色、深色風格各一排、每排全部風格，一頁放得下到玻璃效果', (tester) async {
    await pumpPage(tester);
    final tops = <double>[];
    for (final style in AppStyle.values) {
      final cards = find.bySemanticsLabel(style.label);
      expect(cards, findsNWidgets(2), reason: '${style.label}淺色、深色各一張');
      for (final card in cards.evaluate()) {
        tops.add(
          tester.getTopLeft(find.byElementPredicate((e) => e == card)).dy,
        );
      }
    }
    expect(tops.toSet(), hasLength(2), reason: '排成兩排');
    expect(
      tops.where((top) => top == tops.first),
      hasLength(AppStyle.values.length),
    );
    final glass = tester.getBottomLeft(find.text('玻璃'));
    expect(glass.dy, lessThan(852), reason: '不用往下捲就看得到玻璃效果');
  });

  testWidgets('逐項切換對比與分頁列，核對套用結果與儲存的選項', (tester) async {
    final original = TabBarLook.current.value;
    addTearDown(() => TabBarLook.current.value = original);
    await pumpPage(tester);
    TabBarLook.restore(prefs);

    Future<void> tap(String label) async {
      final target = find.text(label).last;
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    for (final contrast in AppContrast.values) {
      await tap(contrast.label);
      expect(themeSettings.contrast, contrast);
      expect(prefs.getString(PreferKey.layerContrast), contrast.name);
    }
    for (final look in TabBarLook.values) {
      await tap('分頁列');
      await tap(look.label);
      expect(themeSettings.tabBarLook, look);
      expect(prefs.getString(PreferKey.tabBarLook), look.name);
    }
  });

  testWidgets('介面語言維持單列，選簡體後能儲存並切回系統', (tester) async {
    await pumpPage(tester);
    expect(find.text('介面語言'), findsOneWidget);
    await tester.ensureVisible(find.text('介面語言'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('介面語言'));
    await tester.pumpAndSettle();
    expect(find.text('简体中文'), findsWidgets);
    await tester.tap(find.text('简体中文').last);
    await tester.pumpAndSettle();
    expect(prefs.getString(PreferKey.language), 'zh_CN');
    await tester.tap(find.text('介面語言'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('跟隨系統').last);
    await tester.pumpAndSettle();
    expect(prefs.getString(PreferKey.language), 'system');
  });

  // 一排放不下時換成兩排，每個名稱都看得完整。
  for (final (width, scale, runs) in [
    (390.0, 1.0, 1),
    (320.0, 1.0, 1),
    (390.0, 2.0, 2),
    (360.0, 1.6, 1),
    (320.0, 1.6, 2),
    (320.0, 2.0, 2),
  ]) {
    testWidgets('寬 $width、字級 $scale 時風格名稱排成 $runs 排，都看得完整', (tester) async {
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      await pumpPage(tester, size: Size(width, 1400));
      final labels = [
        for (final style in AppStyle.values)
          tester.getRect(find.text(style.label).first),
      ];
      for (final style in AppStyle.values) {
        final label = tester.renderObject<RenderParagraph>(
          find.descendant(
            of: find.text(style.label).first,
            matching: find.byType(RichText),
            matchRoot: true,
          ),
        );
        expect(label.didExceedMaxLines, isFalse);
        expect(
          label.getMaxIntrinsicWidth(double.infinity),
          lessThanOrEqualTo(label.size.width + 0.01),
          reason: style.label,
        );
      }
      expect(labels.map((rect) => rect.top.round()).toSet(), hasLength(runs));
      // 兩排的欄對齊，後一排的名稱在前一排正下方。
      final columns = labels.length ~/ runs;
      for (var i = columns; i < labels.length; i++) {
        expect(
          labels[i].center.dx,
          moreOrLessEquals(labels[i - columns].center.dx, epsilon: 0.01),
        );
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('上面那排只改淺色的風格，下面那排只改深色的風格', (tester) async {
    await pumpPage(tester);
    await tester.tap(find.bySemanticsLabel(AppStyle.tea.label).first);
    await tester.pumpAndSettle();
    expect(themeSettings.lightStyle, AppStyle.tea);
    expect(themeSettings.darkStyle, ThemeSettingsProvider.defaultDarkStyle);

    await tester.tap(find.bySemanticsLabel(AppStyle.kraft.label).last);
    await tester.pumpAndSettle();
    expect(themeSettings.darkStyle, AppStyle.kraft);
    expect(themeSettings.lightStyle, AppStyle.tea);
    expect(prefs.getString(PreferKey.lightStyle), AppStyle.tea.name);
    expect(prefs.getString(PreferKey.darkStyle), AppStyle.kraft.name);
    final context = tester.element(find.byType(AppearanceSettingsPage));
    expect(
      Theme.of(context).scaffoldBackgroundColor,
      const Color(0xFF000000),
      reason: '純黑開著，深色換成牛皮仍是純黑底',
    );
  });

  testWidgets('關掉深色用純黑，深色換回風格自己的底色並保存', (tester) async {
    await pumpPage(tester);
    themeSettings.setStyle(Brightness.dark, AppStyle.tea);
    await tester.pumpAndSettle();
    await tester.tap(find.text('深色用純黑'));
    await tester.pumpAndSettle();
    expect(themeSettings.pureBlack, isFalse);
    expect(prefs.getBool(PreferKey.pureBlack), isFalse);
    final context = tester.element(find.byType(AppearanceSettingsPage));
    expect(
      Theme.of(context).scaffoldBackgroundColor,
      AppStyle.tea.dark.background,
    );
  });

  testWidgets('從強調色選單選顏色，整個 App 的主色跟著換並保存', (tester) async {
    await pumpPage(tester);
    expect(themeSettings.darkStyle, AppStyle.plain);
    expect(find.text(AppAccent.defaultAccent.label), findsOneWidget);

    await tester.tap(find.text('強調色'));
    await tester.pumpAndSettle();
    for (final accent in AppAccent.values.skip(1)) {
      expect(find.text(accent.label), findsWidgets);
    }

    await tester.tap(find.text('竹綠').last);
    await tester.pumpAndSettle();

    expect(themeSettings.accent, AppAccent.bamboo);
    expect(prefs.getString(PreferKey.appAccent), AppAccent.bamboo.name);
    final context = tester.element(find.byType(AppearanceSettingsPage));
    final primary = Theme.of(context).colorScheme.primary;
    expect(
      primary,
      AppStyle.plain.paletteFor(Brightness.dark, AppAccent.bamboo).primary,
    );
    expect(
      HSLColor.fromColor(primary).hue,
      closeTo(HSLColor.fromColor(AppAccent.bamboo.dark!).hue, 2),
      reason: '素色深色選竹綠，開關是綠色而不是白色',
    );
  });

  testWidgets('骨架照固定的樣子與換場', (tester) async {
    await pumpPage(tester);
    final context = tester.element(find.byType(AppearanceSettingsPage));
    expect(SkeletonLook.of(context).strength, SkeletonStrength.standard);
    expect(SkeletonLook.of(context).breath, SkeletonBreath.gentleSweep);
    expect(SkeletonReveal.of(context), const SkeletonReveal());
    expect(SkeletonReveal.of(context).sweeps, isTrue);
    expect(
      SkeletonReveal.of(context).duration,
      const Duration(milliseconds: 600),
    );
  });
}

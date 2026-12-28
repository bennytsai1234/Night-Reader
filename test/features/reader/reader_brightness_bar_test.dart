import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/features/brightness/reader_brightness_bar.dart';
import 'package:night_reader/features/reader/features/menu/reader_menu_style.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';

void main() {
  const accent = AppAccent.sky;

  /// 回傳（自動鈕的底色、膠囊的底色、膠囊裡的填色）。
  Future<(Color, Color, Color)> pumpBar(
    WidgetTester tester,
    AppStyle style,
    Brightness brightness, {
    double level = 0.6,
    bool auto = false,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(style, brightness, accent: accent),
        home: Scaffold(
          body: Align(
            alignment: Alignment.centerLeft,
            child: SizedBox(
              height: 400,
              child: ReaderBrightnessBar(
                auto: auto,
                level: level,
                onAutoChanged: (_) {},
                onChanged: (_) {},
                onChangeEnd: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final surfaces = tester
        .widgetList<GlassSurface>(
          find.descendant(
            of: find.byType(ReaderBrightnessBar),
            matching: find.byType(GlassSurface),
          ),
        )
        .toList();
    expect(surfaces, hasLength(2), reason: '自動鈕與膠囊');
    final fill = tester
        .widgetList<ColoredBox>(
          find.descendant(
            of: find.byType(GlassSurface).last,
            matching: find.byType(ColoredBox),
          ),
        )
        .first;
    return (
      surfaces[0].tint ?? const Color(0x00000000),
      surfaces[1].tint!,
      fill.color,
    );
  }

  const unreached = Color(0xFFD8D3C8);

  testWidgets('牛皮淺色：到的那段淺、沒到的那段和選單同色，自動鈕同到的那段', (tester) async {
    for (final auto in [false, true]) {
      final (button, track, fill) = await pumpBar(
        tester,
        AppStyle.kraft,
        Brightness.light,
        auto: auto,
      );
      expect(button, const Color(0xFFF9F4E6), reason: 'auto $auto');
      expect(track.withValues(alpha: 1), const Color(0xFFEFE3C7));
      expect(track.a, lessThan(1), reason: '玻璃強度也照選單');
      expect(fill, const Color(0xFFF9F4E6), reason: '跟隨系統時也不變淡');
    }
  });

  testWidgets('iPhone 整條同一種顏色，拖到頂端不換色', (tester) async {
    for (final style in [AppStyle.plain, AppStyle.kraft]) {
      final fills = <Color>{};
      for (final level in [0.1, 0.5, 1.0]) {
        final (_, _, fill) = await pumpBar(
          tester,
          style,
          Brightness.light,
          level: level,
        );
        fills.add(fill);
      }
      expect(fills, hasLength(1), reason: style.name);
      if (style == AppStyle.kraft) {
        expect(fills.single, const Color(0xFFF9F4E6), reason: '到的那段淺');
      }
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('紙墨淺色：到的那段與自動鈕是選單色', (tester) async {
    final (button, track, fill) = await pumpBar(
      tester,
      AppStyle.paper,
      Brightness.light,
    );
    expect(button, const Color(0xFFEFE3C7));
    expect(track, unreached);
    expect(fill, const Color(0xFFEFE3C7));
  });

  testWidgets('加暗段用選單的深色填，不用強調色', (tester) async {
    for (final style in [AppStyle.kraft, AppStyle.paper]) {
      final (_, track, fill) = await pumpBar(
        tester,
        style,
        Brightness.light,
        level: 0.1,
      );
      final menu = ReaderMenuStyle.fromPalette(style.light);
      expect(
        track.withValues(alpha: 1),
        style == AppStyle.kraft ? const Color(0xFFEFE3C7) : unreached,
      );
      expect(fill, menu.foreground.withValues(alpha: 0.85));
      expect(fill, isNot(AppAccent.sky.light!.withValues(alpha: 0.85)));
    }
  });

  testWidgets('其他風格與深色照原本的畫法：到的那段深、加暗段用強調色', (tester) async {
    for (final (style, brightness) in [
      (AppStyle.tea, Brightness.light),
      (AppStyle.kraft, Brightness.dark),
      (AppStyle.paper, Brightness.dark),
    ]) {
      final menu = ReaderMenuStyle.fromPalette(style.of(brightness));
      final (_, _, reached) = await pumpBar(tester, style, brightness);
      expect(reached, menu.foreground.withValues(alpha: 0.85));
      final (_, _, dimmed) = await pumpBar(
        tester,
        style,
        brightness,
        level: 0.1,
      );
      expect(dimmed, accent.colorFor(brightness)!.withValues(alpha: 0.85));
    }
  });
}

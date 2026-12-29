import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/navigation/app_page_transition.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';

/// 同一組設定算出的主題要相等：App 根部每次重建都重算一次 `ThemeData`，
/// 不相等時整個 App 讀 `Theme.of` 的元件（含被蓋住的頁面）都跟著重建
/// （ADR 0018）。
void main() {
  ThemeData build({
    AppStyle style = AppStyle.paper,
    Brightness brightness = Brightness.light,
    GlassStrength glassStrength = GlassStrength.frosted,
    AppAccent accent = AppAccent.theme,
  }) => buildAppTheme(
    style,
    brightness,
    glassStrength: glassStrength,
    accent: accent,
  );

  test('同一組設定連算兩次相等', () {
    for (final style in AppStyle.values) {
      for (final brightness in Brightness.values) {
        for (final accent in AppAccent.values) {
          final a = build(style: style, brightness: brightness, accent: accent);
          final b = build(style: style, brightness: brightness, accent: accent);
          expect(
            a,
            b,
            reason: '${style.name}/${brightness.name}/${accent.name}',
          );
          expect(a.hashCode, b.hashCode);
        }
      }
    }
  });

  test('改一個設定才不相等', () {
    final base = build();
    expect(build(style: AppStyle.values.last), isNot(base));
    expect(build(brightness: Brightness.dark), isNot(base));
    expect(build(glassStrength: GlassStrength.values.last), isNot(base));
    expect(build(accent: AppAccent.values.last), isNot(base));
  });

  test('介面文字的標點由標點字型畫，其餘字照介面字型', () {
    void expectFonts(ThemeData theme, String fallback) {
      final styles = <String, TextStyle?>{
        'bodyMedium': theme.textTheme.bodyMedium,
        'titleLarge': theme.textTheme.titleLarge,
        'labelSmall': theme.textTheme.labelSmall,
        'primary bodyMedium': theme.primaryTextTheme.bodyMedium,
        'snackBar': theme.snackBarTheme.contentTextStyle,
        'appBar': theme.appBarTheme.titleTextStyle,
      };
      for (final MapEntry(key: name, value: style) in styles.entries) {
        expect(
          style?.fontFamily,
          AppTextStyles.punctuationFontFamily,
          reason: name,
        );
        expect(style?.fontFamilyFallback, [fallback], reason: name);
      }
    }

    expectFonts(build(), 'sans-serif');
    expectFonts(
      buildAppTheme(AppStyle.paper, Brightness.light, fontFamily: 'TestKai'),
      'TestKai',
    );
  });

  test('換一種換頁動畫，主題不變，換頁的時長照新的', () {
    addTearDown(
      () => AppPageTransition.current.value = AppPageTransition.slide,
    );
    final base = build();
    for (final transition in AppPageTransition.values) {
      AppPageTransition.current.value = transition;
      expect(build(), base, reason: transition.name);
      for (final builder in base.pageTransitionsTheme.builders.values) {
        expect(builder.transitionDuration, transition.duration);
        expect(builder.reverseTransitionDuration, transition.duration);
      }
    }
  });

  test('iPhone 用平台原有字族，匯入後深淺兩色的介面都沿用臺灣標點', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final platform = Typography.material2021(platform: TargetPlatform.iOS);
    for (final brightness in Brightness.values) {
      final system = build(brightness: brightness).textTheme.bodyMedium!;
      expect(system.fontFamilyFallback, [
        platform.black.bodyMedium!.fontFamily,
      ]);
      final custom = buildAppTheme(
        AppStyle.plain,
        brightness,
        fontFamily: 'TestImported',
      );
      expect(
        custom.textTheme.bodyMedium!.fontFamily,
        AppTextStyles.punctuationFontFamily,
      );
      expect(custom.textTheme.bodyMedium!.fontFamilyFallback, ['TestImported']);
    }
  });
}

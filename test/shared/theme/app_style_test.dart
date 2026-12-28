import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/models/reading/highlight.dart';
import 'package:night_reader/features/reader/features/settings/evening_text.dart';
import 'package:night_reader/features/reader/features/settings/reader_highlight_style.dart';
import 'package:night_reader/features/reader/text_view/overlay/highlight_marks.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/sync/settings_sync.dart';
import 'package:night_reader/features/reader/features/menu/reader_menu_style.dart';
import 'package:night_reader/features/settings/theme_settings_provider.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_layers.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('每個風格的淺色、深色與深色純黑', () {
    final palettes = <String, StylePalette>{
      for (final style in AppStyle.values) ...{
        '${style.label}・淺色': style.light,
        '${style.label}・深色': style.dark,
        '${style.label}・純黑': style.dark.toPureBlack(),
      },
    };
    for (final MapEntry(key: name, value: palette) in palettes.entries) {
      final brightness = name.endsWith('淺色')
          ? Brightness.light
          : Brightness.dark;

      test('$name：所有底色都和深淺一致', () {
        expect(palette.brightness, brightness);
        for (final background in [
          palette.background,
          palette.surface,
          palette.bar,
          palette.readerBackground,
        ]) {
          expect(ThemeData.estimateBrightnessForColor(background), brightness);
        }
      });

      // 牛皮和紙墨淺色另以「牛皮、紙墨淺色的定色」逐一核對色碼。
      if (palette.fixedMenu != null) continue;
      test('$name：頁面、卡片、玻璃列與閱讀選單照分層規則拉開', () {
        double l(Color c) => AppLayers.lightness(c);
        final gap = AppLayers.cardGap(brightness);
        // 色碼取整到 8 位元，明度會有些微誤差。
        const tolerance = 0.6;
        expect(
          l(palette.surface) - l(palette.background),
          closeTo(gap, tolerance),
          reason: '卡片比頁面亮',
        );
        if (brightness == Brightness.light) {
          expect(palette.bar, palette.surface, reason: '淺色玻璃與卡片同色');
          final card = AppLayers.lch(palette.surface);
          final page = AppLayers.lch(palette.background);
          // 彩度和色相也要容許色碼取整的誤差。
          expect(
            page.c,
            closeTo(card.c * AppLayers.pageChromaLight, 0.5),
            reason: '頁面彩度是卡片的 ${AppLayers.pageChromaLight} 倍',
          );
          if (card.c < 0.5) {
            expect(page.c, lessThan(0.5), reason: '沒有色調的風格頁面也是灰');
          } else {
            final hue = (page.h - card.h).abs() % 360;
            expect(math.min(hue, 360 - hue), lessThan(1.5), reason: '頁面色相同卡片');
          }
        } else {
          expect(
            l(palette.bar) - l(palette.surface),
            closeTo(AppLayers.floatGapDark, tolerance),
            reason: '深色玻璃比卡片再亮一階',
          );
        }
        expect(
          (l(palette.readerMenu) - l(palette.readerBackground)).abs(),
          closeTo(AppLayers.readerMenuGap(brightness), tolerance),
          reason: '閱讀選單和紙分開',
        );
        // 次要文字和閱讀選單的距離不比和卡片的近：選單底色移動時跟著移。
        final menuMuted = AppLayers.keepGap(
          palette.textMuted,
          palette.text,
          from: palette.surface,
          to: palette.readerMenu,
        );
        expect(
          (l(menuMuted) - l(palette.readerMenu)).abs(),
          greaterThanOrEqualTo(
            (l(palette.textMuted) - l(palette.surface)).abs() - tolerance,
          ),
          reason: '閱讀選單上的次要文字',
        );
      });
    }
  });

  test('純黑只把頁面與閱讀紙換成純黑，字色與主色照風格', () {
    const black = Color(0xFF000000);
    for (final style in AppStyle.values) {
      final dark = style.dark;
      final pure = dark.toPureBlack();
      expect(pure.background, black, reason: style.label);
      expect(pure.readerBackground, black, reason: style.label);
      expect(pure.text, dark.text, reason: style.label);
      expect(pure.readerText, dark.readerText, reason: style.label);
      expect(pure.primary, dark.primary, reason: style.label);
      expect(style.light.toPureBlack(), same(style.light), reason: '淺色不動');
      if (dark.background == black) {
        expect(pure, same(dark), reason: '${style.label}的深色本來就是純黑');
      }
    }
  });

  testWidgets('App、閱讀正文、閱讀選單與高亮取自同一個風格與深淺', (tester) async {
    late BuildContext context;
    Future<void> pump(AppStyle style, ThemeMode mode) async {
      await tester.pumpWidget(
        MaterialApp(
          // 強調色跟隨主題，主色才是風格自己的。
          theme: buildAppTheme(
            style,
            Brightness.light,
            accent: AppAccent.theme,
          ),
          darkTheme: buildAppTheme(
            style,
            Brightness.dark,
            accent: AppAccent.theme,
          ),
          themeMode: mode,
          home: Builder(
            builder: (ctx) {
              context = ctx;
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    for (final style in AppStyle.values) {
      for (final (mode, brightness) in const [
        (ThemeMode.light, Brightness.light),
        (ThemeMode.dark, Brightness.dark),
      ]) {
        await pump(style, mode);
        final expected = style.of(brightness);
        final theme = Theme.of(context);
        final palette = StylePalette.of(context);
        final menu = ReaderMenuStyle.of(context);

        expect(theme.brightness, brightness);
        expect(palette, same(expected));
        expect(theme.scaffoldBackgroundColor, expected.background);
        expect(theme.colorScheme.primary, expected.primary);
        expect(theme.colorScheme.onPrimary, expected.onPrimary);
        expect(menu.brightness, brightness);
        expect(menu.foreground, expected.fixedMenu?.text ?? expected.text);
        expect(menu.accent, expected.primary);
        expect(menu.onAccent, expected.onPrimary);
        expect(ReaderHighlightColor.theme.resolve(palette), expected.highlight);
      }
    }
  });

  testWidgets('閱讀選單的主題每次推導都一樣，上層重建時選單不跟著重建', (tester) async {
    var builds = 0;
    late StateSetter rebuild;
    // 同一個 widget：只有主題改變時才會重建。
    final menu = Builder(
      builder: (context) {
        builds++;
        return ColoredBox(color: AppChrome.of(context).glassTint);
      },
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: StatefulBuilder(
          builder: (context, setState) {
            rebuild = setState;
            return Theme(
              data: ReaderMenuStyle.of(context).toSheetTheme(Theme.of(context)),
              child: menu,
            );
          },
        ),
      ),
    );
    final first = builds;
    rebuild(() {});
    await tester.pump();
    // 原本每次推導出新的 AppChrome、ThemeData 不相等，用到主題的元件全部
    // 重建，按鈕的主題漸變也重播。
    expect(builds, first);
  });

  test('強調色只換主色，其餘配色照風格', () {
    for (final accent in AppAccent.values) {
      for (final style in AppStyle.values) {
        for (final brightness in Brightness.values) {
          final reason = '${accent.label}・${style.label}・${brightness.name}';
          final theme = buildAppTheme(style, brightness, accent: accent);
          final palette = theme.extension<StylePalette>()!;
          final base = style.of(brightness);
          expect(
            palette.primary,
            accent.colorFor(brightness) ?? base.primary,
            reason: reason,
          );
          expect(theme.colorScheme.primary, palette.primary, reason: reason);
          expect(palette.background, base.background, reason: reason);
          expect(palette.text, base.text, reason: reason);
          expect(palette.readerText, base.readerText, reason: reason);
        }
      }
    }
  });

  test('正文另選風格：紙、字、頁首頁尾與高亮照正文，介面照原風格，選單對著實際的紙拉開', () {
    double l(Color c) => AppLayers.lightness(c);
    for (final ui in AppStyle.values) {
      for (final text in AppStyle.values) {
        for (final (brightness, pureBlack) in const [
          (Brightness.light, false),
          (Brightness.dark, false),
          (Brightness.dark, true),
        ]) {
          final reason =
              '介面${ui.label}・正文${text.label}・${brightness.name}・純黑 $pureBlack';
          final base = ui.paletteFor(
            brightness,
            AppAccent.defaultAccent,
            pureBlack: pureBlack,
          );
          final words = text.paletteFor(
            brightness,
            AppAccent.defaultAccent,
            pureBlack: pureBlack,
          );
          final palette = base.withText(words);
          expect(
            palette.readerBackground,
            words.readerBackground,
            reason: reason,
          );
          expect(palette.readerText, words.readerText, reason: reason);
          expect(palette.readerInfo, words.readerInfo, reason: reason);
          expect(palette.highlight, words.highlight, reason: reason);
          expect(palette.background, base.background, reason: reason);
          expect(palette.surface, base.surface, reason: reason);
          expect(palette.text, base.text, reason: reason);
          expect(palette.primary, base.primary, reason: reason);
          final gap = l(palette.readerMenu) - l(palette.readerBackground);
          if (base.fixedMenu != null) {
            expect(
              palette.readerMenu,
              base.readerMenu,
              reason: '$reason：定色的選單不對著紙重算',
            );
          } else {
            expect(
              brightness == Brightness.dark ? gap : -gap,
              closeTo(AppLayers.readerMenuGap(brightness), 0.6),
              reason: '$reason：淺色選單比紙暗、深色比紙亮',
            );
          }
          if (ui == text) expect(palette, same(base), reason: reason);
        }
      }
    }
  });

  group('牛皮、紙墨淺色的定色', () {
    test('牛皮淺色的 App 介面照參考圖定色', () {
      final kraft = AppStyle.kraft.light;
      expect(kraft.background, const Color(0xFFF6E5C8));
      expect(kraft.surface, const Color(0xFFFCF3E6));
      expect(kraft.bar, const Color(0xFFFDF1DC));
      expect(kraft.text, const Color(0xFF22150A));
      expect(kraft.textMuted, const Color(0xFF6B5230));
      expect(kraft.border, const Color(0xFFECE2D1));
      expect(kraft.primary, const Color(0xFF7A5230));
      expect(kraft.selectedPill, const Color(0xFFDEBC8F));
      expect(kraft.progressTrack, const Color(0xFFE8D5B4));
      expect(kraft.readerBackground, const Color(0xFFDDC090));
      expect(kraft.readerText, const Color(0xFF3E3422));
    });

    test('紙墨淺色：卡片與玻璃是白色，頁面、閱讀紙、字與主色不動', () {
      final paper = AppStyle.paper.light;
      expect(paper.surface, const Color(0xFFFFFFFF));
      expect(paper.bar, const Color(0xFFFFFFFF));
      expect(paper.background, const Color(0xFFDFD9CB));
      expect(paper.readerBackground, AppPalette.paper100);
      expect(paper.readerText, const Color(0xFF2A241C));
      expect(paper.text, AppPalette.ink700);
      expect(paper.primary, AppPalette.cinnabar);
      expect(paper.selectedPill, isNull);
      expect(paper.progressTrack, isNull);
    });

    test('兩個風格的表指向同一組選單常數', () {
      final kraft = AppStyle.kraft.light;
      final paper = AppStyle.paper.light;
      expect(kraft.fixedMenu, isNotNull);
      expect(identical(kraft.fixedMenu, paper.fixedMenu), isTrue);
      expect(identical(kraft.fixedMenu, FixedMenuColors.warm), isTrue);
      expect(kraft.readerMenu, FixedMenuColors.menuBackground);
      expect(paper.readerMenu, FixedMenuColors.menuBackground);
      expect(FixedMenuColors.menuBackground, const Color(0xFFEFE3C7));
      expect(FixedMenuColors.menuCard, const Color(0xFFF9F4E6));
      expect(FixedMenuColors.warm.capsuleFill, const Color(0xFF7A5230));
      expect(FixedMenuColors.warm.capsuleText, const Color(0xFFF9F4E6));
      expect(kraft.brightnessColors, (
        reached: const Color(0xFFF9F4E6),
        unreached: null,
      ));
      expect(paper.brightnessColors, (
        reached: const Color(0xFFEFE3C7),
        unreached: const Color(0xFFD8D3C8),
      ));
    });

    test('其他風格與深色沒有定色欄位，照原本的算法', () {
      for (final style in AppStyle.values) {
        for (final brightness in Brightness.values) {
          final palette = style.of(brightness);
          final fixed =
              brightness == Brightness.light &&
              (style == AppStyle.kraft || style == AppStyle.paper);
          final reason = '${style.label}・${brightness.name}';
          expect(palette.fixedMenu != null, fixed, reason: reason);
          expect(palette.brightnessColors != null, fixed, reason: reason);
          if (style != AppStyle.kraft || brightness == Brightness.dark) {
            expect(palette.selectedPill, isNull, reason: reason);
            expect(palette.progressTrack, isNull, reason: reason);
            expect(palette.noticeTones, isNull, reason: reason);
          }
        }
      }
    });

    test('閱讀選單取共用的定色：底、卡片、字、次要字與分隔線', () {
      final kraft = ReaderMenuStyle.fromPalette(AppStyle.kraft.light);
      final paper = ReaderMenuStyle.fromPalette(AppStyle.paper.light);
      expect(
        kraft.background,
        FixedMenuColors.menuBackground.withValues(alpha: 0.96),
      );
      expect(kraft.backgroundElevated, FixedMenuColors.menuCard);
      expect(kraft.foreground, FixedMenuColors.warm.text);
      for (final (name, a, b) in [
        ('底', kraft.background, paper.background),
        ('卡片', kraft.backgroundElevated, paper.backgroundElevated),
        ('字', kraft.foreground, paper.foreground),
        ('次要字', kraft.mutedForeground, paper.mutedForeground),
        ('選單分隔線', kraft.outline, paper.outline),
        ('卡片分隔線', kraft.cardOutline, paper.cardOutline),
      ]) {
        expect(a, b, reason: '兩個風格的選單$name一樣');
      }
      expect(kraft.accent, AppStyle.kraft.light.primary);
      expect(paper.accent, AppStyle.paper.light.primary);
    });

    test('強調色、正文風格與對比不改選單、膠囊與亮度條的定色', () {
      for (final style in [AppStyle.kraft, AppStyle.paper]) {
        for (final contrast in AppContrast.values) {
          final palette = StylePalette.ofTheme(
            buildAppTheme(
              style,
              Brightness.light,
              accent: AppAccent.sky,
              textStyle: AppStyle.bamboo,
              contrast: contrast,
            ),
          );
          final reason = '${style.label}・${contrast.label}';
          expect(palette.primary, AppAccent.sky.light, reason: reason);
          expect(identical(palette.fixedMenu, FixedMenuColors.warm), isTrue);
          expect(palette.readerMenu, FixedMenuColors.menuBackground);
          expect(
            palette.brightnessColors,
            style.light.brightnessColors,
            reason: reason,
          );
          expect(palette.selectedPill, style.light.selectedPill);
          expect(palette.progressTrack, style.light.progressTrack);
        }
      }
    });
  });

  test('對比四段：分層差距乘倍數，選單和紙分得開，字和底色留得夠', () {
    double l(Color c) => AppLayers.lightness(c);
    const tolerance = 0.6;
    for (final contrast in AppContrast.values) {
      final k = contrast.factor;
      for (final ui in AppStyle.values) {
        for (final text in [ui, AppStyle.plain, AppStyle.bamboo]) {
          for (final (brightness, pureBlack) in const [
            (Brightness.light, false),
            (Brightness.dark, false),
            (Brightness.dark, true),
          ]) {
            final reason =
                '${contrast.label}・介面${ui.label}・正文${text.label}・'
                '${brightness.name}・純黑 $pureBlack';
            final dark = brightness == Brightness.dark;
            final base = ui
                .paletteFor(
                  brightness,
                  AppAccent.defaultAccent,
                  pureBlack: pureBlack,
                )
                .withText(
                  text.paletteFor(
                    brightness,
                    AppAccent.defaultAccent,
                    pureBlack: pureBlack,
                  ),
                );
            final palette = base.withContrast(k);
            final menu = ReaderMenuStyle.fromPalette(palette);
            expect(palette.contrast, k, reason: reason);
            expect(palette.text, base.text, reason: '$reason：字色不動');
            expect(
              palette.readerBackground,
              base.readerBackground,
              reason: reason,
            );
            expect(
              l(palette.surface) - l(palette.background),
              // 原始配色寫死的色碼已和規則差半階以內，倍數照它乘。
              closeTo((l(base.surface) - l(base.background)) * k, tolerance),
              reason: '$reason：頁面到卡片',
            );
            if (dark) {
              expect(
                l(palette.bar) - l(palette.surface),
                closeTo((l(base.bar) - l(base.surface)) * k, tolerance),
                reason: '$reason：玻璃比卡片亮',
              );
            }
            if (base.fixedMenu != null) {
              expect(
                palette.readerMenu,
                base.readerMenu,
                reason: '$reason：定色的選單不隨對比移動',
              );
              expect(menu.background, base.readerMenu.withValues(alpha: 0.96));
            }
            // 選單和紙：照倍數拉開，只在字的距離到底時停下，仍至少有「低」的差距。
            final menuGap = dark
                ? l(palette.readerMenu) - l(palette.readerBackground)
                : l(palette.readerBackground) - l(palette.readerMenu);
            final target = AppLayers.readerMenuGap(brightness) * k;
            if (base.fixedMenu == null) {
              expect(
                menuGap,
                lessThanOrEqualTo(target + tolerance),
                reason: reason,
              );
              expect(
                menuGap,
                greaterThanOrEqualTo(
                  AppLayers.readerMenuGap(brightness) * AppContrast.low.factor -
                      tolerance,
                ),
                reason: '$reason：選單和紙分得開',
              );
            }
            final textOnMenu = (l(menu.foreground) - l(palette.readerMenu))
                .abs();
            if (base.fixedMenu == null && menuGap < target - tolerance) {
              expect(
                textOnMenu,
                closeTo(
                  AppLayers.minTextGap +
                      (dark ? AppLayers.floatGapDark * k : 0),
                  tolerance,
                ),
                reason: '$reason：選單停在字的距離到底時',
              );
            }
            for (final (name, ink, ground, min) in [
              (
                '選單上的字',
                menu.foreground,
                palette.readerMenu,
                AppLayers.minTextGap,
              ),
              (
                '面板卡片上的字',
                menu.foreground,
                menu.backgroundElevated,
                AppLayers.minTextGap,
              ),
              ('卡片上的字', palette.text, palette.surface, AppLayers.minTextGap),
              // 次要文字：標準時最少 35，各段不低於 30。
              ('選單上的次要文字', menu.mutedForeground, palette.readerMenu, 30.0),
              (
                '面板卡片上的次要文字',
                menu.mutedForeground,
                menu.backgroundElevated,
                30.0,
              ),
              ('卡片上的次要文字', palette.textMuted, palette.surface, 30.0),
            ]) {
              expect(
                (l(ink) - l(ground)).abs(),
                greaterThanOrEqualTo(min - tolerance),
                reason: '$reason：$name',
              );
            }
          }
        }
      }
    }
  });

  test('buildAppTheme 帶正文風格時掛上組合後的配色', () {
    final theme = buildAppTheme(
      AppStyle.paper,
      Brightness.light,
      textStyle: AppStyle.plain,
    );
    final palette = StylePalette.ofTheme(theme);
    expect(palette.readerBackground, AppStyle.plain.light.readerBackground);
    expect(palette.background, AppStyle.paper.light.background);
    expect(theme.scaffoldBackgroundColor, AppStyle.paper.light.background);
  });

  group('夜間正文配色', () {
    test('只多在深色的正文風格，淺色與介面風格維持六種', () {
      expect(AppStyle.values, hasLength(6));
      expect(ReaderTextStyle.choicesFor(Brightness.light), AppStyle.values);
      expect(ReaderTextStyle.choicesFor(Brightness.dark), [
        ...AppStyle.values,
        ...NightTextStyle.values,
      ]);
      for (final style in NightTextStyle.values) {
        expect(
          AppStyle.values.map((s) => s.name),
          isNot(contains(style.name)),
          reason: '同一個鍵存兩種名稱，不能撞名',
        );
      }
    });

    test('純黑開或關都是純黑紙；頁首頁尾看得清楚、比正文暗；介面不動，選單照紙拉開', () {
      double l(Color c) => AppLayers.lightness(c);
      const black = Color(0xFF000000);
      for (final night in NightTextStyle.values) {
        for (final ui in AppStyle.values) {
          for (final pureBlack in [true, false]) {
            for (final contrast in AppContrast.values) {
              ThemeData build(ReaderTextStyle? text) => buildAppTheme(
                ui,
                Brightness.dark,
                textStyle: text,
                pureBlack: pureBlack,
                contrast: contrast,
              );
              final theme = build(night);
              final palette = StylePalette.ofTheme(theme);
              final base = StylePalette.ofTheme(build(null));
              final reason =
                  '${night.label}・介面${ui.label}・純黑 $pureBlack・'
                  '${contrast.label}';
              expect(palette.readerBackground, black, reason: reason);
              expect(palette.readerText, night.text, reason: reason);
              expect(
                AppLayers.contrastRatio(palette.readerText, black),
                greaterThanOrEqualTo(7),
                reason: reason,
              );
              expect(
                AppLayers.contrastRatio(palette.readerInfo, black),
                greaterThanOrEqualTo(4.5),
                reason: reason,
              );
              expect(
                l(palette.readerInfo),
                lessThan(l(palette.readerText)),
                reason: reason,
              );
              expect(palette.background, base.background, reason: reason);
              expect(palette.surface, base.surface, reason: reason);
              expect(palette.bar, base.bar, reason: reason);
              expect(palette.text, base.text, reason: reason);
              expect(palette.textMuted, base.textMuted, reason: reason);
              expect(palette.primary, base.primary, reason: reason);
              expect(theme.colorScheme, build(null).colorScheme);
              expect(
                palette.readerMenu,
                StylePalette.ofTheme(build(AppStyle.plain)).readerMenu,
                reason: '$reason：選單和其他純黑紙上的一樣',
              );
            }
          }
        }
      }
    });
  });

  group('正文底色的深淺', () {
    test('六種風格照設定的深淺原樣疊，不調淡', () {
      for (final style in AppStyle.values) {
        for (final brightness in Brightness.values) {
          final palette = style.paletteFor(brightness, AppAccent.theme);
          for (final color in ReaderHighlightColor.values) {
            expect(
              palette.highlightFill(color.resolve(palette), 0.5),
              color.resolve(palette).withValues(alpha: 0.5),
              reason: '${style.label} ${color.label}',
            );
          }
        }
      }
    });

    test('夜間正文配色：每一色調到最深字都讀得清楚，拉桿每一段都有差，念到標註的句子也不糊掉', () {
      for (final night in NightTextStyle.values) {
        final palette = AppStyle.kraft
            .paletteFor(Brightness.dark, AppAccent.theme, pureBlack: true)
            .withText(night.paletteFor(Brightness.dark, AppAccent.theme));
        final paper = palette.readerBackground;
        double contrastOn(Color ground) =>
            AppLayers.contrastRatio(palette.readerText, ground);
        for (final color in ReaderHighlightColor.values) {
          final reason = '${night.label}・${color.label}';
          Color fill(double strength) =>
              palette.highlightFill(color.resolve(palette), strength);
          expect(
            contrastOn(
              Color.alphaBlend(fill(ReaderHighlightStrength.max), paper),
            ),
            greaterThanOrEqualTo(3.98),
            reason: reason,
          );
          var last = 0.0;
          for (final strength in [0.06, 0.2, 0.35, 0.5, 0.6]) {
            expect(fill(strength).a, greaterThan(last), reason: reason);
            last = fill(strength).a;
          }
          final reading = Color.alphaBlend(
            fill(ReaderHighlightStrength.defaultValue),
            paper,
          );
          expect(
            AppLayers.lightness(reading),
            greaterThan(8),
            reason: '$reason：調淡後仍看得出念到哪一句',
          );
          for (final mark in HighlightColor.values) {
            final marked = Color.alphaBlend(
              palette.highlightFill(
                mark.value,
                HighlightMarksPainter.fillAlpha,
              ),
              paper,
            );
            expect(
              contrastOn(
                Color.alphaBlend(
                  fill(ReaderHighlightStrength.defaultValue),
                  marked,
                ),
              ),
              greaterThanOrEqualTo(3),
              reason: '$reason 疊在 ${mark.name} 標註上',
            );
          }
        }
      }
    });
  });

  group('ThemeSettingsProvider', () {
    tearDown(() => GetIt.instance.reset());

    Future<SharedPreferences> register(Map<String, Object> values) async {
      SharedPreferences.setMockInitialValues(values);
      final prefs = await SharedPreferences.getInstance();
      GetIt.instance.registerSingleton<SharedPreferences>(prefs);
      return prefs;
    }

    test('預設淺色牛皮、深色素色、純黑開著', () async {
      await register(<String, Object>{});
      final provider = ThemeSettingsProvider();
      expect(provider.lightStyle, AppStyle.kraft);
      expect(provider.darkStyle, AppStyle.plain);
      expect(provider.pureBlack, isTrue);
    });

    test('淺色與深色各自保存，改一邊不動另一邊', () async {
      final prefs = await register(<String, Object>{});
      final provider = ThemeSettingsProvider();
      provider.setStyle(Brightness.light, AppStyle.bamboo);
      expect(provider.darkStyle, AppStyle.plain);
      provider.setStyle(Brightness.dark, AppStyle.tea);
      expect(provider.lightStyle, AppStyle.bamboo);
      provider.setPureBlack(false);

      expect(prefs.getString(PreferKey.lightStyle), AppStyle.bamboo.name);
      expect(prefs.getString(PreferKey.darkStyle), AppStyle.tea.name);
      expect(prefs.getBool(PreferKey.pureBlack), isFalse);
      final reopened = ThemeSettingsProvider();
      expect(reopened.lightStyle, AppStyle.bamboo);
      expect(reopened.darkStyle, AppStyle.tea);
      expect(reopened.pureBlack, isFalse);
    });

    test('正文沒選過時跟介面風格；選過就分開，淺色、深色各自保存', () async {
      final prefs = await register(<String, Object>{});
      final provider = ThemeSettingsProvider();
      expect(provider.textStyleFor(Brightness.light), AppStyle.kraft);
      provider.setStyle(Brightness.light, AppStyle.tea);
      expect(
        provider.textStyleFor(Brightness.light),
        AppStyle.tea,
        reason: '沒選過正文時跟著介面風格換',
      );

      provider.setTextStyle(Brightness.light, AppStyle.plain);
      provider.setStyle(Brightness.light, AppStyle.bamboo);
      expect(provider.textStyleFor(Brightness.light), AppStyle.plain);
      expect(provider.textStyleFor(Brightness.dark), AppStyle.plain);
      expect(provider.darkTextStyle, isNull, reason: '深色的正文沒選過');
      expect(prefs.getString(PreferKey.lightTextStyle), AppStyle.plain.name);
      expect(prefs.containsKey(PreferKey.darkTextStyle), isFalse);
      expect(
        provider.paletteFor(Brightness.light).readerBackground,
        AppStyle.plain.light.readerBackground,
      );
      expect(
        provider.paletteFor(Brightness.light).background,
        AppStyle.bamboo.light.background,
      );

      final reopened = ThemeSettingsProvider();
      expect(reopened.lightTextStyle, AppStyle.plain);
      expect(reopened.darkTextStyle, isNull);
    });

    test('夜間正文配色只存深色那邊：重開還在，淺色的正文與介面風格不動', () async {
      final prefs = await register(<String, Object>{});
      final provider = ThemeSettingsProvider();
      final light = provider.paletteFor(Brightness.light);
      provider.setTextStyle(Brightness.dark, NightTextStyle.midnight);
      expect(prefs.getString(PreferKey.darkTextStyle), 'midnight');
      expect(provider.paletteFor(Brightness.light), light);
      expect(provider.lightTextStyle, isNull);
      expect(provider.darkStyle, AppStyle.plain);

      final reopened = ThemeSettingsProvider();
      expect(reopened.darkTextStyle, NightTextStyle.midnight);
      expect(
        reopened.paletteFor(Brightness.dark).readerText,
        NightTextStyle.midnight.text,
      );
    });

    test('這個深淺沒有的、認不得的正文風格跟介面風格，存著的名稱不動', () async {
      final prefs = await register(<String, Object>{
        PreferKey.lightTextStyle: 'candle',
        PreferKey.darkTextStyle: 'aurora',
      });
      final provider = ThemeSettingsProvider();
      for (final brightness in Brightness.values) {
        expect(
          provider.textStyleFor(brightness),
          provider.styleFor(brightness),
        );
        provider.paletteFor(brightness);
      }
      // 別台較新的版本選的，這台原樣送回，不把那邊的選擇洗掉。
      final records = await SettingsSync(prefs: prefs).local();
      expect(records[PreferKey.lightTextStyle]!.data['v'], 'candle');
      expect(records[PreferKey.darkTextStyle]!.data['v'], 'aurora');
    });

    test('另一台選的夜間正文配色同步過來，馬上換上', () async {
      final other = await SettingsSync(
        prefs: await register(<String, Object>{
          PreferKey.darkTextStyle: 'candle',
        }),
      ).local();
      await GetIt.instance.reset();

      final prefs = await register(<String, Object>{});
      final provider = ThemeSettingsProvider();
      addTearDown(provider.dispose);
      expect(provider.darkTextStyle, isNull);
      await SettingsSync(prefs: prefs).apply(other);
      expect(provider.darkTextStyle, NightTextStyle.candle);
    });

    test('整晚慢慢變預設關閉，手動重選同色當晚優先，換書跨年仍保留，只有開關和原風格跟著同步', () async {
      final prefs = await register({PreferKey.darkTextStyle: 'kraft'});
      final theme = ThemeSettingsProvider();
      addTearDown(theme.dispose);
      expect(theme.eveningText, isFalse);
      theme.setEveningText(true);
      final now = DateTime.utc(2026, 12, 31, 23, 58);
      theme.setTextStyle(Brightness.light, AppStyle.plain, now: now);
      expect(theme.manualTextNight, isNull);
      theme.setTextStyle(Brightness.dark, AppStyle.kraft, now: now);
      final reopened = ThemeSettingsProvider();
      addTearDown(reopened.dispose);
      expect(reopened.eveningText, isTrue);
      final palette = reopened.paletteFor(Brightness.dark);
      expect(palette.readerText, AppStyle.kraft.dark.readerText);
      Color? at(DateTime time) => EveningText.colorAt(
        time,
        palette,
        manualNight: reopened.manualTextNight,
      );
      expect(at(now), isNull);
      expect(at(DateTime.utc(2027, 1, 1, 1, 30)), isNull);
      expect(at(DateTime.utc(2027, 1, 1, 20)), AppStyle.plain.dark.readerText);
      final sync = SettingsSync(prefs: prefs);
      final saved = await sync.local();
      expect(saved[PreferKey.eveningText]!.data['v'], isTrue);
      expect(saved[PreferKey.darkTextStyle]!.data['v'], 'kraft');
      expect(saved.containsKey(PreferKey.manualTextNight), isFalse);
      reopened.setEveningText(false);
      expect(reopened.manualTextNight, isNull);
      await sync.apply(saved);
      expect(reopened.eveningText, isTrue);
      expect(at(now), isNotNull);
    });

    test('正文風格與對比跟著設定同步', () {
      expect(SettingsSync.keys, contains(PreferKey.lightTextStyle));
      expect(SettingsSync.keys, contains(PreferKey.darkTextStyle));
      expect(SettingsSync.keys, contains(PreferKey.layerContrast));
    });

    test('對比預設標準，存了就讀回，淺色、深色的配色一起換', () async {
      final prefs = await register(<String, Object>{});
      final provider = ThemeSettingsProvider();
      expect(provider.contrast, AppContrast.standard);
      final standard = provider.paletteFor(Brightness.dark);
      expect(standard.contrast, 1);

      provider.setContrast(AppContrast.higher);
      expect(prefs.getString(PreferKey.layerContrast), AppContrast.higher.name);
      expect(provider.paletteFor(Brightness.dark).contrast, 1.5);
      expect(provider.paletteFor(Brightness.light).contrast, 1.5);
      expect(
        AppLayers.lightness(provider.paletteFor(Brightness.dark).surface),
        greaterThan(AppLayers.lightness(standard.surface)),
        reason: '深色調高往亮',
      );
      expect(ThemeSettingsProvider().contrast, AppContrast.higher);
    });

    test('淺深共用一個風格時選的，升級後兩邊都沿用，舊的鍵刪掉', () async {
      final prefs = await register(<String, Object>{
        PreferKey.sharedStyle: AppStyle.tea.name,
      });
      final provider = ThemeSettingsProvider();
      expect(provider.lightStyle, AppStyle.tea);
      expect(provider.darkStyle, AppStyle.tea);
      expect(prefs.containsKey(PreferKey.sharedStyle), isFalse);
      expect(prefs.getString(PreferKey.darkStyle), AppStyle.tea.name);
    });

    test('還原舊版備份帶回共用的風格時，以備份為準蓋過兩邊', () async {
      await register(<String, Object>{
        PreferKey.lightStyle: AppStyle.kraft.name,
        PreferKey.darkStyle: AppStyle.plain.name,
        PreferKey.sharedStyle: AppStyle.bamboo.name,
      });
      final provider = ThemeSettingsProvider();
      expect(provider.lightStyle, AppStyle.bamboo);
      expect(provider.darkStyle, AppStyle.bamboo);
    });

    test('認不得的風格（含拿掉的）回到預設', () async {
      await register(<String, Object>{
        PreferKey.lightStyle: 'rainbow',
        PreferKey.darkStyle: 'frost',
      });
      final provider = ThemeSettingsProvider();
      expect(provider.lightStyle, ThemeSettingsProvider.defaultLightStyle);
      expect(provider.darkStyle, ThemeSettingsProvider.defaultDarkStyle);
    });

    test('強調色預設茶金，保存後重新開啟仍是同一個', () async {
      final prefs = await register(<String, Object>{});
      final provider = ThemeSettingsProvider();
      expect(provider.accent, AppAccent.tea);

      provider.setAccent(AppAccent.bamboo);
      expect(prefs.getString(PreferKey.appAccent), AppAccent.bamboo.name);
      expect(ThemeSettingsProvider().accent, AppAccent.bamboo);
    });

    test('無法辨識的強調色回到預設', () async {
      await register(<String, Object>{PreferKey.appAccent: 'rainbow'});
      expect(ThemeSettingsProvider().accent, AppAccent.defaultAccent);
    });
  });

  test('CIELAB 換算：純紅是 L 53.2、C 104.6、色相 40 度', () {
    // 獨立的參考值（sRGB、D65），不靠 lch() 自己算。
    final red = AppLayers.lch(const Color(0xFFFF0000));
    expect(red.l, closeTo(53.24, 0.1));
    expect(red.c, closeTo(104.55, 0.3));
    expect(red.h, closeTo(40.0, 0.3));
    expect(red.l, closeTo(AppLayers.lightness(const Color(0xFFFF0000)), 0.01));
  });
}

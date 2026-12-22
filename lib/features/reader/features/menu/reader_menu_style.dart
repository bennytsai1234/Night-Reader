import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_layers.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';
import 'package:night_reader/shared/widgets/popups/popup_routes.dart';

/// 閱讀選單（上下選單、目錄、閱讀器內面板）的配色，取自目前風格。
class ReaderMenuStyle {
  final Brightness brightness;
  final Color background;
  final Color backgroundElevated;
  final Color foreground;
  final Color mutedForeground;
  final Color outline;

  /// 面板裡分組卡片上的分隔線；[outline] 是直接畫在選單底上的列（目錄）用的。
  /// 兩者和底色的深淺差都照 App 的分隔線和卡片的差距。
  final Color cardOutline;
  final Color accent;
  final Color onAccent;
  final Color accentMuted;

  /// 目錄面板背後的遮罩。比 App 的遮罩重：淺色的面板比紙暗，壓淺了面板和
  /// 露出的那一條正文分不開。
  final Color scrim;

  const ReaderMenuStyle({
    required this.brightness,
    required this.background,
    required this.backgroundElevated,
    required this.foreground,
    required this.mutedForeground,
    required this.outline,
    required this.cardOutline,
    required this.accent,
    required this.onAccent,
    required this.accentMuted,
    required this.scrim,
  });

  factory ReaderMenuStyle.of(BuildContext context) =>
      ReaderMenuStyle.fromPalette(StylePalette.of(context));

  /// 閱讀選單那一層的主題，照外層的主題 [base] 算（[toSheetTheme]）；給
  /// [DerivedTheme]，系統切換深淺時跟著換。
  static ThemeData menuThemeOf(ThemeData base) =>
      ReaderMenuStyle.fromPalette(StylePalette.ofTheme(base))
          .toSheetTheme(base);

  /// 裡面是分組卡片的閱讀器面板用的 [menuThemeOf]（`cards: true`）。
  static ThemeData cardsMenuThemeOf(ThemeData base) =>
      ReaderMenuStyle.fromPalette(StylePalette.ofTheme(base))
          .toSheetTheme(base, cards: true);

  /// 直接放在紙上的失敗畫面用的主題：字照正文的顏色，動作方塊和選單的圓鈕
  /// 同一階，深淺每種紙上都分得出來。
  static ThemeData paperThemeOf(ThemeData base) {
    final palette = StylePalette.ofTheme(base);
    final style = ReaderMenuStyle.fromPalette(palette);
    final theme = style.toSheetTheme(base);
    final text = palette.readerText;
    return theme.copyWith(
      colorScheme: theme.colorScheme.copyWith(
        onSurface: text,
        onSurfaceVariant: text.withValues(alpha: 0.72),
      ),
      extensions: [
        for (final extension in theme.extensions.values)
          extension is AppChrome
              ? extension.copyWith(
                  groupedSurface: style.background.withValues(alpha: 1),
                )
              : extension,
      ],
    );
  }

  factory ReaderMenuStyle.fromPalette(StylePalette palette) {
    // 牛皮、紙墨淺色用共用的定色：選單底、面板卡片、字、次要文字與分隔線
    // 都取 [FixedMenuColors]，不照紙推算；次要文字與分隔線仍照 App 的規則
    // 對著這一組的卡片調。
    final fixed = palette.fixedMenu;
    final menu = palette.readerMenu;
    final background = menu.withValues(alpha: 0.96);
    final foreground = fixed?.text ?? palette.text;
    final surface = fixed?.card ?? palette.surface;
    // 面板裡的卡片照分層：淺色的面板比紙暗，卡片往紙的顏色亮回一階（到
    // 紙色就停）；深色的面板比紙亮，卡片再亮一階。
    final card = fixed != null
        ? fixed.card
        : palette.brightness == Brightness.light
        ? AppLayers.step(
            palette.readerMenu,
            palette.readerBackground,
            AppLayers.cardGapLight * palette.contrast,
          )
        : AppLayers.step(
            palette.readerMenu,
            foreground,
            AppLayers.floatGapDark * palette.contrast,
          );
    final lineGap =
        (AppLayers.lightness(fixed?.border ?? palette.border) -
                AppLayers.lightness(surface))
            .abs();
    return ReaderMenuStyle(
      brightness: palette.brightness,
      background: background,
      backgroundElevated: card,
      foreground: foreground,
      // 次要文字是照卡片調的；閱讀選單淺色比卡片暗，跟著加深。
      mutedForeground: AppLayers.keepGap(
        fixed?.textMuted ?? palette.textMuted,
        foreground,
        from: surface,
        to: menu,
      ),
      outline: AppLayers.step(menu, foreground, lineGap),
      cardOutline: AppLayers.step(card, foreground, lineGap),
      accent: palette.primary,
      onAccent: palette.onPrimary,
      accentMuted: palette.primary.withValues(alpha: 0.18),
      scrim: Colors.black54,
    );
  }

  /// 浮動玻璃選單（上下膠囊、圓形按鈕）的色調：選單底色套上使用者所選
  /// 玻璃強度的不透明度，背後的正文經模糊後只透出色塊。
  Color glassTintOf(BuildContext context) {
    return background.withValues(
      alpha: AppChrome.of(context).glassStrength
          .opacity(dark: brightness == Brightness.dark),
    );
  }

  /// 閱讀器內設定面板（排版、進階、朗讀）使用的主題：
  /// 以選單配色覆寫 App 主題，讓面板與上下選單屬於同一個視覺區域。
  /// 玻璃與分組元件的衍生色（[AppChrome]）也改由選單配色推導，
  /// 不沿用 App 主題掛載的擴充。
  ///
  /// [cards]：裡面是分組卡片的面板給 true，分隔線照卡片算（[cardOutline]）；
  /// 列直接畫在面板底上的（目錄、上下選單）照 [outline]。
  ThemeData toSheetTheme(ThemeData base, {bool cards = false}) {
    final surface = background.withValues(alpha: 1);
    final elevated = Color.alphaBlend(backgroundElevated, surface);
    final accentContainer = Color.alphaBlend(accentMuted, surface);
    final strongOutline = Color.alphaBlend(
      foreground.withValues(alpha: 0.32),
      surface,
    );
    final colorScheme = base.colorScheme.copyWith(
      brightness: brightness,
      primary: accent,
      onPrimary: onAccent,
      primaryContainer: accentContainer,
      onPrimaryContainer: foreground,
      secondaryContainer: accentContainer,
      onSecondaryContainer: foreground,
      surface: surface,
      onSurface: foreground,
      onSurfaceVariant: mutedForeground,
      surfaceContainerLowest: surface,
      surfaceContainerLow: surface,
      surfaceContainer: elevated,
      surfaceContainerHigh: elevated,
      surfaceContainerHighest: elevated,
      outline: strongOutline,
      outlineVariant: outline,
    );
    return base.copyWith(
      colorScheme: colorScheme,
      canvasColor: surface,
      dividerColor: outline,
      iconTheme: base.iconTheme.copyWith(color: foreground),
      textTheme: base.textTheme.apply(
        bodyColor: foreground,
        displayColor: foreground,
      ),
      bottomSheetTheme: base.bottomSheetTheme.copyWith(
        backgroundColor: surface,
        modalBackgroundColor: surface,
      ),
      dialogTheme: base.dialogTheme.copyWith(backgroundColor: elevated),
      extensions: [
        for (final extension in base.extensions.values)
          if (extension is! AppChrome) extension,
        AppChrome.derive(
          brightness: brightness,
          primary: accent,
          background: surface,
          // 分組卡片用浮層色，才能與面板底色區隔。
          surface: elevated,
          bar: surface,
          textPrimary: foreground,
          textSecondary: mutedForeground,
          border: cards ? cardOutline : outline,
          noticeTone: StylePalette.ofTheme(base).noticeTones?.menu,
          contrast: StylePalette.ofTheme(base).contrast,
          glassStrength:
              base.extension<AppChrome>()?.glassStrength ??
              GlassStrength.unspecified,
        ),
      ],
    );
  }
}

/// 閱讀器、漫畫閱讀器的底部提示配色，包在頁面的 [Scaffold] 外面。淺色浮在
/// 紙上時比實際的紙暗一階（同閱讀選單和紙的差距乘對比），字色照閱讀選單：
/// 一般風格和閱讀選單同色；紙墨淺色的選單是不照紙推算的定色，提示改把紙往
/// 字色暗一階，換正文風格也分得出來。目錄或上下選單在畫面上（[menus] 有一個
/// 是 true）時，比選單和紙裡較暗的那一個再暗一階。牛皮淺色用定好的暖棕
/// （[StylePalette.noticeTones]）。深色照 App 的提示。
class ReaderNoticeSurface extends StatelessWidget {
  const ReaderNoticeSurface({
    super.key,
    required this.menus,
    required this.child,
  });

  final List<ValueListenable<bool>> menus;
  final Widget child;

  /// 牛皮淺色的提示浮在紙上時和紙至少差多少明度；差不到就換下一個暖棕。
  static const double minToneGap = 6.5;

  static NoticeColors? colorsOf(ThemeData theme, {required bool overMenu}) {
    final palette = StylePalette.ofTheme(theme);
    if (palette.brightness == Brightness.dark) return null;
    double l(Color color) => AppLayers.lightness(color);
    final gap = AppLayers.readerMenuGap(Brightness.light) * palette.contrast;
    final paper = l(palette.readerBackground);
    final foreground = palette.fixedMenu?.text ?? palette.text;
    if (palette.noticeTones case final tones?) {
      // 牛皮紙上用和選單同色的淺米；正文換成別的風格、和紙太接近時改用
      // 深一點的。
      final background = overMenu
          ? tones.menu
          : [tones.paper, tones.page].firstWhere(
              (tone) => (l(tone) - paper).abs() >= minToneGap,
              orElse: () => tones.menu,
            );
      return (
        background: background,
        foreground: foreground,
        action: AppLayers.noticeAction(palette.primary, foreground, background),
      );
    }
    if (overMenu) {
      final menu = palette.readerMenu;
      // 選單比紙亮（定色配上較暗的紙）時多暗一些，也和露出的紙分得開。
      return (
        background: AppLayers.step(
          menu,
          foreground,
          gap + math.max(0, l(menu) - paper),
        ),
        foreground: foreground,
        action: palette.primary,
      );
    }
    return (
      background: palette.fixedMenu == null
          ? palette.readerMenu
          // 定色不照紙推算，提示改照 App 提示對頁面的算法：紙往字色暗一階。
          : AppLayers.step(palette.readerBackground, foreground, gap),
      foreground: foreground,
      action: palette.primary,
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge(menus),
    child: child,
    builder: (context, child) => NoticeSurface(
      colors: colorsOf(
        Theme.of(context),
        overMenu: menus.any((menu) => menu.value),
      ),
      child: child!,
    ),
  );
}

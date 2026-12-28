import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'app_layers.dart';
import 'app_tokens.dart';

// 高亮色以使用者設定的深淺（不透明度）疊在正文上，取鮮明的螢光筆色，
// 淺色與深色共用。
const _amber = Color(0xFFFFC857);
const _citron = Color(0xFFE8C547);
const _apricot = Color(0xFFF5A742);

/// 夜間正文配色用的高亮：字比六種風格暗，螢光筆色疊上去會比字還亮。
const _copper = Color(0xFFA87434);

const _black = Color(0xFF000000);

/// 正文風格：閱讀紙、正文字、頁首頁尾與高亮的配色從哪裡來。六種外觀風格
/// （[AppStyle]）淺色、深色都能選，深色另有 [NightTextStyle]。
abstract interface class ReaderTextStyle implements Enum {
  String get label;

  /// 這個深淺的配色；只有正文的欄位會用到（[StylePalette.withText]）。
  StylePalette paletteFor(
    Brightness brightness,
    AppAccent accent, {
    bool pureBlack = false,
  });

  /// 這個深淺選得到的正文風格，照色票的順序。
  static List<ReaderTextStyle> choicesFor(Brightness brightness) => [
    ...AppStyle.values,
    if (brightness == Brightness.dark) ...NightTextStyle.values,
  ];

  /// 讀回保存的名稱；沒存過、認不得（例如較新的版本才有的）或這個深淺
  /// 選不到的是 null，跟介面風格。
  static ReaderTextStyle? fromStorage(String? value, Brightness brightness) =>
      choicesFor(brightness).where((style) => style.name == value).firstOrNull;
}

/// 只給深色正文選的配色：純黑紙配暖黃字，字比六種風格暗。沒有自己的介面
/// 配色，不在介面風格裡；紙本來就是純黑，不受「深色用純黑」影響。
enum NightTextStyle implements ReaderTextStyle {
  candle('燭光', text: Color(0xFFC2A671), info: Color(0xFF8F7A52)),
  midnight('深夜', text: Color(0xFFB0925A), info: Color(0xFF8C7145));

  const NightTextStyle(this.label, {required this.text, required this.info});

  @override
  final String label;

  /// 正文字色。
  final Color text;

  /// 頁首頁尾資訊的字色，比正文暗、對紙至少 4.5:1。
  final Color info;

  @override
  StylePalette paletteFor(
    Brightness brightness,
    AppAccent accent, {
    bool pureBlack = false,
  }) {
    assert(brightness == Brightness.dark, '夜間正文配色只有深色');
    return AppStyle.plain
        .paletteFor(Brightness.dark, accent, pureBlack: pureBlack)
        .copyWith(
          readerBackground: _black,
          readerText: text,
          readerInfo: info,
          highlight: _copper,
          highlightContrast: () => 4,
        );
  }
}

/// 外觀風格：一套 App 介面、閱讀選單與閱讀正文的配色，各有淺色與深色。
/// 使用者替淺色、深色各選一個介面風格（App 與閱讀選單），正文（紙與字）
/// 可以另選一個（[ReaderTextStyle]），沒選時跟介面風格
/// （[StylePalette.withText]）；再選強調色（[AppAccent]）與深色要不要純黑，
/// 不個別調色。
enum AppStyle implements ReaderTextStyle {
  plain(
    '素色',
    light: StylePalette(
      brightness: Brightness.light,
      background: Color(0xFFDDDDDD),
      surface: Color(0xFFFFFFFF),
      bar: Color(0xFFFFFFFF),
      text: Color(0xFF111111),
      textMuted: Color(0xFF6B6B6B),
      border: Color(0xFFDADADA),
      primary: Color(0xFF333333),
      secondary: Color(0xFF8E8E93),
      readerBackground: Color(0xFFFFFFFF),
      readerMenu: Color(0xFFDDDDDD),
      readerText: Color(0xFF1A1A1A),
      readerInfo: Color(0xFF636363),
      highlight: _amber,
    ),
    dark: StylePalette(
      brightness: Brightness.dark,
      background: _black,
      surface: Color(0xFF262626),
      bar: Color(0xFF323232),
      text: Color(0xFFEDEDED),
      textMuted: Color(0xFF999999),
      border: Color(0xFF363636),
      primary: Color(0xFFD6D6D6),
      secondary: Color(0xFF8E8E93),
      readerBackground: _black,
      readerMenu: Color(0xFF404040),
      readerText: Color(0xFFC4C4C4),
      readerInfo: Color(0xFF808080),
      highlight: _amber,
    ),
  ),
  paper(
    '紙墨',
    light: StylePalette(
      brightness: Brightness.light,
      background: Color(0xFFDFD9CB),
      surface: Color(0xFFFFFFFF),
      bar: Color(0xFFFFFFFF),
      text: AppPalette.ink700,
      textMuted: AppPalette.ink300,
      border: AppPalette.paper400,
      primary: AppPalette.cinnabar,
      secondary: AppPalette.gold,
      readerBackground: AppPalette.paper100,
      readerMenu: FixedMenuColors.menuBackground,
      readerText: Color(0xFF2A241C),
      readerInfo: Color(0xFF6D675E),
      highlight: _amber,
      fixedMenu: FixedMenuColors.warm,
      brightnessColors: (
        reached: FixedMenuColors.menuBackground,
        unreached: Color(0xFFD8D3C8),
      ),
    ),
    dark: StylePalette(
      brightness: Brightness.dark,
      background: AppPalette.ink600,
      surface: Color(0xFF3A352F),
      bar: Color(0xFF47433B),
      text: AppPalette.ink50,
      textMuted: Color(0xFFA19A87),
      border: Color(0xFF464239),
      primary: AppPalette.cinnabarDark,
      secondary: AppPalette.gold,
      readerBackground: Color(0xFF14110D),
      readerMenu: Color(0xFF504B42),
      readerText: Color(0xFFCFC6B2),
      readerInfo: Color(0xFF938C7D),
      highlight: _amber,
    ),
  ),
  tea(
    '茶褐',
    light: StylePalette(
      brightness: Brightness.light,
      background: Color(0xFFD8CCB1),
      surface: Color(0xFFF6EEDD),
      bar: Color(0xFFF6EEDD),
      text: Color(0xFF2C2014),
      textMuted: Color(0xFF6B5840),
      border: Color(0xFFD2C2A2),
      primary: Color(0xFF7E5124),
      secondary: AppPalette.gold,
      readerBackground: Color(0xFFF0E4CA),
      readerMenu: Color(0xFFCFC2AB),
      readerText: Color(0xFF33241A),
      readerInfo: Color(0xFF6A5945),
      highlight: _apricot,
    ),
    dark: StylePalette(
      brightness: Brightness.dark,
      background: Color(0xFF1B140D),
      surface: Color(0xFF3B3329),
      bar: Color(0xFF494135),
      text: Color(0xFFEDDFC5),
      textMuted: Color(0xFFAE9D7F),
      border: Color(0xFF474034),
      primary: Color(0xFFD9A66B),
      secondary: AppPalette.teaDark,
      readerBackground: Color(0xFF18120B),
      readerMenu: Color(0xFF574C3A),
      readerText: Color(0xFFCDB892),
      readerInfo: Color(0xFF938367),
      highlight: _apricot,
    ),
  ),

  /// 閱讀紙與字取自 Legado 內建的「预设2」；深色是 Legado 的灰底，這裡
  /// 換成和茶褐同一類的近黑暖底。
  kraft(
    '牛皮',
    light: StylePalette(
      brightness: Brightness.light,
      background: Color(0xFFF6E5C8),
      surface: Color(0xFFFCF3E6),
      bar: Color(0xFFFDF1DC),
      text: Color(0xFF22150A),
      textMuted: Color(0xFF6B5230),
      border: Color(0xFFECE2D1),
      primary: Color(0xFF7A5230),
      secondary: AppPalette.gold,
      readerBackground: Color(0xFFDDC090),
      readerMenu: FixedMenuColors.menuBackground,
      readerText: Color(0xFF3E3422),
      readerInfo: Color(0xFF55462D),
      highlight: _apricot,
      selectedPill: Color(0xFFDEBC8F),
      progressTrack: Color(0xFFE8D5B4),
      fixedMenu: FixedMenuColors.warm,
      brightnessColors: (reached: FixedMenuColors.menuCard, unreached: null),
      noticeTones: (
        page: Color(0xFFE8CDA8),
        paper: FixedMenuColors.menuBackground,
        menu: Color(0xFFCBA876),
      ),
    ),
    dark: StylePalette(
      brightness: Brightness.dark,
      background: Color(0xFF1A140B),
      surface: Color(0xFF3B3426),
      bar: Color(0xFF494232),
      text: Color(0xFFEEDDBA),
      textMuted: Color(0xFFAE9C78),
      border: Color(0xFF4B4434),
      primary: Color(0xFFDDA55C),
      secondary: AppPalette.teaDark,
      readerBackground: Color(0xFF19130A),
      readerMenu: Color(0xFF594D37),
      readerText: Color(0xFFD6BF91),
      readerInfo: Color(0xFF958262),
      highlight: _apricot,
    ),
  ),
  bamboo(
    '竹青',
    light: StylePalette(
      brightness: Brightness.light,
      background: Color(0xFFD3D8CA),
      surface: Color(0xFFF6F9F0),
      bar: Color(0xFFF6F9F0),
      text: Color(0xFF1C2619),
      textMuted: Color(0xFF5A6854),
      border: Color(0xFFC9D4BC),
      primary: Color(0xFF4A6B45),
      secondary: Color(0xFFA0844A),
      readerBackground: Color(0xFFE4ECD6),
      readerMenu: Color(0xFFC1CAB6),
      readerText: Color(0xFF202D21),
      readerInfo: Color(0xFF56664F),
      highlight: _citron,
    ),
    dark: StylePalette(
      brightness: Brightness.dark,
      background: Color(0xFF101713),
      surface: Color(0xFF2F3730),
      bar: Color(0xFF3C443D),
      text: Color(0xFFDCE8D6),
      textMuted: Color(0xFF94A48E),
      border: Color(0xFF404741),
      primary: Color(0xFF8FB58A),
      secondary: AppPalette.teaDark,
      readerBackground: Color(0xFF0F1D19),
      readerMenu: Color(0xFF475A50),
      readerText: Color(0xFFB9D7C2),
      readerInfo: Color(0xFF839B8C),
      highlight: _citron,
    ),
  ),

  /// 閱讀紙與字照搬 Legado 內建的豆綠閱讀主題：淺色豆綠紙配近黑字，深色
  /// 純黑配灰字。
  bean(
    '豆綠',
    light: StylePalette(
      brightness: Brightness.light,
      background: Color(0xFFC3D7C6),
      surface: Color(0xFFEAF7EC),
      bar: Color(0xFFEAF7EC),
      text: Color(0xFF112016),
      textMuted: Color(0xFF4E6354),
      border: Color(0xFFD3E0D6),
      primary: Color(0xFF2F7445),
      secondary: AppPalette.gold,
      readerBackground: Color(0xFFC0EDC6),
      readerMenu: Color(0xFFA4C9A9),
      readerText: Color(0xFF0B0B0B),
      readerInfo: Color(0xFF4A5A4C),
      highlight: _amber,
    ),
    dark: StylePalette(
      brightness: Brightness.dark,
      background: _black,
      surface: Color(0xFF252625),
      bar: Color(0xFF323332),
      text: Color(0xFFE6EDE7),
      textMuted: Color(0xFF929C94),
      border: Color(0xFF343534),
      primary: Color(0xFF8CC79A),
      secondary: AppPalette.teaDark,
      readerBackground: _black,
      readerMenu: Color(0xFF404040),
      readerText: Color(0xFFADADAD),
      readerInfo: Color(0xFF7A7A7A),
      highlight: _amber,
    ),
  );

  const AppStyle(this.label, {required this.light, required this.dark});

  @override
  final String label;
  final StylePalette light;
  final StylePalette dark;

  StylePalette of(Brightness brightness) =>
      brightness == Brightness.dark ? dark : light;

  /// 實際套用的配色：主色換成強調色在這個深淺的顏色（[AppAccent.theme]
  /// 照風格），深色且 [pureBlack] 時底色換成純黑（[StylePalette.toPureBlack]）。
  @override
  StylePalette paletteFor(
    Brightness brightness,
    AppAccent accent, {
    bool pureBlack = false,
  }) {
    var palette = of(brightness);
    if (pureBlack) palette = palette.toPureBlack();
    final color = accent.colorFor(brightness);
    return color == null ? palette : palette.copyWith(primary: color);
  }

  /// 讀回保存的名稱；認不得（含已經拿掉的風格）時用 [fallback]。
  static AppStyle fromStorage(String? value, {required AppStyle fallback}) =>
      AppStyle.values.firstWhere(
        (style) => style.name == value,
        orElse: () => fallback,
      );
}

/// 強調色：開關、選取、勾勾、強調按鈕與純文字動作用的主色。預設跟隨風格；
/// 其他顏色各有一個淺色、一個深色版本，不分風格。
enum AppAccent {
  theme('跟隨主題'),
  cinnabar('朱紅', light: Color(0xFFA8322B), dark: Color(0xFFE8806F)),
  rouge('胭脂', light: Color(0xFFB4446C), dark: Color(0xFFF08FB0)),
  amber('琥珀', light: Color(0xFFB5530F), dark: Color(0xFFF59A4A)),
  tea('茶金', light: Color(0xFF8F6A1E), dark: Color(0xFFD9B061)),
  yellow('黃', light: Color(0xFF8A6D00), dark: Color(0xFFE8C547)),
  bamboo('竹綠', light: Color(0xFF3F7A34), dark: Color(0xFF8CC47E)),
  teal('青綠', light: Color(0xFF12796F), dark: Color(0xFF5CC6B8)),
  sky('天藍', light: Color(0xFF1F78B4), dark: Color(0xFF7CC3F0)),
  azurite('石青', light: Color(0xFF2F5F99), dark: Color(0xFF8AB4E8)),
  lotus('藕荷', light: Color(0xFF7446B8), dark: Color(0xFFBFA0F0)),
  gray('灰', light: Color(0xFF666666), dark: Color(0xFFA6A6A6)),
  ink('墨', light: Color(0xFF222222), dark: Color(0xFFE6E6E6));

  const AppAccent(this.label, {this.light, this.dark});

  final String label;
  final Color? light;
  final Color? dark;

  /// 這個深淺用的顏色；[theme] 沒有自己的顏色。
  Color? colorFor(Brightness brightness) =>
      brightness == Brightness.dark ? dark : light;

  /// 沒選過時的強調色：茶金（維護者自己讀書用的設定，2026-11-06）。
  static const AppAccent defaultAccent = AppAccent.tea;

  static AppAccent fromStorage(String? value) => AppAccent.values.firstWhere(
    (accent) => accent.name == value,
    orElse: () => defaultAccent,
  );
}

/// 層次對比（「外觀與主題 → 對比」）：分層的明度差乘上 [factor]，淺色、
/// 深色一起調（[StylePalette.withContrast]）。使用者 2026-11-22 在候選圖上
/// 定的四段，預設「標準」是 [AppLayers] 的原始數字（ADR 0077）。
enum AppContrast {
  low('低', 0.75),
  standard('標準', 1),
  high('高', 1.25),
  higher('更高', 1.5);

  const AppContrast(this.label, this.factor);

  final String label;
  final double factor;

  static const AppContrast defaultContrast = AppContrast.standard;

  static AppContrast fromStorage(String? value) => AppContrast.values
      .firstWhere((c) => c.name == value, orElse: () => defaultContrast);
}

/// 亮度條兩段的顏色（[StylePalette.brightnessColors]）。
typedef BrightnessColors = ({Color reached, Color? unreached});

/// 底部提示的底色（[StylePalette.noticeTones]）：`page` 浮在 App 頁面與面板上，
/// `paper` 浮在閱讀紙上，`menu` 是閱讀選單、目錄或閱讀器面板開著時。
typedef NoticeTones = ({Color page, Color paper, Color menu});

/// 一個風格在某個深淺下的完整配色。
///
/// 以 [ThemeExtension] 掛在 App 主題上：閱讀器與選單一律經 [StylePalette.of]
/// 取色，和 App 介面同一個深淺；正文的欄位（紙、字、頁首頁尾、高亮）可以
/// 來自另一個正文風格（[withText]）。
@immutable
class StylePalette extends ThemeExtension<StylePalette> {
  const StylePalette({
    required this.brightness,
    required this.background,
    required this.surface,
    required this.bar,
    required this.text,
    required this.textMuted,
    required this.border,
    required this.primary,
    required this.secondary,
    required this.readerBackground,
    required this.readerMenu,
    required this.readerText,
    required this.readerInfo,
    required this.highlight,
    this.highlightContrast,
    this.contrast = 1,
    this.selectedPill,
    this.progressTrack,
    this.fixedMenu,
    this.brightnessColors,
    this.noticeTones,
  }) : assert(
         (fixedMenu == null) == (brightnessColors == null),
         '亮度條的定色與共用選單配色一起給',
       );

  final Brightness brightness;

  /// 風格縮圖（「外觀與主題」的書頁、閱讀器的色票）上那個字：淺色是白天
  /// 「日」，深色是晚上「夜」。
  String get glyph => brightness == Brightness.light ? '日' : '夜';

  /// App 頁面底色、卡片與面板底色、頁首與浮動分頁列等玻璃列的色調，照
  /// [AppLayers] 的分層規則算好：淺色頁面比卡片暗、玻璃與卡片同色；深色
  /// 卡片比頁面亮、玻璃再亮一階。
  final Color background;
  final Color surface;
  final Color bar;
  final Color text;
  final Color textMuted;
  final Color border;

  /// 主色：選取狀態、開關、強調按鈕。
  final Color primary;

  /// 點綴色。
  final Color secondary;

  /// 閱讀正文的紙張與文字。
  final Color readerBackground;
  final Color readerText;

  /// 閱讀選單與閱讀器內面板的底色：色調照介面風格，和紙的明度差照
  /// [AppLayers.readerMenuGap]，淺色比紙暗、深色比紙亮；有 [fixedMenu] 的
  /// 風格是它的定色。
  final Color readerMenu;

  /// 閱讀器頁首／頁尾資訊列的文字與圖示。
  final Color readerInfo;

  /// 朗讀高亮與選字反白選「跟隨主題」時的顏色（實際以設定的深淺疊上）。
  final Color highlight;

  /// 高亮調到最深時，正文字對高亮底色至少要有的對比；null 不限。字比較暗的
  /// 配色（[NightTextStyle]）才給，見 [highlightFill]。
  final double? highlightContrast;

  /// 分頁列與分段控制的選中膠囊；null 時分頁列照主色疊在卡片上、分段控制
  /// 用卡片色（淺色）。
  final Color? selectedPill;

  /// 書架書卡進度線的底軌；null 時是分隔線色的一半不透明度。
  final Color? progressTrack;

  /// 閱讀選單、面板與「繼續閱讀」膠囊用的定色（[FixedMenuColors]）；
  /// null 的風格照紙往暗（淺色）或往亮（深色）推算。有值時 [readerMenu]
  /// 是它的 [FixedMenuColors.background]，[withText]、[withContrast] 不再
  /// 重算選單色，閱讀選單的字、次要文字與分隔線也取它的。
  final FixedMenuColors? fixedMenu;

  /// 亮度條「到淺、沒到深」的兩個顏色，和 [fixedMenu] 一起給；自動亮度鈕用
  /// `reached`，`unreached` 是 null 時沒到的那段和閱讀選單同色。整個是 null
  /// 時亮度條照原本的畫法（到的那段深、加暗段用強調色）。
  final BrightnessColors? brightnessColors;

  /// 底部提示的定色（[NoticeTones]）；null 時照提示底下那一層往暗推算。
  final NoticeTones? noticeTones;

  /// 層次對比：分層的明度差乘上這個倍數（[AppContrast]、[withContrast]）；
  /// 1 是 [AppLayers] 的原始數字。
  final double contrast;

  /// 疊在主色上的勾勾與文字：紙白、墨色中對主色對比較高的一個。
  Color get onPrimary =>
      AppLayers.contrastRatio(AppPalette.paper50, primary) >=
          AppLayers.contrastRatio(AppPalette.ink700, primary)
      ? AppPalette.paper50
      : AppPalette.ink700;

  /// 正文上鋪的底色（朗讀高亮、選字、標註）：[color] 以 [strength] 的不透明度
  /// 疊在紙上。有 [highlightContrast] 時整段深淺等比調淡，最深
  /// （[maxHighlightStrength]）剛好留住那個對比，拉桿每一段都還有差別。
  Color highlightFill(Color color, double strength) {
    final target = highlightContrast;
    if (target == null) return color.withValues(alpha: strength);
    double contrastAt(double alpha) => AppLayers.contrastRatio(
      readerText,
      Color.alphaBlend(color.withValues(alpha: alpha), readerBackground),
    );
    var lo = 0.0, hi = maxHighlightStrength;
    if (contrastAt(hi) >= target) return color.withValues(alpha: strength);
    for (var i = 0; i < 12; i++) {
      final mid = (lo + hi) / 2;
      contrastAt(mid) >= target ? lo = mid : hi = mid;
    }
    return color.withValues(alpha: strength * lo / maxHighlightStrength);
  }

  /// 高亮深淺能調到的最深。
  static const double maxHighlightStrength = 0.6;

  /// 「深色用純黑」：App 頁面與閱讀紙換成純黑，卡片、玻璃列、分隔線與閱讀
  /// 選單照 [AppLayers] 從純黑往各自的字色重算，字色與主色不變，所以每個
  /// 風格在純黑上仍帶著自己的字色與卡片色調。淺色、或底色本來就是純黑的
  /// 深色原樣回傳。
  StylePalette toPureBlack() {
    if (brightness == Brightness.light ||
        (background == _black && readerBackground == _black)) {
      return this;
    }
    final card = AppLayers.step(_black, text, AppLayers.cardGapDark);
    final borderGap =
        AppLayers.lightness(border) - AppLayers.lightness(surface);
    return copyWith(
      background: _black,
      surface: card,
      bar: AppLayers.step(card, text, AppLayers.floatGapDark),
      textMuted: AppLayers.keepGap(textMuted, text, from: surface, to: card),
      border: AppLayers.step(card, text, borderGap.abs()),
      readerBackground: _black,
      readerMenu: AppLayers.step(
        _black,
        readerText,
        AppLayers.readerMenuGapDark,
      ),
    );
  }

  /// 底部面板裡用的介面底色：深色時整組往上一階——面板底是卡片那一階、
  /// 面板裡的卡片是玻璃那一階、玻璃再亮一階。深色的面板底若照頁面底色，
  /// 疊在頁面上看不到邊（純黑時兩者都是純黑，遮罩也壓不暗）。淺色的面板是
  /// 頁面底色，靠遮罩把底下壓暗分開，不變。
  StylePalette raisedForSheet() {
    if (brightness == Brightness.light) return this;
    final borderGap =
        AppLayers.lightness(border) - AppLayers.lightness(surface);
    return copyWith(
      background: surface,
      surface: bar,
      bar: AppLayers.step(bar, text, AppLayers.floatGapDark * contrast),
      textMuted: AppLayers.keepGap(textMuted, text, from: surface, to: bar),
      border: AppLayers.step(bar, text, borderGap.abs()),
    );
  }

  /// 介面照這一組、正文（紙、正文字、頁首頁尾、高亮）照 [text] 的配色。
  /// 紙不一樣時，閱讀選單保留這一組的色調，明度對著新的紙重算
  /// （[AppLayers.readerMenuGap]）；有 [fixedMenu] 的不重算。
  StylePalette withText(StylePalette text) {
    if (text == this) return this;
    final paper = text.readerBackground;
    final gap = AppLayers.readerMenuGap(brightness) * contrast;
    return copyWith(
      readerBackground: paper,
      readerText: text.readerText,
      readerInfo: text.readerInfo,
      highlight: text.highlight,
      // null 也要照正文的，不能留著這一組的。
      highlightContrast: () => text.highlightContrast,
      readerMenu: paper == readerBackground || fixedMenu != null
          ? readerMenu
          : AppLayers.withLightness(
              readerMenu,
              AppLayers.lightness(paper) +
                  (brightness == Brightness.dark ? gap : -gap),
            ),
    );
  }

  /// 分層的明度差都乘上 [factor]（調高是離底色更遠：淺色的頁面與閱讀選單
  /// 往暗，深色的卡片、玻璃與閱讀選單往亮）。各層保留原本的色調；淺色以
  /// 卡片為準、深色以頁面為準，紙不動，字色不動（深色的次要文字照原本的
  /// 規則跟著卡片保持差距）。有 [fixedMenu] 的風格選單不動，頁面與卡片
  /// 照原本的倍數。只套在原始數字的配色上。
  StylePalette withContrast(double factor) {
    assert(contrast == 1, '對比只套一次');
    if (factor == 1) return this;
    double l(Color c) => AppLayers.lightness(c);
    Color at(Color tone, double lightness) =>
        AppLayers.withLightness(tone, lightness.clamp(0, 100));
    final dark = brightness == Brightness.dark;
    final menuGap = l(readerMenu) - l(readerBackground);
    // 字色不動：選單往字的方向移到和字只差 [AppLayers.minTextGap] 就停。
    // 深色另外留出面板卡片再亮一階的空間。
    final menuTarget = l(readerBackground) + menuGap * factor;
    final readerMenuScaled = fixedMenu != null
        ? readerMenu
        : at(
            readerMenu,
            dark
                ? math.min(
                    menuTarget,
                    l(text) -
                        AppLayers.minTextGap -
                        AppLayers.floatGapDark * factor,
                  )
                : math.max(menuTarget, l(text) + AppLayers.minTextGap),
          );
    final borderGap = l(border) - l(surface);
    if (!dark) {
      final page = at(
        background,
        l(surface) - (l(surface) - l(background)) * factor,
      );
      final tones = noticeTones;
      return copyWith(
        background: page,
        // 提示離頁面的差距也乘倍數；閱讀器裡的兩個和選單定色一樣不動。
        noticeTones: tones == null
            ? null
            : (
                page: at(
                  tones.page,
                  l(page) - (l(background) - l(tones.page)) * factor,
                ),
                paper: tones.paper,
                menu: tones.menu,
              ),
        border: at(border, l(surface) + borderGap * factor),
        readerMenu: readerMenuScaled,
        contrast: factor,
      );
    }
    final card = at(
      surface,
      l(background) + (l(surface) - l(background)) * factor,
    );
    return copyWith(
      surface: card,
      bar: at(bar, l(card) + (l(bar) - l(surface)) * factor),
      border: at(border, l(card) + borderGap * factor),
      textMuted: AppLayers.keepGap(textMuted, text, from: surface, to: card),
      readerMenu: readerMenuScaled,
      contrast: factor,
    );
  }

  /// 目前主題的配色；主題沒有掛擴充時照紙墨（[ofTheme]）。
  static StylePalette of(BuildContext context) => ofTheme(Theme.of(context));

  /// [theme] 掛的配色；沒掛時照紙墨。
  static StylePalette ofTheme(ThemeData theme) =>
      theme.extension<StylePalette>() ?? AppStyle.paper.of(theme.brightness);

  @override
  StylePalette copyWith({
    Brightness? brightness,
    Color? background,
    Color? surface,
    Color? bar,
    Color? text,
    Color? textMuted,
    Color? border,
    Color? primary,
    Color? secondary,
    Color? readerBackground,
    Color? readerMenu,
    Color? readerText,
    Color? readerInfo,
    Color? highlight,
    ValueGetter<double?>? highlightContrast,
    double? contrast,
    Color? selectedPill,
    Color? progressTrack,
    FixedMenuColors? fixedMenu,
    BrightnessColors? brightnessColors,
    NoticeTones? noticeTones,
  }) {
    return StylePalette(
      brightness: brightness ?? this.brightness,
      background: background ?? this.background,
      surface: surface ?? this.surface,
      bar: bar ?? this.bar,
      text: text ?? this.text,
      textMuted: textMuted ?? this.textMuted,
      border: border ?? this.border,
      primary: primary ?? this.primary,
      secondary: secondary ?? this.secondary,
      readerBackground: readerBackground ?? this.readerBackground,
      readerMenu: readerMenu ?? this.readerMenu,
      readerText: readerText ?? this.readerText,
      readerInfo: readerInfo ?? this.readerInfo,
      highlight: highlight ?? this.highlight,
      highlightContrast: highlightContrast == null
          ? this.highlightContrast
          : highlightContrast(),
      contrast: contrast ?? this.contrast,
      selectedPill: selectedPill ?? this.selectedPill,
      progressTrack: progressTrack ?? this.progressTrack,
      fixedMenu: fixedMenu ?? this.fixedMenu,
      brightnessColors: brightnessColors ?? this.brightnessColors,
      noticeTones: noticeTones ?? this.noticeTones,
    );
  }

  // 強調色會讓 [AppStyle.paletteFor] 每次 copyWith 出新物件；照值比較才能
  // 讓相同設定產生相等的 ThemeData，避免全 App 跟著重建（ADR 0029）。
  @override
  bool operator ==(Object other) =>
      other is StylePalette &&
      other.brightness == brightness &&
      other.background == background &&
      other.surface == surface &&
      other.bar == bar &&
      other.text == text &&
      other.textMuted == textMuted &&
      other.border == border &&
      other.primary == primary &&
      other.secondary == secondary &&
      other.readerBackground == readerBackground &&
      other.readerMenu == readerMenu &&
      other.readerText == readerText &&
      other.readerInfo == readerInfo &&
      other.highlight == highlight &&
      other.highlightContrast == highlightContrast &&
      other.contrast == contrast &&
      other.selectedPill == selectedPill &&
      other.progressTrack == progressTrack &&
      other.fixedMenu == fixedMenu &&
      other.brightnessColors == brightnessColors &&
      other.noticeTones == noticeTones;

  @override
  int get hashCode => Object.hash(
    brightness,
    background,
    surface,
    bar,
    text,
    textMuted,
    border,
    primary,
    secondary,
    readerBackground,
    readerMenu,
    readerText,
    readerInfo,
    Object.hash(highlight, highlightContrast),
    contrast,
    selectedPill,
    progressTrack,
    fixedMenu,
    brightnessColors,
    noticeTones,
  );

  /// 換風格或深淺時不做漸變，在動畫中點一次切換：正文段落快取以文字色
  /// 為鍵，逐幀漸變會讓每一幀都重排正文。
  @override
  StylePalette lerp(ThemeExtension<StylePalette>? other, double t) {
    if (other is! StylePalette) return this;
    return t < 0.5 ? this : other;
  }
}

/// 牛皮、紙墨淺色共用的閱讀選單與「繼續閱讀」膠囊配色：色碼定好，
/// 不照紙往暗推算（[StylePalette.fixedMenu]）。兩個風格的表指向同一份
/// [warm]；選單上的字、次要文字與分隔線取牛皮淺色改色前的那一組。
@immutable
class FixedMenuColors {
  const FixedMenuColors({
    required this.background,
    required this.card,
    required this.text,
    required this.textMuted,
    required this.border,
    required this.capsuleFill,
    required this.capsuleText,
  });

  /// 閱讀選單與面板的底色。
  static const Color menuBackground = Color(0xFFEFE3C7);

  /// 面板裡的卡片。
  static const Color menuCard = Color(0xFFF9F4E6);

  static const FixedMenuColors warm = FixedMenuColors(
    background: menuBackground,
    card: menuCard,
    text: Color(0xFF2E2416),
    textMuted: Color(0xFF6F5D40),
    border: Color(0xFFDDD0B7),
    capsuleFill: Color(0xFF7A5230),
    capsuleText: menuCard,
  );

  final Color background;
  final Color card;

  /// 選單上的字與圖示。
  final Color text;

  /// 次要文字，照 [card] 調、在 [background] 上跟著加深（[AppLayers.keepGap]）。
  final Color textMuted;

  /// 分隔線的參考色：和 [card] 的明度差，就是選單底與面板卡片上分隔線和
  /// 底色的差。
  final Color border;

  /// 書籍詳情「繼續閱讀」膠囊的底色與字、圖示。
  final Color capsuleFill;
  final Color capsuleText;
}

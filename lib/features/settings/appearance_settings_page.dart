import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:night_reader/core/fonts/app_font.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:night_reader/features/settings/settings_provider.dart';
import 'package:night_reader/features/settings/theme_settings_provider.dart';
import 'package:night_reader/shared/navigation/app_page_transition.dart';
import 'package:night_reader/shared/widgets/glass/tab_bar_look.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/lists/app_font_picker_row.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/hit_slop.dart';
import 'package:night_reader/shared/widgets/glass/glass_menu.dart';
import 'package:night_reader/shared/widgets/glass/glass_segmented.dart';
import 'package:night_reader/shared/widgets/lists/grouped_labeled_row.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';
import 'package:night_reader/shared/theme/theme_reveal_scope.dart';
import 'package:night_reader/shared/theme/theme_when_shown.dart';
import 'package:provider/provider.dart';
import 'package:night_reader/shared/widgets/text/drag_overflow_text.dart';
import 'package:night_reader/core/chinese/ui_language.dart';

/// 外觀與主題：淺色與深色各用的介面風格、深色用純黑、對比、強調色、深淺、
/// 玻璃效果、換頁動畫、分頁列與介面字型。當下深淺用的介面風格決定 App 介面
/// 與閱讀選單的配色；正文另選時在閱讀器的「外觀與排版」選。
/// 載入骨架的深淺、呼吸與換場不給選，固定用 `SkeletonLook`、
/// `SkeletonReveal` 的預設。
///
/// 每一列自己聽選了什麼，改一項只重建那一列。換配色時卡片分幾格才換
/// （`ThemeWhenShown.batch`），剛點、剛拖的那一個當格就是新的值，晚幾格的只有
/// 顏色。
class AppearanceSettingsPage extends StatelessWidget {
  const AppearanceSettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final themeSettings = context.read<ThemeSettingsProvider>();
    final appSettings = context.read<SettingsProvider>();
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: const GlassNavHeader(title: '外觀與主題'),
      body: GroupedListView(
        paintsRowsAhead: true,
        children: [
          GroupedSection(
            children: [_styleGrid(context, themeSettings, Brightness.light)],
          ),
          GroupedSection(
            children: [
              _styleGrid(context, themeSettings, Brightness.dark),
              _pureBlackRow(context, themeSettings),
            ],
          ),
          GroupedSection(
            children: [
              Selector<ThemeSettingsProvider, AppContrast>(
                selector: (_, settings) => settings.contrast,
                builder: (_, contrast, _) => GroupedLabeledRow(
                  label: '對比',
                  child: GlassSegmented<AppContrast>(
                    expand: false,
                    segments: [
                      for (final contrast in AppContrast.values)
                        GlassSegment(contrast, contrast.label),
                    ],
                    selected: contrast,
                    // 和風格、純黑一樣，新配色從點擊處暈開；暈開中點回目前那一段
                    // 就取消記下的那一次。
                    onChanged: (contrast) => ThemeRevealScope.of(context)
                        .run(change: () => themeSettings.setContrast(contrast)),
                    onReselected: (contrast) =>
                        ThemeRevealScope.of(context)
                            .run(current: true, change: () {}),
                  ),
                ),
              ),
              Selector<ThemeSettingsProvider, _Shown<AppAccent>>(
                selector: (context, settings) =>
                    _shown(context, settings.accent),
                shouldRebuild: _turnedTo,
                builder: (rowContext, accent, _) => GroupedRow(
                  title: '強調色',
                  value: accent.value.label,
                  trailing: SizedBox.square(
                    dimension: 18,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.primary,
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
                  showChevron: false,
                  onTap: () => _pickAccent(rowContext, themeSettings),
                ),
              ),
              Selector<SettingsProvider, ThemeMode>(
                selector: (_, settings) => settings.themeMode,
                builder: (_, mode, _) => GroupedLabeledRow(
                  label: '深淺',
                  child: GlassSegmented<ThemeMode>(
                    expand: false,
                    segments: const [
                      GlassSegment(ThemeMode.system, '系統'),
                      GlassSegment(ThemeMode.light, '淺色'),
                      GlassSegment(ThemeMode.dark, '深色'),
                    ],
                    selected: mode,
                    onChanged: (mode) =>
                        ThemeRevealScope.of(context)
                            .run(change: () => appSettings.setThemeMode(mode)),
                    onReselected: (mode) =>
                        ThemeRevealScope.of(context)
                            .run(current: true, change: () {}),
                  ),
                ),
              ),
              Selector<ThemeSettingsProvider, GlassStrength>(
                selector: (_, settings) => settings.glassStrength,
                builder: (_, strength, _) => GroupedLabeledRow(
                  label: '玻璃效果',
                  child: GlassSegmented<GlassStrength>(
                    expand: false,
                    segments: [
                      for (final strength in GlassStrength.values)
                        GlassSegment(strength, strength.label),
                    ],
                    selected: strength,
                    onChanged: themeSettings.setGlassStrength,
                  ),
                ),
              ),
            ],
          ),
          GroupedSection(
            children: [
              Selector<SettingsProvider, Locale?>(
                selector: (_, settings) => settings.locale,
                builder: (rowContext, locale, _) {
                  final selected = locale == null
                      ? 'system'
                      : locale.countryCode == 'CN'
                      ? 'zh_CN'
                      : 'zh_TW';
                  const labels = {
                    'system': '跟隨系統',
                    'zh_TW': '繁體中文',
                    'zh_CN': '简体中文',
                  };
                  return GroupedRow(
                    title: '介面語言',
                    value: labels[selected],
                    showChevron: false,
                    onTap: () => _pickOption(
                      rowContext,
                      const ['system', 'zh_TW', 'zh_CN'],
                      label: (choice) => labels[choice]!,
                      selected: selected,
                      onPicked: appSettings.setUiLanguage,
                    ),
                  );
                },
              ),
            ],
          ),
          GroupedSection(
            children: [
              Selector<ThemeSettingsProvider, AppPageTransition>(
                selector: (_, settings) => settings.pageTransition,
                builder: (rowContext, transition, _) => GroupedRow(
                  title: '換頁動畫',
                  value: transition.label,
                  showChevron: false,
                  onTap: () => _pickOption(
                    rowContext,
                    AppPageTransition.values,
                    label: (transition) => transition.label,
                    selected: transition,
                    onPicked: themeSettings.setPageTransition,
                  ),
                ),
              ),
              Selector<ThemeSettingsProvider, TabBarLook>(
                selector: (_, settings) => settings.tabBarLook,
                builder: (rowContext, look, _) => GroupedRow(
                  title: '分頁列',
                  value: look.label,
                  showChevron: false,
                  onTap: () => _pickOption(
                    rowContext,
                    TabBarLook.values,
                    label: (look) => look.label,
                    selected: look,
                    onPicked: themeSettings.setTabBarLook,
                  ),
                ),
              ),
              Selector<ThemeSettingsProvider, AppFont>(
                selector: (_, settings) => settings.uiFont,
                builder: (_, font, _) => AppFontPickerRow(
                  title: 'App 字型',
                  inUse: themeSettings.fontInUse,
                  value: font,
                  onChanged: themeSettings.setUiFont,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 改某個深淺用的風格：改的正是畫面上的深淺時，新配色從點擊處暈開；
/// 改的是另一個深淺，畫面不變，直接存。
void _setStyle(
  BuildContext context,
  ThemeSettingsProvider themeSettings,
  Brightness brightness,
  AppStyle style,
) {
  final current = themeSettings.styleFor(brightness) == style;
  if (Theme.of(context).brightness != brightness) {
    ThemeRevealScope.of(context).discardPending();
    if (!current) themeSettings.setStyle(brightness, style);
    return;
  }
  ThemeRevealScope.of(context).run(
    current: current,
    change: () => themeSettings.setStyle(brightness, style),
  );
}

/// 只拿來上色、或不是剛點的那一個控件的值：跟著所在卡片輪到的那一格才換，不擠在
/// 點下去的那一格。
typedef _Shown<T> = ({T value, bool waiting});

_Shown<T> _shown<T>(BuildContext context, T value) =>
    (value: value, waiting: ThemeWhenShown.waitingOf(context));

bool _turnedTo<T>(_Shown<T> before, _Shown<T> now) =>
    !now.waiting && before.value != now.value;

GroupedContent _styleGrid(
  BuildContext context,
  ThemeSettingsProvider themeSettings,
  Brightness brightness,
) => GroupedContent(
  padding: const EdgeInsets.fromLTRB(
    AppSpacing.lg,
    AppSpacing.lg,
    AppSpacing.lg,
    AppSpacing.md,
  ),
  child: Selector<ThemeSettingsProvider, _Shown<(AppAccent, bool)>>(
    selector: (context, settings) =>
        _shown(context, (settings.accent, settings.pureBlack)),
    shouldRebuild: _turnedTo,
    builder: (_, look, _) => _StyleGrid(
      brightness: brightness,
      accent: look.value.$1,
      pureBlack: look.value.$2,
      onSelected: (style) =>
          _setStyle(context, themeSettings, brightness, style),
    ),
  ),
);

/// 「深色用純黑」：只影響深色，正在深色時從開關處暈開。
Widget _pureBlackRow(
  BuildContext context,
  ThemeSettingsProvider themeSettings,
) => Selector<ThemeSettingsProvider, bool>(
  selector: (_, settings) => settings.pureBlack,
  builder: (_, pureBlack, _) => GroupedSwitchRow(
    title: '深色用純黑',
    value: pureBlack,
    onChanged: (value) {
      if (Theme.of(context).brightness != Brightness.dark) {
        ThemeRevealScope.of(context).discardPending();
        themeSettings.setPureBlack(value);
        return;
      }
      ThemeRevealScope.of(context)
          .run(change: () => themeSettings.setPureBlack(value));
    },
  ),
);

/// 從一組選項挑一個：在那一列旁邊開出選單，目前的打勾。
Future<void> _pickOption<T>(
  BuildContext rowContext,
  List<T> options, {
  required String Function(T option) label,
  required T selected,
  required void Function(T option) onPicked,
}) async {
  final picked = await showGlassMenu<T>(
    context: rowContext,
    anchor: globalRectOf(rowContext),
    entries: [
      for (final option in options)
        GlassMenuItem(
          value: option,
          label: label(option),
          checked: option == selected,
        ),
    ],
  );
  if (picked != null) onPicked(picked);
}

/// 強調色選單：每個色點是套到目前風格與深淺後實際會用的顏色。
Future<void> _pickAccent(
  BuildContext rowContext,
  ThemeSettingsProvider themeSettings,
) async {
  final accent = await showGlassMenu<AppAccent>(
    context: rowContext,
    anchor: globalRectOf(rowContext),
    entries: [
      for (final accent in AppAccent.values)
        GlassMenuItem(
          value: accent,
          label: accent.label,
          checked: accent == themeSettings.accent,
          // 選單開著時系統切換深淺，色點跟著換成那個深淺的顏色。
          swatch: (context) {
            final brightness = Theme.of(context).brightness;
            return themeSettings
                .styleFor(brightness)
                .paletteFor(brightness, accent)
                .primary;
          },
        ),
    ],
  );
  if (accent == null || !rowContext.mounted) return;
  ThemeRevealScope.of(rowContext).run(
    current: accent == themeSettings.accent,
    change: () => themeSettings.setAccent(accent),
  );
}

/// 風格卡：每個風格一張直式小書頁，全部排成一排（字放大到名稱排不下時兩排），
/// 顯示各風格在
/// [brightness] 下的樣子（深色含純黑）。淺色、深色各一排，一頁放得下兩排
/// 與下面的對比、強調色、深淺與玻璃效果。
class _StyleGrid extends StatelessWidget implements GroupedSkeletonItem {
  const _StyleGrid({
    required this.brightness,
    required this.accent,
    required this.pureBlack,
    required this.onSelected,
  });

  final Brightness brightness;

  /// 摺角的主色照目前的強調色畫，選下去看到的就是那個樣子。
  final AppAccent accent;
  final bool pureBlack;
  final ValueChanged<AppStyle> onSelected;

  /// 一般是一排；字放大到有一張的名稱排不下時換成兩排，名稱看得完整。
  static int _columnsFor(BuildContext context, double width) {
    final count = AppStyle.values.length;
    final widest = AppStyle.values
        .map(
          (style) => GroupedItemShape.textSize(
            context,
            style.label,
            style: _StyleCard.labelStyle(selected: true),
            maxWidth: double.infinity,
            maxLines: 1,
          ).width,
        )
        .reduce(math.max);
    return widest <= _cardWidth(width, count) ? count : (count / 2).ceil();
  }

  static double _cardWidth(double width, int columns) =>
      (width - _columnGap * (columns - 1)) / columns;

  static const double _columnGap = AppSpacing.md;
  static const double _rowGap = AppSpacing.lg;

  /// 每張書頁一塊（選中的那張和畫面上一樣浮起），名稱照字排在頁下。
  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) {
    final columns = _columnsFor(context, width);
    final cardWidth = _cardWidth(width, columns);
    final pageHeight = cardWidth / _StyleCard.aspectRatio;
    final selected = context.read<ThemeSettingsProvider>().styleFor(brightness);
    final marks = <SkeletonShape>[];
    var top = 0.0;
    var runHeight = 0.0;
    for (final (index, style) in AppStyle.values.indexed) {
      final column = index % columns;
      if (index > 0 && column == 0) {
        top += runHeight + _rowGap;
        runHeight = 0;
      }
      final left = column * (cardWidth + _columnGap);
      final isSelected = style == selected;
      marks.add(
        SkeletonShape(
          Rect.fromLTWH(
            left,
            top - (isSelected ? _StyleCard.lift : 0),
            cardWidth,
            pageHeight,
          ),
          radius: BorderRadius.circular(6),
        ),
      );
      final label = GroupedItemShape.text(
        context,
        style.label,
        style: _StyleCard.labelStyle(selected: isSelected),
        width: cardWidth,
        maxLines: 1,
        textAlign: TextAlign.center,
      ).centeredIn(cardWidth);
      final labelTop = top + pageHeight + _StyleCard.labelGap;
      marks.addAll(label.marksAt(Offset(left, labelTop)));
      runHeight = math.max(runHeight, labelTop + label.height - top);
    }
    return GroupedItemShape(top + runHeight, marks: marks);
  }

  @override
  Widget build(BuildContext context) {
    // 頭尾兩張往卡片內距補的，要在這一格的外面接。
    return HitSlop(
      inflate: const EdgeInsets.symmetric(horizontal: _columnGap / 2),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = _cardWidth(
            constraints.maxWidth,
            _columnsFor(context, constraints.maxWidth),
          );
          // 窄手機一張卡不到 44 寬：左右各往間隔與卡片內距補一點，補到 44。
          final slop = EdgeInsets.symmetric(
            horizontal: math.min(
              math.max(0, (AppGlass.buttonSize - width) / 2),
              _columnGap / 2,
            ),
          );
          return Wrap(
            spacing: _columnGap,
            runSpacing: _rowGap,
            children: [
              for (final style in AppStyle.values)
                HitSlop(
                  inflate: slop,
                  child: SizedBox(
                    width: width,
                    // 換風格只重建原本選的與剛選的兩張。
                    child: Selector<ThemeSettingsProvider, bool>(
                      selector: (_, settings) =>
                          settings.styleFor(brightness) == style,
                      builder: (_, selected, _) => _StyleCard(
                        style: style,
                        palette: style.paletteFor(
                          brightness,
                          accent,
                          pureBlack: pureBlack,
                        ),
                        selected: selected,
                        onTap: () => onSelected(style),
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

/// 一張摺角書頁：閱讀紙色上一個字（淺色「日」、深色「夜」）與幾條正文色實線，右上角摺起露出
/// 主色；風格名稱寫在頁下。純黑時六張紙都是黑的，靠大面積的字色分出風格。
/// 選中時書頁浮起、加主色外框、名稱變粗。
class _StyleCard extends StatelessWidget {
  const _StyleCard({
    required this.style,
    required this.palette,
    required this.selected,
    required this.onTap,
  });

  final AppStyle style;
  final StylePalette palette;
  final bool selected;
  final VoidCallback onTap;

  /// 選中時書頁往上浮起的距離。
  static const double lift = 2;

  /// 書頁的寬高比與名稱的上方間距；骨架照同一份排。
  static const double aspectRatio = 3 / 4;
  static const double labelGap = AppSpacing.sm;

  /// 頁上那個字的字級、上緣與下緣（行高 1.1）；正文線從下緣底下開始。
  static const double glyphSize = 18;
  static const double glyphTop = 4;
  static const double glyphBottom = glyphTop + glyphSize * 1.1;

  static TextStyle labelStyle({required bool selected}) => AppTextStyles.labelSm
      .copyWith(fontWeight: selected ? FontWeight.w600 : FontWeight.w500);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final chrome = AppChrome.of(context);
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : AppMotion.menu;
    final page = Padding(
      padding: const EdgeInsets.fromLTRB(7, glyphTop, 7, 0),
      child: Align(
        alignment: Alignment.topLeft,
        child: UiText(
          palette.glyph,
          // 書頁是縮圖，字跟著頁面大小，不隨系統字級放大。
          textScaler: TextScaler.noScaling,
          style: AppTextStyles.uiMd.copyWith(
            fontSize: glyphSize,
            color: palette.readerText,
            fontWeight: FontWeight.w600,
            height: 1.1,
          ),
        ),
      ),
    );
    return Semantics(
      label: context.ui(style.label),
      selected: selected,
      button: true,
      // excludeSemantics 也排除了子樹手勢的點擊動作，要在這裡補上。
      onTap: onTap,
      excludeSemantics: true,
      child: PressScale(
        scale: 0.96,
        onTap: onTap,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AspectRatio(
              aspectRatio: aspectRatio,
              // 浮起、外框與陰影隨選取一起漸變（0 未選、1 選中）。
              child: TweenAnimationBuilder<double>(
                tween: Tween<double>(end: selected ? 1 : 0),
                duration: duration,
                curve: AppMotion.menuCurve,
                child: page,
                builder: (context, t, child) => Transform.translate(
                  offset: Offset(0, -lift * t),
                  child: CustomPaint(
                    painter: _FoldedPagePainter(
                      paper: palette.readerBackground,
                      ink: palette.readerText,
                      fold: palette.primary,
                      outline: Color.lerp(chrome.separator, scheme.primary, t)!,
                      outlineWidth:
                          AppGlass.hairline + (2 - AppGlass.hairline) * t,
                      elevation: 1 + 3 * t,
                    ),
                    child: child,
                  ),
                ),
              ),
            ),
            const SizedBox(height: labelGap),
            // 風格名稱固定一行；超出卡寬時可拖動查看，不折行或省略。
            DragOverflowText(
              child: UiText(
                style.label,
                maxLines: 1,
                softWrap: false,
                textAlign: TextAlign.center,
                style: labelStyle(selected: selected).copyWith(
                  color: selected ? scheme.onSurface : chrome.sectionText,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 摺角書頁：紙面、陰影與外框都沿同一條頁形（右上角斜切），外框跟著
/// 摺線走；紙上畫正文色實線，摺過來的那一角是主色。
class _FoldedPagePainter extends CustomPainter {
  const _FoldedPagePainter({
    required this.paper,
    required this.ink,
    required this.fold,
    required this.outline,
    required this.outlineWidth,
    required this.elevation,
  });

  final Color paper;
  final Color ink;
  final Color fold;
  final Color outline;
  final double outlineWidth;
  final double elevation;

  static const double _foldSize = 14;

  /// 左側是裝訂邊，圓角比右側小一點。
  static const double _spineRadius = 4;
  static const double _edgeRadius = 7;

  /// 每行佔頁寬的比例；0 是段落間的空行。段首縮排一格。
  static const List<double> _lines = [0.92, 1, 0.78, 0, 0.86, 1, 0.55, 0, 0.9];
  static const Set<int> _paragraphStarts = {0, 4, 8};

  static Path _pagePath(Size size) {
    final w = size.width;
    final h = size.height;
    return Path()
      ..moveTo(_spineRadius, 0)
      ..lineTo(w - _foldSize, 0)
      ..lineTo(w, _foldSize)
      ..lineTo(w, h - _edgeRadius)
      ..arcToPoint(
        Offset(w - _edgeRadius, h),
        radius: const Radius.circular(_edgeRadius),
      )
      ..lineTo(_spineRadius, h)
      ..arcToPoint(
        Offset(0, h - _spineRadius),
        radius: const Radius.circular(_spineRadius),
      )
      ..lineTo(0, _spineRadius)
      ..arcToPoint(
        const Offset(_spineRadius, 0),
        radius: const Radius.circular(_spineRadius),
      )
      ..close();
  }

  @override
  void paint(Canvas canvas, Size size) {
    final pagePath = _pagePath(size);
    canvas.drawShadow(pagePath, Colors.black, elevation, false);
    canvas.drawPath(pagePath, Paint()..color = paper);

    final left = size.width * 0.13;
    final right = size.width * 0.88;
    final lineWidth = right - left;
    const thickness = 3.0;
    const lineGap = 6.5;
    final paint = Paint()..color = ink.withValues(alpha: 0.85);
    // 從頁面一半、而且在字底下開始：窄視窗的書頁矮，一半會壓到字。
    var top = math.max(size.height * 0.5, _StyleCard.glyphBottom + 3);
    for (var i = 0; i < _lines.length; i++) {
      if (top + thickness > size.height - 4) break;
      final factor = _lines[i];
      if (factor > 0) {
        final start = _paragraphStarts.contains(i)
            ? left + lineWidth * 0.2
            : left;
        final end = left + lineWidth * factor;
        if (end > start) {
          canvas.drawRRect(
            RRect.fromLTRBR(
              start,
              top,
              end,
              top + thickness,
              const Radius.circular(thickness / 2),
            ),
            paint,
          );
        }
      }
      top += factor > 0 ? lineGap : lineGap * 0.6;
    }

    // 摺過來的那一角，貼在紙面上。
    final w = size.width;
    final flap = Path()
      ..moveTo(w - _foldSize, 0)
      ..lineTo(w, _foldSize)
      ..lineTo(w - _foldSize, _foldSize)
      ..close();
    canvas.drawShadow(flap, Colors.black, 1.5, false);
    canvas.drawPath(flap, Paint()..color = fold);

    canvas.drawPath(
      pagePath,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = outlineWidth
        ..strokeJoin = StrokeJoin.round
        ..color = outline,
    );
  }

  @override
  bool shouldRepaint(_FoldedPagePainter oldDelegate) =>
      oldDelegate.paper != paper ||
      oldDelegate.ink != ink ||
      oldDelegate.fold != fold ||
      oldDelegate.outline != outline ||
      oldDelegate.outlineWidth != outlineWidth ||
      oldDelegate.elevation != elevation;
}

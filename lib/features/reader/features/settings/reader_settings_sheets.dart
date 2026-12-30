import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:night_reader/features/reader/features/menu/reader_menu_sheet.dart';
import 'package:night_reader/features/reader/features/settings/reader_settings_controller.dart';
import 'package:night_reader/features/reader/features/settings/swatch_row_shape.dart';
import 'package:night_reader/features/reader/features/settings/reader_settings_groups.dart';
import 'package:night_reader/features/settings/reading_settings_page.dart';
import 'package:night_reader/features/settings/theme_settings_provider.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';
import 'package:night_reader/shared/theme/theme_reveal_scope.dart';
import 'package:provider/provider.dart';
import 'package:night_reader/core/chinese/ui_language.dart';

class ReaderSettingsSheets {
  const ReaderSettingsSheets._();

  /// 排版面板：半高、不加暗色遮罩，調整時可直接看到正文變化。
  static Future<void> showInterfaceSettings(
    BuildContext context,
    ReaderSettingsController settings,
  ) {
    return ReaderMenuSheet.show<void>(
      context,
      settings: settings,
      barrierColor: Colors.transparent,
      builder: (_) => _ReaderInterfaceSheet(settings: settings),
    );
  }
}

class _ReaderInterfaceSheet extends StatefulWidget {
  const _ReaderInterfaceSheet({required this.settings});

  final ReaderSettingsController settings;

  @override
  State<_ReaderInterfaceSheet> createState() => _ReaderInterfaceSheetState();
}

class _ReaderInterfaceSheetState extends State<_ReaderInterfaceSheet> {
  // 關掉面板時還沒提交的步進在 dispose 提交。
  late final ReaderSettingsGroups _groups = ReaderSettingsGroups(
    widget.settings,
  );

  @override
  void dispose() {
    _groups.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.watch<ThemeSettingsProvider>();
    return ReaderSheetScaffold(
      title: '外觀與排版',
      maxHeightFactor: 0.6,
      children: [
        const _ReaderStyleSelector(),
        if (StylePalette.of(context).brightness == Brightness.dark)
          GroupedSection(
            children: [
              GroupedSwitchRow(
                title: '整晚慢慢變',
                value: theme.eveningText,
                onChanged: theme.setEveningText,
              ),
            ],
          ),
        // 面板只放邊讀邊會調的幾項；其他排版、版面、頁首頁尾在閱讀偏好頁。
        _groups.typography(compact: true),
        ..._groups.pageLayout(compact: true),
        GroupedSection(
          children: [
            GroupedRow(
              title: '更多排版設定',
              onTap: () => _openReadingSettings(context),
            ),
          ],
        ),
      ],
    );
  }

  /// 閱讀偏好頁用自己的控制器寫入同一組偏好設定。它蓋著閱讀器時閱讀器的
  /// 動畫是停的，在那邊改一次就排一次正文會卡在半途、拖到返回動畫裡才
  /// 繼續；等它整個關掉（返回動畫播完）才讓閱讀器照最後的設定重讀、排一次
  /// （ADR 0018，和閱讀器「全域系統設定」同一套）。
  Future<void> _openReadingSettings(BuildContext context) async {
    final route = MaterialPageRoute<void>(
      builder: (_) => const ReadingSettingsPage(),
    );
    await Navigator.of(context).push(route);
    await route.completed;
    await widget.settings.loadSettings();
  }
}

/// 正文風格選擇：改的是目前深淺的正文（紙與字），選單與 App 照「外觀與
/// 主題」的介面風格不動，另一個深淺的正文也不動。色票顯示各風格在目前深淺
/// 下的正文紙張與文字（含純黑）：紙色上一個正文字色的大「夜」。深色多了
/// 「燭光」「深夜」（[NightTextStyle]）。
class _ReaderStyleSelector extends StatelessWidget
    implements GroupedSkeletonItem {
  const _ReaderStyleSelector();

  static const double _swatchSize = 52;

  /// 這一排在 [width] 裡的排法，元件與骨架共用。
  ///
  /// 每一格和 Row 裡的 Column 一樣寬：色票與名稱取較寬的（字級放大時名稱比
  /// 色票寬），色票與名稱在格裡置中。放得下時格與格之間平分剩下的寬度，
  /// 至少隔 sm；放不下時左右捲動。
  static ({
    List<GroupedItemShape> labels,
    List<double> columns,
    double gap,
    bool scrolls,
    double start,
  })
  _layoutOf(BuildContext context, double width) {
    final brightness = StylePalette.of(context).brightness;
    final choices = ReaderTextStyle.choicesFor(brightness);
    final labels = [
      for (final style in choices)
        GroupedItemShape.text(
          context,
          style.label,
          style: AppTextStyles.labelSm,
          width: double.infinity,
        ),
    ];
    final columns = [
      for (final label in labels) math.max(_swatchSize, label.width!),
    ];
    final content = columns.fold<double>(0, (sum, column) => sum + column);
    final gaps = columns.length - 1;
    final scrolls = content + gaps * AppSpacing.sm > width;
    final gap = !scrolls
        ? (width - content) / gaps
        : brightness == Brightness.dark
        ? _scrollingGap(width, columns.reduce(math.max))
        : AppSpacing.sm;
    return (
      labels: labels,
      columns: columns,
      gap: gap,
      scrolls: scrolls,
      start: !scrolls
          ? 0
          : _startOf(
              choices.indexOf(
                context.read<ThemeSettingsProvider>().textStyleFor(brightness),
              ),
              columns: columns,
              gap: gap,
              width: width,
            ),
    );
  }

  /// 打開時捲到哪裡：選中的那一格（[index]）整格看得到就從頭排；被切到或在
  /// 右緣外面時，捲到它整格露出、後面那一格露出一半。
  static double _startOf(
    int index, {
    required List<double> columns,
    required double gap,
    required double width,
  }) {
    double endOf(int index) =>
        columns.take(index + 1).fold<double>(0, (sum, column) => sum + column) +
        index * gap;
    final end = endOf(index);
    if (end <= width) return 0;
    final last = columns.length - 1;
    final shown = index == last ? end : end + gap + columns[index + 1] / 2;
    return math.min(shown, endOf(last)) - width;
  }

  /// 深色放不下時的間隔（一般手機就放不下八格；淺色的六格只有很窄的視窗
  /// 才放不下，照 sm 排，看得到的格數最多）：平常是 sm；右緣剛好切在兩格
  /// 之間、只露一點點或只切掉一點點時看不出後面還有，拉開到露出半格。
  /// [column] 是一格的寬。
  static double _scrollingGap(double width, double column) {
    const gap = AppSpacing.sm;
    final shown = width % (column + gap);
    if (shown >= column / 3 && shown <= column - gap) return gap;
    final whole = (width - column / 2) ~/ (column + gap);
    return whole == 0 ? gap : (width - column / 2) / whole - column;
  }

  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) {
    final (:labels, :columns, :gap, scrolls: _, :start) = _layoutOf(
      context,
      width,
    );
    return swatchRowShape(
      labels: labels,
      columns: columns,
      gap: gap,
      swatchSize: _swatchSize,
      viewport: width,
      scrolled: start,
    );
  }

  @override
  Widget build(BuildContext context) {
    final themeSettings = context.watch<ThemeSettingsProvider>();
    final brightness = StylePalette.of(context).brightness;
    final scheme = Theme.of(context).colorScheme;
    // 寬度夠時色票平均分散；窄視窗（分割畫面等）放不下時改為左右捲動。
    return LayoutBuilder(
      builder: (context, constraints) {
        final layout = _layoutOf(context, constraints.maxWidth);
        return _SwatchScroll(
          start: layout.start,
          child: ConstrainedBox(
            constraints: BoxConstraints(minWidth: constraints.maxWidth),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              spacing: layout.scrolls ? layout.gap : AppSpacing.sm,
              children: [
                for (final style in ReaderTextStyle.choicesFor(brightness))
                  _swatch(
                    context,
                    style,
                    style.paletteFor(
                      brightness,
                      AppAccent.theme,
                      pureBlack: themeSettings.pureBlack,
                    ),
                    selected: style == themeSettings.textStyleFor(brightness),
                    scheme: scheme,
                    // 和外觀設定頁一樣，新配色從點擊處像墨水一樣暈開。
                    onTap: () {
                      final current =
                          style == themeSettings.textStyleFor(brightness);
                      // 點的是跟著介面風格、正在顯示的那一個：配色不變，但記下
                      // 這次選擇，之後換介面風格時正文留在這裡。
                      if (current) {
                        themeSettings.setTextStyle(brightness, style);
                      }
                      ThemeRevealScope.of(context).run(
                        current: current,
                        change: () =>
                            themeSettings.setTextStyle(brightness, style),
                      );
                    },
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _swatch(
    BuildContext context,
    ReaderTextStyle style,
    StylePalette palette, {
    required bool selected,
    required ColorScheme scheme,
    required VoidCallback onTap,
  }) {
    return Semantics(
      label: context.ui(style.label),
      selected: selected,
      button: true,
      // excludeSemantics 也排除了子樹手勢的點擊動作，要在這裡補上。
      onTap: onTap,
      excludeSemantics: true,
      child: PressScale(
        onTap: onTap,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AnimatedContainer(
              duration: AppMotion.menu,
              width: _swatchSize,
              height: _swatchSize,
              decoration: BoxDecoration(
                color: palette.readerBackground,
                shape: BoxShape.circle,
                border: Border.all(
                  color: selected ? scheme.primary : scheme.outlineVariant,
                  width: selected ? 3 : 1,
                ),
              ),
              alignment: Alignment.center,
              // 中間的字（淺色「日」、深色「夜」）是正文字色：純黑時紙都是
              // 黑的，靠字色分出風格。
              child: UiText(
                palette.glyph,
                // 色票大小固定，字不隨系統字級放大。
                textScaler: TextScaler.noScaling,
                style: AppTextStyles.uiSm.copyWith(
                  fontSize: 20,
                  color: palette.readerText,
                  fontWeight: FontWeight.w600,
                  height: 1.1,
                ),
              ),
            ),
            const SizedBox(height: AppSpacing.xs),
            UiText(
              style.label,
              style: AppTextStyles.labelSm.copyWith(
                color: selected ? scheme.onSurface : scheme.onSurfaceVariant,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 左右捲動的一排色票，打開時從 [start] 開始；之後選別的不跟著捲。
class _SwatchScroll extends StatefulWidget {
  const _SwatchScroll({required this.start, required this.child});

  final double start;
  final Widget child;

  @override
  State<_SwatchScroll> createState() => _SwatchScrollState();
}

class _SwatchScrollState extends State<_SwatchScroll> {
  late final ScrollController _controller = ScrollController(
    initialScrollOffset: widget.start,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    controller: _controller,
    scrollDirection: Axis.horizontal,
    child: widget.child,
  );
}

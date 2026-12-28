import 'package:flutter/material.dart';
import 'package:night_reader/features/reader/features/brightness/reader_brightness.dart';
import 'package:night_reader/features/reader/features/menu/reader_menu_style.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/core/chinese/ui_language.dart';

/// 閱讀選單左側的亮度條：上方一顆「自動」鈕，下方一條直立膠囊，亮度從下
/// 往上填滿。膠囊中的細線以下是加暗段（[ReaderBrightness.dimZone]），
/// 填色換成主色；iOS 不分這兩段。跟隨系統時膠囊變淡，一拖就改成自己的亮度。牛皮、紙墨淺色
/// （[StylePalette.brightnessColors]）反過來：到的那段淺、沒到的那段深
/// （牛皮和選單同色），加暗段用選單的深色填，不用主色，跟隨系統時也不變淡；
/// 自動鈕固定用到的那段的顏色。
///
/// 膠囊撐滿父層給的高度（減去自動鈕），由選單決定整條多長。
class ReaderBrightnessBar extends StatelessWidget {
  const ReaderBrightnessBar({
    super.key,
    required this.auto,
    required this.level,
    required this.onAutoChanged,
    required this.onChanged,
    required this.onChangeEnd,
  });

  final bool auto;
  final double level;
  final ValueChanged<bool> onAutoChanged;
  final ValueChanged<double> onChanged;
  final ValueChanged<double> onChangeEnd;

  /// 自動鈕加間距之外，膠囊至少要有的高度（兩顆按鈕高）；給不到這麼高時
  /// 整條不畫。
  static const double minPillHeight = AppGlass.buttonSize * 2;

  /// 整條亮度條至少要的高度。
  static const double minHeight =
      AppGlass.buttonSize + AppSpacing.md + minPillHeight;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) => constraints.maxHeight < minHeight
          ? const SizedBox.shrink()
          : _buildBar(context),
    );
  }

  Widget _buildBar(BuildContext context) {
    final menuStyle = ReaderMenuStyle.of(context);
    final tint = menuStyle.glassTintOf(context);
    final colors = StylePalette.of(context).brightnessColors;
    return Column(
      children: [
        GlassIconButton(
          icon: Icons.brightness_auto_rounded,
          tooltip: auto ? '改用自訂亮度' : '亮度跟隨系統',
          tint:
              colors?.reached ??
              (auto ? Color.alphaBlend(menuStyle.accentMuted, tint) : tint),
          color: auto ? menuStyle.accent : menuStyle.foreground,
          onPressed: () => onAutoChanged(!auto),
        ),
        const SizedBox(height: AppSpacing.md),
        Expanded(
          child: _BrightnessPill(
            auto: auto,
            level: level,
            tint: tint,
            colors: colors,
            menuStyle: menuStyle,
            onChanged: onChanged,
            onChangeEnd: onChangeEnd,
          ),
        ),
      ],
    );
  }
}

class _BrightnessPill extends StatefulWidget {
  const _BrightnessPill({
    required this.auto,
    required this.level,
    required this.tint,
    required this.colors,
    required this.menuStyle,
    required this.onChanged,
    required this.onChangeEnd,
  });

  final bool auto;
  final double level;
  final Color tint;
  final BrightnessColors? colors;
  final ReaderMenuStyle menuStyle;
  final ValueChanged<double> onChanged;
  final ValueChanged<double> onChangeEnd;

  @override
  State<_BrightnessPill> createState() => _BrightnessPillState();
}

class _BrightnessPillState extends State<_BrightnessPill> {
  static const double _step = 0.05;
  static const double _iconSize = 22;
  double? _dragLevel;
  double _height = ReaderBrightnessBar.minPillHeight;

  double _levelAt(double dy) => (1 - dy / _height).clamp(0.0, 1.0).toDouble();

  void _update(double dy) {
    final level = _levelAt(dy);
    setState(() => _dragLevel = level);
    widget.onChanged(level);
  }

  void _end() {
    final level = _dragLevel;
    if (level == null) return;
    setState(() => _dragLevel = null);
    widget.onChangeEnd(level);
  }

  /// 條上分背光、加暗兩段。iOS 整條都是加暗段：不畫細線，顏色一律照背光段。
  static bool get _splitsDimZone => ReaderBrightness.dimZone < 1;

  static double _clamp(double level) => level.clamp(0.0, 1.0).toDouble();

  static String _percent(double level) => '${(level * 100).round()}%';

  void _nudge(double delta) => widget.onChangeEnd(_clamp(widget.level + delta));

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        _height = constraints.maxHeight;
        return _buildPill();
      },
    );
  }

  Widget _buildPill() {
    final menuStyle = widget.menuStyle;
    final level = _dragLevel ?? widget.level;
    final inDimZone = _splitsDimZone && level < ReaderBrightness.dimZone;
    final colors = widget.colors;
    // 有定色時到的那段是淺色（不透明，不隨跟隨系統變淡），加暗段用深色。
    final lightFill = colors != null && !inDimZone;
    final fillColor = colors == null
        ? (inDimZone ? menuStyle.accent : menuStyle.foreground)
        : (inDimZone ? menuStyle.foreground : colors.reached);
    final fillOpacity = lightFill
        ? 1.0
        : (widget.auto && _dragLevel == null ? 0.3 : 0.85);
    // 圖示整個被深色填色蓋住時改用選單底色，否則用前景色。
    final iconCovered =
        !lightFill &&
        fillOpacity > 0.5 &&
        _height * level >= AppSpacing.md + _iconSize;
    return Semantics(
      slider: true,
      label: context.ui('亮度'),
      value: widget.auto ? context.ui('跟隨系統') : _percent(level),
      increasedValue: _percent(_clamp(widget.level + _step)),
      decreasedValue: _percent(_clamp(widget.level - _step)),
      onIncrease: () => _nudge(_step),
      onDecrease: () => _nudge(-_step),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (details) => _update(details.localPosition.dy),
        onTapUp: (_) => _end(),
        onVerticalDragStart: (details) => _update(details.localPosition.dy),
        onVerticalDragUpdate: (details) => _update(details.localPosition.dy),
        onVerticalDragEnd: (_) => _end(),
        onVerticalDragCancel: _end,
        child: SizedBox(
          width: AppGlass.buttonSize,
          child: GlassSurface(
            borderRadius: AppRadius.pillShape,
            tint: colors?.unreached ?? widget.tint,
            grouped: false,
            child: ClipRRect(
              borderRadius: AppRadius.pillShape,
              child: Stack(
                children: [
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    height: _height * level,
                    child: ColoredBox(
                      color: fillColor.withValues(alpha: fillOpacity),
                    ),
                  ),
                  if (_splitsDimZone)
                    Positioned(
                      left: AppSpacing.md,
                      right: AppSpacing.md,
                      bottom: _height * ReaderBrightness.dimZone - 1,
                      height: 2,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: menuStyle.mutedForeground.withValues(
                            alpha: 0.6,
                          ),
                          borderRadius: AppRadius.pillShape,
                        ),
                      ),
                    ),
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: AppSpacing.md,
                    child: Icon(
                      inDimZone
                          ? Icons.dark_mode_rounded
                          : Icons.light_mode_rounded,
                      size: _iconSize,
                      color: iconCovered
                          ? menuStyle.background.withValues(alpha: 1)
                          : menuStyle.foreground,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

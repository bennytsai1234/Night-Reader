import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton_text.dart';
import 'package:night_reader/shared/widgets/text/drag_overflow_text.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';

/// 動作方塊：圓角塊，圖示在上、小字在下（Telegram 個人頁按鈕）。書籍詳情的
/// 動作列與失敗、空白畫面（[ActionTileRow]）共用；同一排只有這一種樣子，
/// 不分主要、次要。
class ActionTile extends StatelessWidget {
  const ActionTile({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.tooltip,
    this.labelLines = 1,
  });

  final IconData icon;
  final String label;

  /// null 時停用：變淡、點了沒反應。
  final VoidCallback? onTap;
  final String? tooltip;

  /// 字最多排幾行；整排的高度照最多行的那一塊（[ActionTileRow]）。
  final int labelLines;

  static const double height = 58;
  static const double _iconSize = 22;
  static const double _labelGap = 3;
  static const double _labelInset = AppSpacing.xs;
  static const TextStyle _labelStyle = AppTextStyles.uiXs;

  /// 實際多高：字放大到圖示加字放不進 [height] 時跟著長高。
  static double heightOf(BuildContext context) =>
      heightFor(MediaQuery.textScalerOf(context));

  /// 同 [heightOf]；給排版前就要知道高度、手上只有 [textScaler] 的地方。
  static double heightFor(TextScaler textScaler, {int labelLines = 1}) =>
      math.max(
        height,
        _iconSize +
            _labelGap +
            _labelHeight(textScaler, labelLines) +
            AppSpacing.xs * 2,
      );

  static double _labelHeight(TextScaler textScaler, int lines) =>
      textScaler.scale(_labelStyle.fontSize!) * _labelStyle.height! * lines;

  @override
  Widget build(BuildContext context) {
    final textScaler = MediaQuery.textScalerOf(context);
    // 停用時強調色換回一般字色，整顆再降透明度（[AppDisabled]）。
    final scheme = Theme.of(context).colorScheme;
    final color = onTap == null ? scheme.onSurface : scheme.primary;
    final text = UiText(
      label,
      maxLines: labelLines,
      textAlign: labelLines > 1 ? TextAlign.center : null,
      style: _labelStyle.copyWith(color: color),
    );
    Widget button = Semantics(
      button: true,
      enabled: onTap != null,
      label: context.ui(tooltip ?? label),
      excludeSemantics: true,
      // excludeSemantics 也排除了子樹手勢的點擊動作，要在這裡補上。
      onTap: onTap,
      child: PressScale(
        scale: 0.95,
        onTap: onTap,
        child: SizedBox(
          height: heightFor(textScaler, labelLines: labelLines),
          child: GlassSurface(
            borderRadius: AppRadius.cardMd,
            blur: false,
            tint: AppChrome.of(context).groupedSurface,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: _iconSize, color: color),
                const SizedBox(height: _labelGap),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: _labelInset),
                  child: labelLines == 1
                      ? DragOverflowText(child: text)
                      // 同一排有的一行、有的兩行時，圖示與第一行照樣對齊。
                      : SizedBox(
                          height: _labelHeight(textScaler, labelLines),
                          child: text,
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (onTap == null) {
      button = DisabledDim(child: button);
    }
    if (tooltip != null && tooltip != label) {
      button = Tooltip(message: context.ui(tooltip!), child: button);
    }
    return button;
  }
}

/// 狀態畫面上的一個動作；[onPressed] 是 null 時灰著留在原位。
class AppStateAction {
  const AppStateAction({
    required this.label,
    required this.icon,
    required this.onPressed,
  });

  final String label;
  final IconData icon;
  final VoidCallback? onPressed;
}

/// [ActionTile] 載入中的樣子：同一塊卡片底，圖示與字的位置各畫一塊，換上
/// 真正的動作時底色與大小都不變；[enabled] 是 false 時和停用的動作一樣淡。
class ActionTileSkeleton extends StatelessWidget {
  const ActionTileSkeleton({
    super.key,
    required this.label,
    this.enabled = true,
  });

  final String label;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final card = AppChrome.of(context).groupedSurface;
    final height = ActionTile.heightOf(context);
    final skeleton = LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        const inset = ActionTile._labelInset;
        final icon = groupedGlyphShape(ActionTile._iconSize).centeredIn(width);
        final text = GroupedItemShape.text(
          context,
          context.ui(label),
          style: ActionTile._labelStyle,
          width: width - inset * 2,
          maxLines: 1,
        ).centeredIn(width);
        final top =
            (height - icon.height - ActionTile._labelGap - text.height) / 2;
        return SkeletonShapes(
          height: height,
          shapes: (_) => [
            SkeletonShape(
              Offset.zero & Size(width, height),
              radius: AppRadius.cardMd,
              fill: card,
            ),
            ...icon.marksAt(Offset(0, top)),
            ...text.marksAt(
              Offset(0, top + icon.height + ActionTile._labelGap),
            ),
          ],
        );
      },
    );
    return enabled ? skeleton : DisabledDim(child: skeleton);
  }
}

/// 等寬的一排動作方塊，置中。每一塊是三等分的寬度，所以一塊、兩塊、三塊的
/// 畫面上方塊都一樣大；有字放不進一行時整排一起加寬，寬到滿了才換行，按鈕
/// 上的字不用拖就看得完。
class ActionTileRow extends StatelessWidget {
  const ActionTileRow({super.key, required this.actions});

  final List<AppStateAction> actions;

  static const double maxWidth = 360;
  static const double _gap = AppSpacing.sm;
  static const int _columns = 3;

  /// 為了放下字而加寬時，字的左右另外多留的空。
  static const double _breathing = AppSpacing.sm;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final width = math.min(constraints.maxWidth, maxWidth);
      final count = actions.length;
      final widest = (width - _gap * (count - 1)) / count;
      final column = (width - _gap * (_columns - 1)) / _columns;
      final painters = [
        for (final action in actions)
          TextPainter(
            text: skeletonTextSpan(
              context,
              text: context.ui(action.label),
              style: ActionTile._labelStyle,
            ),
            textDirection: Directionality.of(context),
            textScaler: MediaQuery.textScalerOf(context),
            locale: Localizations.maybeLocaleOf(context),
          )..layout(),
      ];
      const inset = ActionTile._labelInset * 2;
      final oneLine = painters.map((p) => p.width).reduce(math.max);
      final tileWidth = math.min(
        widest,
        math.max(column, oneLine.ceilToDouble() + inset + _breathing),
      );
      final lines = painters
          .map((p) {
            p.layout(maxWidth: math.max(0, tileWidth - inset));
            return p.computeLineMetrics().length;
          })
          .reduce(math.max);
      for (final painter in painters) {
        painter.dispose();
      }
      return Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          for (final (i, action) in actions.indexed) ...[
            if (i > 0) const SizedBox(width: _gap),
            SizedBox(
              width: tileWidth,
              child: ActionTile(
                icon: action.icon,
                label: action.label,
                onTap: action.onPressed,
                labelLines: lines,
              ),
            ),
          ],
        ],
      );
    },
  );
}

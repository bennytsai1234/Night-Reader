import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:night_reader/shared/widgets/action_tiles.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';

export 'package:night_reader/shared/widgets/action_tiles.dart'
    show AppStateAction;

enum AppStateTone { neutral, error }

/// Shared full-page state for empty, filtered-empty, and recoverable error views.
///
/// 圖示到按鈕整塊的中心，一律在頁首下緣到底部之間的 [centerAt]，有沒有說明、
/// 按鈕都一樣。放不下（鍵盤、橫拿、字放大）時從上緣排起、可以捲。
///
/// 呼叫端可以自己讓出頁首與底部，也可以整頁交給這裡：還沒讓出的由這裡讓出
/// （[_insetOf]）。
class AppStateView extends StatelessWidget {
  const AppStateView({
    super.key,
    required this.icon,
    required this.title,
    this.description,
    this.actions = const [],
    this.tone = AppStateTone.neutral,
  });

  final IconData icon;
  final String title;
  final String? description;

  /// 一排同樣大小、同樣顏色的方塊，最該按的排第一；最多三個。返回不放這裡，
  /// 在頁首左上角。
  final List<AppStateAction> actions;
  final AppStateTone tone;

  /// 整塊的中心在可用高度的哪裡；比正中間高一點，看起來才不會往下沉。
  static const double centerAt = 0.45;

  /// 頁首與底部系統區還沒讓出的部分。照手上的高度 [height] 比整頁矮多少判斷：
  /// 上方只補還差的（有的頁只讓出狀態列），少了上下兩段的一段是只讓出頁首。
  static EdgeInsets _insetOf(BuildContext context, double height) {
    final padding = MediaQuery.paddingOf(context);
    final taken = MediaQuery.sizeOf(context).height - height;
    return EdgeInsets.only(
      top: math.max(0, padding.top - taken),
      bottom: taken + 0.5 < padding.vertical ? padding.bottom : 0,
    );
  }

  /// 沒有說明與按鈕時，放在 [width] 寬裡看得完整塊要多高；和其他內容一起捲
  /// 的頁用它留位置。
  double heightFor(BuildContext context, double width) {
    assert(description == null && actions.isEmpty, '只量圖示與標題');
    const inset = AppSpacing.xxl * 2;
    return inset +
        _iconSize +
        AppSpacing.lg +
        GroupedItemShape.textSize(
          context,
          title,
          style: _titleStyle(context),
          maxWidth: math.min(width - inset, ActionTileRow.maxWidth),
        ).height.ceilToDouble();
  }

  static const double _iconSize = 40;

  static TextStyle _titleStyle(BuildContext context) {
    final theme = Theme.of(context);
    return theme.textTheme.titleMedium!.copyWith(
      color: theme.colorScheme.onSurface,
      fontWeight: FontWeight.w600,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final accent = tone == AppStateTone.error
        ? scheme.error
        : scheme.onSurfaceVariant;
    final descriptionText = description?.trim();

    return LayoutBuilder(
      builder: (context, constraints) {
        final bounded = constraints.hasBoundedHeight;
        final height = constraints.maxHeight;
        final inset = bounded ? _insetOf(context, height) : EdgeInsets.zero;
        // 在上面這一段裡置中，中心就落在 [centerAt]；比這一段高時往下長。
        final minHeight = bounded
            ? math.max(
                0.0,
                (height - inset.vertical) * centerAt * 2 - AppSpacing.xxl * 2,
              )
            : 0.0;

        return SingleChildScrollView(
          padding: inset + const EdgeInsets.all(AppSpacing.xxl),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: minHeight),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: ActionTileRow.maxWidth,
                ),
                child: Semantics(
                  container: true,
                  liveRegion: tone == AppStateTone.error,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(icon, size: _iconSize, color: accent),
                      const SizedBox(height: AppSpacing.lg),
                      _BalancedText(title, style: _titleStyle(context)),
                      if (descriptionText != null &&
                          descriptionText.isNotEmpty) ...[
                        const SizedBox(height: AppSpacing.sm),
                        _BalancedText(
                          descriptionText,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: scheme.onSurfaceVariant,
                            height: 1.45,
                          ),
                        ),
                      ],
                      if (actions.isNotEmpty) ...[
                        const SizedBox(height: AppSpacing.xl),
                        ActionTileRow(actions: actions),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 置中的多行標題與說明：每行排得一樣寬，最後一行不會只剩一兩個字（中文沒有
/// 空白可斷，照最大寬度排常把最後一個字擠到下一行）。行數維持照最大寬度
/// 排的行數，只把寬度收到不多出一行的最窄值。
class _BalancedText extends StatelessWidget {
  const _BalancedText(this.text, {this.style});

  final String text;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final effective = DefaultTextStyle.of(context).style.merge(style);
    final displayed = UiLanguageText.convert(context, text);
    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.maxWidth;
        final painter = TextPainter(
          text: TextSpan(text: displayed, style: effective),
          textAlign: TextAlign.center,
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          locale: Localizations.maybeLocaleOf(context),
        );
        int linesAt(double width) {
          painter.layout(maxWidth: width);
          return painter.computeLineMetrics().length;
        }

        var width = maxWidth;
        final lines = linesAt(maxWidth);
        if (lines > 1 && maxWidth.isFinite) {
          var narrow = 0.0;
          var wide = maxWidth;
          // 二分到 1 像素內就夠了。
          while (wide - narrow > 1) {
            final mid = (narrow + wide) / 2;
            if (linesAt(mid) > lines) {
              narrow = mid;
            } else {
              wide = mid;
            }
          }
          width = wide;
        }
        painter.dispose();
        return SizedBox(
          width: width,
          child: UiText(
            displayed,
            translate: false,
            style: effective,
            textAlign: TextAlign.center,
          ),
        );
      },
    );
  }
}

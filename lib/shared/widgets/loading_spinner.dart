import 'dart:ui' show SemanticsRole;

import 'package:flutter/material.dart';

/// 小轉圈：「載入更多」與列內的小狀態（`docs/design/components.md`「狀態視圖」）。
///
/// 平常是不定進度的 [CircularProgressIndicator]。系統要求移除動畫
/// （`MediaQuery.disableAnimations`）時改畫同顏色的靜止圓形箭頭，佔同樣的外框、
/// 整個圖形和轉圈一樣大，和 Android 的不定進度圈一致；這時不建轉圈，也就沒有一直
/// 重複的動畫，動畫中先不回收記憶體才會放開。系統設定在 App 開著時切換，跟著即時換。
class LoadingSpinner extends StatelessWidget {
  const LoadingSpinner({
    super.key,
    this.size,
    this.strokeWidth,
    this.color,
    this.semanticsLabel,
  });

  /// 外框邊長；沒給時是 [defaultSize]，同 [CircularProgressIndicator] 沒給大小
  /// 時的樣子。
  final double? size;

  /// 轉圈的線寬；沒給時照 [CircularProgressIndicator] 的預設。
  final double? strokeWidth;

  /// 沒給時照 [CircularProgressIndicator] 的取色順序（進度圈主題、再來主色）。
  final Color? color;

  /// 讀屏念的標籤；兩種樣子都是「載入中」的語意角色。
  final String? semanticsLabel;

  /// [CircularProgressIndicator] 沒給大小時的直徑（Material 的最小尺寸）。
  static const double defaultSize = 36;

  @override
  Widget build(BuildContext context) {
    if (!MediaQuery.disableAnimationsOf(context)) {
      final spinner = CircularProgressIndicator(
        strokeWidth: strokeWidth,
        color: color,
        semanticsLabel: semanticsLabel,
      );
      return size == null
          ? spinner
          : SizedBox.square(dimension: size, child: spinner);
    }
    final theme = ProgressIndicatorTheme.of(context);
    final box = size ?? defaultSize;
    // 轉圈的筆畫外緣：筆畫照 strokeAlign 跨在外框上（預設置中，外緣超出外框
    // 半個線寬）。
    final ring =
        box +
        (strokeWidth ?? theme.strokeWidth ?? _defaultStrokeWidth) *
            (1 +
                (theme.strokeAlign ??
                    CircularProgressIndicator.strokeAlignCenter));
    // 字形排字時上下位置會取整，最多偏半個像素：留 1 像素，尖端才不超出轉圈。
    final glyph = (ring - 1) / _glyphExtentRatio;
    return Semantics(
      label: semanticsLabel,
      role: SemanticsRole.loadingSpinner,
      child: SizedBox.square(
        dimension: box,
        child: OverflowBox(
          minWidth: glyph,
          maxWidth: glyph,
          minHeight: glyph,
          maxHeight: glyph,
          child: Icon(
            Icons.autorenew_rounded,
            size: glyph,
            color:
                color ?? theme.color ?? Theme.of(context).colorScheme.primary,
          ),
        ),
      ),
    );
  }

  /// [CircularProgressIndicator] 沒給線寬時的預設。
  static const double _defaultStrokeWidth = 4;

  /// 圓形箭頭可見範圍的最長邊佔字形大小的比例（24 格的字形裡，上下兩個箭頭
  /// 尖端之間高 20.6 格）。字形照「整個圖形的外緣 = 轉圈筆畫外緣」縮放，
  /// 看起來和轉圈一樣大；圓環比轉圈略小。
  static const double _glyphExtentRatio = 20.6 / 24;
}

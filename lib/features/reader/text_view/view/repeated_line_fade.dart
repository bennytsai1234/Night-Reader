import 'package:flutter/widgets.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';

import '../core/text_view_types.dart';
import '../measure/document_index.dart';
import '../pipeline/layout_pipeline.dart';

/// 翻完一屏才查兩屏交集內的行框。只記正文塊裡要淡的範圍，之後每幀只改字的透明度。
final class RepeatedLineFade extends AnimationController {
  RepeatedLineFade({required super.vsync})
    : super(value: 1, duration: AppMotion.pressDown + AppMotion.fade);

  /// 先暗下來那一段占整段的比例。
  static final double _dimEnd =
      AppMotion.pressDown.inMicroseconds /
      (AppMotion.pressDown + AppMotion.fade).inMicroseconds;

  final _bands = <BlockKey, Rect>{};

  Rect? bandOf(BlockKey key) => _bands[key];

  void show(
    LayoutPipeline pipeline,
    DocumentIndex index,
    double top,
    double bottom,
  ) {
    _bands.clear();
    for (final key in index.keysInRange(top, bottom)) {
      final blocks = pipeline.blocksOf(key.chapterIndex)?.blocks;
      final origin = index.topOf(key);
      if (blocks == null || key.blockIndex >= blocks.length || origin == null) {
        continue;
      }
      final block = blocks[key.blockIndex];
      if (block.isIllustration || block.isTitle) continue;
      final range = block.charRange;
      for (final line in pipeline.geometry.lineBoxes(
        key.chapterIndex,
        range.start,
        range.end,
      )) {
        if (line.top < top || line.bottom > bottom) continue;
        final band = Rect.fromLTRB(
          0,
          line.top - origin,
          pipeline.layoutSpec.contentWidth,
          line.bottom - origin,
        );
        _bands[key] = _bands[key]?.expandToInclude(band) ?? band;
      }
    }
    if (_bands.isNotEmpty) forward(from: 0);
  }

  /// 重畫原本淡著的字之後再清範圍。
  bool cancel() {
    if (!isAnimating) return false;
    value = 1;
    _bands.clear();
    return true;
  }

  /// 從原色暗到一半再回來，兩頭都接著靜止的樣子，停下那一刻不跳色。
  double get opacity {
    final dimmed = value < _dimEnd
        ? AppMotion.pressDownCurve.transform(value / _dimEnd)
        : 1 - AppMotion.fadeCurve.transform((value - _dimEnd) / (1 - _dimEnd));
    return 1 - 0.5 * dimmed;
  }
}

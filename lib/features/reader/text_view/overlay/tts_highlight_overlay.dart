import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';

import 'package:night_reader/features/reader/text_view/core/text_view_types.dart';

import 'mark_shape.dart';

/// 朗讀高亮：目前朗讀的句段鋪底，畫在字的下面，整句連成一塊
/// （[MarkShape]）。
///
/// 左右貼著句段的頭尾字，不是整行色帶；上下以行格為界。
final class TtsHighlightOverlay extends StatelessWidget {
  const TtsHighlightOverlay({
    super.key,
    required this.sentence,
    required this.rows,
    required this.color,
  });

  /// 這一句停穩時的行框，換句途中也是要停到的位置。
  final List<LineBox> sentence;

  /// 這一幀要畫的列（[MarkShape]）；換句途中和 [sentence] 不同。
  final List<Rect> rows;

  /// 鋪底色，已含使用者設定的深淺（不透明度）。
  final Color color;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: RepaintBoundary(
        child: CustomPaint(
          painter: TtsHighlightPainter(rows: rows, color: color),
          size: Size.infinite,
        ),
      ),
    );
  }
}

final class TtsHighlightPainter extends CustomPainter {
  const TtsHighlightPainter({required this.rows, required this.color});

  final List<Rect> rows;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (rows.isEmpty) return;
    canvas.drawPath(MarkShape.pathOf(rows), Paint()..color = color);
  }

  @override
  bool shouldRepaint(TtsHighlightPainter oldDelegate) =>
      oldDelegate.color != color || !listEquals(oldDelegate.rows, rows);
}

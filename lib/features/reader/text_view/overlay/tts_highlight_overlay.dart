import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';

import 'package:night_reader/features/reader/text_view/core/text_view_types.dart';

import 'mark_shape.dart';

/// 朗讀高亮：目前朗讀的句段鋪底，畫在字的下面，整句連成一塊
/// （[MarkShape]）。
final class TtsHighlightOverlay extends StatelessWidget {
  const TtsHighlightOverlay({
    super.key,
    required this.sentence,
    required this.color,
  });

  /// 目前朗讀句段在 viewport 座標中的行框。
  final List<LineBox> sentence;

  /// 鋪底色，已含使用者設定的深淺（不透明度）。
  final Color color;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: RepaintBoundary(
        child: CustomPaint(
          painter: TtsHighlightPainter(
            rows: MarkShape.rowsOf(sentence),
            color: color,
          ),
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

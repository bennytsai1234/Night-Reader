import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/widgets.dart';

import 'package:night_reader/core/models/reading/highlight.dart';
import 'package:night_reader/features/reader/text_view/core/text_view_types.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';

import 'mark_shape.dart';

/// 正文裡一個標註：[location] 是開頭（章節序號已經對到這台的目錄，章內
/// 第幾個字還要照那一章目前的正文解析），往後畫 [length] 個字，段落分隔
/// 不算。沒有錨點的（從 Legado 的備份轉來的）[unanchoredQuote] 是記下的
/// 原文，畫之前照它核對位置；有錨點的是 null。
typedef ReaderHighlightMark = ({
  int id,
  ReaderLocation location,
  int length,
  String? unanchoredQuote,
  HighlightColor color,
  HighlightStyle style,
});

/// 一個標註在 viewport 上要畫的東西：[boxes] 是字形範圍，每條視覺行一個框，
/// 底線照它畫；[rows] 是底色的每一列（[MarkShape]）。
typedef HighlightPaint = ({
  List<LineBox> boxes,
  List<Rect> rows,
  HighlightColor color,
  HighlightStyle style,
});

/// 標註的顏色。淺色、深色紙上都用同一組，底色以不透明度疊在字上。
extension HighlightColorValue on HighlightColor {
  Color get value => switch (this) {
    HighlightColor.amber => const Color(0xFFFFC857),
    HighlightColor.green => const Color(0xFF6CCB7A),
    HighlightColor.blue => const Color(0xFF5AA9FF),
    HighlightColor.pink => const Color(0xFFFF7FAF),
    HighlightColor.purple => const Color(0xFFB38CFF),
  };
}

/// 正文上的標註：底色墊在字的下面、連成一塊（同朗讀高亮，左右貼著頭尾字、
/// 上下以行格為界），底線畫在每一行字的下緣。不擋字、不接點擊；點已畫的標註由
/// 閱讀畫面照點到的字判斷。
final class HighlightMarksOverlay extends StatelessWidget {
  const HighlightMarksOverlay({super.key, required this.items});

  final List<HighlightPaint> items;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: RepaintBoundary(
        child: CustomPaint(
          painter: HighlightMarksPainter(items: items),
          size: Size.infinite,
        ),
      ),
    );
  }
}

final class HighlightMarksPainter extends CustomPainter {
  const HighlightMarksPainter({required this.items});

  final List<HighlightPaint> items;

  /// 底色的不透明度：比朗讀高亮的預設深一些，捲過去也一眼看得到。
  static const double fillAlpha = 0.32;
  static const double underlineAlpha = 0.9;
  static const double underlineWidth = 2;

  @override
  void paint(Canvas canvas, Size size) {
    for (final (:boxes, :rows, :color, :style) in items) {
      switch (style) {
        case HighlightStyle.fill:
          final paint = Paint()
            ..color = color.value.withValues(alpha: fillAlpha);
          canvas.drawPath(MarkShape.pathOf(rows), paint);
        case HighlightStyle.underline:
          final paint = Paint()
            ..color = color.value.withValues(alpha: underlineAlpha);
          for (final box in boxes) {
            // 行格下緣含行距，底線貼著那一行的字：取行格下方約一成處。
            final height = box.bottom - box.top;
            final y = box.bottom - height * 0.12;
            canvas.drawRRect(
              RRect.fromRectAndRadius(
                Rect.fromLTRB(
                  box.left,
                  y - underlineWidth / 2,
                  box.right,
                  y + underlineWidth / 2,
                ),
                const Radius.circular(underlineWidth / 2),
              ),
              paint,
            );
          }
      }
    }
  }

  @override
  bool shouldRepaint(HighlightMarksPainter old) {
    if (old.items.length != items.length) return true;
    for (var i = 0; i < items.length; i++) {
      final a = old.items[i];
      final b = items[i];
      if (a.color != b.color || a.style != b.style) return true;
      if (!sameLineBoxes(a.boxes, b.boxes)) return true;
      if (!listEquals(a.rows, b.rows)) return true;
    }
    return false;
  }
}

/// 標註清單列首的一條顏色，和正文上那個標註同色。
class HighlightColorBar extends StatelessWidget {
  const HighlightColorBar({super.key, required this.color});

  final HighlightColor color;

  @override
  Widget build(BuildContext context) => Container(
    width: 4,
    height: 28,
    decoration: BoxDecoration(
      color: color.value,
      borderRadius: BorderRadius.circular(2),
    ),
  );
}

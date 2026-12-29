import 'package:flutter/foundation.dart' show listEquals, mapEquals;
import 'package:flutter/widgets.dart';

import 'package:night_reader/features/reader/text_view/core/text_view_types.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';

import 'mark_shape.dart';

/// 正文裡一個書籤的位置：[location] 的章節序號已經對到這台的目錄，章內
/// 第幾個字還要照那一章目前的正文解析（正文變了照錨點找回同一句）。
typedef ReaderMark = ({int id, ReaderLocation location});

/// 書籤在正文旁的記號：書籤那一句開頭那一行，左側邊距畫一條細短線
/// （使用者 2026-11-02 從緞帶、短線、圓點三個候選選定）。
///
/// [lines] 是每個書籤那一行在 viewport 上的行框（只有排好、在附近的章節
/// 才有）；短線畫在左邊距中間，不擋字、不接點擊。
final class BookmarkMarksOverlay extends StatelessWidget {
  const BookmarkMarksOverlay({
    super.key,
    required this.lines,
    required this.textLeft,
    required this.color,
    this.growth = const {},
  });

  final List<LineBox> lines;

  /// 正在長出來或縮回去的短線：[lines] 的第幾條、現在長到幾成。
  final Map<int, Animation<double>> growth;

  /// 正文欄的左緣（viewport 座標），也就是左邊距的寬。
  final double textLeft;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: RepaintBoundary(
        child: CustomPaint(
          painter: _BookmarkMarksPainter(
            lines: lines,
            textLeft: textLeft,
            color: color,
            growth: growth,
          ),
        ),
      ),
    );
  }
}

final class _BookmarkMarksPainter extends CustomPainter {
  _BookmarkMarksPainter({
    required this.lines,
    required this.textLeft,
    required this.color,
    required this.growth,
  }) : super(
         repaint: growth.isEmpty
             ? null
             : Listenable.merge(growth.values.toList()),
       );

  final List<LineBox> lines;
  final Map<int, Animation<double>> growth;
  final double textLeft;
  final Color color;

  static const double _width = 3;

  /// 短線佔那一行行框的幾成高，和字差不多高。
  static const double _heightFactor = 0.7;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.clipRect(Offset.zero & size);
    // 左邊距中間；邊距窄到放不下時貼著畫面左緣。
    final centerX = (textLeft / 2).clamp(_width, double.infinity);
    final paint = Paint()..color = color;
    for (final (i, line) in lines.indexed) {
      final grown = growth[i]?.value ?? 1;
      if (grown <= 0) continue;
      final height = (line.bottom - line.top) * _heightFactor * grown;
      final centerY = (line.top + line.bottom) / 2;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(
            center: Offset(centerX, centerY),
            width: _width,
            height: height,
          ),
          const Radius.circular(_width / 2),
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_BookmarkMarksPainter old) =>
      old.color != color ||
      old.textLeft != textLeft ||
      !mapEquals(old.growth, growth) ||
      !_sameLines(old.lines, lines);

  static bool _sameLines(List<LineBox> a, List<LineBox> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].top != b[i].top || a[i].bottom != b[i].bottom) return false;
    }
    return true;
  }
}

/// 剛加了書籤的那一句亮起來再退掉：和朗讀高亮同一種底色與形狀
/// （[MarkShape]），墊在字下。
final class BookmarkFlashOverlay extends StatelessWidget {
  const BookmarkFlashOverlay({
    super.key,
    required this.sentences,
    required this.covered,
    required this.color,
  });

  /// 正在亮的每一句：要畫的列，和現在亮到幾成。
  final List<({List<Rect> rows, Animation<double> glow})> sentences;

  /// 已經鋪了底色的地方（標註、正在朗讀的那一句）。那裡不再疊一層，不會
  /// 變成更深的一塊。
  final List<List<Rect>> covered;

  /// 亮到底的顏色，已含使用者設定的深淺。
  final Color color;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: RepaintBoundary(
        child: CustomPaint(
          painter: _BookmarkFlashPainter(
            sentences: sentences,
            covered: covered,
            color: color,
          ),
          size: Size.infinite,
        ),
      ),
    );
  }
}

final class _BookmarkFlashPainter extends CustomPainter {
  _BookmarkFlashPainter({
    required this.sentences,
    required this.covered,
    required this.color,
  }) : super(
         repaint: Listenable.merge([
           for (final (rows: _, :glow) in sentences) glow,
         ]),
       );

  final List<({List<Rect> rows, Animation<double> glow})> sentences;
  final List<List<Rect>> covered;
  final Color color;

  /// 每一句真正要塗的範圍：扣掉已經有底色的，兩個書籤在同一句時也只塗一次。
  late final List<Path> _paths = () {
    var taken = Path();
    for (final rows in covered) {
      taken = Path.combine(PathOperation.union, taken, MarkShape.pathOf(rows));
    }
    return [
      for (final (:rows, glow: _) in sentences)
        () {
          final whole = MarkShape.pathOf(rows);
          final own = Path.combine(PathOperation.difference, whole, taken);
          taken = Path.combine(PathOperation.union, taken, whole);
          return own;
        }(),
    ];
  }();

  @override
  void paint(Canvas canvas, Size size) {
    for (final (i, (rows: _, :glow)) in sentences.indexed) {
      final strength = glow.value;
      if (strength <= 0) continue;
      canvas.drawPath(
        _paths[i],
        Paint()..color = color.withValues(alpha: color.a * strength),
      );
    }
  }

  @override
  bool shouldRepaint(_BookmarkFlashPainter old) =>
      old.color != color ||
      old.sentences.length != sentences.length ||
      old.covered.length != covered.length ||
      [
        for (final (i, sentence) in sentences.indexed)
          old.sentences[i].glow != sentence.glow ||
              !listEquals(old.sentences[i].rows, sentence.rows),
        for (final (i, rows) in covered.indexed)
          !listEquals(old.covered[i], rows),
      ].contains(true);
}

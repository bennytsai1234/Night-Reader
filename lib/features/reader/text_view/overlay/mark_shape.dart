import 'dart:math' as math;
import 'dart:ui';

import 'package:night_reader/features/reader/text_view/core/text_view_types.dart';

/// 朗讀高亮與標註底色的形狀：同一句（同一個標註）的每一行連成一整塊，外框
/// 與轉折處都是圓角。整塊畫成一條路徑，行與行交界的半透明色不會疊深。
abstract final class MarkShape {
  /// 左右比字寬出多少，讓底色包住字而不是切齊字緣。
  static const double pad = 4;
  static const double _radius = 7;

  /// 上下兩行的左緣（或右緣）只差這麼多時對齊到外側：更小的缺口放不下兩個
  /// 圓角，看起來像沒對齊。
  static const double _snap = _radius * 2;

  /// 行框併成要畫的每一列：左右外擴，相連的行差一點點的邊對齊。
  static List<Rect> rowsOf(Iterable<LineBox> lines) {
    final rows = [
      for (final line in lines)
        Rect.fromLTRB(line.left - pad, line.top, line.right + pad, line.bottom),
    ];
    // 對齊一條邊可能讓它和再下一行又只差一點點，做到不再變動；邊只往外
    // 移到另一行的邊，一定會停。
    for (var changed = true; changed;) {
      changed = false;
      for (var i = 1; i < rows.length; i++) {
        final above = rows[i - 1];
        final below = rows[i];
        if (!_connected(above, below)) continue;
        final left = math.min(above.left, below.left);
        final right = math.max(above.right, below.right);
        final snapLeft = (above.left - below.left).abs() < _snap;
        final snapRight = (above.right - below.right).abs() < _snap;
        Rect aligned(Rect row) => Rect.fromLTRB(
          snapLeft ? left : row.left,
          row.top,
          snapRight ? right : row.right,
          row.bottom,
        );
        rows[i - 1] = aligned(above);
        rows[i] = aligned(below);
        changed |= rows[i - 1] != above || rows[i] != below;
      }
    }
    return rows;
  }

  /// [sentences] 依閱讀順序接成一條，取 [tail] 到 [head] 這一段。單位是句：
  /// 0 是第一句的開頭，1.5 是第二句走到一半（照畫出來的寬度算）。
  static List<Rect> between(
    List<List<Rect>> sentences, {
    required double tail,
    required double head,
  }) {
    final result = <Rect>[];
    for (final (index, rows) in sentences.indexed) {
      final from = (tail - index).clamp(0.0, 1.0);
      final to = (head - index).clamp(0.0, 1.0);
      if (to <= from) continue;
      final length = rows.fold(0.0, (sum, row) => sum + row.width);
      var walked = 0.0;
      for (final row in rows) {
        // 整句都在範圍裡時不經計算，停穩的位置沒有浮點誤差。
        final left = from == 0
            ? row.left
            : math.max(row.left, row.left + from * length - walked);
        final right = to == 1
            ? row.right
            : math.min(row.right, row.left + to * length - walked);
        walked += row.width;
        if (right <= left) continue;
        final part = Rect.fromLTRB(left, row.top, right, row.bottom);
        final last = result.isEmpty ? null : result.last;
        // 前一句的句尾和這一句的句首在同一行。
        if (last != null && _sameRow(last, part)) {
          result.last = last.expandToInclude(part);
        } else {
          result.add(part);
        }
      }
    }
    return result;
  }

  /// 相連的列圍成一塊；沒有相連的（段落之間空很開、上一行的開頭在下一行的
  /// 結尾右邊）各自一塊。
  static Path pathOf(List<Rect> rows) {
    final path = Path();
    for (var start = 0; start < rows.length;) {
      var end = start + 1;
      while (end < rows.length && _connected(rows[end - 1], rows[end])) {
        end++;
      }
      _addBlock(path, rows.sublist(start, end));
      start = end;
    }
    return path;
  }

  static bool _sameRow(Rect a, Rect b) =>
      math.min(a.bottom, b.bottom) - math.max(a.top, b.top) >
      math.min(a.height, b.height) / 2;

  /// 行距大時字框之間有空隙，不到一行高就算相連。
  static bool _connected(Rect above, Rect below) =>
      below.top - above.bottom < math.min(above.height, below.height) &&
      below.top > above.top &&
      math.min(above.right, below.right) > math.max(above.left, below.left);

  static void _addBlock(Path path, List<Rect> rows) {
    // 上下兩列之間換寬度的高度：比較寬的那一列到自己的邊為止，空隙歸窄的。
    double step(Rect above, Rect below, {required bool aboveWider}) =>
        above.bottom > below.top
        ? (above.bottom + below.top) / 2
        : aboveWider
        ? above.bottom
        : below.top;
    final right = <Offset>[Offset(rows.first.right, rows.first.top)];
    final left = <Offset>[Offset(rows.first.left, rows.first.top)];
    for (var i = 1; i < rows.length; i++) {
      final above = rows[i - 1];
      final below = rows[i];
      if (above.right != below.right) {
        final y = step(above, below, aboveWider: above.right > below.right);
        right
          ..add(Offset(above.right, y))
          ..add(Offset(below.right, y));
      }
      if (above.left != below.left) {
        final y = step(above, below, aboveWider: above.left < below.left);
        left
          ..add(Offset(above.left, y))
          ..add(Offset(below.left, y));
      }
    }
    right.add(Offset(rows.last.right, rows.last.bottom));
    left.add(Offset(rows.last.left, rows.last.bottom));
    final corners = [...right, ...left.reversed];
    for (var i = 0; i < corners.length; i++) {
      final corner = corners[i];
      final enter = _toward(
        corner,
        corners[i == 0 ? corners.length - 1 : i - 1],
      );
      final leave = _toward(corner, corners[(i + 1) % corners.length]);
      if (i == 0) {
        path.moveTo(enter.dx, enter.dy);
      } else {
        path.lineTo(enter.dx, enter.dy);
      }
      path.quadraticBezierTo(corner.dx, corner.dy, leave.dx, leave.dy);
    }
    path.close();
  }

  /// 從轉角往 [next] 走一個圓角；邊太短時走到一半，留給另一端的圓角。
  static Offset _toward(Offset corner, Offset next) {
    final edge = next - corner;
    final length = edge.distance;
    if (length == 0) return corner;
    return corner + edge * (math.min(_radius, length / 2) / length);
  }
}

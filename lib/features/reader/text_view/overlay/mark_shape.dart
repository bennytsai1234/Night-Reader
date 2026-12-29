import 'dart:math' as math;
import 'dart:ui';

import 'package:night_reader/features/reader/text_view/core/text_view_types.dart';

/// 朗讀高亮與標註底色的形狀：同一句（同一個標註）的每一行連成一整塊，邊角
/// 是直角。整塊畫成一條路徑，行與行交界的半透明色不會疊深。
abstract final class MarkShape {
  /// 上下兩行的左緣（或右緣）只差這麼多時對齊到外側，不留看起來像沒對齊的
  /// 小缺口。
  static const double _snap = 14;

  /// 每一行底色的框（`TextGeometry` 的 `fill`）變成要畫的列：相連的行差一點點
  /// 的邊對齊。
  static List<Rect> rowsOf(Iterable<LineBox> lines) {
    final rows = [
      for (final line in lines)
        Rect.fromLTRB(line.left, line.top, line.right, line.bottom),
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
    path.addPolygon([...right, ...left.reversed], true);
  }
}

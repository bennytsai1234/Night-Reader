import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

/// 每一章在地圖上的位置：一章一格，由左往右、由上往下，上緣對齊，高低就是
/// 長短。地圖的單位和正文的邏輯像素一樣，所以放大到 1 倍時一章正好是正文的
/// 寬；全書排成和畫面差不多的比例。
///
/// 一排像一行字：每十章空一格，一排是十的倍數，同一欄永遠是同一個尾數。
/// 章數不多時五章一組，更少就不分。
final class BookMapLayout {
  BookMapLayout._(this._rects, this._lefts, this._row, this.cell, this.size);

  /// 章與章之間空多少，照章寬的比例。
  static const double _gutter = .34;

  /// 組與組之間多空多少，照一章佔的寬。
  static const double _breath = .8;

  static const int _sampled = 400;

  /// [heights] 是各章照正文大小排出來大約多高。
  factory BookMapLayout.arrange({
    required Float64List heights,
    required double chapterWidth,
    required Size area,
  }) {
    final count = heights.length;
    // 少數特別長的章不撐高每一排：照九成的章放得下的高度，超過的縮進格子。
    // 幾千章只抽幾百章來看就夠準。
    final step = (count / _sampled).ceil();
    final sorted = [for (var i = 0; i < count; i += step) heights[i]]..sort();
    final cell = math.max(
      sorted[((sorted.length - 1) * .9).floor()],
      chapterWidth * .5,
    );
    final group = count >= 120
        ? 10
        : count >= 40
        ? 5
        : 0;
    double leftOf(int column, double pitch) =>
        (column + (group == 0 ? 0 : column ~/ group) * _breath) * pitch;
    double widthOf(int columns, double pitch) =>
        leftOf(math.min(columns, count) - 1, pitch) + chapterWidth;
    double heightOf(int columns, double gap) =>
        (count / columns).ceil() * (cell + gap) - gap;

    final tight = chapterWidth * (1 + _gutter);
    final leastGap = math.max(chapterWidth * _gutter, cell * .2);
    final stride = math.max(1, group);
    final most = math.max(12, math.sqrt(count * 60).ceil()) + group;
    var columns = stride;
    var best = 0.0;
    for (var c = stride; c <= math.min(count + stride, most); c += stride) {
      final zoom = math.min(
        area.width / widthOf(c, tight),
        area.height / heightOf(c, leastGap),
      );
      if (zoom > best) {
        best = zoom;
        columns = c;
      }
    }
    // 剩下的寬分給章與章之間，剩下的高分給排與排之間，都有上限。
    final pitch = math.min(
      chapterWidth * 2.2,
      tight * math.max(1, area.width / best / widthOf(columns, tight)),
    );
    final rows = (count / columns).ceil();
    final gap = rows < 2
        ? leastGap
        : ((area.height / best - rows * cell) / (rows - 1))
              .clamp(leastGap, math.max(leastGap, cell * .5))
              .toDouble();
    final lefts = Float64List.fromList([
      for (var c = 0; c < columns; c++) leftOf(c, pitch),
    ]);
    final rects = Float64List(count * 4);
    for (var i = 0; i < count; i++) {
      final left = lefts[i % columns];
      final top = i ~/ columns * (cell + gap);
      final height = heights[i];
      rects[i * 4] = left;
      rects[i * 4 + 1] = top;
      rects[i * 4 + 2] = left + chapterWidth;
      rects[i * 4 + 3] = top + (height < cell ? height : cell);
    }
    return BookMapLayout._(
      rects,
      lefts,
      cell + gap,
      cell,
      Size(widthOf(columns, pitch), heightOf(columns, gap)),
    );
  }

  final Float64List _rects;

  /// 每一欄的左緣。
  final Float64List _lefts;
  final double _row;

  /// 一格最高多高。
  final double cell;

  /// 排與排之間空多高。
  double get rowGap => _row - cell;

  /// 整本書佔的範圍，從 (0, 0) 起。
  final Size size;

  int get length => _rects.length >> 2;

  Rect rectOf(int chapter) {
    final i = chapter * 4;
    return Rect.fromLTRB(
      _rects[i],
      _rects[i + 1],
      _rects[i + 2],
      _rects[i + 3],
    );
  }

  /// 碰得到 [view] 的章；超過 [limit] 章就傳回 null（太遠了，逐章看沒有意義）。
  List<int>? chaptersIn(Rect view, {required int limit}) {
    final columns = _lefts.length;
    final width = _rects[2] - _rects[0];
    var firstColumn = 0;
    while (firstColumn < columns && _lefts[firstColumn] + width < view.left) {
      firstColumn++;
    }
    var lastColumn = columns - 1;
    while (lastColumn >= 0 && _lefts[lastColumn] > view.right) {
      lastColumn--;
    }
    final firstRow = math.max(0, (view.top / _row).floor());
    final lastRow = (view.bottom / _row).floor();
    final found = <int>[];
    for (var row = firstRow; row <= lastRow; row++) {
      if (row * columns >= length) break;
      for (var column = firstColumn; column <= lastColumn; column++) {
        final chapter = row * columns + column;
        if (chapter >= length) break;
        if (_rects[chapter * 4 + 3] < view.top) continue;
        if (found.length == limit) return null;
        found.add(chapter);
      }
    }
    return found;
  }

  /// 離 [point] 最近的一章，與點在那一章的什麼地方（0 到 1）。
  ({int chapter, double fraction}) nearest(Offset point) {
    var best = 0;
    var distance = double.infinity;
    for (var i = 0; i < length; i++) {
      final rect = rectOf(i);
      final dx = math.max(
        0.0,
        math.max(rect.left - point.dx, point.dx - rect.right),
      );
      final dy = math.max(
        0.0,
        math.max(rect.top - point.dy, point.dy - rect.bottom),
      );
      final d = dx * dx + dy * dy;
      if (d < distance) {
        distance = d;
        best = i;
        if (d == 0) break;
      }
    }
    final rect = rectOf(best);
    return (
      chapter: best,
      fraction: ((point.dy - rect.top) / rect.height).clamp(0.0, 1.0),
    );
  }

  Offset pointOf(int chapter, double fraction) {
    final rect = rectOf(chapter);
    return Offset(rect.center.dx, rect.top + rect.height * fraction);
  }
}

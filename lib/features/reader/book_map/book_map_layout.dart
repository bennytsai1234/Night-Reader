import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

/// 每一章在地圖上的位置：一章一格，由左往右、由上往下，上緣對齊，高低就是
/// 長短。地圖的單位和正文的邏輯像素一樣，所以放大到 1 倍時一章正好是正文的
/// 寬；全書排成和畫面差不多的比例。
final class BookMapLayout {
  BookMapLayout._(
    this._rects,
    this._columns,
    this._pitch,
    this._row,
    this.size,
  );

  /// 格子之間空多少，照章寬的比例。
  static const double _gutter = .34;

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
    var pitch = chapterWidth * (1 + _gutter);
    final row = cell + chapterWidth * _gutter;
    Size sizeOf(int columns) => Size(
      (math.min(columns, count) - 1) * pitch + chapterWidth,
      (count / columns).ceil() * row - chapterWidth * _gutter,
    );
    double zoomOf(Size size) =>
        math.min(area.width / size.width, area.height / size.height);

    final guess = math.sqrt(count * row * area.width / (area.height * pitch));
    var columns = 1;
    var best = 0.0;
    for (
      var c = math.max(1, (guess * .5).floor());
      c <= math.max(1, (guess * 2.5).ceil());
      c++
    ) {
      final zoom = zoomOf(sizeOf(c));
      if (zoom > best) {
        best = zoom;
        columns = c;
      }
    }
    // 排數湊不到剛好時多出來的寬，分給章與章之間，不全堆在書的兩側。
    pitch = math.min(
      chapterWidth * 2.6,
      pitch * math.max(1, area.width / best / sizeOf(columns).width),
    );
    final rects = Float64List(count * 4);
    for (var i = 0; i < count; i++) {
      final left = i % columns * pitch;
      final top = i ~/ columns * row;
      final height = heights[i];
      rects[i * 4] = left;
      rects[i * 4 + 1] = top;
      rects[i * 4 + 2] = left + chapterWidth;
      rects[i * 4 + 3] = top + (height < cell ? height : cell);
    }
    return BookMapLayout._(rects, columns, pitch, row, sizeOf(columns));
  }

  final Float64List _rects;
  final int _columns;
  final double _pitch;
  final double _row;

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
    final width = _rects[2] - _rects[0];
    final firstColumn = math.max(0, ((view.left - width) / _pitch).ceil());
    final lastColumn = math.min(_columns - 1, (view.right / _pitch).floor());
    final firstRow = math.max(0, (view.top / _row).floor());
    final lastRow = (view.bottom / _row).floor();
    final found = <int>[];
    for (var row = firstRow; row <= lastRow; row++) {
      if (row * _columns >= length) break;
      for (var column = firstColumn; column <= lastColumn; column++) {
        final chapter = row * _columns + column;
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

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

/// 地圖的三種候選。差在每章怎麼排、看過聽過的顏色，與原處怎麼標。
enum BookMapLook {
  /// 長卷：各章由上往下接著排成一欄一欄，和正文往下讀的方向一樣。
  scroll,

  /// 格子：一章一格，由左往右、由上往下。
  tiles,

  /// 一卷一排：每章是一根直條、底部對齊，高低就是長短，每一卷另起一排。
  volumes,
}

/// 每一章在地圖上的位置。地圖的單位和正文的邏輯像素一樣，所以放大到 1 倍
/// 時一章正好是正文的寬；全書排成和畫面差不多的比例。
///
/// 章照「道」分組：長卷的一道是一欄，另外兩種的一道是一排。找畫面上有哪些
/// 章只看碰得到的道，不必整本走一遍。
final class BookMapLayout {
  BookMapLayout._(this._rects, this._lanes, this.size);

  /// [heights] 是各章照正文大小排出來大約多高。[breaks] 是每一卷的第一章
  /// （只有 [BookMapLook.volumes] 用）。
  factory BookMapLayout.arrange({
    required BookMapLook look,
    required List<double> heights,
    required double chapterWidth,
    required Size area,
    List<int> breaks = const [],
  }) => switch (look) {
    BookMapLook.scroll => _columns(heights, chapterWidth, area),
    BookMapLook.tiles => _rows(
      heights,
      chapterWidth,
      area,
      gutter: .34,
      bottomAligned: false,
    ),
    BookMapLook.volumes => _rows(
      heights,
      chapterWidth,
      area,
      gutter: .3,
      bottomAligned: true,
      breaks: breaks,
    ),
  };

  final Float64List _rects;
  final List<_Lane> _lanes;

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
    final found = <int>[];
    for (var l = _firstLane(view); l < _lanes.length; l++) {
      final lane = _lanes[l];
      if (lane.vertical
          ? lane.bounds.left > view.right
          : lane.bounds.top > view.bottom) {
        break;
      }
      final from = lane.vertical ? view.top : view.left;
      final to = lane.vertical ? view.bottom : view.right;
      var low = lane.first;
      var high = lane.last + 1;
      while (low < high) {
        final middle = (low + high) >> 1;
        final rect = rectOf(middle);
        if ((lane.vertical ? rect.bottom : rect.right) < from) {
          low = middle + 1;
        } else {
          high = middle;
        }
      }
      for (var i = low; i <= lane.last; i++) {
        final rect = rectOf(i);
        if ((lane.vertical ? rect.top : rect.left) > to) break;
        if (found.length == limit) return null;
        found.add(i);
      }
    }
    return found;
  }

  int _firstLane(Rect view) {
    var low = 0;
    var high = _lanes.length;
    while (low < high) {
      final middle = (low + high) >> 1;
      final lane = _lanes[middle];
      final end = lane.vertical ? lane.bounds.right : lane.bounds.bottom;
      if (end < (lane.vertical ? view.left : view.top)) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    return low;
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
    final fraction = rect.height <= 0
        ? 0.0
        : ((point.dy - rect.top) / rect.height).clamp(0.0, 1.0).toDouble();
    return (chapter: best, fraction: fraction);
  }

  Offset pointOf(int chapter, double fraction) {
    final rect = rectOf(chapter);
    return Offset(rect.center.dx, rect.top + rect.height * fraction);
  }

  static BookMapLayout _columns(List<double> heights, double width, Size area) {
    final pitch = width * 1.16;
    final longest = heights.fold<double>(1, math.max);
    var total = 0.0;
    for (final height in heights) {
      total += height;
    }
    // 章與章之間在整本攤開時要剩大約一個像素，看得出一章一章。
    final columnsGuess = math.max(
      1.0,
      math.sqrt(total * area.width / (area.height * pitch)),
    );
    final gap = math.max(width * .06, columnsGuess * pitch / area.width);
    total += gap * heights.length;
    var columns = math.max(
      1,
      math.sqrt(total * area.width / (area.height * pitch)).round(),
    );
    final rects = Float64List(heights.length * 4);
    while (true) {
      final target = math.max(longest, total / columns);
      final lanes = <_Lane>[];
      var x = 0.0;
      var y = 0.0;
      var first = 0;
      var bottom = 0.0;
      void close(int last) {
        lanes.add(_Lane(first, last, Rect.fromLTRB(x, 0, x + width, y - gap)));
        bottom = math.max(bottom, y - gap);
      }

      for (var i = 0; i < heights.length; i++) {
        if (y > 0 && y + heights[i] / 2 > target) {
          close(i - 1);
          first = i;
          x += pitch;
          y = 0;
        }
        _put(rects, i, x, y, width, heights[i]);
        y += heights[i] + gap;
      }
      close(heights.length - 1);
      final size = Size(x + width, bottom);
      // 章長差很多時會多排出幾欄，比畫面寬：減一欄再排。
      if (columns > 1 && size.width / size.height > area.aspectRatio * 1.12) {
        columns--;
        continue;
      }
      return BookMapLayout._(rects, lanes, size);
    }
  }

  static BookMapLayout _rows(
    List<double> heights,
    double width,
    Size area, {
    required double gutter,
    required bool bottomAligned,
    List<int> breaks = const [],
  }) {
    var pitch = width * (1 + gutter);
    // 少數特別長的章不撐高每一排：照九成的章放得下的高度，超過的縮進格子。
    final sorted = List<double>.of(heights)..sort();
    final tall = sorted[((sorted.length - 1) * .9).floor()];
    final cell = math.max(tall, width * .5);
    final rowHeight = cell + width * gutter;
    final groups = <(int, int)>[];
    final starts = {0, ...breaks}.toList()..sort();
    for (var g = 0; g < starts.length; g++) {
      final end = g + 1 < starts.length ? starts[g + 1] : heights.length;
      if (end > starts[g]) groups.add((starts[g], end));
    }
    var groupGap = rowHeight * .5;
    ({double width, double height, double zoom}) fit(int columns) {
      var rows = 0;
      for (final (from, to) in groups) {
        rows += ((to - from) / columns).ceil();
      }
      final w = (math.min(columns, heights.length) - 1) * pitch + width;
      final h =
          rows * rowHeight + (groups.length - 1) * groupGap - width * gutter;
      return (
        width: w,
        height: h,
        zoom: math.min(area.width / w, area.height / h),
      );
    }

    final guess = math.sqrt(
      heights.length * rowHeight * area.width / (area.height * pitch),
    );
    var columns = 1;
    var best = 0.0;
    for (
      var c = math.max(1, (guess * .5).floor());
      c <= math.max(1, (guess * 2.5).ceil());
      c++
    ) {
      final zoom = fit(c).zoom;
      if (zoom > best) {
        best = zoom;
        columns = c;
      }
    }
    // 每一卷要另起一排，排數湊不到剛好：多出來的寬分給章與章之間，多出來的
    // 高分給卷與卷之間，不全堆在書的兩側。
    final loose = fit(columns);
    pitch = math.min(
      width * 2.6,
      pitch * math.max(1, area.width / loose.zoom / loose.width),
    );
    if (groups.length > 1) {
      final spare = area.height / loose.zoom - loose.height;
      groupGap = math.min(
        rowHeight * 3,
        groupGap + spare / (groups.length - 1),
      );
    }
    final rects = Float64List(heights.length * 4);
    final lanes = <_Lane>[];
    var y = 0.0;
    for (final (g, (from, to)) in groups.indexed) {
      if (g > 0) y += groupGap;
      for (var first = from; first < to; first += columns) {
        final last = math.min(to, first + columns) - 1;
        for (var i = first; i <= last; i++) {
          final height = math.min(heights[i], cell);
          _put(
            rects,
            i,
            (i - first) * pitch,
            bottomAligned ? y + cell - height : y,
            width,
            height,
          );
        }
        lanes.add(
          _Lane.row(
            first,
            last,
            Rect.fromLTRB(0, y, (last - first) * pitch + width, y + cell),
          ),
        );
        y += rowHeight;
      }
    }
    final fitted = fit(columns);
    return BookMapLayout._(rects, lanes, Size(fitted.width, fitted.height));
  }

  static void _put(
    Float64List rects,
    int chapter,
    double left,
    double top,
    double width,
    double height,
  ) {
    final i = chapter * 4;
    rects[i] = left;
    rects[i + 1] = top;
    rects[i + 2] = left + width;
    rects[i + 3] = top + height;
  }
}

/// 一欄或一排，裝著連續的 [first] 到 [last] 章。
final class _Lane {
  const _Lane(this.first, this.last, this.bounds) : vertical = true;
  const _Lane.row(this.first, this.last, this.bounds) : vertical = false;

  final int first;
  final int last;
  final Rect bounds;

  /// 章沿著直的方向排。
  final bool vertical;
}

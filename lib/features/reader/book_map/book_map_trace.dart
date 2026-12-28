import 'dart:math' as math;

/// 一段正文讀過的樣子。同一段可以又是以前看過、又是聽過。
abstract final class BookMapMark {
  /// 這一遍看過。
  static const int seen = 1;

  /// 朗讀念過。
  static const int heard = 2;

  /// 以前看過（重刷之前的每一遍併在一起）。
  static const int before = 4;
}

/// 一章裡連續、讀過的樣子相同的一段；[from]、[to] 是章內比例（0 到 1）。
typedef BookMapPart = ({double from, double to, int marks});

/// 整本書看過、聽過與以前看過哪些地方。位置是「第幾章 + 章內比例」，例如
/// 12.25 是第 12 章讀到四分之一；每一種都是不重疊、照順序的 `[起, 迄)`。
final class BookMapTrace {
  BookMapTrace({
    List<(double, double)> seen = const [],
    List<(double, double)> heard = const [],
    List<(double, double)> before = const [],
  }) : _layers = [
         (BookMapMark.seen, seen),
         (BookMapMark.heard, heard),
         (BookMapMark.before, before),
       ];

  /// 原型用的假紀錄：讀到 [now]，中間有幾段跳過、兩晚是聽的，後面偷看過
  /// 一小段。[reread] 時是第二遍：以前整本看過，這一遍讀到 [now]。同樣的
  /// 輸入每次都一樣。
  factory BookMapTrace.sample({
    required int chapterCount,
    required double now,
    bool reread = false,
  }) {
    final end = chapterCount.toDouble();
    final random = math.Random(chapterCount * 31 + 7);
    double at(double share) => end * share;
    final heard = <(double, double)>[
      (at(.17), at(.183)),
      if (reread) (at(.42), at(.445)) else (now, math.min(end, now + at(.02))),
      if (reread) (at(.86), at(.875)),
    ].where((range) => range.$2 > range.$1).toList();

    /// [from] 到 [to] 之間偶爾有整章或半章沒看。
    List<(double, double)> readThrough(double from, double to) {
      final ranges = <(double, double)>[];
      var start = from;
      for (var chapter = from.ceil(); chapter < to; chapter++) {
        if (random.nextDouble() > .025) continue;
        final gap = chapter + random.nextDouble() * .6;
        if (gap > start) ranges.add((start, math.min(gap, to)));
        start = gap + .3 + random.nextDouble() * 1.4;
      }
      if (start < to) ranges.add((start, to));
      return ranges;
    }

    return BookMapTrace(
      seen: [
        for (final range in readThrough(0, now))
          // 聽過、還沒自己看過的那一晚留給朗讀的顏色。
          ..._without(range, heard.first),
        if (!reread && at(.52) > now + 1) (at(.52), at(.52) + .4),
      ],
      heard: heard,
      before: reread ? readThrough(0, at(.93)) : const [],
    );
  }

  static Iterable<(double, double)> _without(
    (double, double) range,
    (double, double) hole,
  ) => [
    (range.$1, math.min(range.$2, hole.$1)),
    (math.max(range.$1, hole.$2), range.$2),
  ].where((part) => part.$2 > part.$1);

  final List<(int, List<(double, double)>)> _layers;

  /// 第 [chapter] 章從頭到尾切成幾段，相鄰的段樣子不同；沒碰過的整章是一段。
  List<BookMapPart> partsOf(int chapter) {
    final cuts = <double>{0, 1};
    final inside = <(int, double, double)>[];
    for (final (mark, ranges) in _layers) {
      for (
        var i = _firstEndingAfter(ranges, chapter.toDouble());
        i < ranges.length && ranges[i].$1 < chapter + 1;
        i++
      ) {
        final from = (ranges[i].$1 - chapter).clamp(0.0, 1.0);
        final to = (ranges[i].$2 - chapter).clamp(0.0, 1.0);
        if (to <= from) continue;
        inside.add((mark, from, to));
        cuts
          ..add(from)
          ..add(to);
      }
    }
    if (inside.isEmpty) return const [(from: 0, to: 1, marks: 0)];
    final sorted = cuts.toList()..sort();
    final parts = <BookMapPart>[];
    for (var i = 1; i < sorted.length; i++) {
      final middle = (sorted[i - 1] + sorted[i]) / 2;
      var marks = 0;
      for (final (mark, from, to) in inside) {
        if (from <= middle && middle < to) marks |= mark;
      }
      if (parts.isNotEmpty && parts.last.marks == marks) {
        final last = parts.removeLast();
        parts.add((from: last.from, to: sorted[i], marks: marks));
      } else {
        parts.add((from: sorted[i - 1], to: sorted[i], marks: marks));
      }
    }
    return parts;
  }

  static int _firstEndingAfter(List<(double, double)> ranges, double position) {
    var low = 0;
    var high = ranges.length;
    while (low < high) {
      final middle = (low + high) >> 1;
      if (ranges[middle].$2 <= position) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    return low;
  }
}

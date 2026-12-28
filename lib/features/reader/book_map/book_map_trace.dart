import 'package:night_reader/core/models/reading/chapter_trace.dart';
import 'package:night_reader/core/models/reading/text_ranges.dart';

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

/// 地圖要畫的每一章讀過哪些地方。[_traceOf] 照第幾章給那一章的紀錄。
final class BookMapTrace {
  const BookMapTrace(this._traceOf);

  final ChapterTrace? Function(int chapter) _traceOf;

  static const List<BookMapPart> _untouched = [(from: 0, to: 1, marks: 0)];

  /// 第 [chapter] 章從頭到尾切成幾段，相鄰的段樣子不同；沒碰過的整章是一段。
  List<BookMapPart> partsOf(int chapter) {
    final trace = _traceOf(chapter);
    if (trace == null || trace.isEmpty || trace.textLength <= 0) {
      return _untouched;
    }
    final layers = [
      (BookMapMark.seen, trace.seen),
      (BookMapMark.heard, trace.heard),
      (BookMapMark.before, trace.before),
    ];
    final cuts = <int>{0, trace.textLength};
    for (final (_, TextRanges(:list)) in layers) {
      for (final (start, end) in list) {
        cuts
          ..add(start.clamp(0, trace.textLength))
          ..add(end.clamp(0, trace.textLength));
      }
    }
    final sorted = cuts.toList()..sort();
    final parts = <BookMapPart>[];
    for (var i = 1; i < sorted.length; i++) {
      final from = sorted[i - 1];
      final to = sorted[i];
      var marks = 0;
      for (final (mark, ranges) in layers) {
        if (ranges.covers(from, to)) marks |= mark;
      }
      final joined = parts.lastOrNull?.marks == marks;
      parts.add((
        from: joined ? parts.removeLast().from : from / trace.textLength,
        to: to / trace.textLength,
        marks: marks,
      ));
    }
    return parts;
  }
}

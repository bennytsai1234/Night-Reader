/// 正文裡的幾段字：`[起, 迄)` 的字元位置，照順序、互不重疊。
///
/// 兩段之間只隔著段落分隔（[_joint] 個換行）時接成一段：一段一段記下來的
/// 位置中間沒有字，不算缺口。
final class TextRanges {
  const TextRanges._(this.list);

  factory TextRanges(Iterable<(int, int)> ranges) {
    final sorted = [
      for (final (start, end) in ranges)
        if (start >= 0 && end > start) (start, end),
    ]..sort((a, b) => a.$1.compareTo(b.$1));
    final joined = <(int, int)>[];
    for (final range in sorted) {
      final last = joined.lastOrNull;
      if (last != null && range.$1 <= last.$2 + _joint) {
        if (range.$2 > last.$2) joined.last = (last.$1, range.$2);
      } else {
        joined.add(range);
      }
    }
    return joined.isEmpty ? empty : TextRanges._(List.unmodifiable(joined));
  }

  /// [encode] 寫出來的字；認不得的那幾段略過。
  factory TextRanges.decode(String text) => text.isEmpty
      ? empty
      : TextRanges([
          for (final part in text.split(' '))
            if (part.split('-') case [final start, final end])
              (int.tryParse(start) ?? -1, int.tryParse(end) ?? -1),
        ]);

  static const TextRanges empty = TextRanges._([]);
  static const int _joint = 2;

  final List<(int, int)> list;

  bool get isEmpty => list.isEmpty;
  bool get isNotEmpty => list.isNotEmpty;

  /// 例如 `0-120 300-452`。
  String encode() => [for (final (start, end) in list) '$start-$end'].join(' ');

  /// [start]～[end] 整段都在裡面。
  bool covers(int start, int end) =>
      list.any((range) => range.$1 <= start && end <= range.$2);

  TextRanges union(TextRanges other) => isEmpty
      ? other
      : other.isEmpty
      ? this
      : TextRanges([...list, ...other.list]);

  TextRanges minus(TextRanges other) {
    if (isEmpty || other.isEmpty) return this;
    final left = <(int, int)>[];
    for (final (start, end) in list) {
      var from = start;
      for (final (cutStart, cutEnd) in other.list) {
        if (cutEnd <= from) continue;
        if (cutStart >= end) break;
        if (cutStart > from) left.add((from, cutStart));
        from = cutEnd;
        if (from >= end) break;
      }
      if (from < end) left.add((from, end));
    }
    // 剪開的地方不到一個段落分隔寬，兩側不能又接回來。
    return left.isEmpty ? empty : TextRanges._(List.unmodifiable(left));
  }

  @override
  bool operator ==(Object other) {
    if (other is! TextRanges || other.list.length != list.length) return false;
    for (var i = 0; i < list.length; i++) {
      if (list[i] != other.list[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hashAll(list);

  @override
  String toString() => encode();
}

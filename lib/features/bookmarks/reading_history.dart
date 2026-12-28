/// 同一本書跨裝置的累計秒數與最後一次閱讀時間。書名保留類別前綴。
typedef BookTime = ({String bookName, int readTime, int lastRead});

/// 依最後一次閱讀的當地日期分組。時長始終是整本累計，收合不影響總計。
class ReadingHistory {
  ReadingHistory(Iterable<BookTime> books, {required DateTime now}) {
    // 用當地年月日相減，跨越日光節約時間的一天也只算一天。
    final today = DateTime.utc(now.year, now.month, now.day);
    final unknown = <BookTime>[];
    final sorted = books.toList()
      ..sort((a, b) => b.lastRead.compareTo(a.lastRead));
    for (final book in sorted) {
      _total += book.readTime;
      final stamp = book.lastRead;
      if (stamp <= 0 || stamp > 8640000000000000) {
        unknown.add(book);
        continue;
      }
      final date = DateTime.fromMillisecondsSinceEpoch(stamp);
      final age = today
          .difference(DateTime.utc(date.year, date.month, date.day))
          .inDays;
      if (age < 7) {
        final label = switch (age) {
          < 0 => null,
          0 => '今天',
          1 => '昨天',
          _ => '週${'一二三四五六日'[date.weekday - 1]}',
        };
        recent.add((book: book, label: label));
        continue;
      }
      final period = switch (age) {
        < 28 => '${age ~/ 7} 週前',
        _ when date.year == now.year => '${date.month} 月',
        _ => '${date.year} 年',
      };
      (earlier[period] ??= []).add(book);
    }
    if (unknown.isNotEmpty) earlier['日期不明'] = unknown;
  }

  final recent = <({BookTime book, String? label})>[];
  final earlier = <String, List<BookTime>>{};
  int _total = 0;
  int get total => _total;
  bool get isEmpty => recent.isEmpty && earlier.isEmpty;
}

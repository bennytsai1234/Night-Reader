import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/bookmarks/reading_history.dart';

void main() {
  final now = DateTime(2026, 3, 2, 0, 1);
  BookTime book(int age) => (
    bookName: '紀錄$age',
    readTime: 60,
    lastRead: DateTime(
      now.year,
      now.month,
      now.day - age,
      23,
      59,
    ).millisecondsSinceEpoch,
  );

  test('按當地日期分組，最近七天跨過週一，週與月年交界不漏書', () {
    final days = [7, 2, 6, 13, 14, 20, 21, 27, 28, 0, 1, 40, 100, -1];
    final history = ReadingHistory(days.map(book), now: now);
    expect(history.total, days.length * 60);
    expect(history.recent.map((e) => e.label), [null, '今天', '昨天', '週六', '週二']);
    expect(history.earlier.keys, [
      '1 週前',
      '2 週前',
      '3 週前',
      '2 月',
      '1 月',
      '2025 年',
    ]);
    expect(history.earlier['1 週前'], [book(7), book(13)]);
    expect(history.earlier['2 週前'], [book(14), book(20)]);
    expect(history.earlier['3 週前'], [book(21), book(27)]);
    expect(history.earlier['2 月'], [book(28)]);
    expect(history.earlier['1 月'], [book(40)]);
    expect(history.earlier['2025 年'], [book(100)]);
  });

  test('較近的週跨年仍按週，缺少日期或時間超出範圍的紀錄排最後', () {
    final history = ReadingHistory([
      for (final stamp in [
        0,
        -1,
        8640000000000001,
        DateTime(2025, 12, 25).millisecondsSinceEpoch,
      ])
        (bookName: '測試$stamp', readTime: 90, lastRead: stamp),
    ], now: DateTime(2026, 1, 2));
    expect(history.earlier.keys, ['1 週前', '日期不明']);
    expect(history.earlier['日期不明'], hasLength(3));
    expect(history.total, 360);
  });
}

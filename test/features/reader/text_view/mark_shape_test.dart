// 朗讀高亮與標註底色的形狀：整句連成一塊、換句時順著文字流過去。

import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/text_view/core/text_view_types.dart';
import 'package:night_reader/features/reader/text_view/overlay/mark_shape.dart';

LineBox line(double left, double right, int row, {double pitch = 22}) =>
    LineBox(
      left: left,
      top: row * pitch,
      right: right,
      bottom: row * pitch + 22,
    );

int blocksIn(Path path) => path.computeMetrics().length;

void main() {
  const pad = MarkShape.pad;

  test('相連的行圍成一塊，沒有接縫', () {
    final rows = MarkShape.rowsOf([
      line(200, 372, 0),
      line(12, 372, 1),
      line(12, 90, 2),
    ]);
    final path = MarkShape.pathOf(rows);
    expect(blocksIn(path), 1);
    for (final x in [220.0, 370.0]) {
      expect(path.contains(Offset(x, 22)), isTrue, reason: '第一、二行交界');
    }
    // 句子以外的字不蓋到。
    expect(path.contains(const Offset(100, 10)), isFalse);
    expect(path.contains(const Offset(200, 55)), isFalse);
  });

  test('行距大時字框之間的空隙也填滿', () {
    final path = MarkShape.pathOf(
      MarkShape.rowsOf([
        line(12, 372, 0, pitch: 34),
        line(12, 90, 1, pitch: 34),
      ]),
    );
    expect(blocksIn(path), 1);
    expect(path.contains(const Offset(50, 28)), isTrue);
    expect(path.contains(const Offset(200, 28)), isFalse);
  });

  test('下一行的結尾在上一行的開頭左邊時是兩塊', () {
    final path = MarkShape.pathOf(
      MarkShape.rowsOf([line(300, 372, 0), line(12, 90, 1)]),
    );
    expect(blocksIn(path), 2);
  });

  test('只差一點點的邊對齊到外側，一路傳到相連的每一行', () {
    final rows = MarkShape.rowsOf([
      line(12, 364, 0),
      line(12, 352, 1),
      line(12, 372, 2),
    ]);
    expect({for (final row in rows) row.right}, {372 + pad});
  });

  test('換句：起點是舊句、終點是新句，途中兩句連著、每一步都不跳', () {
    // 舊句停在第二行中間，新句從那裡接著走到第三行。
    final before = MarkShape.rowsOf([line(200, 372, 0), line(12, 180, 1)]);
    final after = MarkShape.rowsOf([line(180, 372, 1), line(12, 90, 2)]);
    List<Rect> at(double tail, double head) =>
        MarkShape.between([before, after], tail: tail, head: head);

    expect(at(0, 1), before);
    expect(at(1, 2), after);
    expect(
      at(0.5, 1.5).where((row) => row.top == 22),
      hasLength(1),
      reason: '同一行的兩段併成一列',
    );
    double area(List<Rect> rows) =>
        rows.fold(0, (sum, row) => sum + row.width * row.height);
    for (var i = 0; i < 200; i++) {
      final step = (area(at(0, 1 + (i + 1) / 200)) - area(at(0, 1 + i / 200)))
          .abs();
      expect(step, lessThan(2 * 22), reason: '第 $i 步');
    }
  });
}

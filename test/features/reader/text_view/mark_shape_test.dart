// 朗讀高亮與標註底色的形狀：整句連成一塊、邊角是直角。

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
    expect({for (final row in rows) row.right}, {372.0});
  });

  test('邊角是直角，角上也塗滿', () {
    final path = MarkShape.pathOf(
      MarkShape.rowsOf([line(200, 372, 0), line(12, 90, 1), line(12, 90, 2)]),
    );
    for (final corner in const [
      Offset(200.5, 0.5),
      Offset(371.5, 0.5),
      Offset(371.5, 21.5),
      Offset(12.5, 22.5),
      Offset(89.5, 65.5),
    ]) {
      expect(path.contains(corner), isTrue, reason: '$corner');
    }
  });
}

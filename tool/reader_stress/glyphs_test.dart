import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'glyphs.dart';

void main() {
  final page = Uint32List.fromList([1, 2, 3, 4, 5, 6]);
  void check(List<int> pixels, double distance) => checkGlyphs(
    page,
    Uint32List.fromList(pixels),
    width: 2,
    firstRow: 0,
    endRow: 2,
    distance: distance,
  );

  test('半像素向前取整，停住、跳列或漏行都不能代替正確位移', () {
    check(page, .49);
    check([3, 4, 5, 6, 0, 0], .5);
    expect(() => check(page, .5), throwsStateError);
    expect(() => check([3, 4, 5, 6, 0, 0], .49), throwsStateError);
    expect(() => check([3, 4, 0, 0, 0, 0], 1), throwsStateError);
    expect(() => check(page, 2), throwsArgumentError);
  });

  test('只改奇數欄或單一色彩與透明度也會發現', () {
    for (final bit in [1, 256, 65536, 16777216]) {
      expect(() => check([3, 4 ^ bit, 5, 6, 0, 0], 1), throwsStateError);
    }
  });
}

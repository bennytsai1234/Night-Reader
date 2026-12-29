import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/fonts/xxh64.dart';

void main() {
  test('和公開的標準答案一致', () {
    String of(String text) => xxh64(utf8.encode(text));
    expect(of(''), 'ef46db3751d8e999');
    expect(of('a'), 'd24ec4f1a98c6e5b');
    expect(of('abc'), '44bc2cf5ad770999');
    // 超過 32 個位元組，走四路的那一段；尾巴剩 7 個位元組。
    expect(of('Nobody inspects the spammish repetition'), 'fbcea83c8a378bf1');
  });

  test('差一個位元組、起點不在 8 的倍數，都認得出是不是同一份', () {
    final bytes = Uint8List.fromList(List.generate(1003, (i) => i * 7 & 0xff));
    final shifted = Uint8List(1004)..setRange(1, 1004, bytes);
    final same = Uint8List.sublistView(shifted, 1);
    expect(xxh64(same), xxh64(bytes));
    for (final at in [0, 500, 999, 1002]) {
      final changed = Uint8List.fromList(bytes)..[at] ^= 1;
      expect(xxh64(changed), isNot(xxh64(bytes)), reason: '第 $at 個');
    }
  });
}

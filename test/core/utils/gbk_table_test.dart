import 'package:crypto/crypto.dart';
import 'package:fast_gbk/fast_gbk.dart';
import 'package:flutter_test/flutter_test.dart';

/// 壓緊存放的 GBK 對照表要和上游套件的一模一樣。兩個雜湊由上游
/// fast_gbk 1.0.0 的兩張對照表算出（`third_party/fast_gbk/PATCHES.md`）。
void main() {
  test('每一組兩位元組解出來的字和上游相同', () {
    final table = <int>[];
    for (var code = 0x8000; code <= 0xFFFF; code++) {
      final String char;
      try {
        char = gbk.decode([code >> 8, code & 0xFF]);
      } on FormatException {
        continue;
      }
      if (char.isEmpty) continue;
      table.addAll([char.codeUnitAt(0) >> 8, char.codeUnitAt(0) & 0xFF]);
    }
    expect(table.length ~/ 2, 23940);
    expect('${sha256.convert(table)}', _decoded);
  });

  test('每一個字編出來的位元組和上游相同', () {
    // GBK 沒有的字都編成這兩個位元組，只有這一個字真的對到它。
    const missing = (0xA7, 0xF6);
    final table = <int>[];
    for (var unit = 0x80; unit <= 0xFFFF; unit++) {
      if (unit >= 0xD800 && unit <= 0xDFFF) continue;
      final bytes = gbk.encode(String.fromCharCode(unit));
      if ((bytes[0], bytes[1]) == missing && unit != 0xE7B3) continue;
      table.addAll([unit >> 8, unit & 0xFF, ...bytes]);
    }
    expect(table.length ~/ 4, 24006);
    expect('${sha256.convert(table)}', _encoded);
  });
}

const _decoded =
    '6f9763a961666ba3a710f7df6ee555342456d11eacac1a25429a71ae48ce1d17';
const _encoded =
    'd6e57a1a08fd1092ac4d2252eed2972a24b03212d47fa764be35d4b9cbc7e337';

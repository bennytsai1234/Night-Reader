import 'dart:typed_data';

import 'package:night_reader/core/chinese/chinese_utils.dart';

/// 清單保留讀者的原字，掃描與去重用同一種寫法：簡體、半形、英文小寫。
abstract final class MineWords {
  static final _wide = RegExp(r'[！-～　]');

  /// 存著的比對結果是照哪一種寫法與字典算的。改了 [normalize] 或取字的方式就把
  /// 前面的數字加一。
  static const version = '1-${ChineseUtils.dictionaryVersion}';

  static String normalize(String text) => ChineseUtils.t2s(
    text.replaceAllMapped(_wide, (match) {
      final unit = text.codeUnitAt(match.start);
      return String.fromCharCode(unit == 0x3000 ? 32 : unit - 0xfee0);
    }),
  ).toLowerCase();

  /// [text]（轉過 [normalize]）裡有沒有 [terms] 的任何一個。整段只走一遍，
  /// 每個位置只試以這個字開頭的詞：詞多時不必逐詞各掃一遍整章。
  static bool Function(String text) matcher(Set<String> terms) {
    if (terms.length == 1) return (text) => text.contains(terms.single);
    if (terms.contains('')) return (_) => true;
    final byFirst = <int, List<String>>{};
    for (final term in terms) {
      (byFirst[term.codeUnitAt(0)] ??= []).add(term);
    }
    final starts = Uint8List(0x10000);
    for (final first in byFirst.keys) {
      starts[first] = 1;
    }
    return (text) {
      for (var i = 0; i < text.length; i++) {
        final unit = text.codeUnitAt(i);
        if (starts[unit] == 0) continue;
        for (final term in byFirst[unit]!) {
          if (text.startsWith(term, i)) return true;
        }
      }
      return false;
    };
  }
}

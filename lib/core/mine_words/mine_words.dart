import 'package:night_reader/core/chinese/chinese_utils.dart';

/// 清單保留讀者的原字，掃描與去重用同一種寫法：簡體、半形、英文小寫。
abstract final class MineWords {
  static final _wide = RegExp(r'[！-～　]');
  static String normalize(String text) => ChineseUtils.t2s(
    text.replaceAllMapped(_wide, (match) {
      final unit = text.codeUnitAt(match.start);
      return String.fromCharCode(unit == 0x3000 ? 32 : unit - 0xfee0);
    }),
  ).toLowerCase();
}

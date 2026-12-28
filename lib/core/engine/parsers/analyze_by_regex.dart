import '../../utils/java_regexp.dart';

/// AnalyzeByRegex - 正則表達式解析器
/// (原 Android model/analyzeRule/AnalyzeByRegex.kt)
///
/// 「整份內容正則」（getElement、getElements 的規則以 `:` 開頭）用它：
/// `&&` 隔開的每一段依序套用，前面幾段把找到的字串接起來交給下一段，
/// 最後一段交回每一筆的分組（第 0 個是整段）。
class AnalyzeByRegex {
  /// 獲取單個匹配項及其分組
  static List<String>? getElement(String res, List<String> regs) =>
      _groupsOf(res, regs).firstOrNull;

  /// 獲取所有匹配項列表及其分組
  static List<List<String>> getElements(String res, List<String> regs) =>
      _groupsOf(res, regs).toList();

  /// 只取第一筆時不必比對完整份內容，所以是用到才比對的。
  static Iterable<List<String>> _groupsOf(String res, List<String> regs) {
    if (regs.isEmpty) return const [];
    var text = res;
    for (final reg in regs.take(regs.length - 1)) {
      final found = [
        for (final match in javaRegExp(reg).allMatches(text)) match.group(0),
      ];
      if (found.isEmpty) return const [];
      text = found.join();
    }
    return javaRegExp(regs.last)
        .allMatches(text)
        .map(
          (match) => [
            for (var i = 0; i <= match.groupCount; i++) match.group(i) ?? '',
          ],
        );
  }
}

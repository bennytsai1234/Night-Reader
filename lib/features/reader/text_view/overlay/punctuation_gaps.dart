/// 內建標點字型（`NightReaderPunct`）的字佔滿一格、字墨只佔中間或一角：左右
/// 各空出幾分之一個字高。朗讀高亮與標註的頭尾照字墨收，不照字格。
///
/// 數字從字型量出，粗體的字墨略寬、差不到 0.04。沒列的字當成佔滿一格。
/// `test/features/reader/text_view/punctuation_gaps_test.dart` 拿字型核對。
const Map<int, ({double left, double right})> kPunctuationGaps = {
  0x2026: (left: 0.09, right: 0.09), // …
  0x3001: (left: 0.34, right: 0.34), // 、
  0x3002: (left: 0.34, right: 0.34), // 。
  0x300C: (left: 0.50, right: 0.17), // 「
  0x300D: (left: 0.17, right: 0.50), // 」
  0x300E: (left: 0.50, right: 0.13), // 『
  0x300F: (left: 0.13, right: 0.50), // 』
  0xFF01: (left: 0.41, right: 0.41), // ！
  0xFF0C: (left: 0.38, right: 0.39), // ，
  0xFF1A: (left: 0.41, right: 0.41), // ：
  0xFF1B: (left: 0.38, right: 0.39), // ；
  0xFF1F: (left: 0.25, right: 0.24), // ？
};

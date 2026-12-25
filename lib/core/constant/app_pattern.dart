/// AppPattern - 全域正則定義 (原 Android constant/AppPattern.kt)
class AppPattern {
  // 匹配格式化後的圖片格式
  static final RegExp imgPattern = RegExp(
    r'<img[^>]*src=["'
    "'"
    r']([^"'
    "'"
    r']*(?:["'
    "'"
    r'][^>]+\})?)["'
    "'"
    r'][^>]*>',
  );

  static final RegExp nameRegex = RegExp(r'\s+作\s*者.*|\s+\S+\s+著');
  static final RegExp authorRegex = RegExp(r'^\s*作\s*者[:：\s]+|\s+著');

  /// 只認開頭的「作者：」：清手機上已經存著的作者用（`BookHelp.stripAuthorLabel`）。
  /// 不像 [authorRegex] 也拿掉「 著」：那一支不限在結尾，套在既有資料上會
  /// 改掉「王 著文」這種本來就是名字的字。
  static final RegExp authorLabelRegex = RegExp(r'^\s*作\s*者[:：\s]+');
  static final RegExp titleNumPattern = RegExp(r'(第)(.+?)(章)');

  static final RegExp spaceRegex = RegExp(r'\s+');
}

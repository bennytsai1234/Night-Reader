import '../utils/java_regexp.dart';
import '../utils/lru_map.dart';
import '../utils/rule_pattern.dart';
import 'json_read.dart';

/// ReplaceRule - 替換淨化規則模型
/// (原 Android data/entities/ReplaceRule.kt)
class ReplaceRule {
  int id;
  String name; // 規則名稱
  String? group; // 分組
  String pattern; // 替換正則內容
  String replacement; // 替換為內容
  String? scope; // 作用範圍 (書名/書源URL)
  bool scopeTitle; // 是否作用於標題
  bool scopeContent; // 是否作用於正文
  String? excludeScope; // 排除範圍
  bool isEnabled; // 是否啟用
  bool isRegex; // 是否為正則
  int timeoutMillisecond; // 正則執行超時 (ms)
  int order; // 排序序號 (原 Android sortOrder)

  ReplaceRule({
    this.id = 0,
    this.name = '',
    this.group,
    this.pattern = '',
    this.replacement = '',
    this.scope,
    this.scopeTitle = false,
    this.scopeContent = true,
    this.excludeScope,
    this.isEnabled = true,
    this.isRegex = true,
    this.timeoutMillisecond = 3000,
    this.order = 0,
  });

  /// 校驗規則是否合法 (原 Android isValid)
  bool isValid() {
    if (pattern.isEmpty) return false;
    if (isRegex) {
      try {
        javaRegExp(pattern);
      } on FormatException {
        return false;
      }
      // 檢查結尾是否有多餘的 | (原版特有的健壯性檢查)
      if (pattern.endsWith('|') && !pattern.endsWith(r'\|')) {
        return false;
      }
    }
    return true;
  }

  int getValidTimeoutMillisecond() => timeoutOf(timeoutMillisecond);

  /// 能用的逾時（毫秒）；沒寫或不是正數時 3 秒。
  static int timeoutOf(Object? milliseconds) =>
      milliseconds is int && milliseconds > 0 ? milliseconds : 3000;

  bool matchesScope({required String bookName, required String bookOrigin}) {
    final includeScope = scope?.trim();
    final includeMatched =
        includeScope == null ||
        includeScope.isEmpty ||
        _containsNonEmpty(includeScope, bookName) ||
        _containsNonEmpty(includeScope, bookOrigin);
    if (!includeMatched) return false;

    final exclude = excludeScope?.trim();
    if (exclude == null || exclude.isEmpty) return true;
    return !_containsNonEmpty(exclude, bookName) &&
        !_containsNonEmpty(exclude, bookOrigin);
  }

  bool appliesToContent({
    required String bookName,
    required String bookOrigin,
  }) {
    return isEnabled &&
        scopeContent &&
        pattern.isNotEmpty &&
        matchesScope(bookName: bookName, bookOrigin: bookOrigin);
  }

  bool appliesToTitle({required String bookName, required String bookOrigin}) {
    return isEnabled &&
        scopeTitle &&
        pattern.isNotEmpty &&
        matchesScope(bookName: bookName, bookOrigin: bookOrigin);
  }

  /// 處理章節的背景工作提供。設定、匯出、同步都不帶出準備過的條件。
  ReplacePatternCache? patternCache;

  /// 此章一定不符合時略過，其他情況交給原本的正則判斷。
  RegExp? expressionFor(String text) =>
      (patternCache?._get(pattern) ?? _PreparedPattern(pattern)).forText(text);

  /// 套用這一條規則：正文、標題與試跑都用它。正則照 Java 預設（同
  /// Legado）：`.` 不跨段、`^`／`$` 不逐行，開頭寫 `(?s)`、`(?m)` 才開
  /// （[javaRegExp]）。
  ///
  /// 正則規則的「替換為」寫 `@js:` 時，每一處交給 [runJs]（對到的字當
  /// `result`）算出要換成的字，照字面替換（同 Legado）；沒給 [runJs] 或 JS
  /// 出錯時這條不套，正文照舊。
  String apply(
    String content, {
    String Function(String code, String matched)? runJs,
  }) {
    if (pattern.isEmpty) return content;
    try {
      if (isRegex) {
        final reg = expressionFor(content);
        if (reg == null) return content;
        if (replacement.startsWith('@js:')) {
          if (runJs == null) return content;
          final code = replacement.substring(4);
          try {
            return content.replaceAllMapped(
              reg,
              (match) => runJs(code, match.group(0)!),
            );
          } on Object {
            return content;
          }
        }
        return content.replaceAllMapped(
          reg,
          (match) => javaReplacement(replacement, match as RegExpMatch),
        );
      } else {
        return content.replaceAll(pattern, replacement);
      }
    } on FormatException {
      return content;
    }
  }

  factory ReplaceRule.fromJson(Map<String, dynamic> json) {
    return ReplaceRule(
      id: readJsonInt(json['id'], fallback: 0),
      name: _readString(json['name'] ?? json['replaceSummary']),
      group: _readNullableString(json['group']),
      pattern: _readString(json['pattern'] ?? json['regex']),
      replacement: _readString(json['replacement']),
      scope: _readNullableString(json['scope'] ?? json['useTo']),
      scopeTitle: readJsonBool(json['scopeTitle'], fallback: false),
      scopeContent: readJsonBool(json['scopeContent'], fallback: true),
      excludeScope: _readNullableString(json['excludeScope']),
      isEnabled: readJsonBool(
        json['isEnabled'] ?? json['enable'],
        fallback: true,
      ),
      isRegex: readJsonBool(json['isRegex'], fallback: true),
      timeoutMillisecond: readJsonInt(
        json['timeoutMillisecond'],
        fallback: 3000,
      ),
      order: readJsonInt(json['order'] ?? json['serialNumber'], fallback: 0),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id == 0 ? null : id,
      'name': name,
      'group': group,
      'pattern': pattern,
      'replacement': replacement,
      'scope': scope,
      'scopeTitle': scopeTitle ? 1 : 0,
      'scopeContent': scopeContent ? 1 : 0,
      'excludeScope': excludeScope,
      'isEnabled': isEnabled ? 1 : 0,
      'isRegex': isRegex ? 1 : 0,
      'timeoutMillisecond': timeoutMillisecond,
      'order': order,
    };
  }

  /// [toJson] 寫成 `1`／`0` 的開關（同步照它算指紋，不能改）。
  static const List<String> _switches = [
    'scopeTitle',
    'scopeContent',
    'isEnabled',
    'isRegex',
  ];

  /// 把 [toJson] 的結果換成 Legado 讀得懂的樣子：開關寫 `true`／`false`，其餘
  /// 欄位與順序不變。Legado 用 Gson 讀，開關讀到 `1`／`0` 時整份放棄。備份、
  /// 匯出、分享與複製都用它；夜讀讀兩種都認得（`readJsonBool`）。
  static Map<String, dynamic> legadoJsonOf(Map<String, dynamic> json) => {
    ...json,
    for (final key in _switches)
      if (json[key] is int) key: json[key] == 1,
  };

  /// 給 Legado 讀的樣子（[legadoJsonOf]）。
  Map<String, dynamic> toLegadoJson() => legadoJsonOf(toJson());

  static bool _containsNonEmpty(String scopeText, String value) {
    final trimmed = value.trim();
    return trimmed.isNotEmpty && scopeText.contains(trimmed);
  }

  static String _readString(dynamic value) => readJsonString(value) ?? '';

  static String? _readNullableString(dynamic value) => readJsonString(value);
}

/// 閱讀器每章都從欄位重新建立規則。只共用相同條件的準備結果，正文、
/// 替換文字、套用範圍、是否啟用和逾時設定都不留。工作結束時一起放掉。
final class ReplacePatternCache {
  // 每條至少算一千個字元，短條件最多 1,024 條，長條件依字數減少。
  final _patterns = LruMap<String, _PreparedPattern>(
    maxSize: 1024 * 1024,
    sizeOf: (value) =>
        value.pattern.length < 1024 ? 1024 : value.pattern.length,
  );

  _PreparedPattern _get(String pattern) =>
      _patterns.putIfAbsent(pattern, () => _PreparedPattern(pattern));
}

final class _PreparedPattern {
  _PreparedPattern(this.pattern) : needles = ruleNeedles(pattern);

  final String pattern;
  final List<String>? needles;
  RegExp? _expression;

  RegExp? forText(String text) {
    final required = needles;
    if (required != null && !required.any(text.contains)) return null;
    return _expression ??= javaRegExp(pattern);
  }
}

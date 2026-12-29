import '../utils/java_regexp.dart';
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

  int getValidTimeoutMillisecond() {
    return timeoutMillisecond <= 0 ? 3000 : timeoutMillisecond;
  }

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

  /// 每條規則只記目前寫法。讀者改了條件就重新準備，章節正文不留著。
  String? _prepared;
  List<String>? _needles;
  RegExp? _expression;

  /// 此章一定不符合時略過，其他情況交給原本的正則判斷。
  RegExp? expressionFor(String text) {
    if (_prepared != pattern) {
      _expression = null;
      _needles = ruleNeedles(pattern);
      _prepared = pattern;
    }
    final needles = _needles;
    if (needles != null && !needles.any(text.contains)) return null;
    return _expression ??= javaRegExp(pattern);
  }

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

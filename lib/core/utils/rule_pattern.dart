/// 正則 [pattern]（Java 寫法）在 [text] 裡一定對不到、而且先找字比直接跑划算時
/// 是 true。false 只表示要照常跑正則。
///
/// 引擎從每一個位置起試一次：開頭是固定的字（`本站`、`(?:手機|電腦)`）時自己就
/// 能很快跳過，再找一遍字反而慢；開頭可有可無或什麼都對得到（`【?`、`.{0,9}`、
/// `[^\n]*`）時每一個位置都要往下試，先看後面必定出現的字在不在才划算。
bool ruleCannotMatch(String pattern, String text) {
  final needles = ruleNeedles(pattern);
  return needles != null && !needles.any(text.contains);
}

/// [ruleCannotMatch] 要先找的字：對得到的地方一定有其中一段，整個正則是 `a|b`
/// 時每一支各一段。開頭是固定的字、或看不出一定有什麼字時是 null。
///
/// 只認得確定的寫法，拿不準的（反向參照、`(?i)`、少見的跳脫、補充平面的字）
/// 一律當成看不出來。
List<String>? ruleNeedles(String pattern) {
  final start = _looseStart(pattern);
  if (start < 0) return null;

  final needles = <String>[];
  var best = '';
  final run = StringBuffer();
  void flush() {
    if (run.length > best.length) best = run.toString();
    run.clear();
  }

  var i = start;
  while (i < pattern.length) {
    var char = pattern[i];
    final int end;
    switch (char) {
      case '|':
        flush();
        if (best.isEmpty) return null;
        needles.add(best);
        best = '';
        i++;
        continue;
      case '(' || '[' || '.' || '^' || r'$':
        flush();
        final close = _elementEnd(pattern, i);
        if (close == null) return null;
        i = _quantifierEnd(pattern, close);
        continue;
      case ')' || ']' || '{' || '}' || '*' || '+' || '?':
        return null;
      case r'\':
        if (i + 1 >= pattern.length) return null;
        char = pattern[i + 1];
        end = i + 2;
        if (_classEscapes.contains(char)) {
          flush();
          i = _quantifierEnd(pattern, end);
          continue;
        }
        // 英數字的跳脫各有意思（`\x`、`\1`、`\Q`、`\p`），不猜。
        if (_alphanumeric.hasMatch(char)) return null;
      default:
        end = i + 1;
    }
    // 補充平面的字佔兩個碼元，量詞管的是整個字。
    if (char.codeUnitAt(0) & 0xF800 == 0xD800) return null;
    i = _quantifierEnd(pattern, end);
    if (i == end) {
      run.write(char);
    } else {
      // `x+` 至少一個，`x?`、`x*`、`x{…}` 可能一個都沒有。
      if (pattern[end] == '+') run.write(char);
      flush();
    }
  }
  flush();
  if (best.isEmpty) return null;
  return needles..add(best);
}

final _dotAllOrMultiLine = RegExp(r'(?:\(\?[ms]+\))+');
final _alphanumeric = RegExp('[A-Za-z0-9]');
final _braces = RegExp(r'\{\d+(?:,\d*)?\}');
const _classEscapes = {'d', 'D', 's', 'S', 'w', 'W', 'b', 'B', 'n', 'r', 't'};

/// 開頭可有可無或什麼字都對得到時，傳回開頭旗標之後的位置；其他傳回 -1。每條
/// 規則每一章都要問，多數規則看一兩個字就答得出來，群組開頭的一律當成固定。
int _looseStart(String pattern) {
  var at = 0;
  if (pattern.length > 3 &&
      pattern.codeUnitAt(0) == 0x28 /* ( */ &&
      pattern.codeUnitAt(1) == 0x3F /* ? */ &&
      (pattern.codeUnitAt(2) == 0x73 /* s */ ||
          pattern.codeUnitAt(2) == 0x6D /* m */ )) {
    at = _dotAllOrMultiLine.matchAsPrefix(pattern)?.end ?? 0;
  }
  if (at >= pattern.length) return -1;
  final int end;
  switch (pattern.codeUnitAt(at)) {
    case 0x28 /* ( */ :
      return -1;
    case 0x2E /* . */ :
      return at;
    case 0x5B /* [ */ :
      if (pattern.startsWith('^', at + 1)) return at;
      end = _classEnd(pattern, at) ?? pattern.length;
    case 0x5C /* \ */ :
      end = at + 2;
    default:
      end = at + 1;
  }
  if (end >= pattern.length) return -1;
  return switch (pattern.codeUnitAt(end)) {
    0x3F /* ? */ || 0x2A /* * */ => at,
    0x7B /* { */ when pattern.startsWith('0', end + 1) => at,
    _ => -1,
  };
}

/// [at] 的一個字、跳脫、字元集合或群組（不含後面的量詞）結束在哪；看不懂時是
/// null。
int? _elementEnd(String pattern, int at) => switch (pattern[at]) {
  '(' => _groupEnd(pattern, at),
  '[' => _classEnd(pattern, at),
  r'\' => at + 2,
  _ => at + 1,
};

/// [at] 起的量詞（連同 `?`、`+` 的懶惰與所有格寫法）結束在哪；沒有量詞時就是
/// [at]。
int _quantifierEnd(String pattern, int at) {
  if (at >= pattern.length) return at;
  final int end;
  switch (pattern[at]) {
    case '*' || '+' || '?':
      end = at + 1;
    case '{':
      final braces = _braces.matchAsPrefix(pattern, at);
      if (braces == null) return at;
      end = braces.end;
    default:
      return at;
  }
  if (end >= pattern.length) return end;
  return pattern[end] == '+' || pattern[end] == '?' ? end + 1 : end;
}

/// [at] 的 `[` 對應的 `]` 之後；巢狀或交集（Java 專有）時是 null。
int? _classEnd(String pattern, int at) {
  var i = at + 1;
  if (i < pattern.length && pattern[i] == '^') i++;
  // Java 的 `[]a]` 開頭的 `]` 是字，Dart 是空集合：不猜。
  if (i < pattern.length && pattern[i] == ']') return null;
  for (; i < pattern.length; i++) {
    switch (pattern[i]) {
      case r'\':
        if (pattern.startsWith('Q', i + 1)) return null;
        i++;
      case '[' || '&':
        return null;
      case ']':
        return i + 1;
    }
  }
  return null;
}

final _inlineFlags = RegExp(r'\(\?[a-zA-Z-]');

/// [at] 的 `(` 對應的 `)` 之後。群組裡的字不算必要的字，只要跳得過去；裡面開
/// 旗標（`(?i:…)`、`(?i)`）會影響後面，不猜。
int? _groupEnd(String pattern, int at) {
  if (_inlineFlags.matchAsPrefix(pattern, at) != null) return null;
  var i = at + 1;
  while (i < pattern.length) {
    switch (pattern[i]) {
      case r'\':
        if (pattern.startsWith('Q', i + 1)) return null;
        i += 2;
      case '[' || '(':
        final end = _elementEnd(pattern, i);
        if (end == null) return null;
        i = end;
      case ')':
        return i + 1;
      default:
        i++;
    }
  }
  return null;
}

import 'dart:async';
import 'dart:convert';

/// 文字裡換掉秘密的那段字。
const String hiddenSecret = '«已遮蔽»';

/// [text] 裡出現的每個秘密換成 [hiddenSecret]；長的先換，一段秘密包著另一段
/// 時不會只換掉一半。要截短的文字先遮再截：截在一段秘密中間時，留下的半段
/// 認不出來。
String hideSecrets(String text, Set<String> secrets) {
  if (secrets.isEmpty || text.isEmpty) return text;
  final ordered = {
    for (final secret in secrets) ...secretForms(secret),
  }.toList()..sort((a, b) => b.length.compareTo(a.length));
  var out = text;
  String? comparable;
  for (final form in ordered) {
    if (form.isEmpty || form.length > out.length) continue;
    if (!form.contains('%')) {
      if (out.contains(form)) {
        out = out.replaceAll(form, hiddenSecret);
        comparable = null;
      }
      continue;
    }
    if (!out.contains('%')) continue;
    comparable ??= _normalizeSecretEscapes(out);
    final masked = StringBuffer();
    var from = 0;
    for (final start in _escapedMatches(out, comparable, form)) {
      masked
        ..write(out.substring(from, start))
        ..write(hiddenSecret);
      from = start + form.length;
    }
    if (from == 0) continue;
    out = (masked..write(out.substring(from))).toString();
    comparable = null;
  }
  return out;
}

/// 值前面的百分號可能和它的頭兩個字湊成另一個跳脫。第一個百分號以前只對
/// 原文，後面才比等長的跳脫對照文字。原值本身以不完整的跳脫結尾也要遮。
Iterable<int> _escapedMatches(
  String text,
  String comparable,
  String form,
) sync* {
  final escape = form.indexOf('%');
  final prefix = form.substring(0, escape + 1);
  final rest = _normalizeSecretEscapes(form.substring(escape));
  final last = text.length - form.length;
  var from = 0;
  while (from <= last) {
    final start = text.indexOf(prefix, from);
    if (start < 0 || start > last) return;
    if (text.startsWith(form, start) ||
        comparable.startsWith(rest, start + escape)) {
      yield start;
      from = start + form.length;
    } else {
      from = start + 1;
    }
  }
}

/// 切點落在已知登入值裡時退到開頭，或往後移到結尾。位置照原文算。
int secretBoundary(
  String text,
  int at,
  Set<String> forms, {
  required bool toEnd,
}) {
  for (var moved = true; moved && at > 0 && at < text.length;) {
    moved = false;
    for (final form in forms) {
      if (form.isEmpty) continue;
      final from = (at - form.length + 1).clamp(0, text.length);
      final to = (at + form.length - 1).clamp(0, text.length);
      final around = text.substring(from, to);
      final offset = form.contains('%')
          ? _escapedMatches(
                  around,
                  _normalizeSecretEscapes(around),
                  form,
                ).firstOrNull ??
                -1
          : around.indexOf(form);
      if (offset < 0) continue;
      at = from + offset + (toEnd ? form.length : 0);
      moved = true;
    }
  }
  return at;
}

/// 只統一網址跳脫裡兩個十六進位數的大小寫，普通文字和切段位置不變。
String _normalizeSecretEscapes(String text) => text.contains('%')
    ? text.replaceAllMapped(_lowerEscape, (match) => match[0]!.toUpperCase())
    : text;

final _lowerEscape = RegExp(r'%(?:[a-f][a-fA-F0-9]|[A-F0-9][a-f])');

/// 秘密在文字裡可能長的樣子：原樣、網址編碼，與放進 JSON 字串後跳脫一層、
/// 兩層的（書源標頭本身是 JSON 字串，放進書源 JSON 又跳脫一層）。
Set<String> secretForms(String secret) {
  String escaped(String value) {
    final json = jsonEncode(value);
    return json.substring(1, json.length - 1);
  }

  final once = escaped(secret);
  return {
    secret,
    Uri.encodeQueryComponent(secret),
    Uri.encodeComponent(secret),
    once,
    escaped(once),
  };
}

/// 書源標頭是 `@js:`／`<js>` 程式時算出的值裡、不是一般標頭（[isPlainHeader]）
/// 的，記進正在收的那幾份（[noteSecrets]）：AI 修復跑規則的工具交回結果
/// 前遮掉（ADR 0054）。規則 JS 讀得到算出來的標頭（`source.getHeaderMap()`、
/// `java.headerMap`），開場遮的秘密裡沒有這些值。太短的不記，理由同其他秘密。
void noteHeaderSecrets(Map<String, String> headers) => noteSecrets([
  for (final MapEntry(:key, :value) in headers.entries)
    if (!isPlainHeader(key)) ...headerSecretValues(key, value),
]);

/// 標頭可能整行出現，也可能只回顯其中一個 Cookie 或認證值。
Iterable<String> headerSecretValues(String name, String value) sync* {
  yield value;
  switch (name.toLowerCase()) {
    case 'cookie':
      yield* cookieValuesOf(value);
    case 'authorization' || 'proxy-authorization':
      final parts = value.split(' ');
      if (parts.length == 2) yield parts.last;
  }
}

/// 太短的值不遮：「1」「true」這類會把整份內容遮得看不懂，也不是秘密。
const int minSecretLength = 6;

/// 剛寫入或讀到的登入值與 Cookie：正在收的都記下（[collectSecrets]、
/// [watchSecrets]），寫入後馬上刪掉、只在某個路徑有效的也不漏。只放在
/// 記憶體，不寫進紀錄與存檔。網站刪 Cookie 時常把值設成 `deleted`，不算。
void noteSecrets(Iterable<String> values) {
  final sink = Zone.current[_secretsKey] as Set<String>?;
  if (sink == null && _watching.isEmpty && onSecretsNoted == null) return;
  final noted = {
    for (final value in values)
      if (value.trim() case final text
          when text.length >= minSecretLength && text != 'deleted')
        text,
  };
  if (noted.isEmpty) return;
  sink?.addAll(noted);
  for (final watcher in _watching) {
    watcher.addAll(noted);
  }
  onSecretsNoted?.call(noted);
}

/// 書源 isolate 與網路 isolate 設定後，那邊記下的也交給主 isolate 上正在收
/// 的（[watchSecrets]），排在工作的結果前面。
void Function(Set<String> values)? onSecretsNoted;

/// 在 [body] 裡記下的秘密（[noteSecrets]）加進 [sink]：在 worker 裡截短的
/// 地方用，還在同一個 isolate 就遮得到。
Future<T> collectSecrets<T>(Set<String> sink, Future<T> Function() body) =>
    runZoned(body, zoneValues: {_secretsKey: sink});

/// 只遮這一次 [collectSecrets] 收到的值，讓同一份校驗在各處節錄前都能先遮。
String hideCollectedSecrets(String text) =>
    hideSecrets(text, Zone.current[_secretsKey] as Set<String>? ?? const {});

final Object _secretsKey = Object();

/// 主 isolate 上正在做的 AI 工作各自的清單：做的期間，每個 isolate 記下的
/// 秘密都加進 [sink]。傳回的函式是停止收。
void Function() watchSecrets(Set<String> sink) {
  _watching.add(sink);
  return () => _watching.remove(sink);
}

final Set<Set<String>> _watching = Set.identity();

/// 這個 isolate 上有沒有正在收秘密的工作（[watchSecrets]）。
bool get watchingSecrets => _watching.isNotEmpty;

/// `a=1; b=2` 每個 Cookie 的值。
Iterable<String> cookieValuesOf(String cookie) sync* {
  for (final pair in cookie.split(';')) {
    final at = pair.indexOf('=');
    if (at > 0) yield pair.substring(at + 1);
  }
}

/// 登入資料、登入標頭或書源變數裡的值：整份，與 JSON 物件裡的每個值。
Iterable<String> savedSecretValues(String text) sync* {
  yield text;
  if (!text.trimLeft().startsWith('{')) return;
  try {
    if (jsonDecode(text) case final Map<dynamic, dynamic> map) {
      for (final MapEntry(:key, :value) in map.entries) {
        if (value is String || value is num) {
          yield* headerSecretValues('$key', '$value');
        }
      }
    }
  } on FormatException {
    return;
  }
}

/// 照原樣給 AI 看、寫進請求紀錄的標頭鍵：瀏覽器標識、來源網址、內容格式
/// 這些不是秘密。其他的鍵只給名稱，值換成 [hiddenSecret]（ADR 0054）。
bool isPlainHeader(String name) {
  final lower = name.toLowerCase();
  return lower == 'user-agent' ||
      lower == 'referer' ||
      lower == 'content-type' ||
      lower == 'origin' ||
      lower == 'x-requested-with' ||
      lower == 'cache-control' ||
      lower == 'pragma' ||
      lower == 'upgrade-insecure-requests' ||
      lower == 'dnt' ||
      lower.startsWith('accept') ||
      lower.startsWith('sec-fetch-') ||
      lower.startsWith('sec-ch-ua');
}

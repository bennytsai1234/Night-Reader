import 'dart:async';
import 'dart:convert';

/// 文字裡換掉秘密的那段字。
const String hiddenSecret = '«已遮蔽»';

/// [text] 裡出現的每個秘密換成 [hiddenSecret]；長的先換，一段秘密包著另一段
/// 時不會只換掉一半。要截短的文字先遮再截：截在一段秘密中間時，留下的半段
/// 認不出來。
String hideSecrets(String text, Set<String> secrets) {
  if (secrets.isEmpty) return text;
  final ordered = secrets.toList()
    ..sort((a, b) => b.length.compareTo(a.length));
  var out = text;
  for (final secret in ordered) {
    for (final form in secretForms(secret)) {
      out = out.replaceAll(form, hiddenSecret);
    }
  }
  return out;
}

/// 秘密在文字裡可能長的樣子：原樣、網址編碼，與放進 JSON 字串後跳脫一層、
/// 兩層的（書源標頭本身是 JSON 字串，放進書源 JSON 又跳脫一層）。
Set<String> secretForms(String secret) {
  String escaped(String value) {
    final json = jsonEncode(value);
    return json.substring(1, json.length - 1);
  }

  final once = escaped(secret);
  return {secret, Uri.encodeQueryComponent(secret), once, escaped(once)};
}

/// 書源標頭是 `@js:`／`<js>` 程式時算出的值裡、不是一般標頭（[isPlainHeader]）
/// 的，記進 [collectHeaderSecrets] 給的那一份：AI 修復跑規則的工具交回結果
/// 前遮掉（ADR 0054）。規則 JS 讀得到算出來的標頭（`source.getHeaderMap()`、
/// `java.headerMap`），開場遮的秘密裡沒有這些值。太短的不記，理由同其他秘密。
void noteHeaderSecrets(Map<String, String> headers) {
  final sink = Zone.current[_headerSecretsKey] as Set<String>?;
  if (sink == null) return;
  for (final MapEntry(:key, :value) in headers.entries) {
    final text = value.trim();
    if (!isPlainHeader(key) && text.length >= 6) sink.add(text);
  }
}

/// 在 [body] 裡算出的標頭秘密（[noteHeaderSecrets]）加進 [sink]。
Future<T> collectHeaderSecrets<T>(
  Set<String> sink,
  Future<T> Function() body,
) => runZoned(body, zoneValues: {_headerSecretsKey: sink});

final Object _headerSecretsKey = Object();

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

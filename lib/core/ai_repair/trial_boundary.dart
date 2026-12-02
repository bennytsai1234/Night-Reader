import 'dart:convert';

import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/source/lenient_json.dart';
import 'package:night_reader/core/network/local_network.dart';

/// AI 試跑候選書源時的請求規則（ADR 0054）：AI 修復、修復異常書源與 AI
/// 建立書源拿還沒套用的書源試抓、解析、跑程式與校驗時，照修之前的
/// [original] 定（[SourceTrial]）。建立書源給使用者貼的網址 [pastedUrl]。
SourceNetPolicy trialPolicyFor(BookSource original, {String? pastedUrl}) =>
    SourceNetPolicy.forTrial(
      original.bookSourceUrl,
      SourceTrial(
        sites: credentialSitesOf(original, pastedUrl: pastedUrl),
        proxy: staticProxyOf(original.header),
      ),
    );

/// 書源原本就用到的網站：功能性欄位（網址、標頭、登入、程式庫、各段規則）
/// 裡寫到的每個網址，加上建立書源時貼的 [pastedUrl]。說明（註解、變數說明）
/// 與名稱、分組不算：說明常寫作者的網站、發布頁、群組。
CredentialSites credentialSitesOf(BookSource source, {String? pastedUrl}) {
  final json = source.toJson()
    ..removeWhere((key, _) => _notFunctional.contains(key));
  final text = jsonEncode(json);
  return CredentialSites.of([
    source.bookSourceUrl,
    ?pastedUrl,
    for (final match in _urlPattern.allMatches(text)) 'http://${match[1]}',
  ]);
}

/// 書源 JSON 裡不是規則的欄位：寫給人看的說明、名稱與分組。
const Set<String> _notFunctional = {
  'bookSourceName',
  'bookSourceGroup',
  'bookSourceComment',
  'variableComment',
};

/// `https://主機`、`http://主機` 與不寫協定的 `//主機`：主機到路徑、查詢、
/// 引號、空白或 JSON 的跳脫字元為止；IPv6 寫在中括號裡。
final RegExp _urlPattern = RegExp(
  r'''(?:https?:)?//(\[[0-9a-f:.]+\]|[^\s/\\'"`<>?#,;{}()\[\]|^*!$&+=]+)''',
  caseSensitive: false,
);

/// 書源標頭 [header]（JSON 物件，寬鬆寫法也算）寫的代理；沒有、或標頭是
/// `@js:`／`<js>` 程式時是 null。
String? staticProxyOf(String? header) {
  final text = header?.trim() ?? '';
  if (text.isEmpty) return null;
  final lower = text.toLowerCase();
  if (lower.startsWith('@js:') || lower.startsWith('<js>')) return null;
  final Object? decoded;
  try {
    decoded = decodeLenientJson(text);
  } on FormatException {
    return null;
  }
  if (decoded is! Map) return null;
  for (final MapEntry(:key, :value) in decoded.entries) {
    if ('$key' == 'proxy' && value != null && '$value'.isNotEmpty) {
      return '$value';
    }
  }
  return null;
}

/// AI 交出的標頭 [header] 換成用 [original] 的代理：AI 加的 `proxy` 拿掉，
/// 原本有的照原本的。標頭是 `@js:`／`<js>` 程式或讀不懂時照原樣（程式算出
/// 的代理擋不到，ADR 0054）；代理沒變時照原字串，不重排。
String? withOriginalProxy(String? header, String? original) {
  final text = header?.trim() ?? '';
  final keep = staticProxyOf(original);
  if (text.isEmpty) {
    return keep == null ? header : jsonEncode({'proxy': keep});
  }
  final lower = text.toLowerCase();
  if (lower.startsWith('@js:') || lower.startsWith('<js>')) return header;
  final Object? decoded;
  try {
    decoded = decodeLenientJson(text);
  } on FormatException {
    return header;
  }
  if (decoded is! Map) return header;
  final proxyKeys = [
    for (final key in decoded.keys)
      if ('$key' == 'proxy') key,
  ];
  final given = proxyKeys.isEmpty ? null : decoded[proxyKeys.first];
  if ((given == null || '$given'.isEmpty ? null : '$given') == keep) {
    return header;
  }
  return jsonEncode({
    for (final MapEntry(:key, :value) in decoded.entries)
      if ('$key' != 'proxy') '$key': value,
    'proxy': ?keep,
  });
}

/// AI 換了書源網址（[repaired] 對 [original]）時，登入資訊、登入標頭與
/// 書源變數跟不跟著搬：新網址還在原本就用到的網站（同一個可註冊網域換
/// 子網域）才搬；換到別的網域就不搬，讀者在新網站重新登入。
bool keepsLoginData(BookSource original, BookSource repaired) =>
    repaired.bookSourceUrl == original.bookSourceUrl ||
    credentialSitesOf(original).allowsUrl(repaired.bookSourceUrl);

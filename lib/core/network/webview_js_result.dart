import 'dart:convert';

/// 網頁跑 JS 傳回的結果轉成字串。WebView 把字串包成 JSON 字串（加引號與
/// 跳脫），解開才是 JS 傳回的那個字串。
/// HTML 實體不在這裡解，留給規則解析（同 Legado `unescapeJson`）。
String webViewJsResult(Object result) {
  final text = result.toString();
  if (text.length >= 2 && text.startsWith('"') && text.endsWith('"')) {
    return jsonDecode(text) as String;
  }
  return text;
}

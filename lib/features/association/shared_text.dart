import 'package:characters/characters.dart';

/// 分享或選字進來的一段文字要搜尋什麼：去頭尾空白、只取第一行，最多
/// [maxChars] 個字（以使用者看到的一個字為單位，不切開 emoji 或組合字）。
/// 沒有內容時回 null，不打開搜尋頁。
String? sharedSearchQuery(String text, {int maxChars = sharedSearchMaxChars}) {
  final firstLine = text.trim().split(RegExp(r'\r\n|\r|\n')).first.trim();
  if (firstLine.isEmpty) return null;
  final query = firstLine.characters.take(maxChars).toString().trim();
  return query.isEmpty ? null : query;
}

/// 分享的文字最多帶幾個字進搜尋頁。
const int sharedSearchMaxChars = 100;

/// 系統選字選單（Android `ACTION_PROCESS_TEXT`）交給夜讀時用的類型。
/// `MainActivity` 把選字 intent 換成帶這個類型的文字分享，Dart 端看到它
/// 一定帶進搜尋頁，即使選到的是一條網址（[sharedSearchQuery] 後再搜）。
const String processTextMimeType = 'text/x-night-reader-search';

/// [text] 是不是有主機的 http(s) 網址。
bool isWebLink(String text) {
  final uri = Uri.tryParse(text);
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty;
}

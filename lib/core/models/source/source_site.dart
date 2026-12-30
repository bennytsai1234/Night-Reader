import 'package:night_reader/core/models/source/book_source.dart';

/// 書源網址的開頭（`https://www.site.example`）；不是 http(s) 的是 null。
String? siteOrigin(String sourceUrl) {
  final match = RegExp(
    r'^(https?://[^/#?,\s]+)',
    caseSensitive: false,
  ).firstMatch(sourceUrl.trim());
  return match?.group(1);
}

// 書源清單每次重讀都對幾百個網址各問一次，式子只建一次。
final _authority = RegExp(
  r'^https?://((?:(?!,\s*\{)[^/#?\s])+)',
  caseSensitive: false,
);
final _port = RegExp(r':\d*$');

/// 書源網址的主機（小寫）；不是 http(s) 的是 null。書源網址後面的
/// `,{…}` 選項與 `@` 前面的使用者資訊不算，連接埠不分。
String? siteHost(String sourceUrl) {
  final match = _authority.firstMatch(sourceUrl.trim());
  if (match == null) return null;
  var authority = match.group(1)!;
  authority = authority.substring(authority.lastIndexOf('@') + 1);
  if (authority.contains(':')) authority = authority.replaceFirst(_port, '');
  final host = authority.toLowerCase();
  return host.isEmpty ? null : host;
}

/// 書源屬於哪個網站（[siteHost]），和書源管理「按域名分組」同一個分法
/// （`m.site.example` 與 `www.site.example` 算兩個：手機版與電腦版的網頁常不一樣）。
/// 網址不是 http(s) 的，各自算一個網站（傳回書源網址）。
String siteKey(BookSource source) =>
    siteHost(source.bookSourceUrl) ?? source.bookSourceUrl;

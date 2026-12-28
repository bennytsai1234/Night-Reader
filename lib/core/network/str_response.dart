import 'package:dio/dio.dart';

/// StrResponse - 對標 Android help/http/StrResponse.kt
class StrResponse {
  final String url;
  final String body;
  final Map<String, List<String>> headers;
  final Response raw;

  /// 把表單回應交給網頁處理前，已從這一頁的網路串流計量的位元組。
  final int countedBytes;

  StrResponse({
    required this.url,
    required this.body,
    required this.headers,
    required this.raw,
    this.countedBytes = 0,
  });

  /// 不是網站回的、夜讀自己組的回應用的請求（同 Legado
  /// `StrResponse(url, body)`）：[url] 不是 http(s) 網址（例如 `data:`）時
  /// 請求網址是 `http://localhost/`，讀回應的請求網址才不會出錯。
  static RequestOptions requestFor(String url) {
    final scheme = Uri.tryParse(url)?.scheme.toLowerCase();
    final isHttp = scheme == 'http' || scheme == 'https';
    return RequestOptions(path: isHttp ? url : 'http://localhost/');
  }

  List<String> get redirectChain =>
      ((raw.extra['_manualRedirectChain'] as List?) ?? const <dynamic>[])
          .map((item) => item.toString())
          .toList();

  bool get isRedirect => raw.redirects.isNotEmpty || redirectChain.isNotEmpty;

  /// 網站回的是 2xx。4xx、5xx 的頁面照 Legado 也交給規則解析。
  bool get isSuccessful {
    final code = raw.statusCode ?? 200;
    return code >= 200 && code < 300;
  }

  /// 網址或內容帶有「需要登入」的字樣（不分大小寫）。只用來說明解析不出
  /// 東西的原因（ADR 0038）。整頁網頁可能上百 KB，所以直接比對原文，不先
  /// 轉小寫再逐一搜尋。
  bool get looksLikeLoginRequired =>
      _loginRequiredMarker.hasMatch(url) || _loginRequiredMarker.hasMatch(body);

  /// [text] 裡有「需要登入」的字樣。
  static bool mentionsLoginRequired(String text) =>
      _loginRequiredMarker.hasMatch(text);

  /// 明確要求登入或付費的片語。不收單獨的「VIP」「訂閱」：正文與網頁選單
  /// 常有這些字（例如作者在章末求訂閱）。
  static final RegExp _loginRequiredMarker = RegExp(
    'permissionlimit|loginrequired|'
    '需要登录|需要登入|需要登錄|登录后阅读|登入後閱讀|登錄後閱讀|'
    '請先登錄|请先登录|請先登入|请先登入|'
    'vip章节|vip章節|付费章节|付費章節|订阅本章|訂閱本章|购买本章|購買本章',
    caseSensitive: false,
  );
}

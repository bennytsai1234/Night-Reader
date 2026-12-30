import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:night_reader/core/network/cloudflare.dart';
import 'package:night_reader/core/network/cookie_header.dart';
import 'package:night_reader/core/network/interceptors/app_interceptor.dart';
import 'package:night_reader/core/network/interceptors/lenient_cookie_manager.dart';
import 'package:night_reader/core/network/local_network.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';

/// 碰到 Cloudflare 的瀏覽器檢查時，請真的瀏覽器在背景通過它，存下通行
/// Cookie，再重送一次原本的請求；整個過程不需要使用者操作。要真人勾選的
/// 與封鎖網路的網站，改丟出看得懂原因的錯誤。
///
/// 通行 Cookie 只對通過檢查的瀏覽器標識有效，請求就一直送那一個
/// （[CloudflareClearance]）：書源寫的，或手機瀏覽器自己的。同一個書源不論
/// 有沒有剛通過檢查，網站都回同一種（電腦版或手機版）網頁。
class CloudflareInterceptor extends Interceptor {
  CloudflareInterceptor(this._dio, this._cookieJarSave);

  final Dio _dio;
  final Future<void> Function(Uri uri, List<Cookie> cookies) _cookieJarSave;

  static const String _retriedKey = '_cloudflareRetried';

  /// 書源寫的瀏覽器標識，沒寫是 null；轉址與重送時標頭可能已經換過，照這份。
  static const String _writtenKey = '_cloudflareWrittenUserAgent';

  /// 送出的是檢查通過時存下的通行 Cookie（[_ownClearanceName]）。
  static const String _ownClearanceKey = '_cloudflareOwnClearance';

  /// 剛用手機瀏覽器自己的標識通過檢查、正在重送的網站：還沒記住
  /// （[CloudflareClearance.markAccepted]），這一次照樣送它。
  static const String _browserHostKey = '_cloudflareBrowserHost';

  static const String _clearanceName = 'cf_clearance';

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    final headers = options.headers;
    final sent = _header(headers, 'User-Agent');
    final written =
        options.extra.putIfAbsent(_writtenKey, () => sent) as String?;
    final browser = WebViewUserAgent.value;
    final host = options.uri.host;
    final asBrowser =
        options.extra[_browserHostKey] == host ||
        WebViewUserAgent.usedFor(host, written);
    final own = _useOwnClearance(
      headers,
      _ownClearanceName(asBrowser ? null : written),
    );
    options.extra[_ownClearanceKey] = own;
    // 沒寫標識的書源在書源網頁、背景網頁裡拿到的通行 Cookie，也是用手機
    // 瀏覽器自己的標識通過的。
    if (asBrowser ||
        (written == null &&
            _cookieIn(headers, _clearanceName) != null &&
            browser != null)) {
      _setHeader(
        headers,
        'User-Agent',
        browser ?? AppInterceptor.mobileUserAgent,
      );
    } else if (sent != null && sent != written && sent == browser) {
      // 從送手機瀏覽器標識的網站轉址過來：這個網站照原本的。
      _setHeader(
        headers,
        'User-Agent',
        written ?? AppInterceptor.defaultUserAgentFor(options.uri),
      );
    }
    handler.next(options);
  }

  @override
  Future<void> onError(
    DioException err,
    ErrorInterceptorHandler handler,
  ) async {
    final response = err.response;
    if (err.type != DioExceptionType.badResponse || response == null) {
      handler.next(err);
      return;
    }
    final page = classifyBlockedPage(
      statusCode: response.statusCode,
      headers: response.headers.map,
      body: _bodyText(response.data),
    );
    switch (page) {
      case BlockedPage.none:
        handler.next(err);
      case BlockedPage.blocked:
        handler.next(_wrap(err, SiteBlockedException()));
      case BlockedPage.challenge:
        if (err.requestOptions.extra[_retriedKey] == true) {
          // 通過了檢查，重送還是被擋：通行 Cookie 沒被網站接受。記下來，
          // 下一章不必再開瀏覽器等一次。
          await _expireClearance(err.requestOptions);
          await CloudflareClearance.markRejected(
            err.requestOptions.uri,
            SourceNetPolicy.of(err.requestOptions),
            err.requestOptions.extra[_writtenKey] as String?,
          );
          handler.next(_wrap(err, ChallengeNotPassedException()));
          return;
        }
        await _clearAndRetry(err, handler);
    }
  }

  Future<void> _clearAndRetry(
    DioException err,
    ErrorInterceptorHandler handler,
  ) async {
    final request = err.requestOptions;
    final written = request.extra[_writtenKey] as String?;
    // POST 的網址不一定能直接打開（搜尋表單），改開網站首頁；通行 Cookie
    // 對整個網站有效。
    final pageUri = request.method.toUpperCase() == 'GET'
        ? request.uri
        : request.uri.replace(path: '/', query: '');
    AppLog.i('Cloudflare 檢查：請瀏覽器在背景通過 ${request.uri.host}');
    final result = await CloudflareClearance.clear(
      pageUri,
      policy: SourceNetPolicy.of(request),
      userAgent: written,
    );
    switch (result.outcome) {
      case ClearanceOutcome.needsHuman:
        await _forgetOwnClearance(request);
        handler.next(_wrap(err, HumanVerificationRequiredException()));
        return;
      case ClearanceOutcome.failed:
        await _forgetOwnClearance(request);
        handler.next(_wrap(err, ChallengeNotPassedException()));
        return;
      case ClearanceOutcome.rejected:
        // 可能只有這一頁不收，通行 Cookie 其他頁還用得上（[_expireClearance]）。
        handler.next(_wrap(err, ChallengeNotPassedException()));
        return;
      case ClearanceOutcome.passed:
        break;
    }
    final cookies = _parseCookies(result.cookies);
    final userAgent = result.userAgent ?? WebViewUserAgent.value;
    // 書源寫的標識通過的，通行 Cookie 只給寫同一個標識的書源用。
    final byWritten = written != null && userAgent == written;
    // AI 試跑時原本沒用到的網站的通行 Cookie 只帶在這次重送，不存
    // （ADR 0054）。
    if (cookies.isNotEmpty &&
        SourceNetPolicy.of(request)
            .sendsCredentialsTo(request.uri.toString())) {
      await _cookieJarSave(request.uri, [
        for (final cookie in cookies) ...[
          if (cookie.name == _clearanceName)
            _siteCookie(
              _ownClearanceName(byWritten ? written : null),
              cookieValueForRequest(cookie),
            ),
          if (cookie.name != _clearanceName || !byWritten) cookie,
        ],
      ]);
    }
    final headers = <String, dynamic>{...request.headers};
    // 原本的 Cookie 標頭沒有通行 Cookie；Cookie 管理器會照新的合併。
    if (cookies.isNotEmpty) {
      _setHeader(
        headers,
        HttpHeaders.cookieHeader,
        _mergeCookieHeader(request.headers, cookies),
      );
    }
    if (userAgent != null) _setHeader(headers, 'User-Agent', userAgent);
    final retry = request.copyWith(
      extra: {
        ...request.extra,
        _retriedKey: true,
        if (!byWritten) _browserHostKey: request.uri.host,
      },
      headers: headers,
    );
    Future<void> accepted() async {
      if (byWritten) return;
      await CloudflareClearance.markAccepted(request.uri, written);
    }

    try {
      final response = await _dio.fetch<dynamic>(retry);
      await accepted();
      handler.resolve(response);
    } on DioException catch (retryError) {
      // 404 這類是網站自己的回應；被擋的已經換成別種錯誤（[_wrap]）。
      if (retryError.type == DioExceptionType.badResponse) await accepted();
      handler.next(retryError);
    }
  }

  static DioException _wrap(DioException err, Object reason) => DioException(
    requestOptions: err.requestOptions,
    response: err.response,
    type: DioExceptionType.unknown,
    error: reason,
    message: reason.toString(),
  );

  /// 存著的通行 Cookie 失效、也通不過了：拿掉，使用者之後在書源網頁裡親手
  /// 通過的才用得上。
  Future<void> _forgetOwnClearance(RequestOptions request) async {
    if (request.extra[_ownClearanceKey] != true) return;
    final written = request.extra[_writtenKey] as String?;
    final asBrowser = WebViewUserAgent.usedFor(request.uri.host, written);
    await _cookieJarSave(request.uri, [
      _siteCookie(_ownClearanceName(asBrowser ? null : written), '')
        ..maxAge = 0,
    ]);
  }

  /// 剛用手機瀏覽器自己的標識拿到的通行 Cookie，網站沒接受：只留到下次再試
  /// 檢查（[CloudflareClearance.failureMemory]）。沒寫標識的書源帶著它就改送
  /// 手機瀏覽器的標識，一直留著的話，網站恢復正常後還是拿到手機版網頁。之前
  /// 接受過的網站照舊：可能只有這一頁不收，其他頁還用得上。
  Future<void> _expireClearance(RequestOptions request) async {
    final host = request.uri.host;
    final value = _cookieIn(request.headers, _clearanceName);
    if (value == null ||
        request.extra[_browserHostKey] != host ||
        WebViewUserAgent.usedFor(host, request.extra[_writtenKey] as String?) ||
        !SourceNetPolicy.of(request)
            .sendsCredentialsTo(request.uri.toString())) {
      return;
    }
    await _cookieJarSave(request.uri, [
      for (final name in [_ownClearanceName(null), _clearanceName])
        _siteCookie(name, value)
          ..maxAge = CloudflareClearance.failureMemory.inSeconds,
    ]);
  }

  /// 用 [userAgent]（手機瀏覽器自己的是 null）通過檢查拿到的通行 Cookie 在
  /// Cookie 罐裡的名稱：標識不同的書源各有一份，不互相蓋掉。
  static String _ownClearanceName(String? userAgent) =>
      '$_clearanceName.'
      '${userAgent == null ? 'browser' : md5.convert(utf8.encode(userAgent))}';

  /// Cookie 標頭裡叫 [ownName] 的通行 Cookie 改成網站認得的名稱，其他標識的
  /// 拿掉。傳回有沒有它；沒有時原本的 `cf_clearance` 照樣送。
  static bool _useOwnClearance(Map<String, dynamic> headers, String ownName) {
    final cookie = _header(headers, HttpHeaders.cookieHeader);
    if (cookie == null || !cookie.contains('$_clearanceName.')) return false;
    final own = _cookieIn(headers, ownName);
    _setHeader(
      headers,
      HttpHeaders.cookieHeader,
      [
        for (final pair in cookie.split(';'))
          if (pair.split('=').first.trim() case final name
              when !name.startsWith('$_clearanceName.') &&
                  (own == null || name != _clearanceName))
            pair.trim(),
        if (own != null) '$_clearanceName=$own',
      ].join('; '),
    );
    return own != null;
  }

  static String? _cookieIn(Map<String, dynamic> headers, String name) =>
      parseCookieHeader(_header(headers, HttpHeaders.cookieHeader) ?? '')[name];

  static String? _header(Map<String, dynamic> headers, String name) {
    final lower = name.toLowerCase();
    for (final MapEntry(:key, :value) in headers.entries) {
      if (key.toLowerCase() == lower && value != null) return '$value';
    }
    return null;
  }

  /// 對整個網站有效的 Cookie；值照原文，不合 RFC 的也收。
  static Cookie _siteCookie(String name, String value) =>
      parseSetCookieValueLenient('$name=$value')!..path = '/';

  /// 改掉不分大小寫同名的標頭。不先刪再加：Dio 的標頭表比對名稱不分
  /// 大小寫，刪過再加會碰到 Dart VM 的已刪除欄位而丟出型別錯誤。
  static void _setHeader(
    Map<String, dynamic> headers,
    String name,
    String value,
  ) {
    final lower = name.toLowerCase();
    final same = [
      for (final key in headers.keys)
        if (key.toLowerCase() == lower) key,
    ];
    headers[same.isEmpty ? name : same.first] = value;
    for (final key in same.skip(1)) {
      headers.remove(key);
    }
  }

  /// 瀏覽器只交出 `名稱=值`，沒有路徑；不指定的話 Cookie 檔會照觸發檢查
  /// 的網址目錄（例如 `/book/`）存，換到 `/search` 就拿不到。Cloudflare 的
  /// Cookie 都對整個網站（`/`）有效，只存這些；網站自己的 Cookie 照舊由
  /// 回應的 Set-Cookie 存。
  static List<Cookie> _parseCookies(String cookies) => [
    for (final pair in cookies.split(';'))
      if (parseSetCookieValueLenient(pair.trim(), ignoreInvalidCookies: true)
          case final cookie? when isCloudflareCookie(cookie.name))
        cookie..path = '/',
  ];

  /// Cloudflare 檢查通過後設的 Cookie。它綁這台手機的網路，同步時不帶，
  /// 另一台自己在背景通過（ADR 0033、0039）。
  static bool isCloudflareCookie(String name) =>
      name == _clearanceName ||
      name.startsWith('$_clearanceName.') ||
      name == '_cfuvid' ||
      name.startsWith('__cf') ||
      name.startsWith('cf_chl');

  static String _mergeCookieHeader(
    Map<String, dynamic> headers,
    List<Cookie> cookies,
  ) {
    final merged = <String, String>{};
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() != 'cookie') continue;
      for (final pair in '${entry.value}'.split(';')) {
        final index = pair.indexOf('=');
        if (index <= 0) continue;
        merged[pair.substring(0, index).trim()] = pair.substring(index + 1);
      }
    }
    for (final cookie in cookies) {
      final value = cookieValueForRequest(cookie);
      if (!cookiePairFitsHeader(cookie.name, value)) continue;
      merged[cookie.name] = value;
    }
    return merged.entries.map((e) => '${e.key}=${e.value}').join('; ');
  }

  /// 被擋的頁面不大，前 64 KB 就夠判斷。
  static String _bodyText(Object? data) {
    if (data == null) return '';
    if (data is String) return data;
    if (data is List<int>) {
      final bytes = data.length > 65536 ? data.sublist(0, 65536) : data;
      return utf8.decode(bytes, allowMalformed: true);
    }
    return '$data';
  }
}

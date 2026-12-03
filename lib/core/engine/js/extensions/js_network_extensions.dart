import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';

import '../js_extensions.dart';
import 'js_blocking_tasks.dart';
import 'js_jsoup_http.dart';

import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/source/lenient_json.dart';
import 'package:night_reader/core/engine/analyze_url.dart';
import 'package:night_reader/core/engine/source_isolate/source_isolate.dart';
import 'package:night_reader/core/network/cloudflare.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/source/source_interaction.dart';
import 'package:night_reader/core/network/interceptors/app_interceptor.dart';
import 'package:night_reader/core/network/local_network.dart';
import 'package:night_reader/core/network/response_limits.dart';
import 'package:night_reader/core/utils/network_utils.dart';

/// 網路/WebView/I/O 相關 `java.*` 方法的 Dart 側 handler。
///
/// 要等的都經 [onBlocking]：網址在這裡（書源 isolate）組好，網址裡的 JS 也
/// 在這裡跑；發請求交給網路 isolate（[BlockingCall]，ADR 0034）。
extension JsNetworkExtensions on JsExtensions {
  void injectNetworkExtensions() {
    // ─── java.ajax(url) — 返回 body 字串 ─────────────────────────
    // 同 Legado：請求失敗用 runCatching 接住、回傳錯誤文字，規則照常往下跑。
    // 網址組不起來（AnalyzeUrl 在建構時跑網址裡的 JS）照 Legado 在
    // runCatching 外面，錯誤丟給規則；主 isolate 不能停住的錯誤、這項工作
    // 被取消（Legado 失敗時先 `ensureActive()`）、規則碰到上限也照丟
    // （ADR 0034、[BlockingCall.mustPropagate]）。
    onBlocking('ajax', (payload) {
      final url = _parseUrlArg(payload);
      final analyzeUrl = _analyzeUrl(url);
      try {
        return BlockingCall.run(responseBody(analyzeUrl));
      } catch (e) {
        if (BlockingCall.mustPropagate(e)) rethrow;
        AppLog.e('java.ajax($url) error\n$e', error: e);
        return '$e';
      }
    });

    // ─── java.ajaxAll(urlList) — 返回回應陣列（JS 端包成回應物件） ──
    onBlocking('ajaxAll', (payload) {
      if (payload is! List) return const <Object?>[];
      try {
        return BlockingCall.run(
          responses([
            for (final url in payload) _analyzeUrl('$url'),
          ], budget: ResponseBudget()),
        );
      } catch (e) {
        AppLog.e('java.ajaxAll failed: $e');
        rethrow;
      }
    });

    // ─── java.connect(url, header) — 返回 {body, url, code} ──────
    onBlocking('connect', (payload) {
      final url = _parseUrlArg(payload);
      final AnalyzeUrl analyzeUrl;
      try {
        // 同 Legado：給了標頭就取代書源與登入的標頭（`headerMapF`），網址
        // 選項的標頭再蓋過它；沒給或讀不成物件時照書源的。
        analyzeUrl = AnalyzeUrl(
          url,
          source: source as BookSource?,
          headers: _parseOptionalHeaderMap(payload)
              ?.map((key, value) => MapEntry(key, value?.toString() ?? '')),
        );
      } catch (e) {
        // 網址組不起來（例如網址裡的 JS 出錯）也照請求失敗傳回，不丟出。
        AppLog.e('java.connect failed: $e');
        return failedResponse(url, e);
      }
      return BlockingCall.run(connectResponse(analyzeUrl));
    });

    // ─── java.get(url, headers) — 返回 {body, url, code, headers} ─
    onBlocking('get', (payload) {
      if (payload is! List || payload.isEmpty) {
        throw ArgumentError('java.get requires [url, headers]');
      }
      return BlockingCall.run(
        rawResponse(
          method: 'GET',
          url: payload[0].toString(),
          headers: _headersAt(payload, 1),
          cookieJar: source?.enabledCookieJar == true,
          limit: ResponseLimits.bytes,
        ),
      );
    });

    // ─── java.post(url, body, headers) ───────────────────────────
    onBlocking('post', (payload) {
      if (payload is! List || payload.length < 2) {
        throw ArgumentError('java.post requires [url, body, headers]');
      }
      final body = payload[1];
      final headers = _headersAt(payload, 2);
      if (body is String &&
          !headers.keys.any((key) => key.toLowerCase() == 'content-type')) {
        final rawBody = body.trimLeft();
        headers['Content-Type'] =
            (rawBody.startsWith('{') || rawBody.startsWith('['))
            ? 'application/json; charset=utf-8'
            : 'application/x-www-form-urlencoded; charset=utf-8';
      }
      return BlockingCall.run(
        rawResponse(
          method: 'POST',
          url: payload[0].toString(),
          data: body,
          headers: headers,
          cookieJar: source?.enabledCookieJar == true,
          limit: ResponseLimits.bytes,
        ),
      );
    });

    // ─── java.head(url, headers) — 返回 headers/status，且不自動跟跳轉 ───
    onBlocking('head', (payload) {
      if (payload is! List || payload.isEmpty) {
        throw ArgumentError('java.head requires [url, headers]');
      }
      return BlockingCall.run(
        rawResponse(
          method: 'HEAD',
          url: payload[0].toString(),
          headers: _headersAt(payload, 1),
          cookieJar: source?.enabledCookieJar == true,
          limit: ResponseLimits.bytes,
        ),
      );
    });

    // ─── org.jsoup.Jsoup.connect(url)…execute() ──────────────────
    onBlocking(
      'jsoupExecute',
      (payload) => BlockingCall.run(
        jsoupExecute(
          Map<String, Object?>.from(payload as Map),
          limit: ResponseLimits.text,
        ),
      ),
    );

    // ─── java.getCookie(tag, key) ────────────────────────────────
    onBlocking('getCookie', (payload) {
      if (payload is! List || payload.isEmpty) return '';
      final cookie = siteCookie(payload[0].toString());
      final key = payload.length > 1 ? payload[1]?.toString() : null;
      if (key == null || key.isEmpty) return cookie;
      return cookieStore.cookieToMap(cookie)[key] ?? '';
    });

    // ─── java.webView(html, url, js) 這一類 ──────────────────────
    onBlocking('webView', (payload) {
      if (payload is! List) return '';
      return _backstage(payload);
    });
    onBlocking('webViewGetSource', (payload) {
      if (payload is! List) return '';
      return _backstage(payload, sourceRegex: _stringAt(payload, 3));
    });
    onBlocking('webViewGetOverrideUrl', (payload) {
      if (payload is! List) return '';
      return _backstage(payload, overrideUrlRegex: _stringAt(payload, 3));
    });

    // ─── java.startBrowser／startBrowserAwait／getVerificationCode ──
    // 要使用者操作的：只有登入頁按下的動作可以（[SourceInteraction]），其他
    // 地方立刻失敗、記下要開的網頁給閱讀器的「前往驗證」，背景工作不停下來
    // 等人（ADR 0038）。網址與標頭在這裡組好，請求經網路 isolate 送到主
    // isolate 的登入頁，這條停住等使用者。
    onBlocking('startBrowser', (payload) {
      if (!SourceInteraction.allowed) {
        // Legado 會開瀏覽器、不等結果；夜讀不從背景跳出畫面，照日誌記下。
        AppLog.i('書源要開網頁，只有在登入頁才會開: ${_stringAt(payload, 0)}');
        return null;
      }
      _browse(_browseRequest(payload));
      return null;
    });
    onBlocking('startBrowserAwait', (payload) {
      final args = payload is List ? payload : [payload];
      final request = _browseRequest(args);
      if (!SourceInteraction.allowed) SourceInteraction.blocked(request);
      final url = request.url;
      final html = _browse(request);
      if (html == null || html.isEmpty) throw Exception('驗證結果為空');
      // 和 Legado 一樣預設用書源的標頭重抓一次網址，交出通過驗證後的網頁；
      // 書源指定不重抓（第三個參數 false）時交出瀏覽器裡的網頁。
      if (args.length > 2 && args[2] == false) {
        return {
          'body': html,
          'url': url,
          'requestUrl': url,
          'code': 200,
          'message': '',
          'headers': const <String, Object?>{},
          'redirects': const <String>[],
          'autoRedirects': const <String>[],
        };
      }
      return (BlockingCall.run(
        responses([_analyzeUrl(url)], budget: ResponseBudget()),
      ) as List).first;
    });
    onBlocking('getVerificationCode', (payload) {
      if (!SourceInteraction.allowed) SourceInteraction.blocked(null);
      // 圖片照書源的請求抓（同一個登入中的 Cookie 與標頭，回應的 Cookie 也
      // 存下來），驗證碼才對得上這次登入。
      final image = BlockingCall.run(
        responseBytes(_analyzeUrl(_absoluteUrl('$payload'))),
      ) as Uint8List;
      final code = BlockingCall.run(
        askUser(SourceCodeRequest(image: image)),
        forUser: true,
      ) as String?;
      if (code == null || code.isEmpty) throw Exception('驗證結果為空');
      return code;
    });

    // ─── java.getWebViewUA — 手機內建瀏覽器的標識，還沒讀到時用預設 ──
    runtime.onMessage(
      'getWebViewUA',
      (dynamic _) => WebViewUserAgent.value ?? AppInterceptor.mobileUserAgent,
    );

    // ─── java.timeFormatUTC — 真正同步 ───────────────────────────
    runtime.onMessage('timeFormatUTC', (dynamic args) {
      try {
        final time = args[0] as int;
        final format = args[1].toString();
        final offsetMs = args[2] as int;
        final date = DateTime.fromMillisecondsSinceEpoch(
          time,
          isUtc: true,
        ).add(Duration(milliseconds: offsetMs));
        return DateFormat(format).format(date);
      } catch (_) {
        return '';
      }
    });
  }

  /// [url] 在這個書源下組好的請求；網址裡的 JS 在這裡跑完。
  AnalyzeUrl _analyzeUrl(String url) =>
      AnalyzeUrl(url, source: source as BookSource?);

  /// `[網址, 標題]` 要開的網頁。
  SourceBrowseRequest _browseRequest(dynamic payload) {
    final args = payload is List ? payload : [payload];
    return SourceBrowseRequest(
      url: _absoluteUrl(_stringAt(args, 0) ?? ''),
      title: _stringAt(args, 1) ?? '',
      headers: _sourceHeaders(),
    );
  }

  /// 開網頁讓使用者操作，停住等他按完成，傳回網頁內容；沒按完成就離開時
  /// 是 null。只有登入頁按下的動作會走到這裡。
  String? _browse(SourceBrowseRequest request) =>
      BlockingCall.run(askUser(request), forUser: true) as String?;

  String? _absoluteOrNull(String? url) =>
      url == null || url.isEmpty ? null : _absoluteUrl(url);

  String _absoluteUrl(String url) {
    final base = source?.getKey();
    return base == null ? url : NetworkUtils.getAbsoluteURL(base, url);
  }

  /// 書源的標頭（含登入標頭）。AI 試跑時開原本沒用到的網站 [url]，不帶登入
  /// 標頭與 Cookie（ADR 0054）。
  Map<String, String> _sourceHeaders({String? url}) {
    final source = this.source;
    if (source == null) return const {};
    final policy = SourceNetPolicy.current;
    if (url == null || policy == null || policy.sendsCredentialsTo(url)) {
      return AnalyzeUrl.sourceHeaders(source);
    }
    return AnalyzeUrl.sourceHeaders(source, loginHeaders: false)
      ..removeWhere((key, _) => key.toLowerCase() == 'cookie');
  }

  String _backstage(
    List<dynamic> payload, {
    String? sourceRegex,
    String? overrideUrlRegex,
  }) {
    try {
      return BlockingCall.run(
        backstagePage(
          html: _stringAt(payload, 0),
          url: _stringAt(payload, 1),
          javaScript: _stringAt(payload, 2),
          sourceRegex: sourceRegex,
          overrideUrlRegex: overrideUrlRegex,
          tag: source?.getKey(),
          // 同 Legado：書源的標頭含登入標頭（`getHeaderMap(true)`）。
          headerMap: _sourceHeaders(
            url: _absoluteOrNull(_stringAt(payload, 1)),
          ),
        ),
      ) as String;
    } catch (e) {
      AppLog.e('java.webView failed: $e', error: e);
      rethrow;
    }
  }

  static String? _stringAt(List<dynamic> payload, int index) =>
      payload.length > index ? payload[index]?.toString() : null;

  static Map<String, dynamic> _headersAt(List<dynamic> payload, int index) =>
      payload.length > index && payload[index] is Map
      ? Map<String, dynamic>.from(payload[index] as Map)
      : <String, dynamic>{};

  /// 從 JS payload 解析 URL 字串 (兼容 String / List 兩種來源)
  String _parseUrlArg(dynamic payload) {
    if (payload is List && payload.isNotEmpty) return payload[0].toString();
    return payload.toString();
  }

  /// `java.connect` 第二個參數給的標頭：物件，或 Legado 的 JSON 文字（Gson
  /// 寬鬆讀）。沒給、讀不成物件時是 null。
  Map<String, dynamic>? _parseOptionalHeaderMap(dynamic payload) {
    if (payload is! List || payload.length < 2) return null;
    final rawHeaders = payload[1];
    if (rawHeaders is Map) return Map<String, dynamic>.from(rawHeaders);
    if (rawHeaders is String) {
      try {
        final decoded = decodeLenientJson(rawHeaders, numbersAsText: true);
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
      } on FormatException {
        // 不是 JSON。
      }
    }
    return null;
  }
}

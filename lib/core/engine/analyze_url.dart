import 'dart:async';
import 'dart:convert';
import 'dart:io' show File, FileSystemException, TlsException;

import 'package:flutter/foundation.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:dio/dio.dart';
import 'package:night_reader/core/network/source_proxy.dart';
import 'package:night_reader/core/models/source/base_source.dart';
import 'package:night_reader/core/engine/analyze_rule.dart';
import 'package:night_reader/core/engine/js/encode/charsets.dart';
import 'package:night_reader/core/engine/js/encode/encode_utils_base64.dart';
import 'package:night_reader/core/engine/rule_analyzer.dart';
import 'package:night_reader/core/models/source/lenient_json.dart';
import 'package:night_reader/core/network/backstage_webview.dart';
import 'package:night_reader/core/network/http_client.dart';
import 'package:night_reader/core/network/concurrent_rate_limiter.dart';
import 'package:night_reader/core/utils/encoding_detect.dart';
import 'package:night_reader/core/network/cookie_store.dart';
import 'package:night_reader/core/utils/cache_manager.dart';
import 'package:night_reader/core/engine/js/extensions/js_blocking_tasks.dart';
import 'package:night_reader/core/network/interceptors/app_interceptor.dart';
import 'package:night_reader/core/network/interceptors/lenient_cookie_manager.dart';
import 'package:night_reader/core/network/local_network.dart';
import 'package:night_reader/core/network/redirects.dart';
import 'package:night_reader/core/network/response_limits.dart';
import 'package:night_reader/core/network/secret_text.dart';
import 'package:night_reader/core/network/str_response.dart';
import 'package:night_reader/core/engine/source_isolate/source_isolate.dart';
import 'package:night_reader/core/network/cancellation.dart';
import 'package:night_reader/core/utils/encoder_utils.dart';
import 'package:night_reader/core/utils/network_utils.dart';

/// AnalyzeUrl - 書源網址的解析與請求，照 Legado `AnalyzeUrl.kt`。
///
/// 網址規則依序處理：書源標頭與登入標頭 → 網址裡的 `@js:`／`<js>` →
/// `{{}}` 與 `<頁,頁>` → 逗號後的網址選項（`{"method":"POST",...}`）。
/// `{{key}}` 代入原文，發請求時才照 `charset` 編碼查詢參數與表單；內文是
/// JSON 時不編碼。裡面的 JS 同步執行，要等網路的呼叫在書源 isolate 停住等
/// （ADR 0034）。
///
/// 組好之後只剩資料，可以整個送到網路 isolate 發請求（規則 JS 的
/// `java.ajax` 就是這樣）。
class AnalyzeUrl {
  final String rawUrl;
  final String? key;
  final int? page;
  final String baseUrl;
  final BaseSource? source;
  final dynamic ruleData;

  /// 這個請求是哪一章的（同 Legado `AnalyzeUrl.chapter`）：抓正文、播音訊時
  /// 給。網址裡的規則讀 `title` 是它的章名，`java.put` 先存進它。
  final dynamic chapter;
  final String? speakText;
  final int? speakSpeed;

  /// 處理過 JS 與 `{{}}`、還帶著網址選項的網址（Legado `ruleUrl`）。
  String ruleUrl = '';

  /// 完整網址，查詢參數是原文（Legado `url`）。實際送出的見 [requestUrl]。
  String url = '';

  /// 網址選項 `type`：有給時 [getStrResponse] 的內文是回應位元組的十六進位
  /// （同 Legado），`java.downloadFile` 以它當副檔名。
  String? type;

  String method = 'GET';
  final Map<String, String> headerMap = {};

  /// 送不送書源網址網域存的 Cookie（[loginHeaders] 管登入標頭）：外來的
  /// 插圖網址和書源不同網站時不送。
  final bool sourceCookie;

  /// 網址選項的 `body`；給的是 JSON 物件或陣列時轉成 JSON 文字。
  String? body;
  String? charset;

  /// 網址選項 `retry`：回應不是 2xx 時再試幾次（同 Legado）。
  int retry = 0;
  bool useWebView = false;
  String? webJs;
  int webViewDelayTime = 0;

  /// 這個請求的文字、位元組與下載檔回應上限（#693）：建立時照當下的設定，
  /// 跟著請求送到網路 isolate（那裡不一定讀得到同一份設定）。下載檔邊收邊
  /// 寫，不整份留在記憶體，上限比位元組大（`java.downloadFile`）。
  final ResponseLimit textLimit = ResponseLimits.text;
  final ResponseLimit byteLimit = ResponseLimits.bytes;
  final ResponseLimit fileLimit = ResponseLimits.file;

  /// 書源標頭裡的代理（Legado `AnalyzeUrl.proxy`），請求照它連
  /// （[SourceProxyAdapter]）。
  String? proxy;

  /// 網址選項 `serverID`（Legado 用來指定自訂的伺服器）。
  int? serverID;

  /// 給的 [baseUrl] 去掉網址選項，相對網址照它補。
  late final String _givenBaseUrl;

  /// 網址 JS 跑的時候的 `baseUrl`：先是 [_givenBaseUrl]，算出網址後是網址
  /// 的站點（同 Legado）。
  String _jsBaseUrl = '';
  String _urlNoQuery = '';
  String? _encodedQuery;
  String? _encodedForm;

  AnalyzeUrl(
    this.rawUrl, {
    this.key,
    this.page,
    this.speakText,
    this.speakSpeed,
    this.baseUrl = '',
    this.source,
    this.ruleData,
    this.chapter,
    Map<String, String>? headers,
    bool loginHeaders = true,
    this.sourceCookie = true,
  }) {
    final optionStart = _paramPattern.firstMatch(baseUrl);
    _givenBaseUrl = optionStart == null
        ? baseUrl
        : baseUrl.substring(0, optionStart.start);
    _jsBaseUrl = _givenBaseUrl;
    try {
      // 書源標頭與登入標頭只在建立時放一次；initUrl 重跑時沿用，同 Legado。
      // 給了 [headers]（`java.connect` 的標頭，Legado `headerMapF`）就用它
      // 取代這兩份；網址選項的標頭照樣再蓋過去。
      if (headers != null) {
        headerMap.addAll(headers);
      } else {
        _initSourceHeaders();
        if (loginHeaders) _initLoginHeaders();
      }
      // 同 Legado：標頭裡的 `proxy` 是代理，拿出來給請求用，不當標頭送出。
      // AI 試跑時一律用修之前的書源寫的（ADR 0054）：AI 加的代理不用，書源
      // 標頭是程式、登入標頭與 `java.connect` 給的標頭都一樣。
      final given = headerMap.remove('proxy');
      proxy = switch (netPolicy.trial) {
        final trial? => trial.proxy,
        null => given,
      };
      initUrl();
    } finally {
      _releaseJsRule();
    }
  }

  /// 書源的標頭，和送出請求時同一套（Legado `getHeaderMap`）：標頭是 JS 時
  /// 先跑、照 Gson 寬鬆讀、不含代理（`proxy`）；[loginHeaders] 時加上登入標頭。給
  /// 規則 JS 的 `source.getHeaderMap()` 與用網頁抓（`java.webView`）用。
  static Map<String, String> sourceHeaders(
    BaseSource source, {
    bool loginHeaders = true,
  }) => Map.of(
    AnalyzeUrl(
      source.getKey(),
      source: source,
      loginHeaders: loginHeaders,
    ).headerMap,
  );

  /// 網址選項的開頭：網址之後第一個「逗號接 `{`」。
  static final RegExp _paramPattern = RegExp(r'\s*,\s*(?=\{)');

  /// 重新處理網址（Legado `initUrl`）：網址裡的 JS、`{{}}`、頁碼與網址選項
  /// 再跑一次。登入檢查這類規則改了 Cookie 或變數後用它重組網址再抓。
  void initUrl() {
    final owns = _jsRuleInstance == null;
    try {
      ruleUrl = rawUrl;
      _analyzeJs();
      _replaceKeyPageJs();
      _analyzeUrl();
    } finally {
      if (owns) _releaseJsRule();
    }
  }

  /// 組網址期間（書源 header、網址裡的 JS、`{{}}`、選項）共用一個規則與它的
  /// JS 引擎，組完就釋放。每建一個引擎要好幾毫秒，一個網址常有兩三段 JS，
  /// 搜尋時每個書源都要組一次網址，逐段新建會在畫面執行緒上累積成掉幀。
  /// jsLib 裡的變數因此在同一個網址的各段之間延續，和清單逐項共用外層規則
  /// 的引擎一樣；原版 Legado 的 jsLib 作用域更是整個書源共用。
  AnalyzeRule? _jsRuleInstance;

  AnalyzeRule _jsRule() {
    final rule = _jsRuleInstance ??= AnalyzeRule(
      source: source,
      ruleData: ruleData,
    );
    rule
      ..chapter = chapter
      ..key = key
      ..page = page ?? 1
      ..baseUrl = _jsBaseUrl
      ..urlContext = this;
    return rule;
  }

  void _releaseJsRule() {
    _jsRuleInstance?.dispose();
    _jsRuleInstance = null;
  }

  /// 網址 JS 跑到一半要把這個請求交給網路 isolate 時（[send] 裡捕捉它），
  /// 先拿下組網址用的 JS 引擎：引擎連著連接埠，不能跨 isolate（ADR 0034）。
  /// 送出時複製的是當下的物件，[send] 結束就裝回去。
  T whileSendable<T>(T Function() send) {
    final rule = _jsRuleInstance;
    _jsRuleInstance = null;
    try {
      return send();
    } finally {
      _jsRuleInstance = rule;
    }
  }

  /// 跑網址裡的一段 JS（Legado `AnalyzeUrl.evalJS`）：規則裡的 `java` 是
  /// 這個請求。
  dynamic evalJS(String jsStr, [dynamic result]) =>
      _jsRule().evalJS(jsStr, result);

  /// 登入標頭（書源登入程式存的身分資料，例如 token）跟著每次請求送出，蓋過
  /// 書源 header 的同名欄位，網址選項的標頭再蓋過它，同 Legado
  /// （`getHeaderMap(true)`）。
  ///
  /// 只有有登入的書源才找：記憶體沒有時在書源 isolate 停住讀資料庫，讀到
  /// 的（沒有就是空的）記在這條 isolate 的記憶體，之後不再讀。這筆不同步給
  /// 其他 isolate：同一時間登入頁剛寫入的真標頭可能被讀到的舊值蓋掉；登入
  /// 時寫入的經由記憶體同步過來，蓋過這裡記的。不能停住的 isolate（主
  /// isolate）只看記憶體。
  void _initLoginHeaders() {
    final source = this.source;
    if (source is! BaseSource || !source.hasLogin) return;
    final key = source.loginHeaderCacheKey;
    final cache = CacheManager();
    var raw = cache.getMemoryText(key);
    if (raw == null && BlockingCall.available) {
      raw = BlockingCall.run(cacheRead(key)) as String? ?? '';
      cache.applyMirroredWrite(key, raw, 0);
    }
    final login = BaseSource.decodeLoginHeader(raw);
    headerMap.addAll(login);
    _loginHeaders.addAll(login);
  }

  /// 這個請求帶的登入標頭（[_initLoginHeaders]）：AI 試跑時送往原本沒用到的
  /// 網站要拿掉（[_withoutLoginHeaders]）。
  final Map<String, String> _loginHeaders = {};

  /// [headers] 拿掉登入標頭：鍵與值都和登入標頭一樣的那幾個（網址選項蓋過
  /// 的同名標頭不是登入的，照留）。
  Map<String, String> _withoutLoginHeaders(Map<String, String> headers) {
    if (_loginHeaders.isEmpty) return headers;
    return {
      for (final MapEntry(:key, :value) in headers.entries)
        if (_loginHeaders[key] != value) key: value,
    };
  }

  /// 登入標頭帶的 Cookie；沒有是 null。
  String? get _loginCookie => _loginHeaders.entries
      .where((entry) => entry.key.toLowerCase() == 'cookie')
      .firstOrNull
      ?.value;

  /// 這個請求能不能帶登入資料（ADR 0054）：不是 AI 試跑都能；試跑時只有
  /// 送往原本就用到的網站能（[SourceNetPolicy.sendsCredentialsTo]）。
  bool get _sendsCredentials => netPolicy.sendsCredentialsTo(url);

  /// 將 BookSource.header（JSON 格式）解析並注入 headerMap。
  void _initSourceHeaders() {
    final headerStr = source?.header;
    if (headerStr == null || headerStr.isEmpty) return;
    try {
      final resolvedHeaderStr = _resolveMaybeJsString(headerStr);
      final headers = _decodeLooseObject(resolvedHeaderStr);
      if (headers != null) {
        final given = <String, String>{};
        headers.forEach((k, v) {
          // 同 Legado：`"proxy": null` 是沒有代理，不是叫 null 的代理。
          if (v == null && k.toString() == 'proxy') return;
          given[k.toString()] = v.toString();
        });
        headerMap.addAll(given);
        // 程式算出的標頭：AI 修復的工具交回前遮掉（ADR 0054）。
        if (resolvedHeaderStr != headerStr) noteHeaderSecrets(given);
      }
    } catch (e) {
      AppLog.e('AnalyzeUrl source header parse error: $e', error: e);
    }
  }

  static final RegExp _jsPattern = RegExp(
    r'<js>([\s\S]*?)</js>|@js:([\s\S]*)',
    caseSensitive: false,
  );

  /// 網址裡的 `@js:`、`<js></js>`（Legado `analyzeJs`）：JS 前面的文字取代
  /// 目前的結果（裡面的 `@result` 換成目前的結果），JS 拿目前的結果當 `result`。
  void _analyzeJs() {
    var start = 0;
    var result = ruleUrl;
    for (final match in _jsPattern.allMatches(ruleUrl)) {
      if (match.start > start) {
        final text = ruleUrl.substring(start, match.start).trim();
        if (text.isNotEmpty) result = text.replaceAll('@result', result);
      }
      final js = match.group(1) ?? match.group(2) ?? '';
      result = evalJS(js, result)?.toString() ?? '';
      start = match.end;
    }
    if (ruleUrl.length > start) {
      final text = ruleUrl.substring(start).trim();
      if (text.isNotEmpty) result = text.replaceAll('@result', result);
    }
    ruleUrl = result;
  }

  /// `{{}}` 與 `<頁1,頁2>`（Legado `replaceKeyPageJs`）：`{{}}` 裡是 JS，
  /// `{{key}}` 得到搜尋關鍵字原文。常見的幾個直接代入，不必跑 JS。
  void _replaceKeyPageJs() {
    if (ruleUrl.contains('{{') && ruleUrl.contains('}}')) {
      final replaced = RuleAnalyzer(ruleUrl).innerRuleRange(
        '{{',
        '}}',
        fr: (js) => switch (js.trim()) {
          'key' when key != null => key!,
          'page' when page != null => '$page',
          'speakText' when speakText != null => speakText!,
          'speakSpeed' when speakSpeed != null => '$speakSpeed',
          _ => _jsText(evalJS(js)),
        },
      );
      if (replaced.isNotEmpty) ruleUrl = replaced;
    }
    final pageNumber = page;
    if (pageNumber != null) {
      ruleUrl = ruleUrl.replaceAllMapped(_pagePattern, (match) {
        final pages = match.group(1)!.split(',');
        return (pageNumber <= pages.length ? pages[pageNumber - 1] : pages.last)
            .trim();
      });
    }
  }

  static final RegExp _pagePattern = RegExp('<(.*?)>');

  /// `{{}}` 的結果寫進網址：整數的數字不帶小數點（同 Legado）。
  static String _jsText(dynamic value) => switch (value) {
    null => '',
    final double number when number % 1 == 0 && number.isFinite =>
      number.toStringAsFixed(0),
    _ => value.toString(),
  };

  /// 拆出網址與網址選項（Legado `analyzeUrl`）。
  void _analyzeUrl() {
    final optionMatch = _paramPattern.firstMatch(ruleUrl);
    final urlNoOption = optionMatch == null
        ? ruleUrl
        : ruleUrl.substring(0, optionMatch.start);
    url = _absoluteUrl(urlNoOption);
    final base = NetworkUtils.getBaseUrl(url);
    if (base != null && base != '://') _jsBaseUrl = base;
    if (optionMatch != null) {
      _applyOptions(ruleUrl.substring(optionMatch.end));
    }
    _prepareRequest();
  }

  /// 照 [url]、[method]、[body] 準備實際送出的網址與表單。
  void _prepareRequest() {
    _urlNoQuery = url;
    _encodedQuery = null;
    _encodedForm = null;
    if (method == 'GET') {
      final pos = url.indexOf('?');
      if (pos != -1) {
        _encodedQuery = _encodeParams(url.substring(pos + 1), isQuery: true);
        _urlNoQuery = url.substring(0, pos);
      }
    } else {
      final body = this.body;
      if (body != null &&
          !_isJson(body) &&
          !_isXml(body) &&
          _header('Content-Type') == null) {
        _encodedForm = _encodeParams(body, isQuery: false);
      }
    }
  }

  /// 相對網址照 [baseUrl]（沒有時用書源網址）補成完整網址。查詢參數不經
  /// `Uri` 解析，保持原文，發請求時才照字元集編碼。
  String _absoluteUrl(String raw) {
    final trimmed = raw.trim();
    // 同 java.net.URL：書源網址頭尾多打的空白不算（網址只有選項、沒寫路徑時
    // 直接用它）。
    final base = (_givenBaseUrl.isNotEmpty ? _givenBaseUrl : source?.getKey())
        ?.trim();
    if (base == null ||
        base.isEmpty ||
        trimmed.startsWith(RegExp('(?:https?|data):', caseSensitive: false))) {
      return trimmed;
    }
    final queryStart = trimmed.indexOf('?');
    final path = queryStart < 0 ? trimmed : trimmed.substring(0, queryStart);
    final query = queryStart < 0 ? '' : trimmed.substring(queryStart);
    if (path.isEmpty) {
      final baseNoQuery = base.split('?').first;
      return '$baseNoQuery$query';
    }
    return NetworkUtils.getAbsoluteURL(base, path) + query;
  }

  /// 網址選項（Legado `UrlOption`）。
  void _applyOptions(String raw) {
    final options = _decodeLooseObject(raw.trim());
    if (options == null) {
      // 選項是要送出的表單與標頭，可能帶著登入資料：只記是哪個網址的。
      AppLog.w('網址選項不是 JSON，略過（${raw.length} 字）：$url');
      return;
    }
    if ('${options['method'] ?? ''}'.toUpperCase() == 'POST') method = 'POST';
    final headers = switch (options['headers']) {
      final Map map => map,
      final String text when text.trim().isNotEmpty => _decodeLooseObject(text),
      _ => null,
    };
    headers?.forEach((k, v) => headerMap[k.toString()] = v.toString());
    body = switch (options['body']) {
      null => null,
      final String text => text,
      final other => jsonEncode(other),
    };
    // 同 Legado：寫了 type 就算（空字串也是），內文是位元組的十六進位。
    type = options['type']?.toString();
    charset = _nonBlank(options['charset']);
    final given = charset;
    if (given != null && given != 'escape' && !Charsets.supports(given)) {
      // 書源打錯字（例如「UTF–8」用了長破折號）或夜讀不認得的：編碼照
      // UTF-8，解碼照回應自己標的。
      AppLog.w('網址選項的字元集認不得，照 UTF-8：$given');
      charset = null;
    }
    retry = int.tryParse('${options['retry'] ?? ''}') ?? 0;
    useWebView = switch (options['webView']) {
      null || '' || false || 'false' => false,
      _ => true,
    };
    webJs = _nonBlank(options['webJs']);
    final js = _nonBlank(options['js']);
    if (js != null) {
      final value = evalJS(js, url);
      if (value != null) url = value.toString();
    }
    serverID = int.tryParse('${options['serverID'] ?? ''}');
    final delay = int.tryParse('${options['webViewDelayTime'] ?? ''}') ?? 0;
    webViewDelayTime = delay < 0 ? 0 : delay;
  }

  static String? _nonBlank(Object? value) {
    if (value == null) return null;
    final text = value.toString();
    return text.trim().isEmpty ? null : text;
  }

  static bool _isJson(String text) {
    final t = text.trim();
    return (t.startsWith('{') && t.endsWith('}')) ||
        (t.startsWith('[') && t.endsWith(']'));
  }

  static bool _isXml(String text) {
    final t = text.trim();
    return t.startsWith('<') && t.endsWith('>');
  }

  /// 查詢參數與表單照 Legado `encodeParams` 編碼：沒指定字元集時已經編碼
  /// 過的照用，`escape` 用 JS 的 escape，其他照字元集（查詢參數保留
  /// `!$%&()*+,/:;=?@[\]^`{|}`，表單照 Java URLEncoder）。
  String _encodeParams(String params, {required bool isQuery}) {
    final charset = this.charset;
    final escape = charset == 'escape';
    if (isQuery && !escape) {
      if (_alreadyEncoded(params, _queryKeep)) return params;
      return _percentEncode(params, charset);
    }
    final checkEncoded = charset == null || charset.isEmpty;
    final parts = <String>[];
    for (final pair in params.split('&')) {
      final eq = pair.indexOf('=');
      final key = eq < 0 ? pair : pair.substring(0, eq);
      final value = eq < 0 ? null : pair.substring(eq + 1);
      String encode(String text) {
        if (checkEncoded && _alreadyEncoded(text, _formKeep)) return text;
        if (escape) return EncoderUtils.escape(text);
        return Charsets.urlEncode(text, charset);
      }

      parts.add(
        value == null ? encode(key) : '${encode(key)}=${encode(value)}',
      );
    }
    return parts.join('&');
  }

  static const String _queryKeep = r"!$&()*+,-./:;=?@[\]^_`{|}~";
  static const String _formKeep = '*-._';

  /// 只有英數字、[keep] 裡的字與合法的 `%XX`（Legado `encodedQuery`、
  /// `encodedForm`）。
  static bool _alreadyEncoded(String text, String keep) {
    bool isHex(int c) =>
        (c >= 0x30 && c <= 0x39) ||
        (c >= 0x41 && c <= 0x46) ||
        (c >= 0x61 && c <= 0x66);
    for (var i = 0; i < text.length; i++) {
      final c = text.codeUnitAt(i);
      final alnum =
          (c >= 0x30 && c <= 0x39) ||
          (c >= 0x41 && c <= 0x5A) ||
          (c >= 0x61 && c <= 0x7A);
      if (alnum || keep.contains(text[i])) continue;
      if (c == 0x25 &&
          i + 2 < text.length &&
          isHex(text.codeUnitAt(i + 1)) &&
          isHex(text.codeUnitAt(i + 2))) {
        i += 2;
        continue;
      }
      return false;
    }
    return true;
  }

  /// RFC 3986 的非保留字元與 `!$%&()*+,/:;=?@[\]^`{|}` 照原樣，其他照
  /// [charset] 的位元組寫成 `%XX`（Legado 的查詢參數編碼）。
  static String _percentEncode(String text, String? charset) {
    const keep = r"-._~!$%&()*+,/:;=?@[\]^`{|}";
    final out = StringBuffer();
    for (final rune in text.runes) {
      final char = String.fromCharCode(rune);
      final alnum =
          (rune >= 0x30 && rune <= 0x39) ||
          (rune >= 0x41 && rune <= 0x5A) ||
          (rune >= 0x61 && rune <= 0x7A);
      if (alnum || keep.contains(char)) {
        out.write(char);
        continue;
      }
      for (final b in Charsets.encode(char, charset)) {
        out.write('%${b.toRadixString(16).toUpperCase().padLeft(2, '0')}');
      }
    }
    return out.toString();
  }

  /// 規則 JS 裡 `java` 的 `url`、`ruleUrl`、`headerMap`、`type`、`serverID`
  /// （Legado 的 AnalyzeUrl 屬性）與 `isPost()` 要的方法。
  ///
  /// AI 試跑時 `java.headerMap` 看不到登入標頭（ADR 0054）：網址裡的 JS 不能
  /// 把它抄進網址送到別的網站；送出時照樣帶著（[applyJs]）。
  Map<String, Object?> toJs() => {
    'url': url,
    'ruleUrl': ruleUrl,
    'headerMap': netPolicy.trial == null
        ? headerMap
        : _withoutLoginHeaders(headerMap),
    'type': type,
    'serverID': serverID,
    'method': method,
  };

  /// 規則 JS 改過的 `java.url`、`java.headerMap` 寫回來，之後照它送出。
  void applyJs(Object? state) {
    if (state is! Map) return;
    final headers = state['headerMap'];
    if (headers is Map) {
      headerMap
        ..clear()
        ..addAll({
          for (final MapEntry(:key, :value) in headers.entries)
            if (value != null) key.toString(): value.toString(),
        });
      // 試跑時 JS 看不到的登入標頭（[toJs]）補回來；JS 自己給了同名的照它。
      if (netPolicy.trial != null) {
        for (final MapEntry(:key, :value) in _loginHeaders.entries) {
          headerMap.putIfAbsent(key, () => value);
        }
      }
    }
    // 網址組到一半（網址選項的 js）就要送出時，也照目前的網址與標頭準備。
    final newUrl = state['url'];
    if (newUrl != null) url = newUrl.toString();
    _prepareRequest();
  }

  /// 實際送出的網址：GET 的查詢參數已照字元集編碼。
  String get requestUrl {
    if (method != 'GET') return _urlNoQuery;
    final query = _encodedQuery;
    return query == null ? _urlNoQuery : '$_urlNoQuery?$query';
  }

  String? _header(String name) {
    final target = name.toLowerCase();
    for (final MapEntry(:key, :value) in headerMap.entries) {
      if (key.toLowerCase() == target) return value;
    }
    return null;
  }

  /// 這個請求帶的瀏覽器標識（Legado `getUserAgent`）。
  String getUserAgent() =>
      _header('User-Agent') ??
      AppInterceptor.defaultUserAgentFor(Uri.tryParse(url) ?? Uri());

  bool isPost() => method == 'POST';

  /// 交給播放器自己抓的請求（有聲書的音訊，Legado `getMediaItem`）：網址與
  /// 送出時會帶的標頭，含存著的 Cookie 與瀏覽器標識。不送出請求。
  Future<({String url, Map<String, String> headers})> playbackRequest() async {
    // 播放器自己連（ADR 0055），這裡先查一次網址的位址（ADR 0089）。
    await netPolicy.checkUrl(requestUrl);
    await _mergeStoredCookie();
    final headers = requestHeaders;
    if (_header('User-Agent') == null) headers['User-Agent'] = getUserAgent();
    return (url: requestUrl, headers: headers);
  }

  String _resolveMaybeJsString(String raw) {
    final trimmed = raw.trim();
    if (trimmed.startsWith('@js:')) {
      return evalJS(trimmed.substring(4))?.toString() ?? '';
    }
    if (trimmed.toLowerCase().startsWith('<js>') &&
        trimmed.toLowerCase().endsWith('</js>')) {
      return evalJS(trimmed.substring(4, trimmed.length - 5))?.toString() ?? '';
    }
    return raw;
  }

  /// JSON 物件；不是標準 JSON 時照 Gson 寬鬆模式讀（Legado `AnalyzeUrl` 先
  /// `GSONStrict`、再 `GSON`）：`;` 當 `,`、`=`／`=>` 當 `:`、單引號、不加引號的
  /// 名稱與值。Gson 讀不了、但 JS 物件寫法讀得了的（字串相加之類）最後再用
  /// JS 求值。
  Map<String, dynamic>? _decodeLooseObject(String raw) {
    Map<String, dynamic>? asMap(Object? decoded) => switch (decoded) {
      final Map<String, dynamic> map => map,
      final Map map => map.map((k, v) => MapEntry(k.toString(), v)),
      _ => null,
    };
    try {
      return asMap(jsonDecode(raw));
    } catch (_) {}
    try {
      return asMap(decodeLenientJson(raw));
    } on FormatException {
      // 往下試 JS 的寫法。
    }
    try {
      final normalized = evalJS('JSON.stringify(($raw))')?.toString();
      if (normalized == null || normalized.isEmpty) return null;
      return asMap(jsonDecode(normalized));
    } catch (_) {
      return null;
    }
  }

  static final RegExp _dataUri = RegExp(r'^data:.*?;base64,(.*)');

  /// `data:` 網址裡的位元組；不是 `data:` 網址時是 null。
  Uint8List? _dataUriBytes() {
    final payload = _dataUriPayload();
    if (payload == null) return null;
    // Legado `Base64.decode(…, Base64.DEFAULT)`。
    return EncodeUtilsBase64.decodeAndroid(payload);
  }

  /// `data:` 網址裡還沒解碼的 base64；不是 `data:` 網址時是 null。
  String? _dataUriPayload() {
    if (!_urlNoQuery.startsWith('data:')) return null;
    return _dataUri.firstMatch(_urlNoQuery)?.group(1);
  }

  /// 抓網頁，傳回內文（Legado `getStrResponseAwait`）。
  ///
  /// - 網址選項有 `type` 時，內文是回應位元組的十六進位。
  /// - 網址選項開了 `webView`（而且 [useWebView] 為 true）時在看不到的
  ///   瀏覽器裡載入，[jsStr] 是載入後要跑的 JS（網址選項的 `webJs` 優先），
  ///   結果是它的傳回值；[sourceRegex] 在拿到的內容裡找（Legado 是等網頁
  ///   載入的資源網址，WebView 套件拿不到資源載入的事件），找到時內文是
  ///   比對到的那段。POST 先照一般請求送出，再把回應交給瀏覽器。
  /// - 網站回 4xx、5xx 時照樣傳回（[StrResponse.isSuccessful] 為 false），
  ///   交給規則解析；`retry` 是不成功時再試幾次。
  ///
  /// 內文照 Legado 依序照回應標頭、HTML 的 meta、自動偵測解碼（網址選項
  /// 的 `charset` 只用在送出的參數）；回應是 XML 卻沒有宣告時補上
  /// `<?xml version="1.0"?>`。
  Future<StrResponse> getStrResponse({
    CancelToken? cancelToken,
    String? jsStr,
    String? sourceRegex,
    bool useWebView = true,
    ResponseBudget? budget,
  }) async {
    // 規則 JS 裡的請求（java.ajax 這類）沒有傳，跟著所在的書源工作取消。
    cancelToken ??= currentSourceCancelToken;
    if (type != null) {
      final bytes = await getByteArray(
        cancelToken: cancelToken,
        budget: budget,
      );
      return StrResponse(
        url: url,
        body: _hex(bytes),
        headers: const {},
        raw: Response(
          requestOptions: StrResponse.requestFor(requestUrl),
          statusCode: 200,
        ),
      );
    }
    final limiter = ConcurrentRateLimiter(source);
    return limiter.withLimit(() async {
      await _mergeStoredCookie();
      if (this.useWebView && useWebView) {
        return _webViewResponse(
          cancelToken,
          javaScript: webJs ?? jsStr,
          sourceRegex: sourceRegex,
          budget: budget,
        );
      }
      final (response, _) = await _fetch(
        cancelToken,
        limit: textLimit,
        budget: budget,
      );
      final contentType = response.raw.headers.value('content-type') ?? '';
      if (_xmlContentType.hasMatch(contentType) &&
          !response.body.trimLeft().toLowerCase().startsWith('<?xml')) {
        return StrResponse(
          url: response.url,
          body: '<?xml version="1.0"?>${response.body}',
          headers: response.headers,
          raw: response.raw,
        );
      }
      return response;
    }, cancelToken: cancelToken);
  }

  static final RegExp _xmlContentType = RegExp(
    r'(application|text)/\w*\+?xml',
    caseSensitive: false,
  );

  /// 抓這個請求，傳回解碼的回應與原始位元組（Legado `getResponseAwait`）：
  /// 不管網址選項的 `type` 與 `webView`。位元組會整份留下，照位元組上限。
  Future<(StrResponse, Uint8List)> getResponse({
    CancelToken? cancelToken,
  }) async {
    cancelToken ??= currentSourceCancelToken;
    return ConcurrentRateLimiter(source).withLimit(() async {
      await _mergeStoredCookie();
      return _fetch(cancelToken, limit: byteLimit);
    }, cancelToken: cancelToken);
  }

  Future<(StrResponse, Uint8List)> _fetch(
    CancelToken? cancelToken, {
    required ResponseLimit limit,
    ResponseBudget? budget,
  }) async {
    final response = await _send(cancelToken, limit: limit, budget: budget);
    final bytes = Uint8List.fromList(response.data ?? const []);
    return (
      StrResponse(
        url: response.finalUri.toString(),
        body: _decodeResponseBody(bytes, response),
        headers: response.headers.map,
        raw: response,
      ),
      bytes,
    );
  }

  Future<StrResponse> _webViewResponse(
    CancelToken? cancelToken, {
    String? javaScript,
    String? sourceRegex,
    ResponseBudget? budget,
  }) async {
    var pageUrl = requestUrl;
    var countedBytes = 0;
    String? html;
    if (method == 'POST') {
      final response = await _send(
        cancelToken,
        limit: textLimit,
        budget: budget,
      );
      pageUrl = response.finalUri.toString();
      if (budget != null) countedBytes = response.data?.length ?? 0;
      html = _decodeResponseBody(
        Uint8List.fromList(response.data ?? const []),
        response,
      );
    }
    // 瀏覽器載入沒辦法中途停下；取消時不再等它，結果丟掉。
    final result = await untilCancelled(
      BackstageWebView(
        url: pageUrl,
        html: html,
        javaScript: javaScript,
        sourceRegex: sourceRegex,
        headerMap: _sendsCredentials
            ? Map.of(headerMap)
            : _withoutLoginHeaders(headerMap),
        delayTime: webViewDelayTime,
        tag: source?.getKey(),
        netPolicy: netPolicy,
      ).getStrResponse(),
      cancelToken,
    );
    final body = result['body']?.toString() ?? '';
    final finalUrl = result['url']?.toString() ?? pageUrl;
    return StrResponse(
      url: finalUrl,
      body: body,
      countedBytes: countedBytes,
      headers: const {},
      raw: Response(
        requestOptions: StrResponse.requestFor(finalUrl),
        data: body,
        statusCode: 200,
      ),
    );
  }

  /// 抓回應的位元組（Legado `getByteArrayAwait`）；`data:` 網址直接解出來。
  /// 位元組要整份留在記憶體，照位元組上限。
  Future<Uint8List> getByteArray({
    CancelToken? cancelToken,
    ResponseBudget? budget,
  }) async {
    final dataBytes = _dataUriBytes();
    if (dataBytes != null) return dataBytes;
    cancelToken ??= currentSourceCancelToken;
    final limiter = ConcurrentRateLimiter(source);
    return limiter.withLimit(() async {
      await _mergeStoredCookie();
      final response = await _send(
        cancelToken,
        limit: byteLimit,
        budget: budget,
      );
      return Uint8List.fromList(response.data ?? const []);
    }, cancelToken: cancelToken);
  }

  /// 抓回應並邊收邊寫進 [file]（`java.downloadFile`）：走 [getByteArray] 一樣的
  /// 請求管線（Cookie、代理、限流、`retry`），但用 [ResponseType.stream] 邊收
  /// 邊寫，不整份留在記憶體，大小照 [fileLimit]（ADR 0094）。
  ///
  /// 先寫同資料夾的暫存檔，收完才改名成 [file]：中途失敗、超過上限或被取消
  /// 時，原本的 [file] 不動。非 2xx 照 [getByteArray] 的寫法，`retry` 次都
  /// 不是 2xx 時把最後一次的回應寫成檔，不丟錯。
  Future<void> downloadToFile(File file, {CancelToken? cancelToken}) async {
    cancelToken ??= currentSourceCancelToken;
    final payload = _dataUriPayload();
    if (payload != null) {
      // base64 每 4 個字是 3 個位元組：解碼前先估，超過的不配置解開的內容。
      if (payload.length ~/ 4 * 3 > fileLimit.maxBytes + 3) {
        throw responseTooLarge(fileLimit, url: url);
      }
      final bytes = _dataUriBytes()!;
      if (bytes.length > fileLimit.maxBytes) {
        throw responseTooLarge(fileLimit, url: url);
      }
      return _writeThroughPart(file, (part) async {
        await part.writeAsBytes(bytes, flush: true);
        if (cancelToken?.cancelError case final cancelled?) throw cancelled;
        await part.rename(file.path);
      });
    }
    final limiter = ConcurrentRateLimiter(source);
    return limiter.withLimit(() async {
      await _mergeStoredCookie();
      await _writeThroughPart(
        file,
        (part) => _sendToFile(file, part, cancelToken),
      );
    }, cancelToken: cancelToken);
  }

  /// 在 [file] 的資料夾開一個暫存檔交給 [write]，由它收完改名成 [file]；
  /// 沒改名就結束（失敗、超過上限、取消）時刪掉暫存檔，原本的 [file] 不動。
  /// 同一個網址同時下載（好幾條書源 isolate）時，暫存檔各用各的。
  static Future<void> _writeThroughPart(
    File file,
    Future<void> Function(File part) write,
  ) async {
    await file.parent.create(recursive: true);
    final part = File(
      '${file.path}.${DateTime.now().microsecondsSinceEpoch}'
      '-${_partSerial++}.part',
    );
    try {
      await write(part);
    } finally {
      if (await part.exists()) {
        try {
          await part.delete();
        } on FileSystemException {
          // 已經刪掉了。
        }
      }
    }
  }

  /// 下載的暫存檔序號：同一個 isolate 裡的兩次下載不會拿到同一個檔名。
  static int _partSerial = 0;

  /// 送出請求，成功或 `retry` 次都不是 2xx 後，把最後一次的回應放進
  /// [target]。每次再試前刪掉上一次的暫存檔 [part]（非 2xx 的內文也先寫進去）。
  Future<void> _sendToFile(
    File target,
    File part,
    CancelToken? cancelToken,
  ) async {
    var ok = false;
    for (var attempt = 0; attempt <= retry; attempt++) {
      if (attempt > 0 && await part.exists()) await part.delete();
      ok = await _downloadOnce(part, cancelToken);
      if (ok) break;
    }
    await part.rename(target.path);
  }

  /// 送一次請求並把回應寫進 [part]，傳回是不是 2xx。連線一下就斷這類暫時的
  /// 失敗再試兩次（同 [_sendOnce]）；非 2xx 照樣寫進去，交給 [_sendToFile]
  /// 照 `retry` 再送。
  Future<bool> _downloadOnce(File part, CancelToken? cancelToken) async {
    const maxAttempts = 3;
    for (var attempt = 1; ; attempt++) {
      try {
        return await _downloadStream(part, cancelToken);
      } on DioException catch (e) {
        if (e.type == DioExceptionType.cancel) rethrow;
        if (attempt >= maxAttempts || !_isRetryable(e)) rethrow;
        AppLog.d('AnalyzeUrl: 下載失敗 (${e.type}) → 第 $attempt 次重試: $url');
        if (await part.exists()) await part.delete();
        // 退避期間取消就不再試。
        await Future.any<Object?>([
          Future<void>.delayed(Duration(milliseconds: 300 * attempt * attempt)),
          ?cancelToken?.whenCancel,
        ]);
        if (cancelToken?.cancelError case final cancelled?) throw cancelled;
      }
    }
  }

  /// 送一次請求，把回應的串流寫進 [part]；傳回是不是 2xx。
  Future<bool> _downloadStream(File part, CancelToken? cancelToken) async {
    final options = _requestOptions(
      limit: fileLimit,
      responseType: ResponseType.stream,
    );
    final client = HttpClient().client;
    try {
      final response = method == 'POST'
          ? await client.post<ResponseBody>(
              requestUrl,
              data: requestBody,
              options: options,
              cancelToken: cancelToken,
            )
          : await client.get<ResponseBody>(
              requestUrl,
              options: options,
              cancelToken: cancelToken,
            );
      final body = response.data;
      if (body != null) {
        await _writeResponseBody(body, part, cancelToken);
      } else {
        await part.writeAsBytes(const [], flush: true);
      }
      return _isSuccessful(response.statusCode);
    } on DioException catch (e) {
      // 回應太大（#693）：還原成夜讀自己的上限錯誤，不當成網路錯誤，也不再
      // 重試（重試只會再抓一次大的）。
      if (responseLimitOf(e) case final limit?) throw limit;
      final response = e.response;
      // 網站回錯誤碼：照 [getByteArray] 的寫法交給 `retry`，最後一次的回應
      // 就是下載到的內容。
      if (e.type == DioExceptionType.badResponse &&
          response != null &&
          e.error is! AppException) {
        final body = response.data;
        if (body is ResponseBody) {
          await _writeResponseBody(body, part, cancelToken);
        } else {
          await part.writeAsBytes(const [], flush: true);
        }
        return false;
      }
      rethrow;
    } catch (e, stackTrace) {
      if (responseLimitOf(e) case final limit?) throw limit;
      // 串流讀到一半斷線這類：包成 [DioException]，讓 [_downloadOnce] 照
      // [_isRetryable] 決定要不要再試。
      if (e is DioException) rethrow;
      throw DioException(
        requestOptions: RequestOptions(path: requestUrl),
        error: e,
        stackTrace: stackTrace,
      );
    }
  }

  static bool _isSuccessful(int? statusCode) {
    final code = statusCode ?? 200;
    return code >= 200 && code < 300;
  }

  /// 把 [body] 的串流寫進 [part]：邊收邊寫，每一塊寫進磁碟前先暫停收，網路
  /// 比磁碟快時資料不堆在記憶體。取消時停下訂閱、關檔並丟出取消；暫存檔由
  /// 呼叫端刪。
  Future<void> _writeResponseBody(
    ResponseBody body,
    File part,
    CancelToken? cancelToken,
  ) async {
    final sink = part.openWrite();
    final done = Completer<void>();
    late final StreamSubscription<Uint8List> subscription;
    var stopped = false;

    Future<void> stop() async {
      if (stopped) return;
      stopped = true;
      try {
        await subscription.cancel();
      } catch (_) {
        // 本來就斷了。
      }
      try {
        await sink.close();
      } catch (_) {
        // 寫不進去也留不住這個檔。
      }
    }

    final cancelled = cancelToken?.whenCancel.then((_) async {
      await stop();
      if (!done.isCompleted) done.completeError(cancelToken.cancelError!);
    });
    subscription = body.stream.listen(
      (chunk) {
        if (stopped) return;
        sink.add(chunk);
        subscription.pause();
        sink.flush().then(
          (_) {
            if (!stopped) subscription.resume();
          },
          onError: (Object error, StackTrace stackTrace) async {
            await stop();
            if (!done.isCompleted) done.completeError(error, stackTrace);
          },
        );
      },
      onError: (Object error, StackTrace stackTrace) {
        unawaited(() async {
          await stop();
          if (!done.isCompleted) done.completeError(error, stackTrace);
        }());
      },
      onDone: () {
        unawaited(() async {
          if (stopped) return;
          stopped = true;
          try {
            await sink.close();
          } catch (error, stackTrace) {
            if (!done.isCompleted) done.completeError(error, stackTrace);
            return;
          }
          if (!done.isCompleted) done.complete();
        }());
      },
      cancelOnError: true,
    );
    try {
      await done.future;
    } finally {
      cancelled?.ignore();
    }
  }

  /// 存著的 Cookie 併進請求（Legado `setCookie`）：書源網址的網域存的（登入
  /// 標頭、登入頁存下的在這裡，書源打別的網域時照樣帶著，Legado 的
  /// `domain`；外來插圖網址不帶，見 `sourceCookie`），再加這次請求網域存的；
  /// 規則或網址選項給的同名優先。只有一邊有、規則也沒給時照原字串送。AI
  /// 試跑時送往原本沒用到的網站的兩邊都不帶，只送規則給的（ADR 0054）。
  Future<void> _mergeStoredCookie() async {
    final store = CookieStore();
    final credentials = _sendsCredentials;
    final sourceKey = sourceCookie && credentials ? source?.getKey() : null;
    final ofSource = sourceKey == null || sourceKey.isEmpty
        ? ''
        : await store.getCookie(sourceKey);
    final ofRequest = credentials ? await store.getCookie(url) : '';
    // 同一個請求再送一次時（登入檢查的 `java.getStrResponse()`），標頭裡的是
    // 上次合好的，規則給的是上次記下的那份：網站這期間更新的 Cookie 才不會
    // 被上次的舊值蓋掉。
    final current = _header('Cookie');
    var given = current != null && current == _mergedCookie
        ? _givenCookie
        : current;
    // 試跑時送往原本沒用到的網站，登入標頭帶的 Cookie 也不送。
    if (!credentials && given != null && given == _loginCookie) given = null;
    final parts = [ofSource, ofRequest, given ?? ''].where((c) => c.isNotEmpty);
    if (parts.isEmpty) {
      if (!credentials) {
        headerMap.removeWhere((k, _) => k.toLowerCase() == 'cookie');
      }
      return;
    }
    final merged = parts.length == 1
        ? parts.single
        : store.mapToCookie({
            for (final part in parts) ...store.cookieToMap(part),
          });
    headerMap.removeWhere((k, _) => k.toLowerCase() == 'cookie');
    headerMap['Cookie'] = merged;
    _givenCookie = given;
    _mergedCookie = merged;
  }

  /// 上一次 [_mergeStoredCookie] 合好的 Cookie 與當時規則給的。
  String? _mergedCookie;
  String? _givenCookie;

  /// 送出請求，傳回回應的位元組。連線一下就斷這類暫時的失敗再試兩次；網站
  /// 回 4xx、5xx 照樣傳回，不成功時照網址選項 `retry` 再送（同 Legado）。
  Future<Response<List<int>>> _send(
    CancelToken? cancelToken, {
    required ResponseLimit limit,
    ResponseBudget? budget,
  }) async {
    late Response<List<int>> response;
    for (var attempt = 0; attempt <= retry; attempt++) {
      response = await _sendOnce(cancelToken, limit: limit, budget: budget);
      if (_isSuccessful(response.statusCode)) break;
    }
    return response;
  }

  /// 書源請求的選項（位元組與串流共用）：轉址由 AppInterceptor 一跳一跳跟
  /// （同 Legado 的 OkHttp），每一跳照它的網址載入 Cookie 罐、記進請求紀錄，
  /// 書源給的 Cookie 跟著走；HTTP 套件自己跟時，換了網址的開頭就把 Cookie
  /// 丟掉。
  Options _requestOptions({
    required ResponseLimit limit,
    required ResponseType responseType,
    ResponseBudget? budget,
  }) => Options(
    method: method,
    headers: requestHeaders,
    responseType: responseType,
    followRedirects: false,
    // 書源沒開 Cookie 罐時網站回的 Cookie 不存（同 Legado `setCookie`）。
    extra: {
      ...LenientCookieManager.sourceExtra(source?.enabledCookieJar == true),
      SourceProxyAdapter.extraKey: ?proxy,
      ...netPolicy.toExtra(),
      ResponseLimit.extraKey: limit,
      ResponseBudget.extraKey: ?budget,
      if (_loginHeaders.isNotEmpty)
        AppInterceptor.loginHeadersKey: _loginHeaders.keys.toList(),
    },
  );

  Future<Response<List<int>>> _sendOnce(
    CancelToken? cancelToken, {
    required ResponseLimit limit,
    ResponseBudget? budget,
  }) async {
    final options = _requestOptions(
      limit: limit,
      responseType: ResponseType.bytes,
      budget: budget,
    );
    const maxAttempts = 3;
    for (var attempt = 1; ; attempt++) {
      try {
        final client = HttpClient().client;
        return method == 'POST'
            ? await client.post<List<int>>(
                requestUrl,
                data: requestBody,
                options: options,
                cancelToken: cancelToken,
              )
            : await client.get<List<int>>(
                requestUrl,
                options: options,
                cancelToken: cancelToken,
              );
      } on DioException catch (e) {
        // 回應太大（#693）：還原成夜讀自己的上限錯誤，畫面照它寫原因，不
        // 當成網路錯誤；重試只會再抓一次大的。
        if (responseLimitOf(e) case final limit?) throw limit;
        final response = e.response;
        // 網站回錯誤碼、攔截器沒有另外說明原因（Cloudflare、封鎖網路）時，
        // 照 Legado 交給規則。
        if (e.type == DioExceptionType.badResponse &&
            response != null &&
            e.error is! AppException) {
          return Response<List<int>>(
            data: switch (response.data) {
              final List<int> bytes => bytes,
              final String text => utf8.encode(text),
              _ => const [],
            },
            requestOptions: response.requestOptions,
            statusCode: response.statusCode,
            statusMessage: response.statusMessage,
            headers: response.headers,
            isRedirect: response.isRedirect,
            redirects: response.redirects,
            extra: response.extra,
          );
        }
        if (attempt >= maxAttempts || !_isRetryable(e)) rethrow;
        AppLog.d('AnalyzeUrl: 請求失敗 (${e.type}) → 第 $attempt 次重試: $url');
        // 退避期間取消就不再試。
        await Future.any<Object?>([
          Future<void>.delayed(Duration(milliseconds: 300 * attempt * attempt)),
          ?cancelToken?.whenCancel,
        ]);
        if (cancelToken?.cancelError case final cancelled?) throw cancelled;
      }
    }
  }

  /// 這個請求能不能連本機與區域網路（ADR 0089）：照書源的網址；沒有書源
  /// 時照所在的書源工作。
  SourceNetPolicy get netPolicy => switch (source) {
    final source? => SourceNetPolicy.forSourceUrl(source.getKey()),
    null => SourceNetPolicy.current ?? SourceNetPolicy.publicOnly,
  };

  /// POST 實際送出的內文（Legado）：有表單（或沒有內文）時送編碼過的表單；
  /// 有指定 Content-Type 時照原文送；其他當 JSON 送。
  String get requestBody => _encodedForm ?? body ?? '';

  /// 實際送出的標頭：POST 沒指定 Content-Type 時照內文補上（表單或 JSON）。
  /// AI 試跑時送往原本沒用到的網站不帶登入標頭（ADR 0054）。
  Map<String, String> get requestHeaders {
    final headers = _sendsCredentials
        ? Map<String, String>.from(headerMap)
        : _withoutLoginHeaders(headerMap);
    if (method != 'POST' || _header('Content-Type') != null) return headers;
    final form = _encodedForm != null || (body?.trim().isEmpty ?? true);
    headers['Content-Type'] = form
        ? 'application/x-www-form-urlencoded'
        : 'application/json; charset=UTF-8';
    return headers;
  }

  /// 連線一下就斷（連線被重設、Socket 層級故障）再試；網站在時限內沒回應、
  /// 加密連線失敗就不再試（同 Legado：OkHttp 的 `retryOnConnectionFailure`
  /// 只換下一條路線，逾時與 TLS 握手失敗不重送）。重送逾時的請求讓一個不回應
  /// 的網站要等三倍的 15 秒。
  bool _isRetryable(DioException e) {
    switch (e.type) {
      case DioExceptionType.connectionError:
        // 網域查不到再試也查不到（網站不在了，或手機斷網）。
        return !'${e.error}'.contains('Failed host lookup');
      case DioExceptionType.unknown:
        // 網站擋下來（Cloudflare、封鎖網路）這類已經判斷過的原因、加密連線
        // 失敗，再試也一樣；回應太大（[ResourceLimitException]，也是
        // AppException）再試只會再抓一次大的。
        final error = e.error;
        return error != null &&
            error is! AppException &&
            error is! TlsException;
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.cancel:
      case DioExceptionType.badCertificate:
      case DioExceptionType.badResponse:
      case DioExceptionType.transformTimeout:
        return false;
    }
  }

  static String _hex(List<int> bytes) {
    final out = StringBuffer();
    for (final b in bytes) {
      out.write(b.toRadixString(16).padLeft(2, '0'));
    }
    return out.toString();
  }

  /// 解碼回應位元組（[EncodingDetect.decodeResponse]）。網址選項的 charset
  /// 只管送出的參數，同 Legado（newCallStrResponse 解碼時不帶它）。
  String _decodeResponseBody(Uint8List bytes, Response response) =>
      EncodingDetect.decodeResponse(
        bytes,
        response.headers.value('content-type'),
      );
}

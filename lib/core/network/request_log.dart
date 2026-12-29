import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:night_reader/core/network/interceptors/lenient_cookie_manager.dart';
import 'package:night_reader/core/network/page_digest.dart';
import 'package:night_reader/core/network/secret_text.dart';
import 'package:night_reader/core/utils/encoding_detect.dart';
import 'package:night_reader/core/source/source_progress.dart';

/// 一份 [RequestLog] 記什麼；跨 isolate 送得過去（規則 JS 要等的請求在網路
/// isolate 照同樣的設定記，`BlockingCall`）。
typedef RequestLogSettings = ({
  int? responsePreview,
  bool digestPages,
  bool keepPages,
  bool sentHeaders,
  bool live,
  bool returnsPages,
  Set<String> secrets,
});

/// [RequestLog.pages] 的一筆：請求或回應的那一行（同 [RequestLog.lines]），
/// 回應另帶整頁原文 [body]。
typedef LoggedPage = ({String line, String? body});

/// [LoggedPage] 跨 isolate 送的樣子。
List<Object?> loggedPageToJson(LoggedPage page) => [page.line, page.body];

LoggedPage loggedPageFromJson(Object? json) {
  final list = json! as List;
  return (line: list[0]! as String, body: list[1] as String?);
}

/// [RequestLog.live] 一邊跑一邊交回的一行（[reportSourceProgress]）：同
/// [RequestLog.lines] 的一行；[RequestLog.keepPages] 時回應另帶整頁原文
/// （同 [RequestLog.pages] 的 [LoggedPage.body]）。
final class LoggedRequestLine {
  const LoggedRequestLine(this.line, this.body);

  final String line;
  final String? body;
}

/// 一段工作實際送出的請求，依序記在 [lines]；給了 [responsePreview] 時每個
/// 回應也記一行（[recordResponse]），帶內容開頭的那麼多字，POST 這類記下
/// 送出的內容，並數出看起來是暫時性失敗的回應（[transientResponses]）：
/// 書源校驗據此決定要不要重試、失敗時看網站回了什麼（[diagnosisPreview]），
/// AI 修書源拿它看網頁現在長怎樣（長得多）。書源除錯只記網址。
/// [keepPages] 時另外照順序記一份不截、不精簡的（[pages]），給 AI 修復的
/// 完整紀錄。
///
/// 記錄點在所有請求都會經過的地方：Dio 的 `AppInterceptor`（含轉址的每
/// 一跳，規則 JS 的 `java.ajax`、`java.get` 這類也走這裡：它們在網路 isolate
/// 送出，記下的內容由 `BlockingCall` 帶回來，[merge] 接上）與兩種 WebView
/// 的入口。不在 [run] 裡時什麼都不記。
final class RequestLog {
  RequestLog({
    this.responsePreview,
    this.digestPages = false,
    this.keepPages = false,
    this.sentHeaders = false,
    this.live = false,
    this.secrets = const {},
  }) : _returnsPages = false;

  /// 網路 isolate 照停住的 worker 的設定記（[settingsFor]）。
  RequestLog.from(RequestLogSettings settings)
    : responsePreview = settings.responsePreview,
      digestPages = settings.digestPages,
      keepPages = settings.keepPages,
      sentHeaders = settings.sentHeaders,
      live = settings.live,
      secrets = {...settings.secrets},
      _returnsPages = settings.returnsPages;

  /// 網頁先精簡（[digestPage]）再取開頭，給 AI 看。
  final bool digestPages;

  /// 書源校驗的診斷記每個回應的開頭幾個字。
  static const int diagnosisPreview = 160;

  /// 每個回應記內容開頭的幾個字；null 時不記回應。
  final int? responsePreview;

  /// 另外記一份完整的（[pages]）。只在 [withResponses] 時有用。
  final bool keepPages;

  /// 每個請求也記實際送出的標頭（[recordRequestUrl]）：AI 修書源看得出
  /// Cookie 這類有沒有真的送出去。
  final bool sentHeaders;

  /// 每記一行，當下也交給這次 [run] 開始時收書源工作紀錄的人
  /// （[LoggedRequestLine]，[reportSourceProgress]）：規則 JS 同步等網路、
  /// 外層先結束時，已經送出的請求也拿得到。整頁原文只交給收的人，[pages]
  /// 不另留一份。
  final bool live;

  /// 網路 isolate 的這份紀錄要把整頁帶回停住的 worker（[settingsFor]）。
  final bool _returnsPages;

  /// 送出的內容和回應開頭截短前先遮掉的值（[hideSecrets]）：AI 修書源拿這份
  /// 紀錄給 AI 看，截在一段秘密中間時，留下的半段後面認不出來。每一行的
  /// 網址與送出的內容也遮。整頁原文（[pages]）不遮，規則解析要用。跟著
  /// [settingsFor] 帶到網路 isolate，只用在這份紀錄；之後才加進這一份的值
  /// （[collectSecrets]）接著也遮。
  final Set<String> secrets;

  /// 規則 JS 的請求在網路 isolate 照這份設定記。[forwardsDirectly]：網路
  /// isolate 記下的可以直接交給收這份紀錄的人（[live]，而且收的人就是這個
  /// 書源工作的，`BlockingCall` 判斷）；不行時接上（[merge]）時再交。在
  /// [keepingPages] 裡時那邊也記整頁，帶回來交給 [keepingPages]；整頁只交給
  /// 收紀錄的人時不帶回來，同一頁不送兩次。
  RequestLogSettings settingsFor({required bool forwardsDirectly}) {
    final direct = live && forwardsDirectly;
    return (
      responsePreview: responsePreview,
      digestPages: digestPages,
      keepPages: _keepsPageNow,
      sentHeaders: sentHeaders,
      live: direct,
      returnsPages: _currentPageSink != null || (keepPages && !direct),
      secrets: secrets,
    );
  }

  bool get withResponses => responsePreview != null;
  final List<String> lines = [];

  /// 和 [lines] 一筆對一筆，回應另帶整頁原本的內容（照編碼解開，最多
  /// [fullPageBytes] 位元組，不精簡）；[keepPages] 才記，[live] 的交給收
  /// 紀錄的人、不記在這裡。
  final List<LoggedPage> pages = [];

  /// 記進 [pages]：[keepPages] 而且不是 [live]，或是要帶回 worker 的網路
  /// isolate 紀錄。
  bool get _storesPages => _returnsPages || (keepPages && !live);

  /// [pages] 每個回應最多記多少位元組。
  static const int fullPageBytes = 2 * 1024 * 1024;

  int _transientResponses = 0;

  /// 看起來是暫時性失敗的回應數：網站忙碌（429、5xx）、回了空白、連不上。
  int get transientResponses => _transientResponses;

  /// 在這份紀錄裡執行 [body]：裡面送出的請求都記進來。
  Future<T> run<T>(Future<T> Function() body) => runZoned(
    body,
    zoneValues: {
      _requestLogZoneKey: this,
      _liveSinkZoneKey: live ? currentSourceProgress : null,
    },
  );

  /// 在這份紀錄裡執行 [body]，裡面的請求照常記進來，另外照 [pages] 的樣子
  /// （每個回應帶整頁原文）記一份進 [into]。只有 [body] 送出的請求進
  /// [into]：時限到了 [body] 還沒停，之後送的也不會混進別段的 [into]。
  /// 書源校驗只在抓正文時要整頁（找同一章下一頁的連結），其他段不多解開
  /// 整頁。只在 [withResponses] 時有用。
  Future<T> keepingPages<T>(List<LoggedPage> into, Future<T> Function() body) =>
      runZoned(
        body,
        zoneValues: {
          _requestLogZoneKey: this,
          _pageSinkZoneKey: into,
          _liveSinkZoneKey: identical(currentRequestLog, this)
              ? currentRequestLogSink
              : (live ? currentSourceProgress : null),
        },
      );

  /// 接上在別的 isolate 記下的內容（規則 JS 要等的請求在網路 isolate 送出，
  /// ADR 0034）。[forwarded]：網路 isolate 已經直接交給收紀錄的人了
  /// （[settingsFor]），這裡不再交。
  void merge(
    List<String> otherLines,
    int transientResponses, {
    List<LoggedPage> otherPages = const [],
    bool forwarded = false,
  }) {
    lines.addAll(otherLines);
    if (live && !forwarded) {
      if (currentRequestLogSink case final sink?) {
        for (final (i, line) in otherLines.indexed) {
          final body = keepPages && i < otherPages.length
              ? otherPages[i].body
              : null;
          sink(LoggedRequestLine(line, body));
        }
      }
    }
    if (_storesPages) pages.addAll(otherPages);
    _currentPageSink?.addAll(otherPages);
    _transientResponses += transientResponses;
  }

  void _add(String raw, [String? body]) {
    // 網址與送出的內容裡的秘密（[secrets]）也遮掉。
    final line = hideSecrets(raw, secrets);
    lines.add(line);
    currentRequestLogSink?.call(
      LoggedRequestLine(line, keepPages ? body : null),
    );
    if (!withResponses) return;
    if (_storesPages) pages.add((line: line, body: body));
    _currentPageSink?.add((line: line, body: body));
  }

  /// 這一行要不要帶整頁原文：[keepPages]，或在 [keepingPages] 裡。
  bool get _keepsPageNow => keepPages || _currentPageSink != null;
}

/// 請求送出的時刻（微秒）放在 `RequestOptions.extra` 的這個鍵：回應那一行
/// 照它寫花了幾秒（[recordResponse]）。`AppInterceptor` 每送一次（含每一跳
/// 轉址）重記一次。
const String requestStartedKey = '_requestStartedMicros';

/// 超過這麼久的回應才寫花了幾秒：快的不多佔字。曾有書源的搜尋要 48 秒，
/// 校驗只等 20 秒，AI 看不到時間，猜了五輪。
const Duration _slowResponse = Duration(seconds: 1);

/// 回應那一行的「，花了 48.2 秒」；不到 [_slowResponse] 或不知道何時送出是
/// 空字串。
String _elapsedNote(RequestOptions? options) {
  final started = options?.extra[requestStartedKey];
  if (started is! int) return '';
  final elapsed = Duration(
    microseconds: DateTime.now().microsecondsSinceEpoch - started,
  );
  if (elapsed < _slowResponse) return '';
  return '，花了 ${(elapsed.inMilliseconds / 1000).toStringAsFixed(1)} 秒';
}

/// 外層的 [RequestLog]；不在 [RequestLog.run] 裡時是 null。
RequestLog? get currentRequestLog =>
    Zone.current[_requestLogZoneKey] as RequestLog?;

/// [RequestLog.live] 的這次 [RequestLog.run] 開始時收書源工作紀錄的人；不是
/// [RequestLog.live]、或沒有人收時是 null。
void Function(Object entry)? get currentRequestLogSink =>
    Zone.current[_liveSinkZoneKey] as void Function(Object entry)?;

final Object _liveSinkZoneKey = Object();

/// 外層已經在 [RequestLog.run] 裡：裡面的請求會記進外層的紀錄。
bool get isRecordingRequestUrls => currentRequestLog != null;

/// 記下一筆送出的請求。網址 `#` 後面不會送出，記的時候去掉；GET 以外標出
/// 方法，轉址到的網址標出「轉址」。記回應的紀錄（`withResponses`）也記
/// 送出的內容 [body]（POST 的表單這類）：看得出規則實際送了什麼。
/// [RequestLog.sentHeaders] 時也記送出的標頭 [headers]（[_sentHeaders]）。
void recordRequestUrl(
  String method,
  Uri uri, {
  bool redirect = false,
  Object? body,
  Map<String, dynamic>? headers,
}) {
  final log = currentRequestLog;
  if (log == null) return;
  final upper = method.toUpperCase();
  final sent = log.withResponses ? _sentBody(body, log.secrets) : null;
  final sentHeaders = log.sentHeaders && headers != null
      ? _sentHeaders(headers)
      : null;
  log._add(
    '${upper == 'GET' ? '' : '$upper '}${uri.removeFragment()}'
    '${redirect ? '（轉址）' : ''}'
    '${sent == null ? '' : ' 送出：$sent'}'
    '${sentHeaders == null ? '' : ' 標頭：$sentHeaders'}',
  );
}

/// 送出的標頭寫成一行。Cookie 只寫名稱，其他鍵照書源標頭的白名單
/// （[isPlainHeader]）只寫有送、不列值：值可能是網站的登入狀態
/// （ADR 0054 不送 Cookie）；看得出「有沒有送出去」就夠。沒有標頭是 null。
String? _sentHeaders(Map<String, dynamic> headers) {
  final parts = <String>[];
  for (final MapEntry(:key, :value) in headers.entries) {
    if (value == null) continue;
    final text = value is Iterable ? value.join('; ') : '$value';
    final name = key.toLowerCase();
    if (name == 'cookie') {
      final names = [
        for (final pair in text.split(';'))
          if (pair.split('=').first.trim() case final cookie
              when cookie.isNotEmpty)
            cookie,
      ];
      parts.add('Cookie（${names.join('、')}）');
    } else if (isPlainHeader(name)) {
      parts.add('$key: $text');
    } else {
      parts.add('$key（有送，值不列）');
    }
  }
  return parts.isEmpty ? null : parts.join('；');
}

/// 送出的內容寫成一行，最長 [_sentBodyLength] 字；沒有內容是 null。
String? _sentBody(Object? body, Set<String> secrets) {
  final String text;
  switch (body) {
    case null:
      return null;
    case String():
      text = body;
    case List<int>():
      return '${body.length} 位元組';
    case FormData():
      text = [
        for (final MapEntry(:key, :value) in body.fields) '$key=$value',
        for (final MapEntry(:key, :value) in body.files)
          '$key=（檔案 ${value.length} 位元組）',
      ].join('&');
    case Map() || List():
      text = jsonEncode(body);
    default:
      text = '$body';
  }
  // 值本身也會有換行、空白、逗號或 &，排成一行或拆欄位前先遮。
  final line = hideSecrets(
    text,
    secrets,
  ).replaceAll(RegExp(r'\s+'), ' ').trim();
  if (line.isEmpty) return null;
  if (line.length <= _sentBodyLength) return line;
  // 儘量在欄位之間截短。
  final cut = line.substring(0, _sentBodyLength);
  final boundary = cut.lastIndexOf(RegExp(r'[&, ]'));
  return '${boundary > 0 ? cut.substring(0, boundary) : ''}…';
}

const int _sentBodyLength = 2000;

/// 記下一個回應：哪個網址、狀態碼、內容類型、長度與開頭一段（同時送出的
/// 請求回來的順序不一定，所以每行都帶網址）。圖片只寫格式與大小
/// （[_imageNote]）。沒有回應的失敗（連不上、逾時）記下失敗的種類。只在
/// `withResponses` 的紀錄裡記。
void recordResponse(Response<dynamic>? response, {DioException? error}) {
  final log = currentRequestLog;
  if (log == null || !log.withResponses) return;
  if (response == null) {
    final type = error?.type;
    final uri = error?.requestOptions.uri.removeFragment();
    log._add(
      '  ← $uri 沒有回應（${type?.name ?? '未知'}）'
      '${_elapsedNote(error?.requestOptions)}',
    );
    // 網站擋下夜讀（Cloudflare 那幾種）也包成 unknown，只算真的連線斷掉的。
    if (type == DioExceptionType.connectionError ||
        (type == DioExceptionType.unknown && error?.error is IOException)) {
      log._transientResponses++;
    }
    return;
  }
  final status = response.statusCode;
  final type = response.headers.value(Headers.contentTypeHeader);
  final cache = _cacheNote(response.headers);
  final dropped = _droppedCookieNote(response);
  final head =
      '  ← ${response.realUri.removeFragment()} ${status ?? '?'}'
      '${type == null ? '' : ' $type'}${cache == null ? '' : ' $cache'}'
      '${dropped == null ? '' : ' $dropped'}'
      '${_elapsedNote(response.requestOptions)}';
  final empty = _recordBody(log, head, response.data, contentType: type);
  if (status == 429 || (status != null && status >= 500) || empty) {
    log._transientResponses++;
  }
}

/// 網站寫了 Cookie、書源沒開 Cookie 罐所以沒存時（[LenientCookieManager.
/// saveResponseCookiesKey]），寫出是哪幾個，例如「（網站寫了 Cookie
/// PHPSESSID，書源沒開 Cookie 罐，沒存）」：靠工作階段過驗證頁的網站
/// （2026-11-13 一個書源的發現頁）每次都像第一次來，看不到這句不知道為什麼。
/// 只寫名稱，值可能是登入狀態（ADR 0054）。
String? _droppedCookieNote(Response<dynamic> response) {
  if (response.requestOptions.extra[LenientCookieManager
          .saveResponseCookiesKey] !=
      false) {
    return null;
  }
  final names = {
    for (final value in response.headers[HttpHeaders.setCookieHeader] ?? [])
      if (value.split('=').first.trim() case final name when name.isNotEmpty)
        name,
  };
  if (names.isEmpty) return null;
  return '（網站寫了 Cookie ${names.join('、')}，書源沒開 Cookie 罐，沒存）';
}

/// 回應是網站前面的快取伺服器給的時，寫出快取的狀態，例如「（快取 HIT，
/// 存了 120 秒）」：被快取住的錯誤頁（2026-11-12 一個書源的「搜索间隔」）
/// 不管怎麼改參數都一樣，看標頭才知道。沒有這些標頭是 null。
String? _cacheNote(Headers headers) {
  // 經過幾層快取的網站同一個標頭會有好幾個值，全部寫出（`Headers.value`
  // 遇到多個值會丟出例外）。
  String? all(String name) {
    final values = [
      for (final value in headers[name] ?? const <String>[])
        if (value.trim().isNotEmpty) value.trim(),
    ];
    return values.isEmpty ? null : values.join('、');
  }

  final hit = all('cf-cache-status') ?? all('x-cache');
  if (hit == null) return null;
  final age = all('age');
  return '（快取 $hit${age == null ? '' : '，存了 $age 秒'}）';
}

/// 記下 WebView 渲染出的網頁：網址、內容長度與開頭。WebView 拿不到狀態碼，
/// 寫明沒有，不當成 200。
void recordRenderedPage(String? url, Object? body) {
  final log = currentRequestLog;
  if (log == null || !log.withResponses) return;
  final empty = _recordBody(log, '  ← ${url ?? '?'} 網頁渲染（沒有狀態碼）', body);
  if (empty) log._transientResponses++;
}

/// 回應那一行：[head] 接上長度與內容開頭；[RequestLog.pages] 那份接上整頁。
/// 傳回內容是不是空白。[contentType] 是 [Response.headers] 宣告的內容類型：
/// 圖片只寫格式與大小（[_imageNote]），不把位元組解成文字，也不當成一頁留
/// 給讀頁、找字。
bool _recordBody(
  RequestLog log,
  String head,
  Object? data, {
  String? contentType,
}) {
  final full = log._keepsPageNow;
  if (_imageNote(data, contentType) case final image?) {
    log._add('$head，$image');
    return false;
  }
  final decoded = _decode(
    data,
    full || log.digestPages ? _digestBytes : log.responsePreview! * 4,
    log.secrets,
  );
  if (decoded == null) {
    log._add(head);
    return false;
  }
  final (length, text) = decoded;
  if (length == null) {
    log._add('$head，沒有內容');
    return true;
  }
  // 精簡網頁會截短屬性值，排成一行會改掉值裡的空白。原文只給本機解析。
  final visible = hideSecrets(text, log.secrets);
  final raw = visible.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (raw.isEmpty) {
    log._add('$head，$length，沒有內容', full ? text : null);
    return true;
  }
  var collapsed = log.digestPages ? digestPage(visible) : raw;
  // 很短的頁面精簡後沒有任何字（整頁只有一段 alert 程式，例如「搜索间隔:
  // 30 秒」）：給原文，不然看的人要再讀一次原文才知道網站回了什麼。
  final tooShort =
      log.digestPages &&
      raw.length <= 2000 &&
      collapsed.replaceAll(RegExp(r'<[^>]*>|\s'), '').isEmpty;
  if (tooShort) collapsed = raw;
  collapsed = hideSecrets(collapsed, log.secrets);
  final preview = log.responsePreview!;
  final shown = collapsed.length > preview
      ? '${collapsed.substring(0, preview)}…'
      : collapsed;
  // 給 AI 看的寫出精簡後共幾字：它才知道後面還有沒有。
  final digested = !log.digestPages
      ? ''
      : tooShort
      ? '，太短不精簡'
      : '，精簡後 ${collapsed.length} 字';
  log._add(
    '$head，$length$digested'
    '${shown.isEmpty ? '' : '：$shown'}',
    full ? text : null,
  );
  return collapsed.isEmpty;
}

/// 回應是圖片時給 AI 的一行，例如「圖片 JPEG，48,213 位元組」；不是圖片是
/// null。看 [contentType] 是不是 `image/*`，或位元組開頭是常見圖片格式的
/// 檔頭（[data] 不是位元組時只看 [contentType]）。圖片的位元組當文字解開是
/// 幾萬字亂碼，佔掉上下文，AI 也讀不出東西（ADR 0054）。
String? _imageNote(Object? data, String? contentType) {
  if (data == null) return null;
  final declared = _mediaType(contentType);
  final format =
      _imageMagic(data) ??
      (declared.startsWith('image/')
          ? _imageName(declared.substring(6))
          : null);
  if (format == null) return null;
  final bytes = data is List<int> ? data.length : null;
  return '圖片 $format${bytes == null ? '' : '，${_thousands(bytes)} 位元組'}';
}

/// 標頭的內容類型，去掉參數（`; charset=…`）並轉小寫；沒有是空字串。
String _mediaType(String? contentType) =>
    contentType?.split(';').first.trim().toLowerCase() ?? '';

/// [data] 的開頭是常見圖片格式的檔頭時是格式的名稱：JPEG、PNG、GIF、WebP、
/// AVIF 或 BMP；不是位元組、或不是這些格式是 null。
String? _imageMagic(Object data) {
  if (data is! List<int>) return null;
  bool starts(int offset, List<int> magic) {
    if (data.length < offset + magic.length) return false;
    for (final (i, byte) in magic.indexed) {
      if (data[offset + i] != byte) return false;
    }
    return true;
  }

  bool ascii(int offset, String text) => starts(offset, text.codeUnits);
  if (starts(0, const [0xFF, 0xD8, 0xFF])) return 'JPEG';
  if (ascii(0, '\x89PNG\r\n\x1a\n')) return 'PNG';
  if (ascii(0, 'GIF87a') || ascii(0, 'GIF89a')) return 'GIF';
  if (ascii(0, 'RIFF') && ascii(8, 'WEBP')) return 'WebP';
  // BM 之後四個位元組是保留欄位，正常的 BMP 都是 0。
  if (ascii(0, 'BM') && starts(6, const [0, 0, 0, 0])) return 'BMP';
  if (ascii(4, 'ftyp') && (ascii(8, 'avif') || ascii(8, 'avis'))) {
    return 'AVIF';
  }
  return null;
}

/// `image/<子類型>` 的子類型寫成給 AI 看的格式名稱；不認得的照大寫寫出來。
String _imageName(String subtype) => switch (subtype) {
  'jpeg' || 'jpg' || 'pjpeg' => 'JPEG',
  'png' || 'x-png' => 'PNG',
  'gif' => 'GIF',
  'webp' => 'WebP',
  'avif' => 'AVIF',
  'bmp' || 'x-bmp' || 'x-ms-bmp' => 'BMP',
  'svg+xml' => 'SVG',
  '' || '*' => '不認得的格式',
  _ => subtype.toUpperCase(),
};

/// 位元組數加上千分位：「48,213」。
String _thousands(int count) =>
    '$count'.replaceAllMapped(RegExp(r'\B(?=(\d{3})+$)'), (_) => ',');

/// 回應內容的長度與文字；不認得的型別是 null，沒有內容時長度是 null。
/// 位元組照網頁宣告的編碼解開（GBK 這類中文網站），沒宣告的照內容猜，最多
/// 取 [maxBytes] 位元組；保留足夠辨識跨過結尾的登入值的餘量。
(String?, String)? _decode(Object? data, int maxBytes, Set<String> secrets) {
  switch (data) {
    case null:
      return (null, '');
    case String():
      return ('${data.length} 字', data);
    case List<int>():
      final forms = {
        if (data.length > maxBytes)
          for (final secret in secrets) ...secretForms(secret),
      };
      final width = forms.fold(0, (size, form) => math.max(size, form.length));
      final limit = width == 0
          ? maxBytes
          : math.min(RequestLog.fullPageBytes, maxBytes + 4 * (width + 1));
      final bytes = Uint8List.fromList(
        data.length > limit ? data.sublist(0, limit) : data,
      );
      var text = EncodingDetect.decodeWithCharset(
        bytes,
        EncodingDetect.getHtmlEncode(bytes),
      );
      if (width > 0 && data.length > limit) {
        // 最後一個字元可能沒解完，再往前留一個最長值。已看完整的值也不切半。
        final end = secretBoundary(
          text,
          (text.length - width - 1).clamp(0, maxBytes),
          forms,
          toEnd: true,
        );
        text = end == 0 ? hiddenSecret : text.substring(0, end);
      }
      return ('${data.length} 位元組', text);
    case Map() || List():
      final text = jsonEncode(data);
      return ('${text.length} 字', text);
    default:
      return null;
  }
}

const int _digestBytes = RequestLog.fullPageBytes;

final Object _requestLogZoneKey = Object();

/// [RequestLog.keepingPages] 的那一份；不在裡面時是 null。
List<LoggedPage>? get _currentPageSink =>
    Zone.current[_pageSinkZoneKey] as List<LoggedPage>?;

final Object _pageSinkZoneKey = Object();

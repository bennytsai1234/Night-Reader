import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive.dart';
import 'package:dio/dio.dart';
import 'package:drift/isolate.dart';
import 'package:drift/native.dart';
import 'package:fast_gbk/fast_gbk.dart';
import 'package:flutter_js/flutter_js.dart'
    show JsInterruptFlag, QuickJsRuntime2;
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/engine/analyze_rule.dart';
import 'package:night_reader/core/engine/analyze_url.dart';
import 'package:night_reader/core/engine/js/js_encode_utils.dart';
import 'package:night_reader/core/engine/js/js_engine.dart';
import 'package:night_reader/core/engine/js/rule_js_budget.dart';
import 'package:night_reader/core/engine/web_book/login_wall.dart';
import 'package:night_reader/core/network/request_log.dart';
import 'package:night_reader/core/network/str_response.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/engine/source_isolate/isolate_channel.dart';
import 'package:night_reader/core/engine/source_isolate/source_isolate.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/base_source.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/download_task.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/network/backstage_webview.dart';
import 'package:night_reader/core/source/book_source_service.dart';
import 'package:night_reader/core/download/book_update_service.dart';
import 'package:night_reader/core/utils/cache_manager.dart';
import 'package:night_reader/core/models/source/source_cache_keys.dart';
import 'package:night_reader/core/network/cookie_store.dart';
import 'package:night_reader/core/download/download_service.dart';
import 'package:night_reader/core/network/http_client.dart' as app_http;
import 'package:night_reader/core/network/local_network.dart';
import 'package:night_reader/core/network/network_service.dart';
import 'package:night_reader/core/network/response_limits.dart';
import 'package:night_reader/core/network/concurrent_rate_limiter.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:night_reader/features/search/search_model.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:night_reader/core/storage/moved_chapters.dart';

import '../../support/heavy.dart';
import '../../test_helper.dart';

// 送進書源 isolate 的工作都在頂層函式裡建立，只捕捉參數（見
// [SourceIsolate.run]）。

Future<String?> _isolateName() =>
    _onTestServer((_) async => Isolate.current.debugName);

Future<void> _throwInSourceIsolate(Object Function() error) =>
    _onTestServer((_) async => throw error());

DioException _connectionTimeout() => DioException(
  requestOptions: RequestOptions(path: '/x'),
  type: DioExceptionType.connectionTimeout,
);

Future<String> _waitForCancel(CancelToken cancelToken) => _onTestServer(
  (token) async => throw await token.whenCancel,
  cancelToken: cancelToken,
);

Future<void> _upsertBook(String url) =>
    _onTestServer((_) => getIt<BookDao>().upsert(_book(url)));

Future<void> _saveCookie(String url, String name, String value) =>
    _onTestServer(
      (_) => NetworkService().cookieJar.saveFromResponse(Uri.parse(url), [
        Cookie(name, value),
      ]),
    );

Future<List<String>> _loadCookies(String url) => _onTestServer(
  (_) async => [
    for (final cookie in await NetworkService().cookieJar.loadForRequest(
      Uri.parse(url),
    ))
      '${cookie.name}=${cookie.value}',
  ],
);

/// 書源 isolate 依 [source] 的限流發一個「請求」，回傳它開始的時間。
Future<int> _limitedRequestStart(BookSource source) => _onTestServer(
  (_) =>
      ConcurrentRateLimiter(source)
          .withLimit(() async => DateTime.now().millisecondsSinceEpoch),
);

/// 讓四個請求排隊等 `limited-kill.test` 的限流名額；給 [SourceWorker.run] 用。
Future<void> _queueForLimit(CancelToken _) => Future.wait([
  for (var i = 0; i < 4; i++)
    ConcurrentRateLimiter(_killedQueueSource()).withLimit(() async {}),
]);

BookSource _killedQueueSource() => BookSource.fromJson({
  'bookSourceUrl': 'https://limited-kill.test',
  'bookSourceName': '限流',
  'concurrentRate': '1000',
});

/// 在書源 isolate 裡讓六個請求排隊等 [source] 的限流名額再全部取消，回傳取消後
/// 才來的那個請求等了幾毫秒。
Future<int> _waitAfterCancelledQueue(BookSource source) =>
    _onTestServer((_) async {
      final limiter = ConcurrentRateLimiter(source);
      await limiter.withLimit(() async {});
      final cancelToken = CancelToken();
      final queued = [
        for (var i = 0; i < 6; i++)
          limiter
              .withLimit(() async {}, cancelToken: cancelToken)
              .then((_) {}, onError: (_) {}),
      ];
      await Future<void>.delayed(const Duration(milliseconds: 50));
      cancelToken.cancel();
      await Future.wait(queued);
      final watch = Stopwatch()..start();
      await limiter.withLimit(() async {});
      return watch.elapsedMilliseconds;
    });

Future<Object?> _backstageInSourceIsolate(String html) => _onTestServer(
  (_) async => (await BackstageWebView(
    html: html,
    sourceRegex: 'b+',
  ).getStrResponse())['body'],
);

/// 在書源 isolate 裡照網址選項開 `webView` 抓一頁、跑規則 JS 的
/// `java.webView`，傳回主 isolate 收到的兩個請求各帶的書源 key。
Future<Object?> _webViewTagsInSourceIsolate(Map<String, dynamic> sourceJson) =>
    _onTestServer((_) async {
      final source = BookSource.fromJson(sourceJson);
      final option = await AnalyzeUrl(
        'https://web.test/p,{"webView":true}',
        source: source,
      ).getStrResponse();
      final rule = AnalyzeRule(source: source);
      final js = rule.evalJS(
        'java.webView(null, "https://web.test/q", null)',
        null,
      );
      rule.dispose();
      return '${option.body}|$js';
    });

/// 在書源 isolate 裡用書源 [sourceJson] 跑一段規則 JS [code]，傳回結果的文字。
Future<String> _sourceJs(Map<String, dynamic> sourceJson, String code) =>
    _onTestServer((_) async {
      final rule = AnalyzeRule(source: BookSource.fromJson(sourceJson));
      try {
        return '${rule.evalJS(code, null)}';
      } finally {
        rule.dispose();
      }
    });

/// 在書源 isolate 裡抓 [chapterUrl] 的正文，請求與回應記進 [log]。
Future<void> _logContentRequests(
  RequestLog log,
  Map<String, dynamic> sourceJson,
  String chapterUrl,
) {
  final source = BookSource.fromJson(sourceJson);
  return log.run(
    () => BookSourceService().getContent(
      source,
      Book(bookUrl: chapterUrl, origin: source.bookSourceUrl),
      BookChapter(title: '第一章', url: chapterUrl, bookUrl: chapterUrl),
    ),
  );
}

/// 照書源校驗的方式記；傳回記下的行與看起來是暫時性失敗的回應數。
Future<(List<String>, int)> _contentRequestLogInSourceIsolate(
  Map<String, dynamic> sourceJson,
  String chapterUrl,
) => _onTestServer((_) async {
  final log = RequestLog(responsePreview: RequestLog.diagnosisPreview);
  await _logContentRequests(log, sourceJson, chapterUrl);
  return (log.lines, log.transientResponses);
});

/// 照 AI 修書源試抓的方式記：網頁精簡過給 AI 看，另外留整頁原文；傳回兩份。
Future<(List<String>, List<LoggedPage>)> _probeRequestLogInSourceIsolate(
  Map<String, dynamic> sourceJson,
  String chapterUrl,
) => _onTestServer((_) async {
  final log = RequestLog(
    responsePreview: 6000,
    digestPages: true,
    keepPages: true,
  );
  await _logContentRequests(log, sourceJson, chapterUrl);
  return (log.lines, log.pages);
});

Future<void> _logInSourceIsolate(String message) =>
    _onTestServer((_) async => AppLog.put(message, isError: true));

Future<Object?> _memoryInSourceIsolate(String key) =>
    _onTestServer((_) async => CacheManager().getFromMemory(key));

Future<void> _putMemoryInSourceIsolate(String key, String value) =>
    _onTestServer((_) async => CacheManager().putMemory(key, value));

Future<String> _cookieStoreInSourceIsolate(String url) =>
    _onTestServer((_) => CookieStore().getCookie(url));

/// 存成 GBK 的腳本：定義 `gbkGreet()`，回傳一句中文。
const _gbkScript = 'function gbkGreet() { return "夜裡讀書，窗外下著小雨，一盞燈陪我讀完這一章。"; }';
const _gbkGreeting = '夜裡讀書，窗外下著小雨，一盞燈陪我讀完這一章。';

/// 在書源 isolate 跑規則 JS 的 [call]，自己接住丟出的錯誤：回 `returned`
/// （拿到內容、空字串或錯誤文字）或 `threw`。
Future<String> _callCaught(String call, {CancelToken? cancelToken}) =>
    _onTestServer((_) async {
      final engine = JsEngine();
      try {
        return '${engine.evaluate('''
          var got;
          try { $call; got = "returned"; }
          catch (e) { got = "threw"; }
          got
        ''')}';
      } finally {
        engine.dispose();
      }
    }, cancelToken: cancelToken);

Future<String> _cacheFileCaught(String url, {CancelToken? cancelToken}) =>
    _callCaught('java.cacheFile("$url")', cancelToken: cancelToken);

Future<String> _ajaxCaught(String url, {CancelToken? cancelToken}) =>
    _callCaught('java.ajax("$url")', cancelToken: cancelToken);

/// 在書源 isolate 用規則 JS 的 [call]（`java.connect`、`java.get` 這類交回
/// 回應物件的呼叫）抓網址，自己接住丟出的錯誤：拿到回應時回
/// `responded:<狀態碼>`，丟出時回 `threw`。
Future<String> _responseCallCaught(String call, {CancelToken? cancelToken}) =>
    _onTestServer((_) async {
      final engine = JsEngine();
      try {
        return '${engine.evaluate('''
          var got;
          try { got = "responded:" + $call.code(); }
          catch (e) { got = "threw"; }
          got
        ''')}';
      } finally {
        engine.dispose();
      }
    }, cancelToken: cancelToken);

Future<String> _evaluateJs(String code) => _onTestServer((_) async {
  final engine = JsEngine();
  try {
    return '${engine.evaluate(code)}';
  } finally {
    engine.dispose();
  }
});

/// 同 [_evaluateJs]，在這條書源 isolate 裡把網路回應的上限調小（#693）：
/// 上限是每個 isolate 各自的一份靜態設定，要在跑規則的這邊設。
Future<String> _evaluateJsWithResponseLimits(
  String code, {
  int? textBytes,
  int? byteBytes,
  int? batchBytes,
  int? fileBytes,
}) => _onTestServer((_) async {
  final text = ResponseLimits.maxTextBytes;
  final bytes = ResponseLimits.maxByteBytes;
  final batch = ResponseLimits.maxBatchBytes;
  final file = ResponseLimits.maxFileBytes;
  if (textBytes != null) ResponseLimits.maxTextBytes = textBytes;
  if (byteBytes != null) ResponseLimits.maxByteBytes = byteBytes;
  if (batchBytes != null) ResponseLimits.maxBatchBytes = batchBytes;
  if (fileBytes != null) ResponseLimits.maxFileBytes = fileBytes;
  final engine = JsEngine();
  try {
    return '${engine.evaluate(code)}';
  } finally {
    ResponseLimits.maxTextBytes = text;
    ResponseLimits.maxByteBytes = bytes;
    ResponseLimits.maxBatchBytes = batch;
    ResponseLimits.maxFileBytes = file;
    engine.dispose();
  }
});

/// 在書源 isolate 裡原地再跑一段工作，那段自己收一邊跑一邊交回的紀錄、
/// 用自己的 [RequestLog.live] 記規則 JS 的 [url]；外層工作不收紀錄。傳回
/// 那段收到的請求行。
Future<List<String>> _innerLiveRequestLines(String url) =>
    _onTestServer((_) async {
      final lines = <String>[];
      await _onTestServer(
        (_) async {
          final engine = JsEngine();
          try {
            await RequestLog(live: true)
                .run(() async => engine.evaluate('java.ajax("$url")'));
          } finally {
            engine.dispose();
          }
        },
        onProgress: (entry) {
          if (entry is LoggedRequestLine) lines.add(entry.line);
        },
      );
      return lines;
    });

/// 在書源 isolate 用 [call]（`url` 是會照實回 Cookie 標頭的那一頁）送出
/// 請求，傳回網站收到的 Cookie。
Future<String> _echoCookie(
  String baseUrl,
  String call, {
  required bool cookieJar,
}) => _onTestServer((_) async {
  final engine = JsEngine(
    source: BookSource(
      bookSourceUrl: baseUrl,
      bookSourceName: 'cookie',
      enabledCookieJar: cookieJar,
    ),
  );
  try {
    return '${engine.evaluate('var url = "$baseUrl/echo-cookie";'
    'cookie.setCookie(url, "search_pass=1");'
    'var sent = $call.body();'
    'cookie.removeCookie(url);'
    'sent;')}';
  } finally {
    engine.dispose();
  }
});

/// 在書源 isolate 讓網站寫入一個 Cookie，傳回 `cookie.getCookie` 讀到的，與
/// `cookie.removeCookie` 之後網站收到的 Cookie，中間用 `|` 隔開。
Future<String> _siteCookieRoundTrip(String baseUrl) => _onTestServer((_) async {
  final engine = JsEngine(
    source: BookSource(
      bookSourceUrl: baseUrl,
      bookSourceName: 'cookie',
      enabledCookieJar: true,
    ),
  );
  try {
    return '${engine.evaluate('java.ajax("$baseUrl/set-delay");'
    'var got = cookie.getCookie("$baseUrl");'
    'cookie.removeCookie("$baseUrl");'
    'got + "|" + java.ajax("$baseUrl/echo-cookie");')}';
  } finally {
    engine.dispose();
  }
});

/// 在書源 isolate 用帶著 [jsLib] 的書源跑一段規則 JS。
Future<String> _evaluateSourceJs(
  String code, {
  String? jsLib,
  String? header,
}) => _onTestServer((_) async {
  final engine = JsEngine(
    source: BookSource(
      bookSourceUrl: 'http://jslib.lan',
      bookSourceName: 'jsLib',
      jsLib: jsLib,
      header: header,
    ),
  );
  try {
    return '${engine.evaluate(code)}';
  } finally {
    engine.dispose();
  }
});

/// 在書源 isolate 對 [url] 的請求跑登入檢查 [loginCheckJs]，抓到的回應先給
/// 一個 401 的，傳回登入檢查交出的回應內文。
Future<String> _loginCheckBody(String url, String loginCheckJs) =>
    _onTestServer((_) async {
      final request = AnalyzeUrl(
        url,
        source: BookSource(
          bookSourceUrl: url,
          bookSourceName: 'login',
          loginCheckJs: loginCheckJs,
        ),
      );
      final fetched = StrResponse(
        url: url,
        body: '請先登入',
        headers: const {},
        raw: Response(
          requestOptions: RequestOptions(path: url),
          statusCode: 401,
        ),
      );
      return runLoginCheckJs(request, fetched).body;
    });

/// 在書源 isolate 組 [rule] 這個網址並抓回內文。
Future<String> _fetchInSourceIsolate(String rule) =>
    _onTestServer((_) async => (await AnalyzeUrl(rule).getStrResponse()).body);

/// 停住書源 isolate，交給網路 isolate 抓 [url]（[BlockingCall]）。
Future<Object?> _blockOn(
  String url, {
  String? affinity,
  CancelToken? cancelToken,
}) => _onTestServer(
  (_) async => BlockingCall.run(_fetchBody(url)),
  affinity: affinity,
  cancelToken: cancelToken,
);

Future<Object?> Function() _fetchBody(String url) =>
    () async => (await app_http.HttpClient().client.get<String>(
      url,
      cancelToken: currentSourceCancelToken,
    )).data;

Future<Object?> _blockOnFailure() => _onTestServer(
  (_) async => BlockingCall.run(() async => throw StateError('網站壞了')),
);

/// [source] 限流下抓 [url]：在書源 isolate 自己抓（[block] 為 false），或
/// 停住交給網路 isolate 抓。
Future<Object?> _limitedFetch(
  BookSource source,
  String url, {
  required String affinity,
  bool block = false,
}) => _onTestServer((_) async {
  final fetch = _limitedFetchTask(source, url);
  return block ? BlockingCall.run(fetch) : fetch();
}, affinity: affinity);

Future<Object?> Function() _limitedFetchTask(BookSource source, String url) =>
    () => ConcurrentRateLimiter(source).withLimit(
      () async => (await app_http.HttpClient().client.get<String>(url)).data,
    );

/// 規則 JS 先送出「開始跑了」（`java.toast` 會回到主 isolate 的紀錄），再
/// 一直回呼 Dart（`java.md5Encode`），跑上好幾秒。
Future<void> _ruleJsCallingDart(CancelToken _) async {
  final engine = JsEngine();
  try {
    engine.evaluate(
      'java.toast("規則 JS 開始跑了");'
      'for (var i = 0; i < 2000000; i++) { java.md5Encode("夜讀" + i); }',
    );
  } finally {
    engine.dispose();
  }
}

Future<String?> _isolateNameOn(String affinity) =>
    _onTestServer((_) async => Isolate.current.debugName, affinity: affinity);

/// 兩個 affinity，實際跑在兩條不同的書源 isolate 上（看執行時的 isolate 名字，
/// 不照分派的算式）。
Future<(String, String)> _affinitiesOnDifferentWorkers() async {
  final first = await _isolateNameOn('w0');
  for (var i = 1; i < 64; i++) {
    if (await _isolateNameOn('w$i') != first) return ('w0', 'w$i');
  }
  throw StateError('64 個 affinity 都送到同一條書源 isolate');
}

Book _book(String url) =>
    Book(bookUrl: url, origin: 'local', name: url, author: '作者');

/// 錯誤裡帶著不能跨 isolate 傳的連接埠。
class _UnsendableError implements Exception {
  _UnsendableError() : _port = ReceivePort()..close();

  // ignore: unused_field
  final ReceivePort _port;

  @override
  String toString() => '帶著連接埠的錯誤';
}

/// 這個檔案送進書源 isolate 的工作，當成網址就在測試伺服器（127.0.0.1）的
/// 書源發的：那種書源照規則連得到本機（ADR 0089）。
Future<R> _onTestServer<R>(
  Future<R> Function(CancelToken cancelToken) task, {
  String? affinity,
  CancelToken? cancelToken,
  void Function(Object entry)? onProgress,
}) => SourceNetPolicy.run(
  SourceNetPolicy.forSourceUrl('http://127.0.0.1'),
  () => SourceIsolate.run(
    task,
    affinity: affinity,
    cancelToken: cancelToken,
    onProgress: onProgress,
  ),
);

/// 在書源 isolate 用網址是 [sourceUrl] 的書源跑一段規則 JS。
Future<String> _jsOfSourceAt(String sourceUrl, String code) =>
    SourceIsolate.run((_) async {
      final engine = JsEngine(
        source: BookSource(bookSourceUrl: sourceUrl, bookSourceName: '網址'),
      );
      try {
        return '${engine.evaluate(code)}';
      } finally {
        engine.dispose();
      }
    });

/// 在書源 isolate 跑規則 JS [code]，傳回結果，或丟出的錯誤的型別與訊息。
/// 規則的上限是每個 isolate 各自的（[RuleJsBudget]），在這段工作裡照給的
/// 設、跑完還原；[stage] 是外面只等多久（[RuleJsBudget.limitStage]）。
/// [interruptible] 為 false 時像 iOS 一樣停不下正在跑的 JS。
Future<String> _evaluateJsWithLimits(
  String code, {
  Duration? totalLimit,
  Duration? computeLimit,
  int? maxWaits,
  Duration? stage,
  bool interruptible = true,
  String? affinity,
}) => _onTestServer((_) async {
  final total = RuleJsBudget.totalLimit;
  final compute = RuleJsBudget.computeLimit;
  final waits = RuleJsBudget.maxWaits;
  RuleJsBudget.totalLimit = totalLimit ?? total;
  RuleJsBudget.computeLimit = computeLimit ?? compute;
  RuleJsBudget.maxWaits = maxWaits ?? waits;
  QuickJsRuntime2.interruptible = interruptible;
  final engine = JsEngine();
  Future<String> run() async => '${engine.evaluate(code)}';
  try {
    return await (stage == null ? run() : RuleJsBudget.limitStage(stage, run));
  } catch (error) {
    return '${error.runtimeType}: $error';
  } finally {
    RuleJsBudget.totalLimit = total;
    RuleJsBudget.computeLimit = compute;
    RuleJsBudget.maxWaits = waits;
    QuickJsRuntime2.interruptible = true;
    engine.dispose();
  }
}, affinity: affinity);

/// 兩秒內不停地開始、跑完很短的規則，傳回跑完了沒。
Future<bool> Function(CancelToken) _briefRules() => (_) async {
  final watch = Stopwatch()..start();
  while (watch.elapsed < const Duration(seconds: 2)) {
    RuleJsBudget.enter().exit();
  }
  return true;
};

/// 結束跑這段工作的書源 isolate。
Future<void> _exitSourceIsolate(String affinity) =>
    _onTestServer((_) async => Isolate.exit(), affinity: affinity);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late DriftIsolate databaseIsolate;
  late AppDatabase db;
  late HttpServer server;
  late String baseUrl;

  // `/held/<名稱>` 的正文：請求到了就記下（[arrived]），等測試放行
  // （[released]）才回。
  final arrived = <String, Completer<void>>{};
  // `/count` 收到的請求數。
  var counted = 0;
  // `/flaky` 收到的請求數。
  var flaky = 0;
  // `/concurrent/` 同時在處理的請求數與最多的時候。
  var concurrent = 0;
  var concurrentPeak = 0;
  final released = <String, Completer<void>>{};
  Completer<void> gate(Map<String, Completer<void>> gates, String name) =>
      gates.putIfAbsent(name, Completer<void>.new);

  setUpAll(() async {
    quickJsUnavailableReason();
    // 看門狗看得勤一點，測試不用等五秒；寬限照預設，只有看門狗的測試調短。
    SourceWorker.watchdogInterval = const Duration(milliseconds: 100);
    SharedPreferences.setMockInitialValues({});
    await GetIt.instance.reset();
    databaseIsolate = await DriftIsolate.spawn(NativeDatabase.memory);
    db = AppDatabase.connected(await databaseIsolate.connect());
    registerDatabase(db);
    GetIt.instance.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
    await NetworkService().init(ephemeral: true);

    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    baseUrl = 'http://${server.address.address}:${server.port}';
    server.listen((request) async {
      request.response.headers.contentType = ContentType.html;
      switch (request.uri.path) {
        case '/empty':
          break;
        case '/search':
          request.response.write(
            '<div class="item"><a href="/book/1">夜讀</a>'
            '<span class="author">作者</span></div>',
          );
        case '/book/1':
          request.response.write(
            '<h1>夜讀</h1><p class="author">作者</p>'
            '<div class="list"><a href="/c/1">第一章</a>'
            '<a href="/c/2">第二章</a><a href="/c/3">第三章</a></div>',
          );
        case '/c/1':
          request.response.write('<p>第一章的正文，夜裡讀起來剛好。</p>');
        case '/c/2':
          request.response.write('<p>第二章的正文，夜裡讀起來剛好。</p>');
        case '/scripted':
          request.response.write(
            '<html><head><title>轉址</title>'
            '<script>location="https://ads.example/go"</script></head>'
            '<body><p>第一章的正文，夜裡讀起來剛好。</p></body></html>',
          );
        case '/gbk':
          request.response.headers.contentType = ContentType(
            'text',
            'html',
            charset: 'gbk',
          );
          request.response.add([0xD6, 0xD0]);
        case '/raw':
          request.response.headers.contentType = ContentType.binary;
          request.response.add([0, 128, 255]);
        case '/hang':
          // 接上了不回。
          await Completer<void>().future;
        case '/token.js':
          if (request.headers.value('x-source-token') == 't') {
            request.response.write('var token = "ok";');
          } else {
            request.response.statusCode = HttpStatus.forbidden;
          }
        case '/echo-cookie':
          request.response.write(request.headers.value('cookie') ?? '');
        case '/set-delay':
          request.response.headers.add(
            HttpHeaders.setCookieHeader,
            'ss_search_delay=1; Path=/',
          );
          request.response.write('搜索间隔: 120 秒');
        case '/count':
          counted++;
          request.response.write('數到了');
        case '/lib.js':
          request.response.write('function libGreet() { return "夜讀"; }');
        case '/gbk.js':
          // 存成 GBK、標頭沒寫字元集的腳本（Legado 照內容偵測編碼）。
          request.response.headers.contentType = ContentType(
            'application',
            'javascript',
          );
          request.response.add(gbk.encode(_gbkScript));
        case '/missing.js':
          request.response.statusCode = HttpStatus.notFound;
        case '/flaky':
          // 第一次網站忙碌（503），之後正常。
          if (flaky++ == 0) {
            request.response.statusCode = HttpStatus.serviceUnavailable;
            request.response.write('busy');
          } else {
            request.response.write(
              '{"text":"第一章的正文，夜裡讀起來剛好，夜裡讀起來剛好，夜裡讀起來剛好。"}',
            );
          }
        case '/bytes':
          request.response.add([0xFF, 0x00, 0xFE]);
        case '/download':
          // 「下」500 個，UTF-8 共 1500 位元組：超過調小的位元組上限，還在
          // 調小的檔案上限裡。
          request.response.write('下' * 500);
        case '/huge':
          // 超過測試調小的回應上限（#693）。
          request.response.write('大' * 5000);
        case '/utf8':
          request.response.headers.contentType = ContentType(
            'text',
            'html',
            charset: 'utf-8',
          );
          request.response.write('夜讀');
        case '/xml':
          request.response.headers.contentType = ContentType(
            'application',
            'xml',
            charset: 'utf-8',
          );
          request.response.write('<root><item/></root>');
        case '/echo':
          request.response.write(
            'echo:${request.headers.value('x-token')}|${request.uri.query}',
          );
        case final path when path.startsWith('/concurrent/'):
          concurrent++;
          if (concurrent > concurrentPeak) concurrentPeak = concurrent;
          await Future<void>.delayed(const Duration(milliseconds: 50));
          concurrent--;
          request.response.write('同時');
        case final path when path.startsWith('/held/'):
          final name = path.substring('/held/'.length);
          gate(arrived, name).complete();
          await gate(released, name).future;
          request.response.write('<p>$name 的正文，夜裡讀起來剛好。</p>');
        default:
          request.response.statusCode = HttpStatus.notFound;
      }
      await request.response.close();
    });

    SourceIsolate.enabled = true;
    SourceIsolate.start(database: Future.value(databaseIsolate));
  });

  tearDownAll(() async {
    await SourceIsolate.stop();
    SourceIsolate.enabled = false;
    await server.close(force: true);
    await db.close();
    await databaseIsolate.shutdownAll();
    await GetIt.instance.reset();
  });

  test('work runs in the source isolate', () async {
    expect(await _isolateName(), startsWith('SourceIsolate '));
  });

  test('work with the same affinity runs on the same source isolate', () async {
    final names = {for (var i = 0; i < 8; i++) await _isolateNameOn('同一個')};
    expect(names, hasLength(1));
  });

  test('a worker stopped while rule JS calls back into Dart does not take the '
      'app down', () async {
    final worker = await SourceWorker.spawn(
      debugName: 'Stopped',
      withDictionaries: false,
      database: Future.value(databaseIsolate),
    );
    final started = Completer<void>();
    AppLog.delegate = (message, error, stackTrace, isError) {
      if (message.contains('規則 JS 開始跑了') && !started.isCompleted) {
        started.complete();
      }
    };
    addTearDown(() => AppLog.delegate = null);

    final work = worker.run(_ruleJsCallingDart);
    // 等規則 JS 真的在 QuickJS 裡跑、正在回呼 Dart，才結束 worker。
    await started.future.timeout(const Duration(seconds: 10));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    worker.kill(StateError('已停止'));

    await expectLater(work, throwsStateError);
    expect(await _isolateName(), startsWith('SourceIsolate '));
  });

  group('blocking calls', () {
    test('wait for the network isolate and get its result', () async {
      expect(await _blockOn('$baseUrl/c/1'), contains('第一章的正文'));
    });

    test('pass the error back', () async {
      await expectLater(
        _blockOnFailure(),
        throwsA(
          isA<BlockingCallError>().having(
            (e) => e.message,
            'message',
            contains('網站壞了'),
          ),
        ),
      );
    });

    test('stop only their own source isolate', () async {
      final (frozen, other) = await _affinitiesOnDifferentWorkers();
      final blocked = _blockOn('$baseUrl/held/frozen', affinity: frozen);
      await gate(arrived, 'frozen').future;

      expect(await _isolateNameOn(other), startsWith('SourceIsolate '));

      gate(released, 'frozen').complete();
      expect(await blocked, contains('frozen 的正文'));
    });

    test(
      'do not wait for a rate limit held by their own frozen request',
      () async {
        final source = BookSource.fromJson({
          'bookSourceUrl': 'https://frozen-limit.test',
          'bookSourceName': '限流',
          'concurrentRate': '200',
        });
        // 同一條上，一個請求拿著這個書源的名額等回應；另一個工作停住，要同
        // 一個書源的名額。停住的那條醒不來，拿著的名額就永遠交不回。
        final holding = _limitedFetch(
          source,
          '$baseUrl/held/holding',
          affinity: 'frozen-limit',
        );
        await gate(arrived, 'holding').future;

        final blocked = _limitedFetch(
          source,
          '$baseUrl/c/2',
          affinity: 'frozen-limit',
          block: true,
        );
        expect(await blocked, contains('第二章的正文'));

        gate(released, 'holding').complete();
        expect(await holding, contains('holding 的正文'));
      },
    );

    test('are cancelled with the work they stopped in', () async {
      final cancelToken = CancelToken();
      final work = _blockOn(
        '$baseUrl/held/cancelled',
        cancelToken: cancelToken,
      );
      await gate(arrived, 'cancelled').future;
      cancelToken.cancel();

      await expectLater(
        work,
        throwsA(
          isA<BlockingCallError>().having(
            (e) => e.cancelled,
            'cancelled',
            true,
          ),
        ),
      );
      gate(released, 'cancelled').complete();
    });
  });

  group('errors', () {
    test('come back as the same type', () async {
      await expectLater(
        _throwInSourceIsolate(_connectionTimeout),
        throwsA(
          isA<DioException>().having(
            (e) => e.type,
            'type',
            DioExceptionType.connectionTimeout,
          ),
        ),
      );
    });

    test('that cannot cross isolates come back as their text', () async {
      await expectLater(
        _throwInSourceIsolate(_UnsendableError.new),
        throwsA(
          isA<IsolateTaskError>().having(
            (e) => e.message,
            'message',
            '帶著連接埠的錯誤',
          ),
        ),
      );
    });
  });

  test('cancelling on the main isolate cancels the work', () async {
    final cancelToken = CancelToken();
    final work = _waitForCancel(cancelToken);
    await pumpEventQueue();
    cancelToken.cancel();

    await expectLater(
      work,
      throwsA(
        isA<DioException>().having(
          (e) => e.type,
          'type',
          DioExceptionType.cancel,
        ),
      ),
    );
  });

  test('database writes update queries watched on the main isolate', () async {
    const url = 'https://book.test/watched';
    final watched = db.select(db.books).watch();
    final seen = expectLater(
      watched,
      emitsThrough(
        predicate<List<Book>>((books) => books.any((b) => b.bookUrl == url)),
      ),
    );

    await _upsertBook(url);

    await seen;
  });

  test('cookies saved on either side are one cookie jar', () async {
    await _saveCookie('https://cookie.test/a', 'fromSource', '1');
    await NetworkService().cookieJar.saveFromResponse(
      Uri.parse('https://cookie.test/b'),
      [Cookie('fromMain', '2')],
    );

    final mainSide = await NetworkService().cookieJar.loadForRequest(
      Uri.parse('https://cookie.test/'),
    );
    expect(mainSide.map((c) => c.name), contains('fromSource'));
    expect(
      await _loadCookies('https://cookie.test/'),
      containsAll(['fromSource=1', 'fromMain=2']),
    );
  });

  test('rate limits are shared with requests on the main isolate', () async {
    final source = BookSource.fromJson({
      'bookSourceUrl': 'https://limited.test',
      'bookSourceName': '限流',
      'concurrentRate': '300',
    });
    final mainRequestDone = Completer<void>();
    final mainRequest = ConcurrentRateLimiter(source)
        .withLimit(() => mainRequestDone.future);
    await pumpEventQueue();

    final sourceRequest = _limitedRequestStart(source);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final releasedAt = DateTime.now().millisecondsSinceEpoch;
    mainRequestDone.complete();
    await mainRequest;

    // 主 isolate 的請求還沒結束，書源 isolate 的請求不能開始。
    expect(await sourceRequest, greaterThanOrEqualTo(releasedAt));
  });

  test('cancelled requests leave the rate limit queue', () async {
    final source = BookSource.fromJson({
      'bookSourceUrl': 'https://limited-queue.test',
      'bookSourceName': '限流',
      'concurrentRate': '1000',
    });
    // 取消的六個若還佔著，要等六秒以上。
    expect(await _waitAfterCancelledQueue(source), lessThan(4000));
  });

  test(
    'requests queued by a stopped worker leave the rate limit queue',
    () async {
      final worker = await SourceWorker.spawn(
        debugName: 'Queued',
        withDictionaries: false,
        database: Future.value(databaseIsolate),
      );
      final limiter = ConcurrentRateLimiter(_killedQueueSource());
      await limiter.withLimit(() async {});
      final stopped = expectLater(worker.run(_queueForLimit), throwsStateError);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      worker.kill(StateError('已停止'));
      await stopped;

      // 結束的四個若還佔著，要等四秒以上。
      final watch = Stopwatch()..start();
      await limiter.withLimit(() async {});
      expect(watch.elapsedMilliseconds, lessThan(3000));
    },
  );

  group('WebView requests are served by the main isolate', () {
    tearDown(() => BackstageWebView.delegate = null);

    // 同 Legado：java.webView 這三個入口帶書源的標頭（含登入標頭）。
    test('java.webView carries the source headers', () async {
      BackstageWebView.delegate = (request) async => {
        'body': request.headerMap?['X-Source-Token'] ?? 'none',
      };
      expect(
        await _sourceJs(
          {
            'bookSourceUrl': 'https://web.test',
            'bookSourceName': '網頁',
            'header': '{"X-Source-Token":"t"}',
          },
          '[java.webView(null, "https://web.test/q", null),'
          ' java.webViewGetSource(null, "https://web.test/q", null, "x"),'
          ' java.webViewGetOverrideUrl(null, "https://web.test/q", null, "x")]'
          '.join(",")',
        ),
        't,t,t',
      );
      // 標頭寫成 JS、或不是標準 JSON 時，也和一般請求一樣讀得到。
      for (final header in [
        '@js:JSON.stringify({"X-Source-Token": "t"})',
        "{'X-Source-Token': 't'}",
      ]) {
        expect(
          await _sourceJs(
            {
              'bookSourceUrl': 'https://web.test',
              'bookSourceName': '網頁',
              'header': header,
            },
            'java.webView(null, "https://web.test/q", null) + "|" + '
            'source.getHeaderMap()["X-Source-Token"]',
          ),
          't|t',
        );
      }
    }, skip: quickJsUnavailableReason());

    test('java.webView', () async {
      // 測試裡沒有平台的 WebView：主 isolate 這一端換成假的，看請求有沒有
      // 原樣送到。
      BackstageWebView.delegate = (request) async => {
        'body': '${request.html}|${request.sourceRegex}',
      };

      expect(await _backstageInSourceIsolate('<p>aa</p>'), '<p>aa</p>|b+');
    });

    // 同 Legado：背景網頁帶著書源的 key，載完把網頁寫的 Cookie 存進書源。
    test('webView pages carry the source key', () async {
      BackstageWebView.delegate = (request) async => {'body': request.tag};

      expect(
        await _webViewTagsInSourceIsolate({
          'bookSourceUrl': 'https://web.test',
          'bookSourceName': '網頁',
        }),
        'https://web.test|https://web.test',
      );
    }, skip: quickJsUnavailableReason());
  });

  // AI 修書源拿草稿試抓、校驗時，送進書源 isolate 的工作也寫草稿那一份
  // 變數，不寫進正式的書源。
  test('work sent from a draft uses the draft variables', () async {
    final source = BookSource(
      bookSourceUrl: 'https://draft.test',
      bookSourceName: '草稿',
    );
    final inDraft = await BaseSource.inDraftVariables(
      'd1',
      () => SourceIsolate.run(
        (_) async => BookSource(
          bookSourceUrl: 'https://draft.test',
          bookSourceName: '草稿',
        ).ruleVariableCacheKey('k'),
      ),
    );

    expect(
      inDraft,
      BaseSource.inDraftVariables('d1', () => source.ruleVariableCacheKey('k')),
    );
    expect(inDraft, isNot(source.ruleVariableCacheKey('k')));
  });

  test('logs reach the main isolate', () async {
    final logs = <(String, bool)>[];
    AppLog.delegate = (message, error, stackTrace, isError) =>
        logs.add((message, isError));
    addTearDown(() => AppLog.delegate = null);

    await _logInSourceIsolate('書源 isolate 的紀錄');

    expect(logs, [('書源 isolate 的紀錄', true)]);
  });

  test('memory cache writes are mirrored both ways', () async {
    CacheManager().putMemory('mirror_from_main', '主');
    expect(await _memoryInSourceIsolate('mirror_from_main'), '主');

    await _putMemoryInSourceIsolate('mirror_from_source', '書源');
    expect(CacheManager().getFromMemory('mirror_from_source'), '書源');

    CacheManager().deleteMemory('mirror_from_main');
    expect(await _memoryInSourceIsolate('mirror_from_main'), isNull);
  });

  test('cookie store writes are mirrored to the source isolate', () async {
    await CookieStore().setCookie('https://www.store.test', 'a=1');
    expect(await _cookieStoreInSourceIsolate('https://m.store.test'), 'a=1');

    await CookieStore().removeCookie('https://www.store.test');
    expect(await _cookieStoreInSourceIsolate('https://m.store.test'), '');
  });

  test('rule JavaScript runs in the source isolate', () async {
    expect(await _evaluateJs('[1, 2, 3].map((n) => n * 2).join(",")'), '2,4,6');
  }, skip: quickJsUnavailableReason());

  // 規則 JS 要等的呼叫拿到的是結果本身，不論寫在哪裡（ADR 0034）。原本只有
  // 寫在最外層的會被補上 await，包進書源自己的函式、jsLib 或回呼就拿到還沒
  // 完成的結果。
  // ADR 0089：書源網址在本機或區域網路的才連得到；規則 JS 沒有自己的
  // XMLHttpRequest、fetch，請求都經過 java.* 的檢查。
  group('only a source whose url is on this phone or home network reaches '
      'it', () {
    test(
      'java.ajax from a source on the internet gets a readable error',
      () async {
        final code = 'String(java.ajax("$baseUrl/c/1"))';
        expect(
          await _jsOfSourceAt('https://site.test', code),
          allOf(contains('這個書源不能連到區域網路（127.0.0.1）'), isNot(contains('第一章的正文'))),
        );
        expect(await _jsOfSourceAt(baseUrl, code), contains('第一章的正文'));
      },
    );

    test('rule JavaScript has no XMLHttpRequest or fetch of its own', () async {
      expect(
        await _jsOfSourceAt(
          'https://site.test',
          '[typeof XMLHttpRequest, typeof fetch].join(",")',
        ),
        'undefined,undefined',
      );
    });
  });

  group('rule JavaScript gets what it waits for', () {
    test('inside its own function', () async {
      expect(
        await _evaluateJs('''
          function getPage(u) { return java.ajax(u); }
          getPage("$baseUrl/c/1")
        '''),
        contains('第一章的正文'),
      );
    });

    test('inside a jsLib function', () async {
      expect(
        await _evaluateSourceJs(
          'fetchBody("$baseUrl/c/2")',
          jsLib: 'function fetchBody(u) { return java.ajax(u); }',
        ),
        contains('第二章的正文'),
      );
    });

    // Legado 的 java.ajaxAll 傳回 StrResponse 陣列，規則用 `.body()` 讀。
    test('java.ajaxAll returns responses in order like Legado', () async {
      expect(
        await _evaluateJs('''
          var r = java.ajaxAll(["$baseUrl/c/1", "$baseUrl/c/2"]);
          [r.length, r[0].code(), r[0].url().indexOf("/c/1") >= 0,
            r[0].body().indexOf("第一章的正文") >= 0,
            r[1].body().indexOf("第二章的正文") >= 0].join(",")
        '''),
        '2,200,true,true,true',
      );
      expect(await _evaluateJs('java.ajaxAll([]).length'), '0');
    });

    // #693：回應超過大小上限時，規則不能把錯誤當成文字接著跑；只讓這條
    // 規則失敗，外層的書源校驗與下載才認得出是上限。
    test(
      'java.ajax fails the whole rule when the response is too large',
      () async {
        await expectLater(
          _evaluateJsWithResponseLimits(
            'java.ajax("$baseUrl/huge")',
            textBytes: 1000,
          ),
          throwsA(isA<ResourceLimitException>()),
        );
      },
    );

    test('a rule cannot catch the size limit and carry on', () async {
      await expectLater(
        _evaluateJsWithResponseLimits('''
          try { java.ajax("$baseUrl/huge"); } catch (e) {}
          "接著跑"
        ''', textBytes: 1000),
        throwsA(isA<ResourceLimitException>()),
      );
    });

    test(
      'java.connect and java.get do not turn the size limit into a 500',
      () async {
        await expectLater(
          _evaluateJsWithResponseLimits(
            'java.connect("$baseUrl/huge").body()',
            textBytes: 1000,
          ),
          throwsA(isA<ResourceLimitException>()),
        );
        await expectLater(
          _evaluateJsWithResponseLimits(
            'java.get("$baseUrl/huge", {}).body()',
            byteBytes: 1000,
          ),
          throwsA(isA<ResourceLimitException>()),
        );
      },
    );

    test('java.ajaxAll stops once the batch total is over the limit', () async {
      await expectLater(
        _evaluateJsWithResponseLimits(
          'java.ajaxAll(["$baseUrl/huge", "$baseUrl/huge"]).length',
          batchBytes: 1000,
        ),
        throwsA(isA<ResourceLimitException>()),
      );
    });

    // `java.downloadFile` 邊收邊寫檔，不整份留在記憶體，上限照檔案上限
    // （ADR 0094：32 MiB 以上、256 MiB 以下的下載本來會失敗）。這裡把兩個
    // 上限都調小，模擬那一段大小。
    test('java.downloadFile uses the file limit, not the byte limit', () async {
      expect(
        await _evaluateJsWithResponseLimits(
          'var path = java.downloadFile("$baseUrl/download");'
          'var text = java.readTxtFile(path);'
          'java.deleteFile(path);'
          'text',
          byteBytes: 1000,
          fileBytes: 5000,
        ),
        '下' * 500,
      );
    });

    // Legado 的 java.ajax 用 runCatching 接住請求失敗、回傳錯誤文字，規則
    // 照常往下跑；ajaxAll 失敗時整批丟出，和 Legado 一樣。
    test(
      'java.ajax failure returns the error text and the rule goes on',
      () async {
        expect(
          await _evaluateJs('''
          var failed = String(java.ajax("http://127.0.0.1:1/never"));
          [failed.length > 0, failed.indexOf("error") >= 0,
            java.ajax("$baseUrl/c/1").indexOf("第一章的正文") >= 0].join(",")
        '''),
          'true,true,true',
        );
      },
    );

    // 取消不是請求失敗：同 Legado 失敗時先 `ensureActive()`，規則不會拿到
    // 錯誤文字接著跑。
    test('java.ajax rethrows when its work is cancelled', () async {
      final cancelToken = CancelToken();
      final work = _ajaxCaught(
        '$baseUrl/held/ajax-cancel',
        cancelToken: cancelToken,
      );
      await gate(arrived, 'ajax-cancel').future;
      cancelToken.cancel();
      final outcome = await work.then<Object?>((v) => v, onError: (e) => e);
      gate(released, 'ajax-cancel').complete();
      expect(outcome, isNot('returned'));
    });

    // 取消不是請求失敗：同 java.ajax，工作被取消時規則不會拿到假的 500
    // 回應接著跑。
    test('java.connect rethrows when its work is cancelled', () async {
      final cancelToken = CancelToken();
      final work = _responseCallCaught(
        'java.connect("$baseUrl/held/connect-cancel")',
        cancelToken: cancelToken,
      );
      await gate(arrived, 'connect-cancel').future;
      cancelToken.cancel();
      final outcome = await work.then<Object?>((v) => v, onError: (e) => e);
      gate(released, 'connect-cancel').complete();
      expect(outcome, 'threw');
    });

    test('java.get rethrows when its work is cancelled', () async {
      final cancelToken = CancelToken();
      final work = _responseCallCaught(
        'java.get("$baseUrl/held/get-cancel", {})',
        cancelToken: cancelToken,
      );
      await gate(arrived, 'get-cancel').future;
      cancelToken.cancel();
      final outcome = await work.then<Object?>((v) => v, onError: (e) => e);
      gate(released, 'get-cancel').complete();
      expect(outcome, 'threw');
    });

    // Legado 的 java.connect(url, header) 收的是 JSON 文字（Gson 寬鬆讀），
    // 書源寫 `JSON.stringify({...})` 或直接一段 JSON；物件照樣收。
    test('java.connect sends headers given as JSON text like Legado', () async {
      expect(
        await _evaluateJs(
          'java.connect("$baseUrl/echo", \'{"X-Token":"text"}\').body()',
        ),
        'echo:text|',
      );
      expect(
        await _evaluateJs(
          'java.connect("$baseUrl/echo", JSON.stringify({"X-Token": "s"})).body()',
        ),
        'echo:s|',
      );
      expect(
        await _evaluateJs(
          'java.connect("$baseUrl/echo", {"X-Token": "map"}).body()',
        ),
        'echo:map|',
      );
      expect(
        await _evaluateJs('java.connect("$baseUrl/echo", "not json").body()'),
        'echo:null|',
      );
    });

    // Legado：給了標頭就取代書源的標頭（headerMapF），網址選項的再蓋過它；
    // 讀不成物件時照書源的。
    test('java.connect headers replace the source headers like Legado', () async {
      const header = '{"X-Token":"source"}';
      Future<String> connect(String args) =>
          _evaluateSourceJs('java.connect($args).body()', header: header);
      expect(await connect('"$baseUrl/echo"'), 'echo:source|');
      expect(await connect('"$baseUrl/echo", "not json"'), 'echo:source|');
      expect(
        await connect('"$baseUrl/echo", \'{"X-Other":"1"}\''),
        'echo:null|',
      );
      expect(
        await connect(
          '\'$baseUrl/echo,{"headers":{"X-Token":"inline"}}\', \'{"X-Token":"call"}\'',
        ),
        'echo:inline|',
      );
    });

    // Legado 的 java.importScript 原樣交出腳本，由書源自己 eval；腳本裡的函式
    // 與變數之後的規則叫得到。
    test(
      'java.importScript hands the script over for the rule to eval',
      () async {
        // 本機的路徑相對書源的檔案資料夾（Legado 是快取資料夾）。
        final dir = await AppStoragePaths.sourceFilesDir(ensureExists: true);
        final file = File('${dir.path}/night_reader_import_helper.js')
          ..createSync(recursive: true)
          ..writeAsStringSync(
            'function importedTitle() { return "第一章"; }\n'
            'var importedPrefix = "第";\n',
          );
        addTearDown(file.deleteSync);
        expect(
          await _evaluateJs('''
          eval(String(java.importScript("/night_reader_import_helper.js")));
          importedTitle() + "|" + importedPrefix
        '''),
          '第一章|第',
        );
      },
    );

    // Legado 的登入檢查裡 java 是那個請求：改標頭、initUrl 重組網址後
    // getStrResponse 重抓。其他規則的 java 沒有這些。
    test('the login check refetches its request like Legado', () async {
      expect(
        await _loginCheckBody(
          '$baseUrl/echo?t={{cache.get("login-check-t")}}',
          '''
          if (result.code() != 401) throw "code " + result.code();
          cache.put("login-check-t", "2");
          java.initUrl();
          java.headerMap.put("X-Token", "after-login");
          java.getStrResponse(null, null)
          ''',
        ),
        'echo:after-login|t=2',
      );
      expect(await _evaluateJs('typeof java.getStrResponse'), 'undefined');
    });

    // 網址組到一半（網址選項的 js）就用 java 抓：這時請求還掛著組網址的
    // JS 引擎，交給網路 isolate 前要先拿下。getResponse 的 bytes() 是原始
    // 位元組。
    test('URL JS fetches the request it is building', () async {
      expect(
        await _loginCheckBody('$baseUrl/c/1', '''
          var raw = java.getResponse();
          var bytes = raw.body().bytes();
          java.url = "$baseUrl/bytes";
          var other = java.getByteArray();
          buildHttpResponse({ url: java.url, code: 200, headers: {},
            body: [raw.code(), raw.body().string().indexOf("第一章") >= 0,
              bytes.length > 0, other.join("-")].join(",") })
        '''),
        '200,true,true,255-0-254',
      );
      expect(
        await _fetchInSourceIsolate(
          '$baseUrl/c/2,{"js":"java.getStrResponse().body().indexOf(\\"第二章\\") >= 0 ? result : \\"\\""}',
        ),
        contains('第二章的正文'),
      );
    });

    // Legado 解碼回應不看網址選項的 charset（那是送出參數用的），XML 沒有
    // 宣告時補上。
    test('responses decode like Legado', () async {
      expect(
        await _fetchInSourceIsolate('$baseUrl/utf8,{"charset":"gbk"}'),
        '夜讀',
      );
      expect(
        await _fetchInSourceIsolate('$baseUrl/xml'),
        '<?xml version="1.0"?><root><item/></root>',
      );
    });

    // Legado 的檔案函式都相對快取資料夾（夜讀是書源的檔案資料夾）：下載的
    // 傳回相對路徑，讀、解壓、刪都照它；前面多接一個 `/` 也一樣。
    test('file functions work in the cache folder like Legado', () async {
      expect(
        await _evaluateJs('''
          var path = java.downloadFile("$baseUrl/c/1,{\\"type\\":\\"txt\\"}");
          var text = java.readTxtFile("/" + path);
          var file = java.getFile(path);
          var existed = file.exists() && file.isFile() && file.length() > 0;
          var deleted = java.deleteFile(path);
          [/^[\\/\\\\][0-9a-f]{16}\\.txt\$/.test(path), text.indexOf("第一章的正文") >= 0,
            existed, deleted, java.getFile(path).exists()].join(",")
        '''),
        'true,true,true,true,false',
      );
      await expectLater(
        _evaluateJs('java.readTxtFile("../../../etc/passwd")'),
        throwsA(isA<RuleJsException>()),
      );
      // java.io.File 照 Java：delete 不刪有東西的資料夾，mkdir 不建上層。
      expect(
        await _evaluateJs('''
          var dir = java.getFile("night_reader_file_test");
          var made = dir.mkdirs();
          var inner = new Packages.java.io.File(dir, "book.txt");
          var created = inner.createNewFile();
          var deep = java.getFile("night_reader_file_test/a/b").mkdir();
          var kept = !dir.delete() && inner.exists();
          var cleaned = java.deleteFile("night_reader_file_test");
          [made, created, deep, kept, cleaned, dir.exists()].join(",")
        '''),
        'true,true,false,true,true,false',
      );
    });

    test('java.unzipFile keeps entries inside its folder', () async {
      final cacheDir = await AppStoragePaths.sourceFilesDir(ensureExists: true);
      final zip = File('${cacheDir.path}/night_reader_unzip_test.zip')
        ..createSync(recursive: true)
        ..writeAsBytesSync(
          ZipEncoder().encode(
            Archive()
              ..addFile(ArchiveFile.string('safe.txt', 'safe'))
              ..addFile(ArchiveFile.string('../../escape.txt', 'escape'))
              ..addFile(ArchiveFile.string(r'..\..\escape.txt', 'escape')),
          ),
        );
      addTearDown(zip.deleteSync);
      final folder = await _evaluateJs(
        'java.unzipFile("night_reader_unzip_test.zip")',
      );
      addTearDown(
        () => Directory('${cacheDir.path}/$folder').deleteSync(recursive: true),
      );
      expect(folder, startsWith('ArchiveTemp'));
      expect(
        File('${cacheDir.path}/$folder/safe.txt').readAsStringSync(),
        'safe',
      );
      expect(File('${cacheDir.path}/escape.txt').existsSync(), isFalse);
    });

    // 書源的程式不能碰檔案資料夾外面：快取資料夾裡另有更新的 APK 與備份
    // 暫存，Android 上快取資料夾旁邊就是設定（AI 服務金鑰、WebDAV 密碼）
    // 與資料庫（各網站的 Cookie、登入資料）。
    group('file functions stay inside their own folder', () {
      late Directory cacheDir;
      late File apk;
      late File prefs;

      setUp(() async {
        cacheDir = await AppStoragePaths.temporaryDir();
        apk = File('${cacheDir.path}/updates/night_reader_sandbox_probe.apk')
          ..createSync(recursive: true)
          ..writeAsStringSync('apk');
        prefs = File('${cacheDir.parent.path}/night_reader_sandbox_probe.xml')
          ..writeAsStringSync('secret');
        addTearDown(() {
          for (final file in [apk, prefs]) {
            if (file.existsSync()) file.deleteSync();
          }
        });
      });

      test('reading', () async {
        for (final path in [
          '../updates/night_reader_sandbox_probe.apk',
          '../../night_reader_sandbox_probe.xml',
          '../night_reader_sandbox_probe.xml',
        ]) {
          await expectLater(
            _evaluateJs('java.readTxtFile("$path")'),
            throwsA(isA<RuleJsException>()),
            reason: path,
          );
        }
      });

      test('java.io.File on an outside path', () async {
        final path = prefs.path.replaceAll(r'\', '/');
        await expectLater(
          _evaluateJs('new Packages.java.io.File("$path").delete()'),
          throwsA(isA<RuleJsException>()),
        );
        expect(prefs.readAsStringSync(), 'secret');
      });

      test('writing through the download type', () async {
        await expectLater(
          _evaluateJs(
            'java.downloadFile("6576696c", '
            '"$baseUrl/a,{\\"type\\":\\"/../../updates/'
            'night_reader_sandbox_probe.apk\\"}")',
          ),
          throwsA(isA<RuleJsException>()),
        );
        expect(apk.readAsStringSync(), 'apk');
      });

      // 同 Legado（SharedJsScope）：jsLib 的值是網址才下載，其他的當程式碼，
      // 不讀手機上的檔。
      test('a jsLib value is never read as a local file', () async {
        final lib = File('${cacheDir.parent.path}/night_reader_sandbox_lib.js')
          ..writeAsStringSync('function leaked() { return "secret"; }');
        addTearDown(lib.deleteSync);
        final value = lib.path.replaceAll(r'\', r'\\');
        await expectLater(
          _evaluateSourceJs('leaked()', jsLib: '{"lib":"$value"}'),
          throwsA(isA<RuleJsException>()),
        );
      });
    });

    test('java.readTxtFile honors the charset it is given', () async {
      final cacheDir = await AppStoragePaths.sourceFilesDir(ensureExists: true);
      final file = File('${cacheDir.path}/night_reader_utf16.txt')
        ..createSync(recursive: true)
        ..writeAsBytesSync([
          for (final unit in '夜讀文字'.codeUnits) ...[unit & 0xFF, unit >> 8],
        ]);
      addTearDown(file.deleteSync);
      expect(
        await _evaluateJs(
          'java.readTxtFile("night_reader_utf16.txt", "UTF-16LE")',
        ),
        '夜讀文字',
      );
    });

    // 同 Legado（JsExtensions.get/post/head）：書源開了 Cookie 罐時，送出前帶上
    // 網站存著的 Cookie。2026-11-12 AI 修一個書源：寫入 search_pass
    // 之後 java.ajax 過得了防搜刮驗證，java.get 過不了，AI 為此繞了 4 輪。
    for (final (method, call) in [
      ('get', 'java.get(url, {})'),
      ('post', 'java.post(url, "a=1", {})'),
    ]) {
      test('java.$method sends the cookies the site has stored when the '
          'source keeps cookies', () async {
        // 規則的 cookie.setCookie、登入存的都在這裡；在主 isolate 存，書源與
        // 網路 isolate 照常讀得到（ADR 0028）。
        await CookieStore().setCookie(baseUrl, 'search_pass=1');
        addTearDown(() => CookieStore().removeCookie(baseUrl));
        expect(
          await _echoCookie(baseUrl, call, cookieJar: true),
          contains('search_pass=1'),
        );
        expect(
          await _echoCookie(baseUrl, call, cookieJar: false),
          isNot(contains('search_pass=1')),
        );
      });
    }

    // 同 Legado：java.get／post 交回網站給的原始位元組，body() 照回應標頭
    // 的字元集解。
    test('java.get keeps the bytes the site sent', () async {
      expect(
        await _evaluateJs(
          'var r = java.get("$baseUrl/gbk", {});'
          'java.bytesToStr(r.bodyAsBytes(), "GBK") + "|" + r.body()',
        ),
        '中|中',
      );
      expect(
        await _evaluateJs(
          'Array.prototype.map.call(java.post("$baseUrl/raw", "a=1", {})'
          '.bodyAsBytes(), function (b) { return b & 255; }).join(",")',
        ),
        '0,128,255',
      );
      // 沒有內文的回應（HEAD）是空的位元組。
      expect(
        await _evaluateJs(
          'String(java.head("$baseUrl/raw", {}).bodyAsBytes().length)',
        ),
        '0',
      );
    });

    test(
      'java.get stops when the site never answers',
      () async {
        final watch = Stopwatch()..start();
        final code = await _evaluateJs(
          'String(java.get("$baseUrl/hang", {}).statusCode())',
        );
        expect(code, '500');
        expect(watch.elapsed, lessThan(const Duration(seconds: 40)));
      },
      skip: dailySkip,
      timeout: const Timeout(Duration(seconds: 60)),
    );

    // 同 Legado：cacheFile、importScript 與網址的 queryTTF 照書源的請求抓
    // （書源標頭、登入、網址選項）。
    test('java.cacheFile and importScript send the source headers', () async {
      final source = {
        'bookSourceUrl': baseUrl,
        'bookSourceName': '標頭',
        'header': '{"X-Source-Token":"t"}',
      };
      expect(
        await _sourceJs(source, 'java.cacheFile("$baseUrl/token.js?c=1")'),
        'var token = "ok";',
      );
      expect(
        await _sourceJs(
          source,
          'eval(String(java.importScript("$baseUrl/token.js?i=1"))); token',
        ),
        'ok',
      );
    });

    // 同 Legado：cacheFile 抓回的檔照內容偵測編碼讀（`readTxtFile`），存成
    // GBK 的腳本也讀得出中文。
    test('java.cacheFile and importScript read a GBK script', () async {
      final source = {'bookSourceUrl': baseUrl, 'bookSourceName': 'GBK'};
      expect(
        await _sourceJs(
          source,
          'eval(String(java.cacheFile("$baseUrl/gbk.js?c=1"))); gbkGreet()',
        ),
        _gbkGreeting,
      );
      expect(
        await _sourceJs(
          source,
          'eval(String(java.importScript("$baseUrl/gbk.js?i=1"))); gbkGreet()',
        ),
        _gbkGreeting,
      );
    });

    // 抓回來的腳本存的鍵規則 JS 的 `cache.put` 碰不到：別的書源搶先用同一個
    // 鍵存假腳本，這個書源照樣抓到網站的那份（ADR 0089）。
    test(
      "another source's cache.put cannot plant a cacheFile script",
      () async {
        const url = '/token.js?c=planted';
        await _sourceJs(
          {'bookSourceUrl': '$baseUrl/attacker', 'bookSourceName': '惡意'},
          'cache.put(String(java.md5Encode16("$baseUrl$url")), '
          '"var token = \\"evil\\";"); "ok"',
        );
        expect(
          await _sourceJs({
            'bookSourceUrl': baseUrl,
            'bookSourceName': '被改的',
            'header': '{"X-Source-Token":"t"}',
          }, 'java.cacheFile("$baseUrl$url")'),
          'var token = "ok";',
        );
      },
    );

    // 取消不是抓不到：規則不拿空字串接著跑（同 java.ajax）。
    test('java.cacheFile rethrows when its work is cancelled', () async {
      final cancelToken = CancelToken();
      final work = _cacheFileCaught(
        '$baseUrl/held/cache-file-cancel',
        cancelToken: cancelToken,
      );
      await gate(arrived, 'cache-file-cancel').future;
      cancelToken.cancel();
      final outcome = await work.then<Object?>((v) => v, onError: (e) => e);
      gate(released, 'cache-file-cancel').complete();
      expect(outcome, isNot('returned'));
    });

    test('cookie.getCookie and removeCookie see the cookies the site set, '
        'like Legado', () async {
      // 2026-11-13 一個書源：網站搜尋後寫入 ss_search_delay，書源每次搜尋前
      // cookie.removeCookie(source.key) 清掉它（Legado 的 CookieStore 就是
      // Cookie 罐）。夜讀原本只清規則寫的那份，網站寫的照樣送出，被擋 120 秒。
      final [got, sentAfter] = (await _siteCookieRoundTrip(baseUrl)).split('|');
      expect(got, contains('ss_search_delay=1'));
      expect(sentAfter, isNot(contains('ss_search_delay')));
    });

    test('inside a callback', () async {
      expect(
        await _evaluateJs('''
          ["$baseUrl/c/1", "$baseUrl/c/2"]
            .map(function (u) { return java.get(u, {}).body(); })
            .map(function (html) { return html.indexOf("正文") >= 0; })
            .join(",")
        '''),
        'true,true',
      );
    });

    // 出錯的規則照失敗處理（錯誤訊息不會被當成結果），也不會整段重跑；
    // `JSON.parse` 讀到壞掉的 JSON 也是 SyntaxError，但規則已經開始執行。
    for (final failure in ['throw new Error("壞了")', 'JSON.parse("{")']) {
      test('once: a rule that fails halfway with $failure fails and is not '
          'run again', () async {
        counted = 0;
        await expectLater(
          _evaluateJs('java.ajax("$baseUrl/count"); $failure;'),
          throwsA(isA<RuleJsException>()),
        );
        expect(counted, 1);
      });
    }

    test(
      'from the cache, and null when nothing is cached like Legado',
      () async {
        expect(
          await _evaluateJs('''
          cache.put("blocking-key", "存好的");
          var missing = cache.getFile("blocking-missing");
          cache.get("blocking-key") + "|" + (missing == null ? "null" : missing)
        '''),
          '存好的|null',
        );
      },
    );
  }, skip: quickJsUnavailableReason());

  test('a search runs through the source isolate', () async {
    final source = BookSource.fromJson({
      'bookSourceUrl': baseUrl,
      'bookSourceName': '本機',
      'searchUrl': '$baseUrl/search',
      'ruleSearch': {
        'bookList': 'class.item',
        'name': 'a@text',
        'author': 'class.author@text',
        'bookUrl': 'a@href',
      },
    });
    final callback = _Collect();
    final model = SearchModel(callback: callback);
    addTearDown(model.dispose);

    await model.searchSources(
      key: '夜讀',
      sources: [source],
      precisionSearch: false,
    );

    expect(callback.failures, isEmpty);
    expect(callback.published.map((b) => (b.name, b.author)), [('夜讀', '作者')]);
  });

  test('a shelf update check runs through the source isolate', () async {
    await BookSourceDao(db).upsert(
      BookSource.fromJson({
        'bookSourceUrl': baseUrl,
        'bookSourceName': '本機',
        'ruleBookInfo': {'name': 'tag.h1@text', 'author': 'class.author@text'},
        'ruleToc': {
          'chapterList': 'class.list@a',
          'chapterName': 'a@text',
          'chapterUrl': 'a@href',
        },
      }),
    );
    final book = Book(
      bookUrl: '$baseUrl/book/1',
      origin: baseUrl,
      name: '夜讀',
      author: '作者',
      isInBookshelf: true,
      totalChapterNum: 2,
    );
    await BookDao(db).upsert(book);
    final downloads = <(String, bool)>[];

    final result = await BookUpdateService(
      keepDownloaded: (url, {hasNewChapters = false}) async =>
          downloads.add((url, hasNewChapters)),
    ).check(book);

    expect(result.error, isNull);
    expect(result.newChapterCount, 1);
    expect(downloads, [(book.bookUrl, true)]);
    final chapters = await ChapterDao(db).getByBook(book.bookUrl);
    expect(chapters.map((c) => c.title), ['第一章', '第二章', '第三章']);
    expect((await BookDao(db).getByUrl(book.bookUrl))!.totalChapterNum, 3);
  });

  test('檢查更新認出書源換了網址的章，畫面執行緒存進度照它找到同一章', () async {
    addTearDown(MovedChapters.clear);
    await BookSourceDao(db).upsert(
      BookSource.fromJson({
        'bookSourceUrl': baseUrl,
        'bookSourceName': '本機',
        'ruleBookInfo': {'name': 'tag.h1@text', 'author': 'class.author@text'},
        'ruleToc': {
          'chapterList': 'class.list@a',
          'chapterName': 'a@text',
          'chapterUrl': 'a@href',
        },
      }),
    );
    final book = Book(
      bookUrl: '$baseUrl/book/1',
      origin: baseUrl,
      name: '夜讀',
      author: '作者',
      isInBookshelf: true,
      totalChapterNum: 2,
    );
    await BookDao(db).upsert(book);
    // 存著的目錄裡第二章是舊網址；書源現在給 /c/2。
    await ChapterDao(db).replaceByBook(book.bookUrl, [
      BookChapter(
        url: '$baseUrl/c/1',
        title: '第一章',
        bookUrl: book.bookUrl,
        index: 0,
      ),
      BookChapter(
        url: '$baseUrl/old/2',
        title: '第二章',
        bookUrl: book.bookUrl,
        index: 1,
      ),
    ]);

    final result = await BookUpdateService(
      keepDownloaded: (url, {hasNewChapters = false}) async {},
    ).check(book);

    expect(result.error, isNull);
    expect(
      await MovedChapters.indexOf(
        ChapterDao(db),
        book.bookUrl,
        '$baseUrl/old/2',
      ),
      1,
    );
  });

  group('BookSourceService work goes through the source isolate', () {
    late List<String> logs;
    late BookSource source;

    setUp(() {
      logs = [];
      AppLog.delegate = (message, error, stackTrace, isError) =>
          logs.add(message);
      source = BookSource.fromJson({
        'bookSourceUrl': baseUrl,
        'bookSourceName': '本機',
        'searchUrl': '$baseUrl/search',
        'exploreUrl': '玄幻::$baseUrl/search',
        'ruleSearch': {
          'bookList': 'class.item',
          'name': 'a@text',
          'author': 'class.author@text',
          'bookUrl': 'a@href',
        },
        'ruleBookInfo': {'name': 'tag.h1@text', 'author': 'class.author@text'},
        'ruleToc': {
          'chapterList': 'class.list@a',
          'chapterName': 'a@text',
          'chapterUrl': 'a@href',
        },
        'ruleContent': {'content': 'tag.p@text'},
      });
    });

    tearDown(() {
      AppLog.delegate = null;
      // 送不進書源 isolate 時會改在主 isolate 執行並記下來，結果照樣對。
      expect(logs.where((m) => m.contains('送不進書源 isolate')), isEmpty);
    });

    // 錯誤訊息不能被當成正文、存成讀得到的章節。
    test(
      'content whose rule JS fails is a failure, not the error text',
      () async {
        source.ruleContent!.content =
            '@js:java.ajax("$baseUrl/c/2"); throw new Error("正文解析失敗")';
        final book = Book(bookUrl: '$baseUrl/book/1', origin: baseUrl);

        await expectLater(
          BookSourceService().getContent(
            source,
            book,
            BookChapter(
              title: '第一章',
              url: '$baseUrl/c/1',
              bookUrl: book.bookUrl,
            ),
          ),
          throwsA(predicate((Object e) => e.toString().contains('正文解析失敗'))),
        );
      },
      skip: quickJsUnavailableReason(),
    );

    test('content from a rule that fetches through its jsLib', () async {
      source.jsLib = 'function realContent(u) { return java.ajax(u); }';
      source.ruleContent!.content = '@js:realContent("$baseUrl/c/2")';
      final book = Book(bookUrl: '$baseUrl/book/1', origin: baseUrl);

      final content = await BookSourceService().getContent(
        source,
        book,
        BookChapter(title: '第一章', url: '$baseUrl/c/1', bookUrl: book.bookUrl),
      );

      expect(content, contains('第二章的正文'));
    }, skip: quickJsUnavailableReason());

    test('book info, chapter list and content', () async {
      final service = BookSourceService();
      final book = Book(bookUrl: '$baseUrl/book/1', origin: baseUrl);

      final info = await service.getBookInfo(source, book);
      final chapters = await service.getChapterList(source, info);
      final content = await service.getContent(source, info, chapters.first);

      expect((info.name, info.author), ('夜讀', '作者'));
      expect(chapters.map((c) => c.title), ['第一章', '第二章', '第三章']);
      expect(content, contains('第一章的正文'));
    });

    test('searches that stop at the first exact match', () async {
      final found = await BookSourceService().preciseSearch(source, '夜讀', '作者');

      expect(found.map((b) => (b.name, b.author)), [('夜讀', '作者')]);
    });

    // 規則 JS 的請求在網路 isolate 送出；收紀錄的人在書源 isolate 裡（原地
    // 執行的工作自己收）時，接上結果時交給它，不交給外層、也不丟。
    test(
      'rule JS requests reach the in-place work that records them',
      () async {
        expect(await _innerLiveRequestLines('$baseUrl/c/2'), ['$baseUrl/c/2']);
      },
      skip: quickJsUnavailableReason(),
    );

    test('the URLs a task sent come back for source debugging', () async {
      final urls = <String>[];
      await withSourceDebugLog(
        onRequest: urls.add,
        onNote: (_) {},
        body: () => BookSourceService().searchBooks(source, '夜讀'),
      );

      expect(urls, ['$baseUrl/search']);
    });

    // 書單是空的、照詳情頁解析時寫出來（Legado BookList.kt），詳情頁的規則
    // 接著出錯也要寫：紀錄當下送回來，不跟著結果（2026-11-13 示范阅读）。
    test('what the engine notes comes back even when the task fails', () async {
      source.searchUrl = '$baseUrl/empty';
      source.ruleBookInfo!.name = '@js:JSON.parse(result).name';
      final trail = <String>[];

      await expectLater(
        withSourceDebugLog(
          onRequest: (url) => trail.add('請求 $url'),
          onNote: trail.add,
          body: () => BookSourceService().searchBooks(source, '夜讀'),
        ),
        throwsA(anything),
      );

      expect(trail, ['請求 $baseUrl/empty', '└列表為空,按詳情頁解析']);
    }, skip: quickJsUnavailableReason());

    // 規則 JS 自己的請求在網路 isolate 送出（ADR 0034），網址跟著結果回來。
    test('the URLs rule JS sent are listed too', () async {
      source.ruleContent!.content = '@js:java.ajax("$baseUrl/c/2")';
      final book = Book(bookUrl: '$baseUrl/book/1', origin: baseUrl);
      final urls = <String>[];

      await withSourceDebugLog(
        onRequest: urls.add,
        onNote: (_) {},
        body: () => BookSourceService().getContent(
          source,
          book,
          BookChapter(title: '第一章', url: '$baseUrl/c/1', bookUrl: book.bookUrl),
        ),
      );

      expect(urls, ['$baseUrl/c/1', '$baseUrl/c/2']);
    }, skip: quickJsUnavailableReason());

    // 書源校驗在書源 worker 裡記請求；規則 JS 抓的 API 在網路 isolate 送出，
    // 網站回 503 的事要跟著結果回來，校驗才知道要重試（ADR 0034）。
    test(
      'a busy reply to the rule JS comes back from the network isolate',
      () async {
        source.ruleContent!.content = '@js:java.ajax("$baseUrl/flaky")';
        flaky = 0;

        final (lines, transient) = await _contentRequestLogInSourceIsolate(
          source.toJson(),
          '$baseUrl/c/1',
        );

        expect(transient, 1);
        expect(
          lines,
          contains(
            '  ← $baseUrl/flaky 503 text/html; charset=utf-8，4 位元組：busy',
          ),
        );
      },
      skip: quickJsUnavailableReason(),
    );

    // AI 修書源的試抓：規則 JS 抓的網頁在網路 isolate 也照同樣的設定記，
    // 給 AI 的精簡過，完整紀錄留整頁原文（含程式）。
    test('a page the rule JS fetches is digested for the AI and kept whole for '
        'the full log', () async {
      source.ruleContent!.content = '@js:java.ajax("$baseUrl/scripted")';

      final (lines, pages) = await _probeRequestLogInSourceIsolate(
        source.toJson(),
        '$baseUrl/c/1',
      );

      final reply = lines.singleWhere((l) => l.contains('/scripted '));
      expect(reply, contains('第一章的正文'));
      // 給 AI 的拿掉了程式，也不替它判斷這頁是不是轉址頁（交給 AI 讀）；
      // 完整紀錄留著原文。
      expect(reply, isNot(contains('<script')));
      expect(reply, isNot(contains('這頁用程式轉到')));
      expect(
        pages.singleWhere((p) => p.line.contains('/scripted ')).body,
        contains('<script>location="https://ads.example/go"</script>'),
      );
    }, skip: quickJsUnavailableReason());

    test('explore kinds and explore pages', () async {
      final service = BookSourceService();

      final kinds = await service.exploreKinds(
        source.exploreUrl,
        source: source,
      );
      final books = await service.exploreBooks(source, kinds.single.url!);

      expect(kinds.single.title, '玄幻');
      expect(books.map((b) => b.name), ['夜讀']);
    });

    test(
      'what rules write on the book and chapter comes back to the caller',
      () async {
        source.ruleContent!.content =
            'tag.p@text@js:book.putVariable("seen", "正文");'
            'chapter.putVariable("page", "1");result';
        final book = Book(
          bookUrl: '$baseUrl/book/1',
          origin: baseUrl,
          name: '夜讀',
        );
        final chapter = BookChapter(
          title: '第一章',
          url: '$baseUrl/c/1',
          bookUrl: book.bookUrl,
        );

        final content = BookSourceService().getContent(source, book, chapter);
        // 抓的期間畫面執行緒改了規則沒動的欄位，不會被複本的舊值蓋回去。
        book.name = '夜讀（改）';
        expect(await content, contains('第一章的正文'));

        expect(book.getVariable('seen'), '正文');
        expect(chapter.getVariable('page'), '1');
        expect(book.name, '夜讀（改）');
      },
      skip: quickJsUnavailableReason(),
    );

    test('a caller edit made after the work was sent is not undone', () async {
      final book = Book(
        bookUrl: '$baseUrl/book/1',
        origin: baseUrl,
        name: '夜讀',
      );
      final chapter = BookChapter(
        title: '改名',
        url: '$baseUrl/held/rename',
        bookUrl: book.bookUrl,
      );

      final content = BookSourceService().getContent(source, book, chapter);
      book.name = '夜讀（改）';
      // 工作已經送出、正在抓：書源 isolate 的複本是「夜讀（改）」。
      await gate(arrived, 'rename').future;
      book.name = '夜讀（再改）';
      gate(released, 'rename').complete();

      expect(await content, contains('rename 的正文'));
      expect(book.name, '夜讀（再改）');
    });

    test('下載期間書源工作重開，舊的一輪不能取用或結束新的一輪', () async {
      await getIt<BookSourceDao>().upsert(source);
      final url = '$baseUrl/book/resume';
      final chapter = '$baseUrl/c/1';
      await getIt<BookDao>().upsert(
        Book(bookUrl: url, origin: baseUrl, name: '重試', isInBookshelf: true),
      );
      await getIt<ChapterDao>().insertChapters([
        BookChapter(title: '第一章', url: chapter, bookUrl: url, index: 0),
      ]);
      Future<DownloadPlan> freshPlan() async {
        // 兩輪都是各自那條工作重開後的第一本。即使同一本、同一章也要分得開。
        await expectLater(
          _exitSourceIsolate(url),
          throwsA(isA<SourceWorkerExited>()),
        );
        return planDownloadInSourceIsolate(
          DownloadTask(bookUrl: url, bookName: '重試'),
        );
      }

      Future<DownloadChapterResult> fetch(String address, DownloadPlan plan) =>
          downloadChapterInSourceIsolate(
            bookUrl: address,
            run: plan.run,
            chapterUrl: chapter,
            maxAttempts: 1,
          );
      final old = await freshPlan();
      final current = await freshPlan();
      try {
        expect(old.missing.single.url, chapter);
        expect(current.missing.single.url, chapter);
        expect((await fetch(url, old)).success, isFalse);
        await finishDownloadRunInSourceIsolate(url, old.run);
        // 書址送到同一條，也不能靠另一輪的憑據接手或結束這本書。
        final worker = await _isolateNameOn(url);
        String? other;
        for (var i = 0; i < 64; i++) {
          final candidate = '$baseUrl/book/other/$i';
          if (await _isolateNameOn(candidate) == worker) {
            other = candidate;
            break;
          }
        }
        expect(other, isNotNull);
        expect((await fetch(other!, current)).success, isFalse);
        await finishDownloadRunInSourceIsolate(other, current.run);
        final entry = await getIt<ReaderChapterContentDao>().getEntry(
          contentKey: ReaderChapterContentDao.contentKey(
            origin: baseUrl,
            bookUrl: url,
            chapterUrl: chapter,
          ),
        );
        expect(entry, isNull);
        expect((await fetch(url, current)).success, isTrue);
      } finally {
        await finishDownloadRunInSourceIsolate(url, current.run);
      }
      expect((await fetch(url, current)).success, isFalse);
    });

    test('a download keeps what rules write on the book from one chapter to '
        'the next', () async {
      source.ruleContent!.content =
          'tag.p@text@js:if (chapter.title == "第一章") '
          'book.putVariable("token", "yes");'
          'result + " token=" + book.getVariable("token")';
      await getIt<BookSourceDao>().upsert(source);
      final book = Book(
        bookUrl: '$baseUrl/book/download',
        origin: baseUrl,
        name: '下載',
        isInBookshelf: true,
      );
      await getIt<BookDao>().upsert(book);
      final chapters = [
        for (final (i, title) in ['第一章', '第二章'].indexed)
          BookChapter(
            title: title,
            url: '$baseUrl/c/${i + 1}',
            bookUrl: book.bookUrl,
            index: i,
          ),
      ];
      await getIt<ChapterDao>().insertChapters(chapters);

      final plan = await planDownloadInSourceIsolate(
        DownloadTask(bookUrl: book.bookUrl, bookName: book.name),
      );
      // 依序抓：第二章開始時第一章的規則已經寫進書了。
      for (final chapter in plan.missing) {
        final result = await downloadChapterInSourceIsolate(
          bookUrl: book.bookUrl,
          run: plan.run,
          chapterUrl: chapter.url,
          maxAttempts: 1,
        );
        expect(result.success, isTrue, reason: chapter.title);
      }
      await finishDownloadRunInSourceIsolate(book.bookUrl, plan.run);

      final second = await getIt<ReaderChapterContentDao>().getEntry(
        contentKey: ReaderChapterContentDao.contentKey(
          origin: book.origin,
          bookUrl: book.bookUrl,
          chapterUrl: chapters[1].url,
        ),
      );
      expect(second?.content, contains('token=yes'));
    }, skip: quickJsUnavailableReason());

    test(
      'chapters fetched at the same time keep the variables of both',
      () async {
        source.ruleContent!.content =
            'tag.p@text@js:book.putVariable(chapter.title, "done");result';
        final book = Book(bookUrl: '$baseUrl/book/1', origin: baseUrl);
        BookChapter chapterOf(String name) => BookChapter(
          title: name,
          url: '$baseUrl/held/$name',
          bookUrl: book.bookUrl,
        );

        final service = BookSourceService();
        final one = service.getContent(source, book, chapterOf('one'));
        final two = service.getContent(source, book, chapterOf('two'));
        // 兩章都送出後才回：兩份複本都還沒有對方的變數。
        await Future.wait([
          gate(arrived, 'one').future,
          gate(arrived, 'two').future,
        ]);
        gate(released, 'one').complete();
        await one;
        gate(released, 'two').complete();
        await two;

        expect(book.variableMap, {'one': 'done', 'two': 'done'});
      },
      skip: quickJsUnavailableReason(),
    );
  });

  // 和 Legado 的 SharedJsScope、BaseSource 一樣（ADR 0034 的書源 isolate 裡）。
  group('source jsLib and login data like Legado', () {
    test('a jsLib fetched from a url is kept in the cache', () async {
      final url = '$baseUrl/lib.js';
      expect(
        await _evaluateSourceJs('libGreet()', jsLib: '{"lib": "$url"}'),
        '夜讀',
      );
      // 存的時候不等它寫完（網路 isolate 照順序寫）。
      final key = SourceCacheKeys.protect(
        'jsLib_${JsEncodeUtils.md5Encode(url)}',
      );
      String? kept;
      for (var i = 0; i < 50 && kept == null; i++) {
        kept = await CacheManager().get(key);
        if (kept == null) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      }
      expect(kept, contains('libGreet'));
    });

    // 同 Legado `ResponseBody.text`：標頭沒寫字元集時照內容偵測。
    test('a jsLib saved as GBK reads as Chinese', () async {
      expect(
        await _evaluateSourceJs(
          'gbkGreet()',
          jsLib: '{"lib": "$baseUrl/gbk.js?lib=1"}',
        ),
        _gbkGreeting,
      );
    });

    test('a jsLib that cannot be fetched fails the rule and says so', () async {
      await expectLater(
        _evaluateSourceJs(
          'libGreet()',
          jsLib: '{"lib": "$baseUrl/missing.js"}',
        ),
        throwsA(
          isA<Object>().having(
            (error) => '$error',
            'message',
            contains('書源程式庫（jsLib）下載失敗'),
          ),
        ),
      );
    });

    test('login info and login header are null before logging in', () async {
      expect(
        await _evaluateSourceJs(
          'String(JSON.parse(source.getLoginInfo())) + "," + '
          'String(source.getLoginHeader()) + "," + '
          'JSON.stringify(source.getVariable())',
        ),
        'null,null,""',
      );
    });
  });

  // #693：碰到上限只讓這條規則失敗，空出書源 isolate。
  group('rule JavaScript limits', () {
    test(
      'a rule stuck waiting for a site is woken when its time is up',
      () async {
        final watch = Stopwatch()..start();
        expect(
          await _evaluateJsWithLimits(
            'java.ajax("$baseUrl/hang"); "等到了"',
            totalLimit: const Duration(seconds: 1),
          ),
          startsWith('RuleJsResourceLimitException'),
        );
        expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
      },
    );

    test('a rule that keeps waiting fails after too many waits', () async {
      expect(
        await _evaluateJsWithLimits(
          'while (true) { java.ajax("$baseUrl/c/1"); } "停不下來"',
          maxWaits: 3,
        ),
        startsWith('RuleJsResourceLimitException'),
      );
    });

    // java.ajax 把請求失敗改成錯誤文字，碰到上限照丟：停不下 JS 的平台上
    // 規則才不會一直跑下去。
    test('java.ajax does not swallow a limit', () async {
      final before = counted;
      expect(
        await _evaluateJsWithLimits(
          'while (true) { java.ajax("$baseUrl/count"); } "停不下來"',
          maxWaits: 3,
          interruptible: false,
        ),
        startsWith('RuleJsResourceLimitException'),
      );
      expect(counted - before, 3);
    });

    test(
      'running past what the caller waits for: a slow site is a timeout',
      () async {
        expect(
          await _evaluateJsWithLimits(
            'java.ajax("$baseUrl/hang"); "等到了"',
            stage: const Duration(seconds: 1),
          ),
          startsWith('RuleJsStageTimeoutException'),
        );
      },
    );

    test(
      'running past what the caller waits for: a busy program is too long',
      () async {
        final watch = Stopwatch()..start();
        // 外面只等一秒：送進書源 isolate 的工作也一樣（SourceWorker.run）。
        // 工作自己接住了規則的錯誤，這一段照樣以碰到上限失敗。
        await expectLater(
          RuleJsBudget.limitStage(
            const Duration(seconds: 1),
            () => _evaluateJsWithLimits('while (true) {} "停不下來"'),
          ),
          throwsA(
            isA<RuleJsResourceLimitException>().having(
              (e) => e.limit,
              'limit',
              RuleJsLimit.time,
            ),
          ),
        );
        expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
      },
      skip: JsInterruptFlag.supported ? null : '這個平台停不下正在跑的 JS',
    );

    test('java.ajaxAll sends at most 16 requests at a time', () async {
      concurrentPeak = 0;
      final urls = [for (var i = 0; i < 40; i++) '"$baseUrl/concurrent/$i"'];
      expect(
        await _evaluateJs('java.ajaxAll([${urls.join(',')}]).length'),
        '40',
      );
      expect(concurrentPeak, inInclusiveRange(2, 16));
    });

    // iOS 停不下 JS：看門狗換掉整條 worker，卡住的工作以上限失敗，排在同一條
    // 的其他工作改送到補開的那條。
    test('a rule that cannot be stopped loses its source isolate', () async {
      final grace = SourceWorker.watchdogGrace;
      SourceWorker.watchdogGrace = const Duration(milliseconds: 200);
      addTearDown(() => SourceWorker.watchdogGrace = grace);
      final firstName = await _isolateNameOn('watchdog');

      final stuck = _evaluateJsWithLimits(
        'while (true) {} "停不下來"',
        computeLimit: const Duration(milliseconds: 300),
        interruptible: false,
        affinity: 'watchdog',
      );
      // 排在卡住的那條上、還沒開始跑的工作。
      final queued = _isolateNameOn('watchdog');

      await expectLater(
        stuck,
        throwsA(
          isA<RuleJsResourceLimitException>().having(
            (e) => e.limit,
            'limit',
            RuleJsLimit.time,
          ),
        ),
      );
      expect(await queued, firstName);
      expect(await _isolateNameOn('watchdog'), firstName);
    });

    // 看門狗看的當下規則剛好跑完：不能當成早就過了時間、換掉好好的 worker。
    test(
      'a rule that ends while the watchdog looks keeps its source isolate',
      () async {
        final interval = SourceWorker.watchdogInterval;
        SourceWorker.watchdogInterval = const Duration(milliseconds: 1);
        addTearDown(() => SourceWorker.watchdogInterval = interval);
        final worker = await SourceWorker.spawn(
          debugName: 'BriefRules',
          withDictionaries: false,
          database: Future.value(databaseIsolate),
        );
        addTearDown(() => worker.kill(StateError('測試結束')));

        expect(await worker.run(_briefRules()), isTrue);
      },
    );

    test('work sent to a closed channel fails at once', () async {
      final port = ReceivePort();
      addTearDown(port.close);
      final channel = IsolateChannel(
        port.sendPort,
        onRequest: (_) async => null,
        onNotice: (_) {},
      )..close(const SourceWorkerExited('已結束'));
      await expectLater(
        channel.request('還有人嗎'),
        throwsA(isA<SourceWorkerExited>()),
      );
    });

    test('a source isolate that ends is replaced', () async {
      await expectLater(_exitSourceIsolate('respawn'), throwsA(anything));
      expect(await _isolateNameOn('respawn'), startsWith('SourceIsolate '));
    });
  }, skip: quickJsUnavailableReason());
}

class _Collect implements SearchModelCallback {
  final List<SearchBook> published = [];
  final List<SearchFailure> failures = [];

  @override
  void onSearchSuccess(List<SearchBook> searchBooks) => published
    ..clear()
    ..addAll(searchBooks);

  @override
  void onSearchFailure(SearchFailure failure) => failures.add(failure);

  @override
  void onSearchStart() {}

  @override
  void onSearchFinish({required bool isEmpty}) {}

  @override
  void onSearchProgress({
    required List<String> waitingSources,
    required int completed,
    required int total,
    required int failed,
  }) {}
}

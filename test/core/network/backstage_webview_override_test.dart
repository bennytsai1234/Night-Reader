import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/network/backstage_webview.dart';
import 'package:night_reader/core/network/cloudflare.dart';
import 'package:night_reader/core/network/local_network.dart';
import 'package:night_reader/core/network/webview_cloudflare_solver.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

/// 背景網頁等網頁跳到某個網址（`java.webViewGetOverrideUrl`、網址選項的
/// `overrideUrlRegex`）：同 Legado 的 `SnifferWebClient`，網頁載完只跑書源給
/// 的 JS，不交回網頁內容；等到符合的跳轉（或逾時）才結束。
void main() {
  late _RecordingWebView webView;

  setUp(() {
    webView = _RecordingWebView();
    WebViewPlatform.instance = webView;
    // 測試的網站都當成外面的網站（背景網頁開之前先查網址的位址）。
    lookupHost = (_) async => [InternetAddress('93.184.216.34')];
  });
  tearDown(() => lookupHost = InternetAddress.lookup);

  testWidgets('a redirect that comes two seconds after the page loads is '
      'still caught', (tester) async {
    Map<String, dynamic>? result;
    unawaited(
      BackstageWebView(
        url: 'https://site.test/play',
        overrideUrlRegex: r'.*\.mp3',
      ).getStrResponse().then((value) => result = value),
    );
    await tester.pump();

    webView.pageFinished('https://site.test/play');
    await tester.pump(const Duration(milliseconds: 1500));
    expect(result, isNull, reason: '網頁載完不交回整頁');

    await tester.pump(const Duration(milliseconds: 500));
    webView.navigate('https://cdn.test/1.mp3');
    await tester.pump();
    expect(result?['body'], 'https://cdn.test/1.mp3');
  });

  testWidgets('the source script runs, and a partial match or a frame does '
      'not end the wait', (tester) async {
    Map<String, dynamic>? result;
    unawaited(
      BackstageWebView(
        url: 'https://site.test/play',
        overrideUrlRegex: r'https://cdn\.test/.*\.mp3',
        javaScript: 'play()',
      ).getStrResponse().then((value) => result = value),
    );
    await tester.pump();

    webView.pageFinished('https://site.test/play');
    await tester.pump(const Duration(milliseconds: 1100));
    expect(webView.ran, ['play()']);

    // 同 Legado 的 matches：整段網址都要符合。
    webView.navigate('https://site.test/go?to=https://cdn.test/1.mp3');
    // iframe 裡的跳轉不算。
    webView.navigate('https://cdn.test/ad.mp3', mainFrame: false);
    await tester.pump();
    expect(result, isNull);

    webView.navigate('https://cdn.test/1.mp3');
    await tester.pump();
    expect(result?['body'], 'https://cdn.test/1.mp3');
  });

  testWidgets('with a resource pattern too, an address in the page is taken '
      'as before', (tester) async {
    webView.page = '<audio src="https://cdn.test/2.m3u8"></audio>';
    Map<String, dynamic>? result;
    unawaited(
      BackstageWebView(
        url: 'https://site.test/play',
        overrideUrlRegex: r'.*\.mp3',
        sourceRegex: r'https://cdn\.test/[^"]+\.m3u8',
      ).getStrResponse().then((value) => result = value),
    );
    await tester.pump();

    webView.pageFinished('https://site.test/play');
    await tester.pump(const Duration(milliseconds: 1100));
    expect(result?['body'], 'https://cdn.test/2.m3u8');
  });

  testWidgets('without a redirect pattern the page content is returned as '
      'before', (tester) async {
    Map<String, dynamic>? result;
    unawaited(
      BackstageWebView(url: 'https://site.test/book')
          .getStrResponse()
          .then((value) => result = value),
    );
    await tester.pump();

    webView.pageFinished('https://site.test/book');
    await tester.pump(const Duration(milliseconds: 1100));
    expect(result?['body'], '<html>內容</html>');
  });

  // 標頭名稱不分大小寫，同不開網頁的請求；沒寫就用手機瀏覽器自己的（ADR
  // 0072）。
  testWidgets('the page is opened with the identity the source writes', (
    tester,
  ) async {
    const url = 'https://site.test/';
    for (final (headers, expected) in [
      (null, <String>[]),
      ({'user-agent': 'Written/1'}, ['Written/1']),
    ]) {
      webView.userAgents.clear();
      final page = BackstageWebView(
        url: url,
        headerMap: headers,
      ).getStrResponse();
      await tester.pump();
      webView.pageFinished(url);
      await tester.pump(const Duration(milliseconds: 1100));
      await page;
      expect(webView.userAgents, expected);
    }
  });

  // R7：sourceRegex 等網頁真的載入、整段符合的資源網址（Legado
  // onLoadResource）；WebView 套件收不到這個事件，改讀 Resource Timing。
  testWidgets('a resource the page loads later is waited for, and the source '
      'script runs once', (tester) async {
    Map<String, dynamic>? result;
    unawaited(
      BackstageWebView(
        url: 'https://site.test/read',
        sourceRegex: r'https://api\.test/chapter\?.*',
        javaScript: 'load()',
      ).getStrResponse().then((value) => result = value),
    );
    await tester.pump();

    webView.pageFinished('https://site.test/read');
    await tester.pump(const Duration(milliseconds: 1100));
    expect(result, isNull, reason: '還沒載入就不交回網頁內容');

    await tester.pump(const Duration(seconds: 2));
    webView.resources = [
      'https://cdn.test/app.js',
      'https://api.test/chapter?id=1',
    ];
    await tester.pump(const Duration(seconds: 2));
    expect(result?['body'], 'https://api.test/chapter?id=1');
    expect(webView.evaluated.where((js) => js == 'load()'), hasLength(1));
  });

  testWidgets('waiting for a redirect, a matching resource that loads later '
      'ends the wait too', (tester) async {
    Map<String, dynamic>? result;
    unawaited(
      BackstageWebView(
        url: 'https://site.test/play',
        overrideUrlRegex: r'.*\.mp3',
        sourceRegex: r'.*\.m3u8.*',
      ).getStrResponse().then((value) => result = value),
    );
    await tester.pump();

    webView.pageFinished('https://site.test/play');
    await tester.pump(const Duration(milliseconds: 1100));
    expect(result, isNull);

    webView.resources = ['https://cdn.test/a.m3u8?t=1'];
    await tester.pump(const Duration(seconds: 2));
    expect(result?['body'], 'https://cdn.test/a.m3u8?t=1');
  });

  testWidgets('an address written in the page is taken at once, as before', (
    tester,
  ) async {
    webView.page = '<video src="https://cdn.test/v.m3u8"></video>';
    Map<String, dynamic>? result;
    unawaited(
      BackstageWebView(
        url: 'https://site.test/watch',
        sourceRegex: r'https://cdn\.test/[^"]+\.m3u8',
      ).getStrResponse().then((value) => result = value),
    );
    await tester.pump();

    webView.pageFinished('https://site.test/watch');
    await tester.pump(const Duration(milliseconds: 1100));
    expect(result?['body'], 'https://cdn.test/v.m3u8');
  });

  testWidgets('when nothing matches, the page is returned at the end', (
    tester,
  ) async {
    Map<String, dynamic>? result;
    unawaited(
      BackstageWebView(
        url: 'https://site.test/watch',
        sourceRegex: r'.*\.m3u8',
      ).getStrResponse().then((value) => result = value),
    );
    await tester.pump();

    webView.pageFinished('https://site.test/watch');
    await tester.pump(const Duration(seconds: 10));
    expect(result, isNull, reason: '等的途中不交回');

    await tester.pump(const Duration(seconds: 25));
    expect(result?['body'], '<html>內容</html>');
  });

  // ADR 0089：書源在背景開的網頁不開本機與區域網路的網址。
  group('a source on the internet', () {
    setUp(
      () => lookupHost = (host) async => [
        InternetAddress(host == 'home.test' ? '192.168.1.20' : '93.184.216.34'),
      ],
    );

    testWidgets('cannot open a background page at home', (tester) async {
      Object? error;
      unawaited(
        BackstageWebView(
          url: 'http://[::ffff:127.0.0.1]/admin',
          netPolicy: SourceNetPolicy.publicOnly,
        ).getStrResponse().catchError((Object e) {
          error = e;
          return <String, dynamic>{};
        }),
      );
      await tester.pump();
      expect(error, isA<LocalNetworkBlockedException>());
      expect(webView.loaded, isEmpty, reason: '網頁沒開');
    });

    testWidgets('is stopped when its page goes to the home network, frames '
        'included', (tester) async {
      Object? error;
      unawaited(
        BackstageWebView(
          url: 'https://site.test/play',
          netPolicy: SourceNetPolicy.publicOnly,
        ).getStrResponse().catchError((Object e) {
          error = e;
          return <String, dynamic>{};
        }),
      );
      await tester.pump();
      expect(webView.loaded, ['https://site.test/play']);

      expect(
        await webView.navigate('http://home.test/ad', mainFrame: false),
        NavigationDecision.prevent,
      );
      expect(error, isNull, reason: '框架擋掉就好，網頁照常');
      expect(
        await webView.navigate('http://home.test/router'),
        NavigationDecision.prevent,
      );
      await tester.pump();
      expect(error, isA<LocalNetworkBlockedException>());
    });

    testWidgets('does not pass a Cloudflare check that leads home', (
      tester,
    ) async {
      final solver = WebViewCloudflareSolver();
      ClearanceResult? atHome;
      unawaited(
        solver
            .solve(
              Uri.parse('http://10.0.0.1/'),
              SourceNetPolicy.publicOnly,
              'A',
            )
            .then((r) => atHome = r),
      );
      await tester.pump();
      expect(atHome?.outcome, ClearanceOutcome.failed);
      expect(webView.loaded, isEmpty, reason: '檢查頁沒開');

      ClearanceResult? redirected;
      unawaited(
        solver
            .solve(
              Uri.parse('https://site.test/'),
              SourceNetPolicy.publicOnly,
              'A',
            )
            .then((r) => redirected = r),
      );
      await tester.pump();
      expect(webView.loaded, ['https://site.test/']);
      expect(webView.userAgents, ['A'], reason: '用請求送的標識通過檢查');
      expect(
        await webView.navigate('http://home.test/'),
        NavigationDecision.prevent,
      );
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(redirected?.outcome, ClearanceOutcome.failed);
      expect(webView.html, ['<html></html>'], reason: '用完換成空白頁，網頁的程式停下');
    });
  });

  testWidgets('a redirect cancels the previous page script', (tester) async {
    final response = BackstageWebView(
      url: 'https://site.test/a',
      sourceRegex: r'https://site.test/audio',
      javaScript: 'load()',
    ).getStrResponse();
    await tester.pump();
    webView.pageFinished('https://site.test/a');
    await tester.pump(const Duration(milliseconds: 500));
    webView.pageFinished('https://site.test/b');
    await tester.pump(const Duration(seconds: 1));
    webView.resources = ['https://site.test/audio'];
    await tester.pump(const Duration(seconds: 1));
    expect(webView.evaluated, ['load()']);
    expect((await response)['url'], 'https://site.test/b');
  });

  testWidgets('a stuck platform load still times out', (tester) async {
    webView.pendingLoad = Completer<void>();
    Object? error;
    unawaited(
      BackstageWebView(url: 'https://site.test/a')
          .getStrResponse()
          .catchError((Object e) {
            error = e;
            return <String, dynamic>{};
          }),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 60));
    expect(error.toString(), contains('WebView timeout'));
    webView.pendingLoad!.complete();
    await tester.pump();
  });

  testWidgets('a source at home opens pages at home', (tester) async {
    final timeout = expectLater(
      BackstageWebView(
        url: 'http://192.168.1.20/play',
        netPolicy: SourceNetPolicy.anyNetwork,
      ).getStrResponse(),
      throwsA(predicate((e) => e.toString().contains('WebView timeout'))),
    );
    await tester.pump();
    expect(webView.loaded, ['http://192.168.1.20/play']);
    expect(
      await webView.navigate('http://192.168.1.20/next'),
      NavigationDecision.navigate,
    );
    await tester.pump(const Duration(seconds: 60));
    await timeout;
  });
}

/// 記下網頁載完、跳轉的回呼，測試自己觸發；執行 JS 回一份固定的網頁。
class _RecordingWebView extends WebViewPlatform {
  PageEventCallback? _onPageFinished;
  NavigationRequestCallback? _onNavigationRequest;

  void pageFinished(String url) => _onPageFinished?.call(url);

  /// 書源給的 JS（[BackstageWebView.javaScript]）跑過的。
  final List<String> ran = [];

  /// 網頁內容（`outerHTML`）。
  String page = '<html>內容</html>';

  /// 網頁載入過的資源網址（Resource Timing）。
  List<String> resources = [];

  /// 交回結果的 JS（`runJavaScriptReturningResult`）跑過的，不含讀資源清單。
  final List<String> evaluated = [];

  /// 網頁要跳去 [url]，傳回 App 准不准。
  FutureOr<NavigationDecision>? navigate(String url, {bool mainFrame = true}) =>
      _onNavigationRequest?.call(
        NavigationRequest(url: url, isMainFrame: mainFrame),
      );

  /// 網頁開過的網址（`loadRequest`）。
  final List<String> loaded = [];

  /// 開網頁前設的瀏覽器標識。
  final List<String?> userAgents = [];

  /// 直接給內容開的網頁（`loadHtmlString`）。
  final List<String> html = [];
  Completer<void>? pendingLoad;

  @override
  PlatformWebViewController createPlatformWebViewController(
    PlatformWebViewControllerCreationParams params,
  ) => _Controller(params, this);

  @override
  PlatformNavigationDelegate createPlatformNavigationDelegate(
    PlatformNavigationDelegateCreationParams params,
  ) => _Delegate(params, this);

  @override
  PlatformWebViewWidget createPlatformWebViewWidget(
    PlatformWebViewWidgetCreationParams params,
  ) => throw StateError('背景請求不應建立畫面元件');
}

class _Controller extends PlatformWebViewController {
  _Controller(super.params, this._web) : super.implementation();

  final _RecordingWebView _web;

  @override
  Future<void> loadRequest(LoadRequestParams params) async {
    _web.loaded.add('${params.uri}');
    await _web.pendingLoad?.future;
  }

  @override
  Future<void> loadHtmlString(String html, {String? baseUrl}) async =>
      _web.html.add(html);

  @override
  Future<void> setJavaScriptMode(JavaScriptMode javaScriptMode) async {}

  @override
  Future<void> setBackgroundColor(Color color) async {}

  @override
  Future<void> setUserAgent(String? userAgent) async =>
      _web.userAgents.add(userAgent);

  @override
  Future<void> setPlatformNavigationDelegate(
    PlatformNavigationDelegate handler,
  ) async {}

  @override
  Future<void> runJavaScript(String javaScript) async =>
      _web.ran.add(javaScript);

  @override
  Future<Object> runJavaScriptReturningResult(String javaScript) async {
    // 真的 WebView 把字串結果編成 JSON 字串交回。
    if (javaScript.contains('getEntriesByType')) {
      return jsonEncode(jsonEncode(_web.resources));
    }
    _web.evaluated.add(javaScript);
    if (javaScript == 'load()') return 'null';
    return jsonEncode(_web.page);
  }
}

class _Delegate extends PlatformNavigationDelegate {
  _Delegate(super.params, this._web) : super.implementation();

  final _RecordingWebView _web;

  @override
  Future<void> setOnPageFinished(PageEventCallback onPageFinished) async =>
      _web._onPageFinished = onPageFinished;

  @override
  Future<void> setOnNavigationRequest(
    NavigationRequestCallback onNavigationRequest,
  ) async => _web._onNavigationRequest = onNavigationRequest;

  @override
  Future<void> setOnPageStarted(PageEventCallback onPageStarted) async {}

  @override
  Future<void> setOnHttpError(HttpResponseErrorCallback onHttpError) async {}

  @override
  Future<void> setOnProgress(ProgressCallback onProgress) async {}

  @override
  Future<void> setOnWebResourceError(
    WebResourceErrorCallback onWebResourceError,
  ) async {}

  @override
  Future<void> setOnUrlChange(UrlChangeCallback onUrlChange) async {}

  @override
  Future<void> setOnHttpAuthRequest(
    HttpAuthRequestCallback onHttpAuthRequest,
  ) async {}

  @override
  Future<void> setOnSSlAuthError(SslAuthErrorCallback onSslAuthError) async {}
}

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';
import 'package:webview_flutter_wkwebview/webview_flutter_wkwebview.dart';

import 'package:html_unescape/html_unescape.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/network/cookie_store.dart';
import 'package:night_reader/core/network/local_network.dart';
import 'package:night_reader/core/network/request_log.dart';
import 'package:night_reader/core/network/source_webview_guard.dart';
import 'package:night_reader/core/network/webview_js_result.dart';
import 'package:night_reader/core/network/webview_cloudflare_solver.dart';

class BackstageWebView {
  final String? url;
  final String? html;
  final String? javaScript;
  final String? sourceRegex;
  final String? overrideUrlRegex;
  final Map<String, String>? headerMap;
  final int delayTime;

  /// 書源的 key（[BookSource.getKey]）：網頁每載完一頁，就把那一頁的 Cookie
  /// 存進這個書源（同 Legado `BackstageWebView` 的 `tag`），之後不開網頁的
  /// 請求帶得到網頁程式寫下的 Cookie。null 是不存。
  final String? tag;

  /// 這個網頁屬於的書源能不能連區域網路（ADR 0089）：一開始的網址、主頁框
  /// 的跳轉與轉址照它擋。跟著這個物件送到主 isolate。
  final SourceNetPolicy netPolicy;

  /// 設定後改由它載入：WebView 只能在主 isolate 用，書源 isolate 把這個
  /// 請求（只有網址、HTML 與規則這些資料）交給主 isolate 執行
  /// （ADR 0028）。
  static Future<Map<String, dynamic>> Function(BackstageWebView request)?
  delegate;

  BackstageWebView({
    this.url,
    this.html,
    this.javaScript,
    this.sourceRegex,
    this.overrideUrlRegex,
    this.headerMap,
    this.delayTime = 0,
    this.tag,
    SourceNetPolicy? netPolicy,
  }) : netPolicy =
           netPolicy ?? SourceNetPolicy.current ?? SourceNetPolicy.publicOnly;

  /// 跳轉的網址 [url] 整段符合 [overrideUrlRegex]（同 Legado 的 `matches`）。
  @visibleForTesting
  static bool overrideUrlMatches(String url, String overrideUrlRegex) =>
      RegExp('^(?:$overrideUrlRegex)\$').hasMatch(url);

  /// 網頁載入過的資源網址裡第一個整段符合 [sourceRegex] 的（同 Legado
  /// `onLoadResource` 的 `resUrl.matches(sourceRegex)`）；沒有是 null。
  @visibleForTesting
  static String? resourceMatching(List<String> loaded, String sourceRegex) {
    final pattern = RegExp('^(?:$sourceRegex)\$');
    for (final resource in loaded) {
      if (pattern.hasMatch(resource)) return resource;
    }
    return null;
  }

  /// 網頁載入過的資源網址（瀏覽器的 Resource Timing：圖、程式、XHR、
  /// fetch）。WebView 套件收不到 Legado 用的 `onLoadResource`，改讀這份。
  /// 順便把紀錄的上限加大（瀏覽器預設 250 筆，滿了之後新的資源不再記）。
  static const _loadedResourcesJs =
      '(performance.setResourceTimingBufferSize && '
      'performance.setResourceTimingBufferSize(5000), '
      'JSON.stringify(performance.getEntriesByType("resource")'
      '.map(function (e) { return e.name; })))';

  /// [controller] 的網頁載入過、整段符合 [sourceRegex] 的資源網址；還沒有或
  /// 讀不到（網頁還在換頁）是 null。
  static Future<String?> _loadedResource(
    WebViewController controller,
    String sourceRegex,
  ) async {
    try {
      final loaded = await controller.runJavaScriptReturningResult(
        _loadedResourcesJs,
      );
      final urls = jsonDecode(webViewJsResult(loaded));
      if (urls is! List) return null;
      return resourceMatching([
        for (final u in urls) u.toString(),
      ], sourceRegex);
    } catch (_) {
      return null;
    }
  }

  /// [sourceRegex] 在網頁內容裡找到的資源網址，有分組時取第一組；沒找到是
  /// null。等網頁載入的資源（[_loadedResource]）之外的另一條路：網址寫在
  /// HTML 屬性裡，實體（`&amp;`）解開才是真的網址。
  @visibleForTesting
  static String? sourceIn(String content, String sourceRegex) {
    final page = HtmlUnescape().convert(content);
    final match = RegExp(sourceRegex).firstMatch(page);
    if (match == null) return null;
    return match.groupCount > 0
        ? (match.group(1) ?? match.group(0) ?? '')
        : (match.group(0) ?? '');
  }

  /// 瀏覽器裡 [pageUrl] 那一頁的 Cookie 存進書源 [tag]（同 Legado：整份換成
  /// 瀏覽器那一份，`CookieStore.setCookie`）。[read] 是測試換掉讀瀏覽器 Cookie
  /// 的那一步。
  @visibleForTesting
  static Future<void> saveCookies(
    String tag,
    String pageUrl, {
    Future<String?> Function(Uri uri) read = WebViewNative.cookies,
  }) async {
    try {
      final uri = Uri.tryParse(pageUrl);
      if (uri == null || !uri.hasScheme || uri.host.isEmpty) return;
      final cookie = await read(uri);
      if (cookie == null || cookie.isEmpty) return;
      await CookieStore().setCookie(tag, cookie);
    } catch (error) {
      // 只記錯誤的種類：資料庫的錯誤訊息會帶出寫入的 Cookie 值。
      AppLog.w('存背景網頁的 Cookie 失敗: ${error.runtimeType}');
    }
  }

  Future<Map<String, dynamic>> getStrResponse() async {
    // 給了 HTML 時網址只當基準網址，沒有載入。
    if ((html ?? '').isEmpty && (url ?? '').isNotEmpty) {
      // AI 試跑時讀過登入資料，就不能開原本沒用到的網站（ADR 0054）。
      netPolicy.checkCredentialLeak(url!);
      if (Uri.tryParse(url!) case final uri?) recordRequestUrl('GET', uri);
    }
    final result = await _render();
    recordRenderedPage(result['url'] as String? ?? url, result['body']);
    return result;
  }

  Future<Map<String, dynamic>> _render() async {
    final delegate = BackstageWebView.delegate;
    if (delegate != null) return delegate(this);
    final completer = Completer<Map<String, dynamic>>();

    // Setup WebViewController
    late final PlatformWebViewControllerCreationParams params;
    if (WebViewPlatform.instance is WebKitWebViewPlatform) {
      params = WebKitWebViewControllerCreationParams(
        allowsInlineMediaPlayback: true,
        mediaTypesRequiringUserAction: const <PlaybackMediaTypes>{},
      );
    } else {
      params = const PlatformWebViewControllerCreationParams();
    }

    final controller = WebViewController.fromPlatformCreationParams(params);

    await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
    unawaited(WebViewNative.refreshUserAgent());
    await controller.setBackgroundColor(const Color(0x00000000));

    if (headerMap != null && headerMap!.containsKey('User-Agent')) {
      await controller.setUserAgent(headerMap!['User-Agent']);
    }

    await blockLocalFiles(controller);
    // Android specific settings
    if (controller.platform is AndroidWebViewController) {
      await AndroidWebViewController.enableDebugging(false);
      await (controller.platform as AndroidWebViewController)
          .setMediaPlaybackRequiresUserGesture(false);
    }

    Timer? poll;
    var page = 0;
    void cancelPage() {
      page++;
      poll?.cancel();
    }

    Timer? deadline;

    void release() {
      poll?.cancel();
      deadline?.cancel();
      controller.loadHtmlString('<html></html>').ignore();
    }

    void finish(Map<String, dynamic> result) {
      if (completer.isCompleted) return;
      completer.complete(result);
      release();
    }

    void finishError(Object error) {
      if (completer.isCompleted) return;
      completer.completeError(error);
      release();
    }

    await controller.setNavigationDelegate(
      NavigationDelegate(
        // 書源網站的憑證不驗（同書源的連線，見 sourceHttpClient）。
        onSslAuthError: (error) => error.proceed(),
        onPageStarted: (_) => cancelPage(),
        onPageFinished: (String currentUrl) {
          if (completer.isCompleted) return;
          // AI 試跑時原本沒用到的網站的 Cookie 不存（ADR 0054）。
          if (tag case final key?
              when netPolicy.sendsCredentialsTo(currentUrl) &&
                  netPolicy.sendsCredentialsTo(key)) {
            unawaited(saveCookies(key, currentUrl));
          }
          cancelPage();
          final id = page;
          bool stale() => completer.isCompleted || id != page;
          void checkPage() async {
            var retryCount = 0;
            // 等網頁跳到某個網址的（[overrideUrlRegex]）：同 Legado 的
            // SnifferWebClient，網頁載完只跑書源給的 JS，不交回網頁內容，
            // 等到符合的跳轉（[onNavigationRequest]）或逾時才結束。跳轉常在
            // 網頁跑了一陣子之後才發生（例如播放頁幾秒後才導向音訊）。
            // 同時有 [sourceRegex] 的，也等網頁載入符合的資源（Legado 兩條路
            // 都在 SnifferWebClient 裡、先到先得），並在網頁內容裡找（夜讀
            // 另外的一條路），先到的為準。
            final regex = sourceRegex;
            final waitsForResource = regex != null && regex.isNotEmpty;
            if (overrideUrlRegex?.isNotEmpty ?? false) {
              final js = javaScript;
              if (js != null && js.isNotEmpty) {
                unawaited(controller.runJavaScript(js).catchError((_) {}));
              }
              if (waitsForResource) {
                try {
                  final content = webViewJsResult(
                    await controller.runJavaScriptReturningResult(
                      'document.documentElement.outerHTML',
                    ),
                  );
                  if (stale()) return;
                  if (sourceIn(content, regex) case final source?) {
                    finish({'body': source, 'url': currentUrl, 'code': 200});
                  }
                } catch (_) {
                  // 網頁還在換頁、讀不到內容：照樣等跳轉。
                }
                void pollResources() async {
                  if (stale()) return;
                  if (await _loadedResource(controller, regex)
                      case final found?) {
                    if (stale()) return;
                    finish({'body': found, 'url': currentUrl, 'code': 200});
                    return;
                  }
                  if (stale()) return;
                  poll = Timer(const Duration(seconds: 1), pollResources);
                }

                pollResources();
              }
              return;
            }

            final jsToRun = javaScript?.isNotEmpty == true
                ? javaScript!
                : 'document.documentElement.outerHTML';

            // 等資源時書源的 JS 只跑一次（它可能點按鈕、捲頁），之後每一輪讀
            // 資源清單與網頁內容；這是書源 JS 跑出來的內容，等到最後都沒等到
            // 時交回。
            String? pageContent;
            var scriptAttempted = false;
            // 最近一次跑 JS 的錯誤，逾時的時候一起說出來。
            Object? scriptError;

            void evaluateAndCheck() async {
              if (stale()) return;
              try {
                // 同 Legado：等網頁載入整段符合 sourceRegex 的資源，回應的
                // 內容就是那個網址。
                if (waitsForResource) {
                  if (await _loadedResource(controller, regex)
                      case final found?) {
                    if (stale()) return;
                    finish({'body': found, 'url': currentUrl, 'code': 200});
                    return;
                  }
                }
                if (stale()) return;
                // 點擊、捲動可能沒有回傳值，不能用結果判斷是否已經執行。
                final firstRun = !waitsForResource || !scriptAttempted;
                scriptAttempted = true;
                final result = await controller.runJavaScriptReturningResult(
                  firstRun ? jsToRun : 'document.documentElement.outerHTML',
                );
                scriptError = null;
                if (stale()) return;
                if (result.toString().isNotEmpty &&
                    result.toString() != 'null') {
                  final content = webViewJsResult(result);
                  if (!waitsForResource) {
                    finish({'body': content, 'url': currentUrl, 'code': 200});
                    return;
                  }
                  pageContent ??= content;
                  // 網址寫在網頁內容裡的（夜讀另外的一條路），找到就交回。
                  if (sourceIn(content, regex) case final source?) {
                    finish({'body': source, 'url': currentUrl, 'code': 200});
                    return;
                  }
                }
                // 優先交回腳本結果，腳本沒回傳時用後續讀到的第一份網頁。
                if (waitsForResource &&
                    pageContent != null &&
                    retryCount > 30) {
                  finish({'body': pageContent, 'url': currentUrl, 'code': 200});
                  return;
                }
              } catch (e) {
                // 網頁可能還沒準備好，下一輪再試。
                scriptError = e;
              }

              if (stale()) return;
              if (retryCount > 30) {
                finishError(
                  Exception(
                    scriptError == null
                        ? 'JS execution timeout'
                        : 'JS execution timeout: $scriptError',
                  ),
                );
                return;
              }
              retryCount++;
              poll = Timer(
                const Duration(milliseconds: 1000),
                evaluateAndCheck,
              );
            }

            evaluateAndCheck();
          }

          poll = Timer(Duration(milliseconds: 1000 + delayTime), checkPage);
        },
        onNavigationRequest: (NavigationRequest request) async {
          // 同 Legado `shouldOverrideUrlLoading` 的 `matches`：整段網址都要
          // 符合；只看主畫面的跳轉（Android 的外掛本來就只回報主畫面）。
          final pattern = overrideUrlRegex;
          if (pattern != null && pattern.isNotEmpty && request.isMainFrame) {
            if (overrideUrlMatches(request.url, pattern)) {
              finish({'body': request.url, 'url': request.url, 'code': 200});
              return NavigationDecision.prevent;
            }
          }
          // 不是網站的網址（ADR 0088）、不准連的區域網路（ADR 0089）不開；
          // 主畫面被帶去區域網路時直接說原因，不等到逾時。
          final blocked = await backgroundPageBlocked(
            request.url,
            policy: netPolicy,
            isMainFrame: request.isMainFrame,
          );
          if (blocked == null) return NavigationDecision.navigate;
          if (request.isMainFrame && blocked is LocalNetworkBlockedException) {
            finishError(blocked);
          }
          return NavigationDecision.prevent;
        },
      ),
    );

    Future<void> load() async {
      try {
        if (html != null && html!.isNotEmpty) {
          if (url == null || !isWebPageUrl(url!)) {
            await controller.loadHtmlString(html!);
          } else if (await backgroundPageBlocked(url!, policy: netPolicy)
              case final blocked?) {
            finishError(blocked);
          } else if (!completer.isCompleted) {
            await controller.loadHtmlString(html!, baseUrl: url);
          }
        } else if (url != null) {
          if (await backgroundPageBlocked(url!, policy: netPolicy)
              case final blocked?) {
            finishError(blocked);
          } else {
            if (completer.isCompleted) return;
            await controller.loadRequest(
              Uri.parse(url!),
              headers: headerMap ?? {},
            );
          }
        } else {
          finishError(Exception('No URL or HTML provided'));
        }
      } catch (e) {
        finishError(e);
      }
    }

    if (!completer.isCompleted) {
      deadline = Timer(const Duration(seconds: 60), () {
        finishError(Exception('WebView timeout (60s)'));
      });
      unawaited(load());
    }

    return completer.future;
  }
}

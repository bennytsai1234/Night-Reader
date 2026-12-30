import 'dart:async';

import 'package:flutter/material.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/network/cookie_store.dart';
import 'package:night_reader/core/network/source_webview_guard.dart';
import 'package:night_reader/core/source/source_interaction.dart';
import 'package:night_reader/core/network/webview_cloudflare_solver.dart';
import 'package:night_reader/core/network/webview_js_result.dart';
import 'package:night_reader/core/utils/network_utils.dart';
import 'package:night_reader/features/about/external_url_launcher.dart';
import 'package:night_reader/shared/navigation/transition_settled.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:webview_flutter/webview_flutter.dart';

/// 閱讀器的「前往驗證」：開書源 [sourceUrl] 要使用者操作的那一頁
/// [request]（ADR 0038），使用者離開、返回動畫播完才回來，呼叫端接著重抓。
/// 去過之後就不再記著這一頁，重抓又要驗證時記新的。
Future<void> openSourceVerification(
  BuildContext context, {
  required String sourceUrl,
  required String sourceName,
  required SourceBrowseRequest request,
}) async {
  SourceInteraction.forgetVerification(sourceUrl);
  await Navigator.of(context).push<String>(
    SourceBrowserPage.route(
      sourceUrl: sourceUrl,
      url: request.url,
      title: request.title.isEmpty ? sourceName : request.title,
      headers: request.headers,
    ),
  );
  if (context.mounted) await TransitionSettled.uncovered(context);
}

/// 書源登入用的瀏覽器：沒有表單的書源在這裡登入（網頁登入），書源程式要
/// 使用者在網頁上操作（`java.startBrowser`、`startBrowserAwait`）、閱讀器的
/// 「前往驗證」也開這一頁。
///
/// 每載完一頁，就把書源網站與這一頁在瀏覽器裡的 Cookie 存給夜讀，同
/// Legado；離開時再存一次，不論按的是完成還是返回，都不會白登入。右上角
/// 打勾是完成，傳回網頁內容（書源程式等的就是它）；沒按完成就離開傳回
/// null。系統返回鍵先在網頁裡回上一頁，頁首的返回鈕才是離開。
class SourceBrowserPage extends StatefulWidget {
  const SourceBrowserPage({
    super.key,
    required this.sourceUrl,
    required this.url,
    required this.title,
    this.headers = const {},
  });

  /// 開這一頁一律用這個路由：網頁是系統元件，換頁縮放時不能把整頁先畫成一
  /// 張再縮。
  static MaterialPageRoute<String> route({
    required String sourceUrl,
    required String url,
    required String title,
    Map<String, String> headers = const {},
  }) => MaterialPageRoute(
    allowSnapshotting: false,
    builder: (_) => SourceBrowserPage(
      sourceUrl: sourceUrl,
      url: url,
      title: title,
      headers: headers,
    ),
  );

  /// 書源的網址：Cookie 存在這個網站名下。
  final String sourceUrl;
  final String url;
  final String title;

  /// 書源的標頭（含登入標頭）；`User-Agent` 換成瀏覽器的標識，網站才認得
  /// 是同一個裝置。
  final Map<String, String> headers;

  @override
  State<SourceBrowserPage> createState() => _SourceBrowserPageState();
}

class _SourceBrowserPageState extends State<SourceBrowserPage> {
  late final WebViewController _controller;

  /// 載入進度（0–1）；載完是 null，不畫進度線。
  final ValueNotifier<double?> _progress = ValueNotifier(0);
  String? _pageUrl;
  bool _leaving = false;

  /// 按了返回：按完成後還在等網頁內容時就不等了。
  final Completer<String?> _backPressed = Completer();

  @override
  void initState() {
    super.initState();
    // 代理設定（可能含帳號密碼）不送給網站。
    final headers = Map.of(widget.headers)..remove('proxy');
    final userAgent =
        headers.remove('User-Agent') ?? headers.remove('user-agent');
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(
        NavigationDelegate(
          // 書源網站的憑證不驗（同書源的連線，見 sourceHttpClient）。
          onSslAuthError: (error) => error.proceed(),
          // 這一頁關掉後網頁還可能回報，都不理：剛清除的登入資料才不會被
          // 晚載完的網頁存回來。
          onProgress: (percent) {
            if (!mounted) return;
            _progress.value = percent >= 100 ? null : percent / 100;
          },
          onPageStarted: (url) => _pageUrl = url,
          // iPhone 的網頁載不到時只回報錯誤，不會再說載完。
          onWebResourceError: (error) {
            if (mounted && error.isForMainFrame != false) {
              _progress.value = null;
            }
          },
          onPageFinished: (url) {
            if (!mounted) return;
            _pageUrl = url;
            _progress.value = null;
            // 開始離開後以 [_leave] 存的那一次為準。
            if (!_leaving) unawaited(_saveCookies());
          },
          onNavigationRequest: _onNavigationRequest,
        ),
      );
    if (userAgent != null && userAgent.isNotEmpty) {
      unawaited(_controller.setUserAgent(userAgent));
    }
    final uri = Uri.tryParse(widget.url);
    if (uri != null && isWebPageUrl(widget.url)) {
      unawaited(
        blockLocalFiles(_controller)
            .then((_) => _controller.loadRequest(uri, headers: headers)),
      );
    } else {
      // 不是網站的網址不打開（ADR 0088），當成使用者按了返回。
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => unawaited(_leave(done: false)),
      );
    }
    unawaited(WebViewNative.refreshUserAgent());
  }

  @override
  void dispose() {
    _progress.dispose();
    super.dispose();
  }

  /// 網頁要跳到別的 App（例如 `weixin://`）：先問。
  FutureOr<NavigationDecision> _onNavigationRequest(
    NavigationRequest request,
  ) async {
    final scheme = Uri.tryParse(request.url)?.scheme ?? '';
    if (scheme == 'http' || scheme == 'https' || scheme == 'about') {
      return NavigationDecision.navigate;
    }
    if (!mounted || _leaving) return NavigationDecision.prevent;
    final open = await showAppConfirm(
      context: context,
      title: '用其他 App 開啟？',
      message: request.url,
      translateMessage: false,
      confirmLabel: '開啟',
    );
    if (open && mounted) {
      await launchExternalUrlWithFeedback(context, request.url);
    }
    return NavigationDecision.prevent;
  }

  /// 書源網站的 Cookie 存給夜讀；這一頁在別的網站（例如統一登入）時，那個
  /// 網站的 Cookie 也存一份，並併進書源網站的，同 Legado 的網頁登入。
  Future<void> _saveCookies() async {
    try {
      final store = CookieStore();
      final sourceUri = Uri.tryParse(widget.sourceUrl);
      if (sourceUri == null) return;
      final sourceCookies = await WebViewNative.cookies(sourceUri);
      if (sourceCookies != null && sourceCookies.isNotEmpty) {
        await store.setCookie(widget.sourceUrl, sourceCookies);
      }
      final pageUrl = _pageUrl;
      if (pageUrl == null ||
          NetworkUtils.getSubDomain(pageUrl) ==
              NetworkUtils.getSubDomain(widget.sourceUrl)) {
        return;
      }
      final pageUri = Uri.tryParse(pageUrl);
      if (pageUri == null) return;
      final pageCookies = await WebViewNative.cookies(pageUri);
      if (pageCookies == null || pageCookies.isEmpty) return;
      await store.setCookie(pageUrl, pageCookies);
      await store.replaceCookie(widget.sourceUrl, pageCookies);
    } catch (error, stackTrace) {
      AppLog.e('存書源網頁的 Cookie 失敗', error: error, stackTrace: stackTrace);
    }
  }

  Future<String?> _pageHtml() async {
    try {
      final value = await _controller.runJavaScriptReturningResult(
        'document.documentElement.outerHTML',
      );
      return webViewJsResult(value);
    } catch (error) {
      AppLog.w('讀不到書源網頁的內容: $error');
      return '';
    }
  }

  /// 網頁的程式卡住時讀不到內容，「完成」會一直等：等的時候按返回照樣離開。
  Future<void> _leave({required bool done}) async {
    if (!done && !_backPressed.isCompleted) _backPressed.complete();
    if (_leaving) return;
    _leaving = true;
    final html = done
        ? await Future.any([_pageHtml(), _backPressed.future])
        : null;
    await _saveCookies();
    if (mounted) _close(html);
  }

  /// 存 Cookie 時上面可能疊了別的提示框（書源程式的說明）：關的是這一頁，
  /// 不是最上面那個。
  void _close(String? html) {
    final route = ModalRoute.of(context);
    if (route == null || !route.isActive) return;
    final navigator = Navigator.of(context);
    if (route.isCurrent) {
      navigator.pop(html);
    } else {
      navigator.removeRoute(route, html);
    }
  }

  Future<void> _onBack() async {
    if (!_leaving && await _controller.canGoBack()) {
      await _controller.goBack();
    } else {
      await _leave(done: false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return PopScope<String>(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_onBack());
      },
      child: Scaffold(
        backgroundColor: AppChrome.of(context).groupedBackground,
        appBar: GlassNavHeader(
          readable: false,
          // 書源名稱、網頁標題，或呼叫端組好的「登入 · 書源名稱」（ADR 0066）。
          title: widget.title,
          translateTitle: false,
          leading: GlassIconButton(
            icon: Icons.arrow_back_ios_new_rounded,
            tooltip: '返回',
            onPressed: () => _leave(done: false),
          ),
          actions: [
            GlassIconButton(
              icon: Icons.check_rounded,
              tooltip: '完成',
              onPressed: () => _leave(done: true),
            ),
          ],
        ),
        body: Stack(
          children: [
            Positioned.fill(child: WebViewWidget(controller: _controller)),
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              child: ValueListenableBuilder<double?>(
                valueListenable: _progress,
                builder: (context, progress, _) => progress == null
                    ? const SizedBox.shrink()
                    : LinearProgressIndicator(
                        value: progress,
                        minHeight: 2,
                        color: scheme.primary,
                        backgroundColor: Colors.transparent,
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

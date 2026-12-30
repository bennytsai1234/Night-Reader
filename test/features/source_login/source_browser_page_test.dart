import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/features/source_login/source_browser_page.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

import '../../test_helper.dart';

/// 測試自己觸發網頁事件、決定網頁內容什麼時候讀得到的假瀏覽器。
class _FakeBrowser extends WebViewPlatform {
  Completer<Object>? html;
  late _FakeDelegate events;

  @override
  PlatformWebViewController createPlatformWebViewController(
    PlatformWebViewControllerCreationParams params,
  ) => _FakeController(params, this);

  @override
  PlatformNavigationDelegate createPlatformNavigationDelegate(
    PlatformNavigationDelegateCreationParams params,
  ) => events = _FakeDelegate(params);

  @override
  PlatformWebViewWidget createPlatformWebViewWidget(
    PlatformWebViewWidgetCreationParams params,
  ) => _FakeWidget(params);
}

class _FakeController extends PlatformWebViewController {
  _FakeController(super.params, this._browser) : super.implementation();

  final _FakeBrowser _browser;

  @override
  Future<void> loadRequest(LoadRequestParams params) async {}

  @override
  Future<bool> canGoBack() async => false;

  @override
  Future<void> setPlatformNavigationDelegate(
    PlatformNavigationDelegate handler,
  ) async {}

  @override
  Future<Object> runJavaScriptReturningResult(String javaScript) async =>
      _browser.html?.future ?? '<html></html>';

  @override
  Future<void> setJavaScriptMode(JavaScriptMode javaScriptMode) async {}
}

class _FakeDelegate extends PlatformNavigationDelegate {
  _FakeDelegate(super.params) : super.implementation();

  late NavigationRequestCallback navigate;
  late ProgressCallback progress;
  late PageEventCallback finish;
  WebResourceErrorCallback? fail;

  @override
  Future<void> setOnNavigationRequest(NavigationRequestCallback value) async =>
      navigate = value;

  @override
  Future<void> setOnProgress(ProgressCallback value) async => progress = value;

  @override
  Future<void> setOnWebResourceError(WebResourceErrorCallback value) async =>
      fail = value;

  @override
  Future<void> setOnPageStarted(PageEventCallback value) async {}

  @override
  Future<void> setOnPageFinished(PageEventCallback value) async =>
      finish = value;

  @override
  Future<void> setOnSSlAuthError(SslAuthErrorCallback value) async {}
}

class _FakeWidget extends PlatformWebViewWidget {
  _FakeWidget(super.params) : super.implementation();

  @override
  Widget build(BuildContext context) => const SizedBox.expand();
}

void main() {
  const native = MethodChannel('night_reader/webview');
  late _FakeBrowser browser;
  late GlobalKey<NavigatorState> navigator;

  /// 瀏覽器的 Cookie 什麼時候讀得到；null 是馬上。
  Completer<String?>? cookies;

  setUp(() async {
    await GetIt.instance.reset();
    setupTestDI();
    cookies = null;
    navigator = GlobalKey();
    final previous = WebViewPlatform.instance;
    WebViewPlatform.instance = browser = _FakeBrowser();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          ..setMockMethodCallHandler(
            native,
            (call) async =>
                call.method == 'getCookies' ? cookies?.future : null,
          );
    addTearDown(() {
      messenger.setMockMethodCallHandler(native, null);
      if (previous != null) WebViewPlatform.instance = previous;
    });
  });

  tearDown(() => GetIt.instance.reset());

  /// 開瀏覽器頁，傳回它關掉時交出的網頁內容。
  Future<Future<String?>> open(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        builder: (_, child) => BackdropGroup(child: child!),
        home: const Scaffold(body: Text('登入頁')),
      ),
    );
    final result = navigator.currentState!.push<String>(
      SourceBrowserPage.route(
        sourceUrl: 'https://site.test',
        url: 'https://site.test/login',
        title: '書源',
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(SourceBrowserPage), findsOneWidget);
    return result;
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
  }

  // 網頁是系統元件，換頁縮放時整頁先畫成一張再縮，樣子可能不對；真的從登入
  // 與驗證兩個入口開的那一頁也要是這個路由（見 source_login_page_test）。
  testWidgets('這一頁換頁時不先畫成一張', (tester) async {
    unawaited(await open(tester));
    final route = ModalRoute.of(tester.element(find.byType(SourceBrowserPage)));
    expect(route!.allowSnapshotting, isFalse);
  });

  // 網頁的程式卡住時讀不到內容，「完成」會一直等；這時還要離得開。
  testWidgets('等不到網頁內容時，按返回照樣離開', (tester) async {
    browser.html = Completer();
    final result = await open(tester);

    await tester.tap(find.byTooltip('完成'));
    await tester.pump();
    await tester.tap(find.byTooltip('返回'));
    await settle(tester);

    expect(find.byType(SourceBrowserPage), findsNothing);
    expect(await result, isNull);

    // 之後才讀到的內容不再關掉別的頁面。
    browser.html!.complete('<html>遲到</html>');
    await settle(tester);
    expect(find.text('登入頁'), findsOneWidget);
  });

  // 按了離開、還在存 Cookie 時，書源程式的說明（longToast）可能剛好跳出來。
  testWidgets('離開途中跳出提示框，關掉的是瀏覽器頁，不是提示框', (tester) async {
    cookies = Completer();
    final result = await open(tester);

    await tester.tap(find.byTooltip('完成'));
    await tester.pump();
    unawaited(
      showAppAlert<void>(
        context: navigator.currentContext!,
        message: '書源的說明',
        actions: const [AppAlertAction(label: '關閉', value: null)],
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    cookies!.complete(null);
    await settle(tester);

    expect(tester.takeException(), isNull);
    expect(find.byType(SourceBrowserPage, skipOffstage: false), findsNothing);
    expect(await result, '<html></html>');
    expect(find.text('書源的說明'), findsOneWidget);
  });

  testWidgets('離開途中網頁要開別的 App：不再問', (tester) async {
    cookies = Completer();
    await open(tester);

    await tester.tap(find.byTooltip('返回'));
    await tester.pump();
    final decision = browser.events.navigate(
      const NavigationRequest(url: 'otherapp://login', isMainFrame: true),
    );
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('用其他 App 開啟？'), findsNothing);

    cookies!.complete(null);
    await settle(tester);
    expect(await decision, NavigationDecision.prevent);
    expect(find.text('登入頁'), findsOneWidget);
  });

  // iPhone 的網頁載不到時只回報錯誤，不會再說載完。
  testWidgets('網頁載不到時收掉載入進度線', (tester) async {
    await open(tester);
    browser.events.progress(10);
    await tester.pump();
    expect(find.byType(LinearProgressIndicator), findsOneWidget);

    browser.events.fail?.call(
      const WebResourceError(
        errorCode: -1009,
        description: '沒有網路',
        isForMainFrame: true,
      ),
    );
    await tester.pump();
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });

  // 離開時存的那一次就是最後一次：返回的動畫還在播時載完的不再存。
  testWidgets('返回的動畫還在播時才載完的網頁，不再存 Cookie', (tester) async {
    var reads = 0;
    await open(tester);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(native, (call) async {
          if (call.method == 'getCookies') reads++;
          return null;
        });
    await tester.tap(find.byTooltip('返回'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byType(SourceBrowserPage), findsOneWidget);
    expect(reads, 1);

    browser.events.finish('https://site.test/home');
    await settle(tester);
    expect(reads, 1);
  });

  // 例如離開後馬上按「清除登入資料」：晚載完的網頁不能把 Cookie 存回來。
  testWidgets('關掉瀏覽器頁之後才載完的網頁，不再存 Cookie', (tester) async {
    await open(tester);
    await tester.tap(find.byTooltip('返回'));
    await settle(tester);
    expect(find.byType(SourceBrowserPage), findsNothing);

    var reads = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(native, (call) async {
          if (call.method == 'getCookies') reads++;
          return null;
        });
    browser.events
      ..progress(50)
      ..finish('https://site.test/home');
    await settle(tester);

    expect(tester.takeException(), isNull);
    expect(reads, 0);
  });
}

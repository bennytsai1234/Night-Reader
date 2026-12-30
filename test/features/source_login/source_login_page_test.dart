import 'dart:io' as io;
import 'dart:async';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/network/network_service.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/network/cookie_store.dart';
import 'package:night_reader/features/source_login/source_browser_page.dart';
import 'package:night_reader/features/source_login/source_login_page.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/app_state_view.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

import '../../support/fake_webview.dart';
import '../../test_helper.dart';

/// 讀出書源之後、寫回之前，別處（同步、書源編輯）剛好也來寫。
class _RacingDao extends BookSourceDao {
  _RacingDao(super.db);
  Future<void> Function()? onRead;
  Future<void>? other;

  @override
  Future<BookSource?> getByUrl(String url) async {
    final source = await super.getByUrl(url);
    final race = onRead;
    onRead = null;
    // 別處的寫入不在這裡的交易裡。
    if (race != null) other = Zone.root.run(race);
    return source;
  }
}

void main() {
  late AppDatabase db;
  late BookSourceDao dao;

  setUp(() async {
    await GetIt.instance.reset();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    registerDatabase(db);
    dao = getIt<BookSourceDao>();
  });

  tearDown(() async {
    await db.close();
    await GetIt.instance.reset();
  });

  const url = 'https://login.example';
  final source = BookSource(
    bookSourceUrl: url,
    bookSourceName: '要登入的書源',
    bookSourceGroup: '小說,$loginRequiredSourceGroupTag',
    loginUrl: '@js: function login() {}',
    loginUi: '''[
      {name: "帳號", type: "text"},
      {name: "切換線路", type: "button", action: "line()",
        style: {layout_flexGrow: 1, layout_flexBasisPercent: 1}},
    ]''',
  );

  /// 網站的 Cookie 檔放在記憶體，測試結束時清掉這個站的。
  Future<void> useCookieJar(WidgetTester tester) async {
    await tester.runAsync(() => NetworkService().init(ephemeral: true));
    addTearDown(
      () => tester.runAsync(
        () => NetworkService().cookieJar.delete(Uri.parse(url), true),
      ),
    );
  }

  /// 從起始頁開登入，傳回 [openSourceLogin] 的結果（關掉、存好之後才有）。
  Future<Future<bool>> openLogin(
    WidgetTester tester, {
    BookSource? login,
    VoidCallback? onLoggedIn,
    Finder? until,
  }) async {
    final shown = until ?? find.text('帳號');
    late Future<bool> result;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: BackdropGroup(
          child: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => result = openSourceLogin(
                  context,
                  login ?? source,
                  onLoggedIn: onLoggedIn,
                ),
                child: const Text('開啟'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('開啟'));
    // 開頁前先讀已存的表單內容（資料庫）。
    for (var i = 0; i < 20 && shown.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
    return result;
  }

  /// 等 [openSourceLogin] 存好、比完傳回。存檔與比對在測試的假時間裡排，
  /// 資料庫要真的時間，所以兩邊輪流推進。
  Future<bool> settle(WidgetTester tester, Future<bool> result) async {
    bool? changed;
    unawaited(result.then((value) => changed = value));
    for (var i = 0; i < 100 && changed == null; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pumpAndSettle();
    return changed!;
  }

  /// 關掉登入頁，等 [openSourceLogin] 傳回。
  Future<bool> close(WidgetTester tester, Future<bool> result) async {
    await tester.state<NavigatorState>(find.byType(Navigator).first).maybePop();
    return settle(tester, result);
  }

  testWidgets('連點「登入」兩下只開一頁，關掉後還能再開', (tester) async {
    setupTestDI();
    await tester.runAsync(() => dao.upsert(source));
    final results = <bool>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: BackdropGroup(
          child: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => unawaited(
                  openSourceLogin(context, source).then(results.add),
                ),
                child: const Text('開啟'),
              ),
            ),
          ),
        ),
      ),
    );
    Finder pages() => find.byType(SourceLoginPage, skipOffstage: false);
    Future<void> advance() async {
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    // 還在讀已存的登入資料、頁面沒出來前，第二下照樣點得到。
    await tester.tap(find.text('開啟'));
    await tester.tap(find.text('開啟'));
    await advance();
    expect(pages(), findsOneWidget);
    expect(results, [false], reason: '第二下當作沒登入，不觸發重抓');

    await tester.state<NavigatorState>(find.byType(Navigator)).maybePop();
    await advance();
    expect(pages(), findsNothing);
    expect(results, [false, false]);

    await tester.tap(find.text('開啟'));
    await advance();
    expect(pages(), findsOneWidget);
    await tester.state<NavigatorState>(find.byType(Navigator)).maybePop();
    await advance();
  });

  testWidgets('shows the saved form, saves edits on leaving and clears the '
      'login-required mark', (tester) async {
    setupTestDI();
    await tester.runAsync(() async {
      await dao.upsert(source);
      await source.putLoginInfo('{"帳號":"舊帳號","token":"keep"}');
    });

    final closed = await openLogin(tester);

    expect(find.text('登入 · 要登入的書源'), findsOneWidget);
    expect(find.text('切換線路'), findsOneWidget);
    expect(find.widgetWithText(TextField, '舊帳號'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '新帳號');

    expect(await close(tester, closed), isTrue);
    final saved = await tester.runAsync(() => source.getLoginInfo());
    expect(jsonDecode(saved!), {'帳號': '新帳號', 'token': 'keep'});
    final stored = await tester.runAsync(() => dao.getByUrl(url));
    expect(stored!.groupTags, isNot(contains(loginRequiredSourceGroupTag)));
    expect(stored.groupTags, contains('小說'));
  });

  for (final (name, sql, check) in [
    (
      'keeps rules changed elsewhere meanwhile',
      "UPDATE book_sources SET searchUrl = '/new', enabled = 0",
      (BookSource? stored) {
        expect(stored!.searchUrl, '/new');
        expect(stored.enabled, isFalse);
        expect(stored.groupTags, isNot(contains(loginRequiredSourceGroupTag)));
      },
    ),
    (
      'does not bring back a source deleted meanwhile',
      'DELETE FROM book_sources',
      (BookSource? stored) => expect(stored, isNull),
    ),
  ]) {
    testWidgets('clearing the login-required mark $name', (tester) async {
      setupTestDI();
      final racing = _RacingDao(db);
      await getIt.unregister<BookSourceDao>();
      getIt.registerSingleton<BookSourceDao>(racing);
      await tester.runAsync(() async {
        await dao.upsert(source);
        await source.putLoginInfo('{"帳號":"舊帳號"}');
      });

      final closed = await openLogin(tester);
      await tester.enterText(find.byType(TextField), '新帳號');
      racing.onRead = () => db.customStatement(sql);
      expect(await close(tester, closed), isTrue);
      expect(racing.onRead, isNull, reason: '有讀書源');
      await tester.runAsync(() async => racing.other);

      final stored = await tester.runAsync(() => dao.getByUrl(url));
      check(stored);
    });
  }

  group('login data cleared after editing a field stays cleared', () {
    const channel = MethodChannel('night_reader/webview');

    /// 改過欄位、按了「清除登入資料」並確認；清瀏覽器的 Cookie 要等 [gate]。
    Future<Future<bool>> editThenClear(
      WidgetTester tester,
      Completer<void> gate,
    ) async {
      setupTestDI();
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        if (call.method == 'clearCookies') await gate.future;
        return null;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );
      await tester.runAsync(() async {
        await dao.upsert(source);
        await source.putLoginInfo('{"帳號":"舊帳號"}');
      });
      final closed = await openLogin(tester);
      await tester.enterText(find.byType(TextField), '改過的帳號');
      await tester.ensureVisible(find.text('清除登入資料'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('清除登入資料'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('清除'));
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
      return closed;
    }

    testWidgets('leaving after it finished', (tester) async {
      final closed = await editThenClear(tester, Completer()..complete());
      expect(find.text('已清除登入資料'), findsOneWidget);
      await close(tester, closed);
      expect(await tester.runAsync(() => source.getLoginInfo()), isNull);
    });

    testWidgets('leaving while it is still clearing', (tester) async {
      final gate = Completer<void>();
      final closed = await editThenClear(tester, gate);
      expect(await tester.runAsync(() => source.getLoginInfo()), isNull);

      final navigator = tester.state<NavigatorState>(
        find.byType(Navigator).first,
      );
      await navigator.maybePop();
      var settled = false;
      unawaited(closed.whenComplete(() => settled = true));
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(
        await tester.runAsync(() => source.getLoginInfo()),
        isNull,
        reason: '離開時不把表單存回去',
      );
      expect(settled, isFalse, reason: '清完才比登入資料有沒有變');
      gate.complete();
      expect(await settle(tester, closed), isTrue);
      expect(await tester.runAsync(() => source.getLoginInfo()), isNull);
      // 清掉了就還是要登入。
      final stored = await tester.runAsync(() => dao.getByUrl(url));
      expect(stored!.groupTags, contains(loginRequiredSourceGroupTag));
    });
  });

  testWidgets('leaving without edits changes nothing', (tester) async {
    setupTestDI();
    await tester.runAsync(() => dao.upsert(source));

    final closed = await openLogin(tester);

    expect(await close(tester, closed), isFalse);
    final stored = await tester.runAsync(() => dao.getByUrl(url));
    expect(stored!.groupTags, contains(loginRequiredSourceGroupTag));
  });

  /// 開著的網頁那一頁換頁時不先畫成一張再縮。
  void expectScaledLive(WidgetTester tester) => expect(
    ModalRoute.of(tester.element(find.byType(SourceBrowserPage)))!
        .allowSnapshotting,
    isFalse,
  );

  group('a cookie the website set in the cookie jar', () {
    // 網頁登入時網站的回應設了工作階段 Cookie（存在 Cookie 檔，不在表單、
    // 登入標頭與夜讀自己存的 Cookie 裡）：照樣算登入資料變了，讓呼叫端
    // 重抓。登入網頁在子路徑，回應沒寫 Path 的 Cookie 只屬於那一層。
    testWidgets('counts as changed after logging in on the website', (
      tester,
    ) async {
      setupTestDI();
      final webView = FakeWebViewPlatform();
      final previousPlatform = WebViewPlatform.instance;
      WebViewPlatform.instance = webView;
      addTearDown(() {
        if (previousPlatform != null) {
          WebViewPlatform.instance = previousPlatform;
        }
      });
      final web = BookSource(
        bookSourceUrl: url,
        bookSourceName: '網頁登入的書源',
        loginUrl: '/account/login',
      );
      await useCookieJar(tester);
      await tester.runAsync(() => dao.upsert(web));

      final result = await openLogin(
        tester,
        login: web,
        until: find.byType(SourceBrowserPage),
      );
      expect(find.byType(SourceBrowserPage), findsOneWidget);
      expectScaledLive(tester);

      await tester.runAsync(
        () => NetworkService().cookieJar.saveFromResponse(
          Uri.parse('$url/account/login'),
          [io.Cookie('sid', 'fresh-session')],
        ),
      );

      expect(await close(tester, result), isTrue);
    });

    // 表單頁開著時網站的回應也會換 Cookie（例如按了表單上的其他按鈕）；
    // 沒按登入就不算。
    testWidgets('does not count when leaving the form without logging in', (
      tester,
    ) async {
      setupTestDI();
      await useCookieJar(tester);
      await tester.runAsync(() => dao.upsert(source));

      final closed = await openLogin(tester);
      await tester.runAsync(
        () => NetworkService().cookieJar.saveFromResponse(Uri.parse(url), [
          io.Cookie('sid', 'other-session'),
        ]),
      );

      expect(await close(tester, closed), isFalse);
    });
  });

  group('tells the caller it logged in', () {
    testWidgets('when the login data changed', (tester) async {
      setupTestDI();
      await tester.runAsync(() => dao.upsert(source));
      var loggedIn = 0;

      // 前面的測試存的帳號會留在 App 共用的快取裡，每個測試填不同的。
      final closed = await openLogin(tester, onLoggedIn: () => loggedIn++);
      await tester.enterText(find.byType(TextField), '要校驗的帳號');

      expect(await close(tester, closed), isTrue);
      expect(loggedIn, 1);
    });

    testWidgets('not when leaving without logging in', (tester) async {
      setupTestDI();
      await tester.runAsync(() => dao.upsert(source));
      var loggedIn = 0;

      final closed = await openLogin(tester, onLoggedIn: () => loggedIn++);

      expect(await close(tester, closed), isFalse);
      expect(loggedIn, 0);
    });
  });

  group('log in on the website', () {
    // 頁首右邊只有打勾，「在網站登入」在表單最下面的卡片
    //
    Future<void> showActions(WidgetTester tester) async {
      await tester.ensureVisible(find.text('在網站登入'));
      await tester.pumpAndSettle();
    }

    testWidgets('replaces the form, so going back lands where login was '
        'opened', (tester) async {
      setupTestDI();
      final webView = FakeWebViewPlatform();
      final previousPlatform = WebViewPlatform.instance;
      WebViewPlatform.instance = webView;
      addTearDown(() {
        if (previousPlatform != null) {
          WebViewPlatform.instance = previousPlatform;
        }
      });
      await tester.runAsync(() => dao.upsert(source));
      var loggedIn = 0;

      final result = await openLogin(tester, onLoggedIn: () => loggedIn++);
      await tester.enterText(find.byType(TextField), '網站登入前填的帳號');
      await showActions(tester);
      await tester.tap(find.text('在網站登入'));
      await tester.pumpAndSettle();

      expect(find.byType(SourceBrowserPage), findsOneWidget);
      expectScaledLive(tester);
      expect(find.byType(SourceLoginPage), findsNothing);
      expect(webView.loaded, [Uri.parse(url)]);

      // 離開前先存 Cookie（真的非同步），存完才開始返回。
      await tester.tap(find.byTooltip('返回'));
      for (var i = 0; i < 50 && find.text('開啟').evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 16));
      }
      // 返回途中露出的是打開登入的地方，不是表單。
      expect(find.byType(SourceBrowserPage), findsOneWidget);
      expect(find.text('開啟'), findsOneWidget);
      expect(find.byType(SourceLoginPage), findsNothing);

      expect(await settle(tester, result), isTrue);
      expect(loggedIn, 1);
      expect(find.byType(SourceBrowserPage), findsNothing);
      // 換成瀏覽器時表單頁照樣把填的內容存好。
      final saved = await tester.runAsync(() => source.getLoginInfoMap());
      expect(saved?['帳號'], '網站登入前填的帳號');
    });

    testWidgets('stays under a form that cannot be read', (tester) async {
      setupTestDI();
      final broken = BookSource.fromJson({
        ...source.toJson(),
        'loginUi': '[{name: "帳號", type: ',
      });
      await tester.runAsync(() => dao.upsert(broken));

      await openLogin(tester, login: broken);

      expect(find.text('登入表單讀不出來'), findsOneWidget);
      // 整塊的中心在頁首下緣到動作卡片之間，和其他頁同一個比例。
      final state = find.byType(AppStateView);
      final header = tester.getRect(find.byType(GlassNavHeader)).bottom;
      final below = tester.getRect(state).bottom;
      expect(
        tester
            .getRect(
              find.descendant(of: state, matching: find.byType(Column)).first,
            )
            .center
            .dy,
        closeTo(header + (below - header) * AppStateView.centerAt, 0.5),
      );
      // 表單壞了還能改在網站登入、看標頭、清掉舊資料。
      for (final title in ['在網站登入', '登入標頭', '清除登入資料']) {
        final row = tester.widget<GroupedRow>(
          find.widgetWithText(GroupedRow, title),
        );
        expect(row.enabled, isTrue, reason: title);
      }
    });

    testWidgets('橫拿或字放大到放不下時，讀不出表單的提示看得到標題，和動作一起捲', (tester) async {
      setupTestDI();
      final broken = BookSource.fromJson({
        ...source.toJson(),
        'loginUi': '[{name: "帳號", type: ',
      });
      await tester.runAsync(() => dao.upsert(broken));
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearAllTestValues);
      for (final (size, scale, scrolls) in [
        (const Size(390, 844), 1.0, false),
        (const Size(800, 400), 1.0, true),
        (const Size(320, 640), 2.0, true),
        (const Size(640, 320), 2.0, true),
      ]) {
        final reason = '$size、字級 $scale';
        const notch = FakeViewPadding(top: 47, bottom: 34);
        tester.view
          ..devicePixelRatio = 1
          ..physicalSize = size
          ..padding = notch
          ..viewPadding = notch;
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        await openLogin(tester, login: broken, until: find.text('登入表單讀不出來'));

        final header = tester.getRect(find.byType(GlassNavHeader)).bottom;
        final title = tester.getRect(find.text('登入表單讀不出來'));
        final icon = tester.getRect(find.byIcon(Icons.error_outline_rounded));
        expect(icon.top, greaterThanOrEqualTo(header), reason: reason);
        expect(title.top, greaterThan(icon.bottom), reason: reason);
        expect(
          title.bottom,
          lessThanOrEqualTo(size.height - notch.bottom),
          reason: '$reason：一打開就看得到整個標題',
        );
        final card = find.byType(GroupedSection);
        expect(
          tester.getRect(card).top,
          greaterThanOrEqualTo(title.bottom),
          reason: '$reason：卡片不蓋住標題',
        );
        if (!scrolls) {
          expect(tester.getRect(card).bottom, size.height - notch.bottom);
        }
        // 捲到底時最後一個動作在系統區上面，按得到。
        await tester.drag(
          find.byIcon(Icons.error_outline_rounded),
          const Offset(0, -1000),
        );
        await tester.pumpAndSettle();
        final last = tester.getRect(find.widgetWithText(GroupedRow, '清除登入資料'));
        expect(
          last.bottom,
          lessThanOrEqualTo(size.height - notch.bottom + 0.01),
          reason: reason,
        );
        expect(find.text('清除登入資料').hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull, reason: reason);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      }
    });

    testWidgets('is greyed out when the source URL is a name', (tester) async {
      setupTestDI();
      final named = BookSource.fromJson({
        ...source.toJson(),
        'bookSourceUrl': '聚合書源',
      });
      await tester.runAsync(() => dao.upsert(named));

      await openLogin(tester, login: named);
      await showActions(tester);

      expect(find.text('登入標頭'), findsOneWidget);
      // 一律畫出、灰掉（ADR 0059）。
      final row = tester.widget<GroupedRow>(
        find.widgetWithText(GroupedRow, '在網站登入'),
      );
      expect(row.enabled, isFalse);
    });

    testWidgets('刪除登入標頭照 Legado 連 Cookie 一起清，表單內容留著', (tester) async {
      setupTestDI();
      await useCookieJar(tester);
      await tester.runAsync(() async {
        await dao.upsert(source);
        // 前面的測試留下的，先換成本次要看的。
        await source.putLoginInfo('{"帳號":"舊帳號"}');
        await source.putLoginHeader('{"Authorization":"Bearer keep"}');
        await CookieStore().setCookie(url, 'sid=clear');
        await NetworkService().cookieJar.saveFromResponse(Uri.parse(url), [
          io.Cookie('session', 'jar'),
        ]);
      });
      await openLogin(tester);
      await tester.ensureVisible(find.text('刪除登入標頭'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('刪除登入標頭'));
      for (var i = 0; i < 80 && find.text('已刪除登入標頭').evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }

      expect(await tester.runAsync(() => source.getLoginHeader()), isNull);
      expect(
        await tester.runAsync(() => CookieStore().getCookie(url)),
        isEmpty,
      );
      expect(
        await tester.runAsync(
          () => NetworkService().cookieJar.loadForRequest(Uri.parse(url)),
        ),
        isEmpty,
      );
      expect(
        await tester.runAsync(() => source.getLoginInfo()),
        '{"帳號":"舊帳號"}',
      );
      expect(find.widgetWithText(TextField, '舊帳號'), findsOneWidget);
    });

    test('opens the login URL when it is a URL, else the source URL', () {
      BookSource withLogin(String? loginUrl, [String sourceUrl = url]) =>
          BookSource(
            bookSourceUrl: sourceUrl,
            bookSourceName: '書源',
            loginUrl: loginUrl,
          );

      expect(sourceWebsiteLoginUrl(withLogin('@js: login()')), url);
      expect(sourceWebsiteLoginUrl(withLogin('function login() {}')), url);
      expect(sourceWebsiteLoginUrl(withLogin(null)), url);
      expect(
        sourceWebsiteLoginUrl(withLogin('/user/login')),
        'https://login.example/user/login',
      );
      expect(
        sourceWebsiteLoginUrl(withLogin('https://passport.example/login')),
        'https://passport.example/login',
      );
      expect(
        sourceWebsiteLoginUrl(withLogin('HTTPS://passport.example/login')),
        'https://passport.example/login',
      );
      expect(sourceWebsiteLoginUrl(withLogin('user/login')), url);
      expect(sourceWebsiteLoginUrl(withLogin('/login', '聚合書源')), isNull);
    });
  });
}

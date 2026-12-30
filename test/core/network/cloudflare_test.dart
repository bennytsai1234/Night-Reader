import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/isolate.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/engine/source_isolate/source_isolate.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/network/local_network.dart';
import 'package:night_reader/core/network/cloudflare.dart';
import 'package:night_reader/core/network/network_service.dart';
import 'package:night_reader/core/network/concurrent_rate_limiter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../test_helper.dart';

const _webViewUserAgent = 'NightReaderTestWebView/1.0';

/// 書源寫的標識：兩種手機瀏覽器的、電腦版。
const _mobileA = 'Mozilla/5.0 (Linux; Android 16; K) Written/A Mobile';
const _mobileB = 'mozilla/5.0 (iPhone; CPU iPhone OS 18_0) Written/B';
const _desktop = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) Written/1';

/// 網站發給 [userAgent] 的通行 Cookie，只對這個標識有效。
String _clearanceFor(String? userAgent) => 'for-${userAgent.hashCode}';

/// 假的瀏覽器：照 [outcome] 回報，[rejected] 裡的標識通不過；記下被叫了幾
/// 次、用什麼標識開網站（null 是手機瀏覽器自己的）。
class _FakeSolver implements CloudflareSolver {
  ClearanceOutcome outcome = ClearanceOutcome.passed;
  int calls = 0;
  SourceNetPolicy? lastPolicy;
  final List<String?> userAgents = [];
  final Set<String> rejected = {};

  @override
  Future<ClearanceResult> solve(
    Uri uri,
    SourceNetPolicy policy,
    String? userAgent,
  ) async {
    calls++;
    userAgents.add(userAgent);
    lastPolicy = policy;
    // 讓同時被擋的請求都排到這一次後面。
    await Future<void>.delayed(const Duration(milliseconds: 50));
    if (rejected.contains(userAgent)) return const ClearanceResult.failed();
    final used = userAgent ?? _webViewUserAgent;
    return switch (outcome) {
      ClearanceOutcome.passed => ClearanceResult.passed(
        cookies: 'cf_clearance=${_clearanceFor(used)}; __cf_bm=b',
        userAgent: used,
      ),
      ClearanceOutcome.needsHuman => const ClearanceResult.needsHuman(),
      ClearanceOutcome.failed ||
      ClearanceOutcome.rejected => const ClearanceResult.failed(),
    };
  }
}

/// 在 worker 裡借一個固定間隔限流的名額，然後一直不做完。
Future<void> Function(CancelToken) _holdRateSlot(String key) =>
    (_) => ConcurrentRateLimiter(
      BookSource(bookSourceUrl: key, concurrentRate: '10'),
    ).withLimit(() => Completer<void>().future);

/// 在 worker 裡抓網頁；只捕捉網址。
Future<String> Function(CancelToken) _fetchTask(
  String url, {
  String? userAgent,
}) =>
    (_) async =>
        (await NetworkService().dio.get<String>(
          url,
          options: Options(
            headers: {'User-Agent': ?userAgent},
            extra: SourceNetPolicy.anyNetwork.toExtra(),
          ),
        )).data ??
        '';

void main() {
  NetworkTestBinding.ensureInitialized();

  late HttpServer server;
  late String baseUrl;
  final solver = _FakeSolver();
  // 網站收到的（標識, Cookie）。
  final seen = <(String?, String)>[];

  setUpAll(() async {
    await NetworkService().init(ephemeral: true);
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    baseUrl = 'http://${server.address.address}:${server.port}';
    // 測試的網站在本機：這個檔案的請求當成網址在本機的書源發的（ADR 0089）。
    NetworkService().dio.options.extra.addAll(
      SourceNetPolicy.forSourceUrl(baseUrl).toExtra(),
    );
    server.listen((request) async {
      final cookie = request.headers.value(HttpHeaders.cookieHeader) ?? '';
      final userAgent = request.headers.value(HttpHeaders.userAgentHeader);
      final response = request.response;
      seen.add((userAgent, cookie));
      switch (request.uri.path) {
        // 網站不接受夜讀的請求：通過檢查也一樣被擋。
        case '/always-challenged':
          response.statusCode = HttpStatus.forbidden;
          response.headers.set('cf-mitigated', 'challenge');
          response.write('<script>window._cf_chl_opt={};</script>');
        // 像 Cloudflare 保護的網站：要通行 Cookie，而且瀏覽器標識要和通過
        // 檢查的瀏覽器一樣。
        case final path when path.startsWith('/protected'):
          if (cookie.contains('cf_clearance=${_clearanceFor(userAgent)}')) {
            response.write('<p>正文</p>');
          } else {
            response.statusCode = HttpStatus.forbidden;
            response.headers.set('cf-mitigated', 'challenge');
            response.headers.set('server', 'cloudflare');
            response.write(
              '<title>Just a moment...</title>'
              '<script>window._cf_chl_opt={};</script>',
            );
          }
        // 這一頁剛好沒檢查，直接給內容。
        case '/open':
          response.write('<p>正文</p>');
        case '/blocked':
          response.statusCode = HttpStatus.forbidden;
          response.headers.set('cf-ray', '1234');
          response.write('<h1>Sorry, you have been blocked</h1>');
        case '/firewall':
          response.statusCode = HttpStatus.forbidden;
          response.write('您的IP归属地不受信任，已被网站防火墙拦截');
        default:
          response.statusCode = HttpStatus.notFound;
      }
      await response.close();
    });
  });

  setUp(() async {
    CloudflareClearance.reset();
    CloudflareClearance.solver = solver;
    solver
      ..outcome = ClearanceOutcome.passed
      ..calls = 0
      ..userAgents.clear()
      ..rejected.clear();
    WebViewUserAgent.resetSites();
    seen.clear();
    await NetworkService().cookieJar.deleteAll();
  });

  tearDownAll(() async {
    CloudflareClearance.solver = null;
    await server.close(force: true);
  });

  test('a Cloudflare check is passed in the background and the request '
      'goes through', () async {
    final response = await NetworkService().dio.get<String>(
      '$baseUrl/protected/1',
    );

    expect(response.data, '<p>正文</p>');
    expect(solver.calls, 1);
    expect(
      solver.lastPolicy,
      SourceNetPolicy.anyNetwork,
      reason: '瀏覽器照發出請求的書源擋區域網路',
    );

    // 之後的請求自動帶通行 Cookie 與瀏覽器標識，不再檢查。
    final next = await NetworkService().dio.get<String>('$baseUrl/protected/2');
    expect(next.data, '<p>正文</p>');
    expect(solver.calls, 1);
  });

  test('the clearance covers the whole site, not just the page that was '
      'checked', () async {
    await NetworkService().dio.get<String>('$baseUrl/protected/book/1');
    final search = await NetworkService().dio.get<String>(
      '$baseUrl/protected/search',
    );

    expect(search.data, '<p>正文</p>');
    expect(solver.calls, 1);
  });

  test('a site that still blocks after the check is not checked again for '
      'a while', () async {
    for (var i = 0; i < 2; i++) {
      try {
        await NetworkService().dio.get<String>('$baseUrl/always-challenged');
        fail('should stay blocked');
      } on DioException catch (e) {
        expect(e.error, isA<ChallengeNotPassedException>());
      }
    }
    expect(solver.calls, 1);
  });

  test('requests blocked at the same time share one check', () async {
    final pages = await Future.wait([
      for (var i = 0; i < 5; i++)
        NetworkService().dio.get<String>('$baseUrl/protected/$i'),
    ]);

    expect(pages.map((page) => page.data), everyElement('<p>正文</p>'));
    expect(solver.calls, 1);
  });

  test('a site that wants a human click is reported and not retried for '
      'a while', () async {
    solver.outcome = ClearanceOutcome.needsHuman;

    Future<Object?> failure() async {
      try {
        await NetworkService().dio.get<String>('$baseUrl/protected/1');
        return null;
      } on DioException catch (e) {
        return e;
      }
    }

    final first = await failure();
    expect(first, isA<DioException>());
    expect(
      (first! as DioException).error,
      isA<HumanVerificationRequiredException>(),
    );
    expect(userErrorReason(first), '網站要求真人驗證，夜讀不能自動通過');

    await failure();
    expect(solver.calls, 1);
  });

  // 准與不准連區域網路的書源各開各的瀏覽器：一邊通不過、或通過了網站仍不
  // 接受，不能讓另一邊十分鐘內連試都不試。
  test('一種權限的書源通不過，不影響同網站另一種權限的書源', () async {
    final site = Uri.parse('https://site.example/book');
    solver.outcome = ClearanceOutcome.failed;
    await CloudflareClearance.clear(site);
    await CloudflareClearance.clear(site);
    expect(solver.calls, 1, reason: '同一種權限十分鐘內不再試');

    solver.outcome = ClearanceOutcome.passed;
    final other = await CloudflareClearance.clear(
      site,
      policy: SourceNetPolicy.anyNetwork,
    );
    expect(other.outcome, ClearanceOutcome.passed);

    await CloudflareClearance.markRejected(
      site,
      SourceNetPolicy.anyNetwork,
      null,
    );
    final rejected = await CloudflareClearance.clear(
      site,
      policy: SourceNetPolicy.anyNetwork,
    );
    expect(rejected.outcome, ClearanceOutcome.rejected);
    expect(solver.calls, 2);
  });

  group('同一個書源一直送同一個標識', () {
    // 網站對電腦版與手機版回不同的網頁，書源規則只對得上其中一種。
    Future<String?> get(
      String path, {
      String? userAgent,
      String? cookie,
    }) async => (await NetworkService().dio.get<String>(
      '$baseUrl$path',
      options: Options(headers: {'User-Agent': ?userAgent, 'Cookie': ?cookie}),
    )).data;
    List<String?> sent() => [for (final (userAgent, _) in seen) userAgent];

    test('沒寫標識的書源通過檢查後，沒帶通行 Cookie、重開 App 也照樣', () async {
      List<String>? stored;
      WebViewUserAgent.onStoreSites = (sites) => stored = sites;
      addTearDown(() => WebViewUserAgent.onStoreSites = null);
      expect(await get('/protected/1'), '<p>正文</p>');
      expect(solver.userAgents, [null], reason: '用手機瀏覽器自己的標識通過');
      seen.clear();

      await get('/protected/2');
      // 規則或使用者清掉了 Cookie，這一頁又剛好沒檢查。
      await NetworkService().cookieJar.deleteAll();
      await get('/open');
      WebViewUserAgent.resetSites();
      WebViewUserAgent.restoreSites(stored!);
      await get('/open');

      expect(sent(), List.filled(3, _webViewUserAgent));
    });

    test('寫了手機瀏覽器標識的書源通過檢查前後都一樣', () async {
      for (final written in [_mobileA, _mobileB]) {
        solver.userAgents.clear();
        seen.clear();
        expect(await get('/protected/1', userAgent: written), '<p>正文</p>');
        expect(await get('/protected/2', userAgent: written), '<p>正文</p>');
        await get('/open', userAgent: written);

        expect(solver.userAgents, [written], reason: '用書源的標識通過檢查');
        expect(sent(), List.filled(4, written));
      }
    });

    // 手機的瀏覽器裝成別種通不過，先試只是白等半分鐘，搜尋等不到那麼久。
    for (final written in [_desktop, 'okhttp/4.12.0', 'Dalvik/2.1 (Android)']) {
      test('寫 $written 的書源直接用手機瀏覽器的通過，之後一直送它', () async {
        expect(await get('/protected/1', userAgent: written), '<p>正文</p>');
        expect(solver.userAgents, [null], reason: '只開一次瀏覽器');
        seen.clear();

        await get('/protected/2', userAgent: written);
        await NetworkService().cookieJar.deleteAll();
        await get('/open', userAgent: written);
        expect(sent(), List.filled(2, _webViewUserAgent));
        expect(solver.calls, 1);
      });
    }

    test('沒寫的與寫電腦版的書源同時搜尋，共用一次檢查', () async {
      final pages = await Future.wait([
        get('/protected/1'),
        get('/protected/2', userAgent: _desktop),
        get('/protected/3', userAgent: 'okhttp/4.12.0'),
      ]);
      expect(pages, everyElement('<p>正文</p>'));
      expect(solver.userAgents, [null]);
    });

    test('共用的檢查通不過，十分鐘內誰都不再開瀏覽器', () async {
      solver.outcome = ClearanceOutcome.failed;
      for (final userAgent in [_desktop, null, 'okhttp/4.12.0', _desktop]) {
        await expectLater(
          get('/protected/1', userAgent: userAgent),
          throwsA(isA<DioException>()),
        );
      }
      expect(solver.calls, 1);
    });

    test('寫手機版的通不過後，和沒寫的共用同一次檢查', () async {
      solver.rejected.add(_mobileA);
      final first = get('/protected/1', userAgent: _mobileA);
      while (solver.calls < 2) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(
        await Future.wait([first, get('/protected/2')]),
        everyElement('<p>正文</p>'),
      );
      expect(solver.userAgents, [_mobileA, null]);
    });

    test('書源寫的標識通不過時改用手機瀏覽器的，之後不再換來換去', () async {
      solver.rejected.add(_mobileA);
      expect(await get('/protected/1', userAgent: _mobileA), '<p>正文</p>');
      expect(solver.userAgents, [_mobileA, null]);
      seen.clear();

      await get('/protected/2', userAgent: _mobileA);
      await NetworkService().cookieJar.deleteAll();
      await get('/open', userAgent: _mobileA);
      await get('/protected/3', userAgent: _mobileA);
      expect(sent().toSet(), {_webViewUserAgent});
      expect(solver.userAgents, [_mobileA, null, null], reason: '不再拿通不過的試');
    });

    // 搜尋與校驗只等一個書源 20 秒，兩種標識都試過要更久：這次來不及用上，
    // 下次要接得下去，不能每次都從通不過的試起。
    test('檢查途中請求被取消，下次不再拿通不過的標識試', () async {
      solver.rejected.add(_mobileA);
      final cancel = CancelToken();
      final cancelled = NetworkService().dio.get<String>(
        '$baseUrl/protected/1',
        cancelToken: cancel,
        options: Options(headers: {'User-Agent': _mobileA}),
      );
      unawaited(expectLater(cancelled, throwsA(isA<DioException>())));
      while (solver.calls < 2) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      cancel.cancel();
      // 等這次檢查在背景做完。
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(WebViewUserAgent.sites, isEmpty);

      expect(await get('/protected/2', userAgent: _mobileA), '<p>正文</p>');
      expect(solver.userAgents, [_mobileA, null, null]);
    });

    // 瀏覽器過得了、夜讀的請求還是被擋：不是這個網站要手機瀏覽器的標識，
    // 恢復正常後照原本的送。
    test('通過了檢查、重送還是被擋的網站不記住', () async {
      solver.rejected.add(_mobileA);
      for (final userAgent in [_mobileA, _desktop, null]) {
        CloudflareClearance.reset();
        await NetworkService().cookieJar.deleteAll();
        solver.userAgents.clear();
        seen.clear();
        await expectLater(
          get('/always-challenged', userAgent: userAgent),
          throwsA(isA<DioException>()),
        );
        expect(solver.userAgents.last, isNull);
        expect(sent(), hasLength(2));
        expect(sent().last, _webViewUserAgent, reason: '重送用通過檢查的標識');
        expect(WebViewUserAgent.sites, isEmpty);

        final saved = await NetworkService().cookieJar.loadForRequest(
          Uri.parse(baseUrl),
        );
        expect(
          [
            for (final cookie in saved)
              if (cookie.name.startsWith('cf_clearance')) cookie.maxAge,
          ],
          [600, 600],
          reason: '沒用的通行 Cookie 不一直留著',
        );
      }
      seen.clear();
      await get('/open', userAgent: _mobileA);
      expect(sent(), [_mobileA]);
    });

    test('通過過的網站有一頁一直被擋，其他頁照樣用通行 Cookie', () async {
      for (final userAgent in [null, _desktop, _mobileA]) {
        CloudflareClearance.reset();
        WebViewUserAgent.resetSites();
        await NetworkService().cookieJar.deleteAll();
        solver.calls = 0;
        expect(await get('/protected/1', userAgent: userAgent), '<p>正文</p>');
        for (var i = 0; i < 2; i++) {
          await expectLater(
            get('/always-challenged', userAgent: userAgent),
            throwsA(isA<DioException>()),
          );
        }
        expect(await get('/protected/2', userAgent: userAgent), '<p>正文</p>');
        expect(solver.calls, 2, reason: '第一頁一次，被擋的那一頁一次');
        expect(
          WebViewUserAgent.sites,
          hasLength(userAgent == _mobileA ? 0 : 1),
        );
      }
    });

    test('同網站的書源標識不同，通行 Cookie 各用各的', () async {
      for (var i = 0; i < 3; i++) {
        for (final userAgent in [_mobileA, null, _mobileB]) {
          expect(await get('/protected/$i', userAgent: userAgent), '<p>正文</p>');
        }
      }
      expect(solver.userAgents, [_mobileA, null, _mobileB], reason: '各檢查一次就好');
      expect(
        [for (final (_, cookie) in seen) cookie],
        everyElement(isNot(contains('cf_clearance.'))),
        reason: '夜讀自己取的名稱不送給網站',
      );
    });

    test('一個標識通不過，十分鐘內不再試，也不影響另一個標識的書源', () async {
      solver.outcome = ClearanceOutcome.failed;
      for (var i = 0; i < 2; i++) {
        await expectLater(
          get('/protected/$i', userAgent: _mobileA),
          throwsA(isA<DioException>()),
        );
      }
      expect(solver.userAgents, [_mobileA, null]);

      solver.outcome = ClearanceOutcome.passed;
      expect(await get('/protected/1', userAgent: _mobileB), '<p>正文</p>');
    });

    test('舊版存下的通行 Cookie 還有效就照用，失效了自己換新', () async {
      WebViewUserAgent.value = _webViewUserAgent;
      Future<void> store(String clearance) =>
          NetworkService().cookieJar.saveFromResponse(Uri.parse(baseUrl), [
            Cookie('cf_clearance', clearance)..path = '/',
          ]);
      await store(_clearanceFor(_webViewUserAgent));
      expect(await get('/protected/1'), '<p>正文</p>');
      expect(solver.calls, 0);

      await store('expired');
      expect(await get('/protected/2'), '<p>正文</p>');
      expect(await get('/protected/3'), '<p>正文</p>');
      expect(solver.calls, 1);
      expect(sent().toSet(), {_webViewUserAgent});
    });

    // 書源網頁（登入、前往驗證）裡拿到的通行 Cookie 由書源帶著，蓋過 Cookie
    // 罐裡的。
    test('存著的失效又通不過時，換用使用者親手通過的', () async {
      expect(await get('/protected/1'), '<p>正文</p>');
      final jar = NetworkService().cookieJar;
      final site = Uri.parse(baseUrl);
      await jar.saveFromResponse(site, [
        for (final saved in await jar.loadForRequest(site))
          if (saved.name.startsWith('cf_clearance'))
            Cookie(saved.name, 'expired')..path = '/',
      ]);
      solver.outcome = ClearanceOutcome.needsHuman;
      await expectLater(get('/protected/2'), throwsA(isA<DioException>()));

      final cookie = 'cf_clearance=${_clearanceFor(_webViewUserAgent)}';
      expect(await get('/protected/3', cookie: cookie), '<p>正文</p>');
      expect(solver.calls, 2);
    });
  });

  test('blocked networks are reported without opening a browser', () async {
    for (final path in ['/blocked', '/firewall']) {
      try {
        await NetworkService().dio.get<String>('$baseUrl$path');
        fail('should be blocked');
      } on DioException catch (e) {
        expect(e.error, isA<SiteBlockedException>());
        expect(userErrorReason(e), '網站封鎖了目前的網路，換一個網路才能用');
      }
    }
    expect(solver.calls, 0);
  });

  test('a newly read browser identity is stored for the next launch', () {
    // 開 App 時用存下的標識，不為了讀它載入瀏覽器元件；讀到新的才存。
    final stored = <String>[];
    WebViewUserAgent.onStore = stored.add;
    addTearDown(() => WebViewUserAgent.onStore = null);

    const older = 'Mozilla/5.0 (Linux; Android 16) Chrome/1.0';
    WebViewUserAgent.value = older;
    WebViewUserAgent.value = older;
    WebViewUserAgent.value = null;
    // 最後停在這個檔裡假瀏覽器的標識，之後的測試照常。
    WebViewUserAgent.value = _webViewUserAgent;

    expect(stored, [older, _webViewUserAgent]);
  });

  test('ordinary error pages are left alone', () async {
    try {
      await NetworkService().dio.get<String>('$baseUrl/missing');
      fail('should be 404');
    } on DioException catch (e) {
      expect(e.type, DioExceptionType.badResponse);
      expect(e.response?.statusCode, 404);
    }
    expect(solver.calls, 0);
  });

  group('in a source worker', () {
    late DriftIsolate databaseIsolate;
    late AppDatabase db;
    late SourceWorker worker;

    setUpAll(() async {
      SharedPreferences.setMockInitialValues({});
      await GetIt.instance.reset();
      databaseIsolate = await DriftIsolate.spawn(NativeDatabase.memory);
      db = AppDatabase.connected(await databaseIsolate.connect());
      registerDatabase(db);
      worker = await SourceWorker.spawn(
        debugName: 'CloudflareTest',
        withDictionaries: false,
        database: Future.value(databaseIsolate),
      );
    });

    tearDownAll(() async {
      worker.kill(StateError('test done'));
      await db.close();
      await databaseIsolate.shutdownAll();
      await GetIt.instance.reset();
    });

    test('a killed worker gives back the rate slots it held', () async {
      const key = 'https://rate-limited.example';
      final held = await SourceWorker.spawn(
        debugName: 'RateHolder',
        withDictionaries: false,
        database: Future.value(databaseIsolate),
      );
      unawaited(held.run(_holdRateSlot(key)).catchError((_) {}));
      // 等 worker 借到名額。
      await Future<void>.delayed(const Duration(milliseconds: 300));
      held.kill(StateError('timed out'));

      final next = await ConcurrentRateLimiter(
        BookSource(bookSourceUrl: key, concurrentRate: '10'),
      ).withLimit(() async => 'ok').timeout(const Duration(seconds: 2));
      expect(next, 'ok');
    });

    test('the check is passed by the main isolate and its cookies are '
        'shared', () async {
      expect(await worker.run(_fetchTask('$baseUrl/protected/1')), '<p>正文</p>');
      expect(solver.calls, 1);

      // 通行 Cookie 存在主 isolate 的 Cookie 檔，主 isolate 也用得到。
      final main = await NetworkService().dio.get<String>(
        '$baseUrl/protected/2',
      );
      expect(main.data, '<p>正文</p>');
      expect(solver.calls, 1);
    });

    test('標識換成手機瀏覽器的，書源 isolate 與主 isolate 一樣', () async {
      solver.rejected.add(_mobileA);
      final task = _fetchTask('$baseUrl/protected/1', userAgent: _mobileA);
      expect(await worker.run(task), '<p>正文</p>');
      seen.clear();
      await NetworkService().cookieJar.deleteAll();

      final open = _fetchTask('$baseUrl/open', userAgent: _mobileA);
      await worker.run(open);
      await open(CancelToken());
      expect(
        [for (final (userAgent, _) in seen) userAgent],
        [_webViewUserAgent, _webViewUserAgent],
      );
    });
  });
}

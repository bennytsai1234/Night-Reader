import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/isolate.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/ai_repair/repair_rule_tools.dart';
import 'package:night_reader/core/ai_repair/trial_boundary.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/engine/js/js_engine.dart';
import 'package:night_reader/core/engine/source_isolate/source_isolate.dart';
import 'package:night_reader/core/models/source/base_source.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/network/cookie_store.dart';
import 'package:night_reader/core/network/local_network.dart';
import 'package:night_reader/core/network/network_service.dart';
import 'package:night_reader/core/network/secret_text.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../test_helper.dart';

class _MinimalServicesBinding extends BindingBase
    with SchedulerBinding, ServicesBinding {
  static _MinimalServicesBinding? _instance;

  static _MinimalServicesBinding ensureInitialized() =>
      _instance ??= _MinimalServicesBinding();
}

/// 網站收到的一個請求：主機、路徑與這裡看的兩個標頭。
typedef _Seen = ({String host, String path, String? token, String? cookie});

/// 在書源 isolate 用 [source] 跑規則 JS [code]（只捕捉資料）。
Future<String> Function(CancelToken) _evaluate(
  Map<String, dynamic> sourceJson,
  String code,
) => (_) async {
  final engine = JsEngine(source: BookSource.fromJson(sourceJson));
  try {
    return '${engine.evaluate(code)}';
  } finally {
    engine.dispose();
  }
};

/// AI 試跑書源時（ADR 0054）登入資料只送往書源原本就用到的網站、Cookie 與
/// 檔案只動得到該動的；不是試跑時照舊。原本用到的網站是 127.0.0.1，別的
/// 網站是 127.0.0.2（同一台的另一個位址，IP 照位址比）。
void main() {
  _MinimalServicesBinding.ensureInitialized();
  late HttpServer home;
  late HttpServer other;
  late String site;
  late String elsewhere;
  late DriftIsolate databaseIsolate;
  late AppDatabase db;
  late SourceWorker worker;
  final seen = <_Seen>[];
  const token = 'login-token-5566778899';

  Future<void> serve(HttpRequest request) async {
    seen.add((
      host: request.requestedUri.host,
      path: request.uri.path,
      token: request.headers.value('x-token'),
      cookie: request.headers.value(HttpHeaders.cookieHeader),
    ));
    final response = request.response;
    if (request.uri.path == '/hop') {
      response
        ..statusCode = HttpStatus.found
        ..headers.set(
          HttpHeaders.locationHeader,
          request.uri.queryParameters['to']!,
        );
    } else {
      response.write('ok');
    }
    await response.close();
  }

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await GetIt.instance.reset();
    await NetworkService().init(ephemeral: true);
    databaseIsolate = await DriftIsolate.spawn(NativeDatabase.memory);
    db = AppDatabase.connected(await databaseIsolate.connect());
    registerDatabase(db);
    GetIt.instance.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
    SourceIo.configure(database: Future.value(databaseIsolate));
    home = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    other = await HttpServer.bind(InternetAddress('127.0.0.2'), 0);
    home.listen(serve);
    other.listen(serve);
    site = 'http://127.0.0.1:${home.port}';
    elsewhere = 'http://127.0.0.2:${other.port}';
    worker = await SourceWorker.spawn(
      debugName: 'TrialCredentials',
      withDictionaries: false,
      database: Future.value(databaseIsolate),
    );
  });

  tearDownAll(() async {
    worker.kill(StateError('測試結束'));
    await home.close(force: true);
    await other.close(force: true);
    await db.close();
    await databaseIsolate.shutdownAll();
    await GetIt.instance.reset();
  });

  BookSource source() => BookSource(
    bookSourceUrl: site,
    bookSourceName: '站',
    searchUrl: '/s',
    loginUrl: '/login',
  );

  setUp(() async {
    seen.clear();
    await source().putLoginHeader('{"X-Token":"$token"}');
    await CookieStore().setCookie(site, 'sid=login-cookie');
    await CookieStore().removeCookie(elsewhere);
  });

  /// 跑 [code]；[trial] 時照 AI 試跑的規則。
  Future<String> run(String code, {bool trial = false}) {
    Future<String> go() => worker.run(_evaluate(source().toJson(), code));
    return trial ? SourceNetPolicy.run(trialPolicyFor(source()), go) : go();
  }

  _Seen at(String host, String path) =>
      seen.lastWhere((request) => request.host == host && request.path == path);

  group('not a trial, as before', () {
    test('the login header and the source cookie go to any site, and stay '
        'through a redirect to another site', () async {
      await run('java.ajax("$elsewhere/echo")');
      expect(at('127.0.0.2', '/echo').token, token);
      expect(at('127.0.0.2', '/echo').cookie, contains('sid=login-cookie'));

      await run('java.ajax("$site/hop?to=$elsewhere/landing")');
      expect(at('127.0.0.2', '/landing').token, token);
      expect(at('127.0.0.2', '/landing').cookie, contains('sid=login-cookie'));
    });

    test(
      'reading the login data does not stop requests to other sites',
      () async {
        final result = await run(
          'source.getLoginHeader(); java.ajax("$elsewhere/after")',
        );
        expect(result, 'ok');
      },
    );
  }, skip: quickJsUnavailableReason());

  group('in a trial', () {
    test('the login header and the source cookie only go to the sites the '
        'source already uses', () async {
      await run('java.ajax("$site/echo")', trial: true);
      expect(at('127.0.0.1', '/echo').token, token);
      expect(at('127.0.0.1', '/echo').cookie, contains('sid=login-cookie'));

      await run('java.ajax("$elsewhere/echo")', trial: true);
      expect(at('127.0.0.2', '/echo').token, isNull);
      expect(at('127.0.0.2', '/echo').cookie ?? '', isNot(contains('sid=')));
    });

    test(
      'a redirect to another site drops the login header and the cookie',
      () async {
        await run('java.ajax("$site/hop?to=$elsewhere/landing")', trial: true);
        expect(at('127.0.0.1', '/hop').token, token);
        expect(at('127.0.0.2', '/landing').token, isNull);
        expect(
          at('127.0.0.2', '/landing').cookie ?? '',
          isNot(contains('sid=')),
        );
      },
    );

    test(
      'after rule JS reads the login data it cannot reach other sites',
      () async {
        final result = await run(
          'var h = source.getLoginHeader(); '
          'var a = java.ajax("$site/same"); '
          'var b = java.ajax("$elsewhere/after"); a + "|" + b',
          trial: true,
        );
        expect(result, startsWith('ok|'));
        expect(result, contains('試跑時讀過登入資料後不能連到 127.0.0.2'));
        expect(seen.where((request) => request.path == '/after'), isEmpty);

        // 沒讀過的照樣連得到（不帶登入資料）。
        expect(await run('java.ajax("$elsewhere/after")', trial: true), 'ok');
      },
    );

    test('a rule variable the source saved counts as login data too', () async {
      await run('source.put("tok", "$token")');
      final result = await run(
        'var t = source.get("tok"); java.ajax("$elsewhere/leak?t=" + t)',
        trial: true,
      );
      expect(result, contains('試跑時讀過登入資料後不能連到 127.0.0.2'));
      expect(seen.where((request) => request.path == '/leak'), isEmpty);
    });

    test('cookie.clear() and setCookie leave the other sites alone', () async {
      await CookieStore().setCookie(elsewhere, 'keep=1');
      await run(
        'cookie.setCookie("$elsewhere", "planted=1"); cookie.clear(); "done"',
        trial: true,
      );
      expect(await CookieStore().getCookie(elsewhere), 'keep=1');
      expect(await CookieStore().getCookie(site), isEmpty);
    });

    test('files written go into the draft folder, the real ones are only read', () async {
      final real = await AppStoragePaths.sourceFilesDir(ensureExists: true);
      final kept = File('${real.path}/trial_kept.txt')
        ..writeAsStringSync('正式的');
      addTearDown(() {
        if (kept.existsSync()) kept.deleteSync();
      });
      const draft = 'trial-files';
      final result = await BaseSource.inDraftVariables(
        draft,
        () => run(
          'var path = java.downloadFile("6576696c", "$site/new,{\\"type\\":\\"txt\\"}"); '
          '[path.replace(/^[\\/\\\\]/, ""), java.readTxtFile(path), '
          'java.readTxtFile("trial_kept.txt"), java.deleteFile("trial_kept.txt"), '
          'java.getFile("trial_kept.txt").delete()].join(",")',
          trial: true,
        ),
      );
      final parts = result.split(',');
      expect(parts.sublist(1), ['evil', '正式的', 'false', 'false']);
      expect(kept.readAsStringSync(), '正式的');
      expect(File('${real.path}/${parts[0]}').existsSync(), isFalse);
      final draftDir = await AppStoragePaths.sourceFileDraftDir(draft);
      expect(File('${draftDir.path}/${parts[0]}').existsSync(), isTrue);

      await BaseSource.discardDraftVariables(draft);
      expect(draftDir.existsSync(), isFalse);
    });
  }, skip: quickJsUnavailableReason());

  test('the JS tool hides header values the source computes with JS', () async {
    const signed = 'dyn-sign-1122334455';
    final dynamic = source()
      ..header = '@js:JSON.stringify({"X-Sign": "$signed"})';
    final result = await runRepairJs(
      dynamic,
      code:
          'java.ajax("$site/signed"); '
          'JSON.stringify(source.getHeaderMap())',
      pages: const {},
      timeout: const Duration(seconds: 30),
      database: Future.value(databaseIsolate),
    );
    expect(result, contains('X-Sign'), reason: result);
    expect(result, isNot(contains(signed)), reason: result);
    expect(result, contains(hiddenSecret), reason: result);
  }, skip: quickJsUnavailableReason());
}

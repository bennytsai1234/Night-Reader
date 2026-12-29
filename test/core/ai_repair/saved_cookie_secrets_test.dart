import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/isolate.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/ai_repair/ai_repair_secrets.dart';
import 'package:night_reader/core/ai_repair/trial_boundary.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/engine/source_isolate/source_isolate.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/network/cookie_store.dart';
import 'package:night_reader/core/network/local_network.dart';
import 'package:night_reader/core/network/network_service.dart';
import 'package:night_reader/core/network/secret_text.dart';
import 'package:night_reader/core/network/source_cookie_jar.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../test_helper.dart';

/// 在書源 isolate 抓 [url] 這個書源的首頁：它的 Cookie 罐轉給主 isolate（同
/// App）。
Future<String> Function(CancelToken) _fetch(String url) =>
    (_) => SourceNetPolicy.run(
      SourceNetPolicy.forSourceUrl(url),
      () async => '${(await NetworkService().dio.get<String>('$url/')).data}',
    );

/// 照 AI 試跑 [source] 這個書源的規則，在書源 isolate 抓 [url]。
Future<String> Function(CancelToken) _fetchInTrial(String source, String url) =>
    (_) => SourceNetPolicy.run(
      trialPolicyFor(_source(source)),
      () async => '${(await NetworkService().dio.get<String>(url)).data}',
    );

BookSource _source(String url) =>
    BookSource(bookSourceUrl: url, bookSourceName: '範例書站');

/// 上一次開 App 時登入、這次才從檔案讀回來的 Cookie 也不送給 AI（ADR 0054）。
/// 和 App 一樣：主 isolate 用存在檔案裡的 Cookie 罐，書源 isolate 轉給它。
void main() {
  NetworkTestBinding.ensureInitialized();
  late Directory directory;
  late HttpServer server;
  late DriftIsolate databaseIsolate;
  late SourceWorker worker;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await GetIt.instance.reset();
    directory = await Directory.systemTemp.createTemp('nr-saved-cookies');
    // 上一次開 App 存的。
    final before = SourceCookieJar(directory.path);
    Future<void> save(String url, String value) => before.saveFromResponse(
      Uri.parse(url),
      [Cookie('sid', value)..path = '/'],
    );
    await save('http://127.0.0.1/', 'served-login-123');
    await save('https://www.site.example/', 'saved-login-123');
    await save('https://m.site.example/', 'subdomain-login-123');
    await save('https://xn--fsq.example/', 'idn-login-123');
    await save('https://api.elsewhere.example/', 'api-login-123');
    await save('https://user.elsewhere.example/', 'api-user-login-123');
    await save('https://script.example/', 'script-login-123');
    await save('https://author.example/', 'author-login-123');
    await save('http://localhost/', 'localhost-login-123');
    await save('https://broken.example/', 'broken-login-123');
    await save('https://m.broken.example/', 'beside-broken-123');
    final broken = directory
        .listSync(recursive: true)
        .whereType<File>()
        .singleWhere((file) => file.uri.pathSegments.last == 'broken.example');
    broken.writeAsStringSync('{"/');

    // 這一次開 App：記憶體是空的。
    await NetworkService().init(cookieJar: SourceCookieJar(directory.path));
    databaseIsolate = await DriftIsolate.spawn(NativeDatabase.memory);
    registerDatabase(AppDatabase.connected(await databaseIsolate.connect()));
    GetIt.instance.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
    SourceIo.configure(database: Future.value(databaseIsolate));
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) {
      final cookie = request.headers.value(HttpHeaders.cookieHeader);
      request.response
        ..write('工作階段 $cookie')
        ..close();
    });
    worker = await SourceWorker.spawn(
      debugName: 'SavedCookieSecrets',
      withDictionaries: false,
      database: Future.value(databaseIsolate),
    );
  });

  tearDownAll(() async {
    worker.kill(StateError('測試結束'));
    await server.close(force: true);
    await getIt<AppDatabase>().close();
    await databaseIsolate.shutdownAll();
    await directory.delete(recursive: true);
  });

  final logged = <String>[];
  setUp(() {
    logged.clear();
    AppLog.delegate = (message, _, _, _) => logged.add(message);
  });
  tearDown(() {
    AppLog.delegate = null;
    expect(logged, isNot(contains(contains('AI 修書源讀不到'))));
  });

  test('書源 isolate 抓的網頁把上次登入的 Cookie 印出來：給 AI 前遮掉', () async {
    final site = 'http://127.0.0.1:${server.port}';
    final page = await worker.run(_fetch(site));
    expect(page, contains('served-login-123'), reason: '抓網頁時照常帶上');

    final secrets = await aiRepairSecretsOf(_source(site));

    expect(redactAiRepairSecrets(page, secrets), '工作階段 sid=$aiRepairRedacted');
  });

  test('同網站的子網域這次還沒用過：它存著的登入也算', () async {
    expect(
      await aiRepairSecretsOf(_source('https://www.site.example#備註')),
      containsAll(['saved-login-123', 'subdomain-login-123']),
    );
  });

  test('中文網域照送出的網址找', () async {
    expect(
      await aiRepairSecretsOf(_source('https://例.example')),
      contains('idn-login-123'),
    );
  });

  test('搜尋、接口放在別的網域：那邊存著的登入也算，說明裡的網址不算', () async {
    await CookieStore().setCookie(
      'https://api.elsewhere.example/',
      'token=rule-login-123',
    );
    final source = _source('https://new.example')
      ..searchUrl = 'https://api.elsewhere.example/s?q={{key}}'
      ..ruleContent = ContentRule(
        content: "@js:java.ajax('https://script.example/c')",
      )
      ..bookSourceComment = '發布頁 https://author.example/';

    expect(await aiRepairSecretsOf(source), {
      'api-login-123',
      'api-user-login-123',
      'script-login-123',
      'rule-login-123',
    });
  });

  test('試跑連到書源沒寫過的網站：不帶它的 Cookie，但一樣遮', () async {
    final noted = <String>{};
    final stop = watchSecrets(noted);
    addTearDown(stop);

    final page = await worker.run(
      _fetchInTrial(
        'http://127.0.0.1:${server.port}',
        'http://localhost:${server.port}/',
      ),
    );

    expect(page, isNot(contains('localhost-login-123')));
    expect(noted, contains('localhost-login-123'));
    expect(noted, isNot(contains('saved-login-123')));
  });

  test('沒存過 Cookie 的網站：沒有要遮的', () async {
    expect(await aiRepairSecretsOf(_source('https://new.example')), isEmpty);
  });

  test('一個 Cookie 檔寫壞了：同網站其他的照樣遮', () async {
    expect(await aiRepairSecretsOf(_source('https://broken.example')), {
      'beside-broken-123',
    });
  });
}

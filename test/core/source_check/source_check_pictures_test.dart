import 'dart:async';
import 'dart:io';

import 'package:drift/isolate.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/constant/source_type.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/engine/source_isolate/source_isolate.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/network/network_service.dart';
import 'package:night_reader/core/source_check/source_check_isolate.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../features/comic_reader/comic_test_pages.dart';
import '../../test_helper.dart';

/// 走真的 [spawnSourceCheck]：在書源 worker 裡照規則從本機網站搜尋、讀目錄與
/// 正文，再抓第 1 章的圖，確認抓圖那條路要的東西 worker 裡都有。
void main() {
  NetworkTestBinding.ensureInitialized();

  late HttpServer server;
  late String site;
  late DriftIsolate databaseIsolate;
  late AppDatabase db;
  // 依第幾張圖回應；測試各自換掉。
  late FutureOr<void> Function(HttpRequest request, String picture) picture;
  final asked = <String>[];

  setUpAll(() async {
    quickJsUnavailableReason();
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
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    site = 'http://${server.address.address}:${server.port}';
    server.listen((request) async {
      final path = request.uri.path;
      final response = request.response;
      if (path == '/pic') {
        final id = request.uri.queryParameters['id']!;
        asked.add(id);
        await picture(request, id);
        return;
      }
      response.headers.contentType = ContentType.html;
      response.write(switch (path) {
        '/rank' => '<a class="book" href="/book">本站漫畫</a>',
        '/search' when request.uri.queryParameters['q'] == '本站漫畫' =>
          '<a class="book" href="/book">本站漫畫</a>',
        '/book' => '<h1>本站漫畫</h1><a class="ch" href="/c/1">第1話</a>',
        '/c/1' => '<p>$site/pic?id=1</p><p>$site/pic?id=2</p>',
        _ => '<p>沒有</p>',
      });
      await response.close();
    });
  });

  setUp(asked.clear);

  tearDownAll(() async {
    await server.close(force: true);
    await db.close();
    await databaseIsolate.shutdownAll();
    await GetIt.instance.reset();
  });

  BookSource source({String? imageDecode}) => BookSource(
    bookSourceUrl: site,
    bookSourceName: '漫畫站',
    bookSourceType: SourceType.image,
    header: '{"X-Source":"comic"}',
    searchUrl: '/search?q={{key}}',
    exploreUrl: '排行::/rank',
    ruleSearch: SearchRule(
      bookList: 'class.book',
      name: 'text',
      bookUrl: 'href',
    ),
    ruleBookInfo: BookInfoRule(name: 'tag.h1@text'),
    ruleToc: TocRule(
      chapterList: 'class.ch',
      chapterName: 'text',
      chapterUrl: 'href',
    ),
    ruleContent: ContentRule(content: 'tag.p@text', imageDecode: imageDecode),
  );

  Future<SourceCheckIsolateHandle> spawn(
    BookSource source, {
    int seconds = 10,
  }) => spawnSourceCheck(
    source,
    IsolateCheckConfig(
      keyword: '站上沒有',
      timeoutSeconds: seconds,
      checkSearch: true,
      checkDiscovery: false,
      checkInfo: true,
      checkCategory: true,
      checkContent: true,
    ),
    const Duration(seconds: 50),
    openWorker: (stop) => SourceWorker.spawn(
      debugName: 'SourceCheck',
      withDictionaries: false,
      database: Future.value(databaseIsolate),
      cancelToken: stop,
    ),
  );

  Future<SourceCheckIsolateResult> check(
    BookSource source, {
    int seconds = 10,
  }) async => (await (await spawn(source, seconds: seconds)).result)!;

  Future<void> answer(
    HttpRequest request,
    List<int> bytes, {
    String type = 'image/png',
  }) async {
    request.response.headers.set(HttpHeaders.contentTypeHeader, type);
    request.response.add(bytes);
    await request.response.close();
  }

  test('a comic whose keyword and picture addresses are unusual is healthy: '
      'the picture is asked for with the headers of the source', () async {
    String? header;
    picture = (request, _) {
      header = request.headers.value('x-source');
      return answer(request, stripedPng(2, 2, 0, 0));
    };
    final result = await check(source());

    expect(result.isHealthy, isTrue, reason: result.logs.join('\n'));
    expect(asked, ['1']);
    expect(header, 'comic');
  });

  test('a picture is decoded by the rule of the source first', () async {
    picture = (request, _) => answer(request, [
      for (final byte in stripedPng(2, 2, 0, 0)) byte ^ 0x01,
    ], type: 'application/octet-stream');
    const decode =
        'var out = []; for (var i = 0; i < result.length; i++) '
        'out.push(result[i] ^ 0x01); out';

    final decoded = await check(source(imageDecode: decode));
    expect(decoded.isHealthy, isTrue, reason: decoded.logs.join('\n'));

    final locked = await check(source());
    expect(locked.message, contains('圖片打不開：網站回的不是圖'));
    // 解不開的位元組不當成文字寫進診斷。
    final report = locked.diagnostics.single;
    expect(report, allOf(contains('/pic?id=1'), contains('/pic?id=2')));
    expect(report, matches(RegExp(r'^[^\x00-\x09\x0B-\x1F\uFFFD]*$')));
  });

  test('an error page instead of the first picture is made up for by the '
      'second', () async {
    picture = (request, id) => id == '1'
        ? answer(request, '<p>禁止</p>'.codeUnits, type: 'text/html')
        : answer(request, stripedPng(2, 2, 0, 0));
    final result = await check(source());

    expect(result.isHealthy, isTrue, reason: result.logs.join('\n'));
    expect(asked, ['1', '2']);
  });

  /// 圖一直沒送完；連線斷了就完成。
  (Future<void> started, Future<void> dropped) neverEnds() {
    final started = Completer<void>();
    final dropped = Completer<void>();
    picture = (request, id) async {
      if (id == '2') return answer(request, stripedPng(2, 2, 0, 0));
      final socket = await request.response.detachSocket();
      socket.listen(
        (_) {},
        onError: (_) {},
        onDone: () {
          if (!dropped.isCompleted) dropped.complete();
          socket.destroy();
        },
      );
      started.complete();
    };
    return (started.future, dropped.future);
  }

  test('a picture past the time limit is dropped, not left loading', () async {
    final (_, dropped) = neverEnds();
    final result = await check(source(), seconds: 2);

    expect(result.isHealthy, isTrue, reason: result.logs.join('\n'));
    expect(asked, ['1', '2']);
    await dropped.timeout(const Duration(seconds: 5));
  });

  test('a check that is stopped drops the picture it was loading', () async {
    final (started, dropped) = neverEnds();
    final handle = await spawn(source(), seconds: 30);
    await started.timeout(const Duration(seconds: 20));
    handle.abort();

    expect(await handle.result, isNull);
    await dropped.timeout(const Duration(seconds: 5));
  });
}

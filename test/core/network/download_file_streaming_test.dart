import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/engine/analyze_url.dart';
import 'package:night_reader/core/network/local_network.dart';
import 'package:night_reader/core/network/network_service.dart';
import 'package:night_reader/core/network/response_limits.dart';
import 'package:path/path.dart' as p;

import '../../test_helper.dart';

/// 不用 [TestWidgetsFlutterBinding]：它把 HttpClient 換成一律回 400，這個
/// 檔案要連本機的假伺服器（同 `response_limits_test.dart`）。
class _MinimalServicesBinding extends BindingBase
    with SchedulerBinding, ServicesBinding {
  static _MinimalServicesBinding? _instance;

  static _MinimalServicesBinding ensureInitialized() =>
      _instance ??= _MinimalServicesBinding();
}

/// 假伺服器回 [bytes]。
Future<void> _send(HttpResponse response, List<int> bytes) async {
  response.headers.contentType = ContentType.binary;
  response.add(bytes);
  await response.close();
}

/// 直接寫 HTTP 回應：測傳輸層自己決定的長度（chunked、gzip）。
Future<void> _rawResponse(
  HttpRequest request,
  String headers,
  List<int> body,
) async {
  final socket = await request.response.detachSocket(writeHeaders: false);
  socket.write('HTTP/1.1 200 OK\r\n$headers\r\n\r\n');
  socket.add(body);
  await socket.flush();
  await socket.close();
}

void main() {
  setupTestDI();
  _MinimalServicesBinding.ensureInitialized();

  late HttpServer server;
  late String baseUrl;
  late Future<void> Function(HttpRequest request) handler;
  late Directory dir;

  setUpAll(() async {
    await NetworkService().init();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    baseUrl = 'http://${server.address.address}:${server.port}';
    server.listen((request) async {
      try {
        await handler(request);
      } catch (_) {
        // 客戶端中途取消時回應寫不進去。
      }
    });
  });

  tearDownAll(() async {
    await server.close(force: true);
  });

  setUp(() async {
    handler = (request) => _send(request.response, utf8.encode('ok'));
    dir = await Directory.systemTemp.createTemp('night_reader_download');
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  /// 本機的網站照本機書源放行（ADR 0089）。
  Future<T> asLocal<T>(Future<T> Function() body) =>
      SourceNetPolicy.run(SourceNetPolicy.forSourceUrl(baseUrl), body);

  Future<void> download(
    File target, {
    String path = '/file',
    CancelToken? cancelToken,
  }) => asLocal(
    () =>
        AnalyzeUrl('$baseUrl$path')
            .downloadToFile(target, cancelToken: cancelToken),
  );

  List<String> names() => [
    for (final entity in dir.listSync()) p.basename(entity.path),
  ];

  test('writes the response bytes to the file', () async {
    final bytes = List<int>.generate(200 * 1024, (i) => i % 251);
    handler = (request) => _send(request.response, bytes);
    final target = File(p.join(dir.path, 'book.txt'));

    await download(target);

    expect(target.readAsBytesSync(), bytes);
    expect(names(), ['book.txt']);
  });

  // ADR 0094：`java.downloadFile` 改成邊收邊寫之後，32 MiB 以上、256 MiB
  // 以下的下載不再被位元組上限擋下。這裡把兩個上限都調小，模擬那一段大小。
  test(
    'a download between the byte limit and the file limit succeeds',
    () async {
      final byteLimit = ResponseLimits.maxByteBytes;
      final fileLimit = ResponseLimits.maxFileBytes;
      ResponseLimits.maxByteBytes = 1000;
      ResponseLimits.maxFileBytes = 5000;
      addTearDown(() {
        ResponseLimits.maxByteBytes = byteLimit;
        ResponseLimits.maxFileBytes = fileLimit;
      });
      handler = (request) => _send(request.response, List.filled(2000, 65));
      final target = File(p.join(dir.path, 'big.bin'));

      await download(target);

      expect(target.lengthSync(), 2000);
    },
  );

  test('a download over the file limit leaves no file', () async {
    final before = ResponseLimits.maxFileBytes;
    ResponseLimits.maxFileBytes = 1000;
    addTearDown(() => ResponseLimits.maxFileBytes = before);
    handler = (request) => _send(request.response, List.filled(2000, 65));
    final target = File(p.join(dir.path, 'big.bin'));

    await expectLater(
      download(target),
      throwsA(
        predicate(
          (error) => responseLimitOf(error)?.message.contains('沒有下載') ?? false,
        ),
      ),
    );
    expect(target.existsSync(), isFalse);
    expect(names(), isEmpty);
  });

  test(
    'gzip growing past the file limit is counted after decompression',
    () async {
      final before = ResponseLimits.maxFileBytes;
      ResponseLimits.maxFileBytes = 1000;
      addTearDown(() => ResponseLimits.maxFileBytes = before);
      // 表頭宣告的是壓縮後的大小（遠小於上限），解開後才超過。
      final body = List.filled(50000, 97);
      final compressed = gzip.encode(body);
      handler = (request) => _rawResponse(
        request,
        'Content-Length: ${compressed.length}\r\n'
        'Content-Encoding: gzip\r\n'
        'Content-Type: application/octet-stream',
        compressed,
      );
      final target = File(p.join(dir.path, 'zipped.bin'));

      await expectLater(
        download(target),
        throwsA(predicate((error) => responseLimitOf(error) != null)),
      );
      expect(target.existsSync(), isFalse);
      expect(names(), isEmpty);
    },
  );

  test('data: URLs are written as before', () async {
    final target = File(p.join(dir.path, 'data.bin'));

    await AnalyzeUrl('data:application/octet-stream;base64,5aSc6K6A')
        .downloadToFile(target);

    expect(utf8.decode(target.readAsBytesSync()), '夜讀');
  });

  test('a data: URL over the file limit is refused', () async {
    final before = ResponseLimits.maxFileBytes;
    ResponseLimits.maxFileBytes = 2;
    addTearDown(() => ResponseLimits.maxFileBytes = before);
    final target = File(p.join(dir.path, 'data.bin'));

    await expectLater(
      AnalyzeUrl('data:application/octet-stream;base64,5aSc6K6A')
          .downloadToFile(target),
      throwsA(predicate((error) => responseLimitOf(error) != null)),
    );
    expect(target.existsSync(), isFalse);
  });

  test('a redirect is followed and the final response is written', () async {
    final requests = <String>[];
    handler = (request) async {
      requests.add(request.uri.path);
      if (request.uri.path == '/start') {
        request.response.statusCode = HttpStatus.found;
        request.response.headers.set(HttpHeaders.locationHeader, '/final');
        await request.response.close();
        return;
      }
      await _send(request.response, utf8.encode('轉址後的內容'));
    };
    final target = File(p.join(dir.path, 'redirect.txt'));

    await download(target, path: '/start');

    expect(target.readAsStringSync(), '轉址後的內容');
    expect(requests, ['/start', '/final']);
  });

  // 轉址前要放掉舊回應的串流：dio 包在外面那層的取消傳不到底下的連線，
  // 用 adapter 放的函式直接取消實際的訂閱。
  test('a stream response can be released without reading it', () async {
    var cancelled = false;
    final source = StreamController<Uint8List>(
      onCancel: () => cancelled = true,
    );
    addTearDown(source.close);
    final body = ResponseBody(
      source.stream,
      302,
      headers: {
        'location': ['/final'],
      },
    );
    await applyResponseLimit(
      body,
      RequestOptions(
        path: '$baseUrl/start',
        responseType: ResponseType.stream,
        extra: {
          ResponseLimit.extraKey: const ResponseLimit(
            maxBytes: 1000,
            message: '太大',
          ),
        },
      ),
    );
    final cancel = body.extra[ResponseLimits.streamCancelKey];

    expect(cancel, isA<void Function()>());
    (cancel! as void Function())();
    await Future<void>.delayed(Duration.zero);

    expect(cancelled, isTrue);
  });

  test('a limited stream is not read before someone listens', () async {
    var listened = false;
    final source = StreamController<Uint8List>(onListen: () => listened = true);
    addTearDown(source.close);
    final body = ResponseBody(source.stream, 200);
    await applyResponseLimit(
      body,
      RequestOptions(
        path: '$baseUrl/file',
        responseType: ResponseType.stream,
        extra: {
          ResponseLimit.extraKey: const ResponseLimit(
            maxBytes: 1000,
            message: '太大',
          ),
        },
      ),
    );
    await Future<void>.delayed(Duration.zero);

    expect(listened, isFalse);
    final subscription = body.stream.listen(null);
    addTearDown(subscription.cancel);
    expect(listened, isTrue);
  });

  test('a cancelled data: download keeps the existing target', () async {
    final target = File(p.join(dir.path, 'data.bin'))..writeAsStringSync('舊的');
    final cancelToken = CancelToken()..cancel();

    await expectLater(
      AnalyzeUrl('data:application/octet-stream;base64,5aSc6K6A')
          .downloadToFile(target, cancelToken: cancelToken),
      throwsA(isA<DioException>()),
    );
    expect(target.readAsStringSync(), '舊的');
    expect(
      dir.listSync().where((entry) => entry.path.endsWith('.part')),
      isEmpty,
    );
  });

  test('cancelling mid-write leaves no partial or target file', () async {
    final sent = Completer<void>();
    final release = Completer<void>();
    handler = (request) async {
      request.response.headers.contentType = ContentType.binary;
      request.response.add(List.filled(64 * 1024, 65));
      await request.response.flush();
      sent.complete();
      await release.future;
      await request.response.close();
    };
    final target = File(p.join(dir.path, 'cancelled.bin'));
    final cancelToken = CancelToken();
    addTearDown(() {
      if (!release.isCompleted) release.complete();
    });

    final pending = download(target, cancelToken: cancelToken);
    await sent.future.timeout(const Duration(seconds: 10));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    cancelToken.cancel();

    await expectLater(
      pending,
      throwsA(
        predicate(
          (error) =>
              error is DioException && error.type == DioExceptionType.cancel,
        ),
      ),
    );
    expect(target.existsSync(), isFalse);
    expect(names(), isEmpty);
    release.complete();
  });

  test('two downloads of the same URL do not collide', () async {
    final bytes = List<int>.generate(100 * 1024, (i) => i % 251);
    handler = (request) async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await _send(request.response, bytes);
    };
    final target = File(p.join(dir.path, 'same.bin'));

    await Future.wait([
      download(target, path: '/same'),
      download(target, path: '/same'),
    ]);

    expect(target.readAsBytesSync(), bytes);
    expect(names(), ['same.bin']);
  });

  test('a failed download keeps the existing target', () async {
    final before = ResponseLimits.maxFileBytes;
    ResponseLimits.maxFileBytes = 1000;
    addTearDown(() => ResponseLimits.maxFileBytes = before);
    handler = (request) => _send(request.response, List.filled(2000, 65));
    final target = File(p.join(dir.path, 'book.txt'))
      ..writeAsStringSync('舊的內容');

    await expectLater(
      download(target),
      throwsA(predicate((error) => responseLimitOf(error) != null)),
    );

    expect(target.readAsStringSync(), '舊的內容');
    expect(names(), ['book.txt']);
  });

  // 同 [AnalyzeUrl.getByteArray]：不是 2xx 不丟錯，照 `retry` 再送，最後一次
  // 的回應就是下載到的內容。
  test('a failed status is retried and the last response is written', () async {
    var hits = 0;
    handler = (request) async {
      hits++;
      request.response.statusCode = HttpStatus.notFound;
      request.response.write('not found');
      await request.response.close();
    };
    final target = File(p.join(dir.path, 'missing.txt'));

    await asLocal(
      () => AnalyzeUrl('$baseUrl/missing,{"retry":1}').downloadToFile(target),
    );

    expect(hits, 2);
    expect(target.readAsStringSync(), 'not found');
  });

  test('a server that recovers on the retry is written', () async {
    var hits = 0;
    handler = (request) async {
      if (hits++ == 0) {
        request.response.statusCode = HttpStatus.serviceUnavailable;
        request.response.write('busy');
        await request.response.close();
        return;
      }
      await _send(request.response, utf8.encode('好了'));
    };
    final target = File(p.join(dir.path, 'recovered.txt'));

    await asLocal(
      () => AnalyzeUrl('$baseUrl/flaky,{"retry":1}').downloadToFile(target),
    );

    expect(hits, 2);
    expect(target.readAsStringSync(), '好了');
  });
}

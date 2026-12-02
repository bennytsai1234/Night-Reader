import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/io_client.dart';
import 'package:night_reader/core/engine/analyze_url.dart';
import 'package:night_reader/core/engine/js/extensions/js_jsoup_http.dart';
import 'package:night_reader/core/engine/web_book/illustration_fetcher.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/storage/book_illustration_storage.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/network/local_network.dart';
import 'package:night_reader/core/network/network_service.dart';
import 'package:night_reader/core/network/response_limits.dart';
import 'package:night_reader/core/network/source_proxy.dart';
import 'package:night_reader/core/network/source_tls.dart';

import '../../test_helper.dart';

/// 不用 [TestWidgetsFlutterBinding]：它把 HttpClient 換成一律回 400，這個
/// 檔案要連本機的假伺服器（同 `post_redirect_test.dart`）。
class _MinimalServicesBinding extends BindingBase
    with SchedulerBinding, ServicesBinding {
  static _MinimalServicesBinding? _instance;

  static _MinimalServicesBinding ensureInitialized() =>
      _instance ??= _MinimalServicesBinding();
}

/// 假伺服器回 [bytes]；[gzipBody] 時照 gzip 壓起來送（客戶端會自己解開）。
Future<void> _send(
  HttpResponse response,
  List<int> bytes, {
  bool gzipBody = false,
}) async {
  response.headers.contentType = ContentType.html;
  if (gzipBody) {
    response.headers.set(HttpHeaders.contentEncodingHeader, 'gzip');
    bytes = gzip.encode(bytes);
  }
  response.add(bytes);
  await response.close();
}

/// 直接寫 HTTP 回應：測表頭宣告的長度與實際內容不一致、連線中途被關。
Future<void> _rawResponse(
  HttpRequest request,
  String headers,
  List<int> body, {
  bool destroy = false,
}) async {
  final socket = await request.response.detachSocket(writeHeaders: false);
  socket.write('HTTP/1.1 200 OK\r\n$headers\r\n\r\n');
  socket.add(body);
  await socket.flush();
  if (destroy) {
    socket.destroy();
  } else {
    await socket.close();
  }
}

void main() {
  setupTestDI();
  _MinimalServicesBinding.ensureInitialized();

  late HttpServer server;
  late String baseUrl;
  late Future<void> Function(HttpRequest request) handler;

  setUpAll(() async {
    await NetworkService().init();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    baseUrl = 'http://${server.address.address}:${server.port}';
    server.listen((request) async {
      await handler(request);
    });
  });

  setUp(() {
    handler = (request) async {
      await _send(request.response, utf8.encode('ok'));
    };
  });

  tearDownAll(() async {
    await server.close(force: true);
  });

  /// 走書源的連線（[SourceProxyAdapter]），照本機書源擋區域網路。
  Dio sourceDio() {
    final dio = Dio(BaseOptions(receiveTimeout: const Duration(seconds: 10)));
    dio.httpClientAdapter = SourceProxyAdapter();
    dio.options.extra.addAll(SourceNetPolicy.forSourceUrl(baseUrl).toExtra());
    return dio;
  }

  Future<Response<List<int>>> fetch(
    String path,
    ResponseLimit limit, {
    ResponseBudget? budget,
  }) => sourceDio().get<List<int>>(
    '$baseUrl$path',
    options: Options(
      responseType: ResponseType.bytes,
      extra: {ResponseLimit.extraKey: limit, ResponseBudget.extraKey: ?budget},
    ),
  );

  const small = ResponseLimit(maxBytes: 1000, message: '這一頁太大');

  test('a text response over the limit fails that request only', () async {
    handler = (request) => _send(request.response, List.filled(2000, 65));

    await expectLater(
      fetch('/page', small),
      throwsA(
        predicate(
          (error) =>
              responseLimitOf(error)?.message == '這一頁太大' &&
              error is DioException &&
              error.type == DioExceptionType.unknown,
        ),
      ),
    );
  });

  test(
    'a response announced as over the limit fails without reading it',
    () async {
      handler = (request) => _rawResponse(
        request,
        'Content-Length: 5000\r\nContent-Type: text/html',
        const [],
      );

      await expectLater(
        fetch('/page', small),
        throwsA(predicate((error) => responseLimitOf(error) != null)),
      );
    },
  );

  test(
    'a response lying about a small Content-Length is still counted',
    () async {
      final body = ResponseBody(
        Stream.value(Uint8List.fromList(List.filled(2000, 65))),
        200,
        headers: {
          Headers.contentLengthHeader: ['10'],
        },
      );

      await expectLater(limitResponseBody(body, small), completes);
      await expectLater(
        body.stream.toList(),
        throwsA(isA<ResourceLimitException>()),
      );
    },
  );

  test(
    'gzip expanding past the limit is counted after decompression',
    () async {
      handler = (request) =>
          _send(request.response, List.filled(50000, 97), gzipBody: true);

      await expectLater(
        fetch('/page', small),
        throwsA(predicate((error) => responseLimitOf(error) != null)),
      );
    },
  );

  test(
    'a connection closed mid-body is not reported as a size limit',
    () async {
      handler = (request) => _rawResponse(
        request,
        'Content-Length: 2000\r\nContent-Type: text/html',
        List.filled(1000, 65),
        destroy: true,
      );

      await expectLater(
        fetch('/page', ResponseLimit(maxBytes: 2500, message: '太大')),
        throwsA(
          predicate(
            (error) => error is DioException && responseLimitOf(error) == null,
          ),
        ),
      );
    },
  );

  test('both parallel responses count against the batch total', () async {
    handler = (request) => _send(request.response, List.filled(800, 65));
    final budget = ResponseBudget();
    final before = ResponseLimits.maxBatchBytes;
    ResponseLimits.maxBatchBytes = 1000;
    addTearDown(() => ResponseLimits.maxBatchBytes = before);
    final large = ResponseLimit(maxBytes: 5000, message: '單頁太大');

    await Future.wait([
      fetch('/a', large, budget: budget),
      fetch('/b', large, budget: budget),
    ]).catchError((Object error) {
      expect(responseLimitOf(error)?.message, contains('大小上限'));
      return const <Response<List<int>>>[];
    });
    expect(budget.received, greaterThan(ResponseLimits.maxBatchBytes));
  });

  test('a downloaded file over the file limit is removed', () async {
    handler = (request) => _send(request.response, List.filled(2000, 65));
    final before = ResponseLimits.maxFileBytes;
    ResponseLimits.maxFileBytes = 1000;
    addTearDown(() => ResponseLimits.maxFileBytes = before);
    final dir = await Directory.systemTemp.createTemp('night_reader_limit');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/audio.mp3');

    await expectLater(
      NetworkService().dio.download(
        '$baseUrl/audio',
        file.path,
        options: Options(
          extra: {
            ...SourceNetPolicy.forSourceUrl(baseUrl).toExtra(),
            ResponseLimit.extraKey: ResponseLimits.file,
          },
        ),
      ),
      throwsA(predicate((error) => responseLimitOf(error) != null)),
    );
    expect(file.existsSync(), isFalse);
  });

  test('covers go through a limited http client of their own', () async {
    handler = (request) => _send(request.response, List.filled(2000, 65));
    final client = LimitedHttpClient(
      IOClient(sourceHttpClient(allowLocalNetwork: true)),
      small,
    );
    addTearDown(client.close);

    await expectLater(
      client.get(Uri.parse('$baseUrl/cover.jpg')),
      throwsA(isA<ResourceLimitException>()),
    );
  });

  test(
    'the import connection without a user agent still gets the limit',
    () async {
      handler = (request) => _send(request.response, List.filled(2000, 65));
      final dio = Dio();
      dio.httpClientAdapter = LimitedHttpClientAdapter(
        IOHttpClientAdapter(
          createHttpClient: () => sourceHttpClient(allowLocalNetwork: true),
        ),
      );

      await expectLater(
        dio.get<String>(
          '$baseUrl/import.json',
          options: Options(
            responseType: ResponseType.plain,
            extra: {ResponseLimit.extraKey: small},
          ),
        ),
        throwsA(predicate((error) => responseLimitOf(error) != null)),
      );
    },
  );

  test('Jsoup with maxBodySize(0) is capped by the text limit', () async {
    final before = ResponseLimits.maxTextBytes;
    ResponseLimits.maxTextBytes = 1000;
    addTearDown(() => ResponseLimits.maxTextBytes = before);
    handler = (request) => _send(request.response, List.filled(2000, 65));

    await expectLater(
      SourceNetPolicy.run(
        SourceNetPolicy.forSourceUrl(baseUrl),
        () => jsoupExecute({
          'url': '$baseUrl/page',
          'method': 'GET',
          'data': const [],
          'headers': const [],
          'cookies': const {},
          'timeout': 5000,
          'maxBodySize': 0,
          'followRedirects': true,
        })(),
      ),
      throwsA(isA<ResourceLimitException>()),
    );
  });

  test('AnalyzeUrl pages and bytes use their own limits', () async {
    final textLimit = ResponseLimits.maxTextBytes;
    final byteLimit = ResponseLimits.maxByteBytes;
    ResponseLimits.maxTextBytes = 1000;
    ResponseLimits.maxByteBytes = 1000;
    addTearDown(() {
      ResponseLimits.maxTextBytes = textLimit;
      ResponseLimits.maxByteBytes = byteLimit;
    });
    handler = (request) => _send(request.response, List.filled(2000, 65));

    Future<T> asLocal<T>(Future<T> Function() body) =>
        SourceNetPolicy.run(SourceNetPolicy.forSourceUrl(baseUrl), body);

    await expectLater(
      asLocal(() => AnalyzeUrl('$baseUrl/page').getStrResponse()),
      throwsA(predicate((error) => responseLimitOf(error) != null)),
    );
    await expectLater(
      asLocal(() => AnalyzeUrl('$baseUrl/image.jpg').getByteArray()),
      throwsA(predicate((error) => responseLimitOf(error) != null)),
    );
    await expectLater(
      asLocal(() => AnalyzeUrl('$baseUrl/raw').getResponse()),
      throwsA(predicate((error) => responseLimitOf(error) != null)),
    );
  });

  test(
    'HEAD only reads headers, so a large announced length is fine',
    () async {
      handler = (request) => _rawResponse(
        request,
        'Content-Length: 5000\r\nContent-Type: application/zip',
        const [],
      );

      final response = await sourceDio().head<List<int>>(
        '$baseUrl/big.zip',
        options: Options(
          responseType: ResponseType.bytes,
          extra: {ResponseLimit.extraKey: small},
        ),
      );
      expect(response.headers.value(Headers.contentLengthHeader), '5000');
    },
  );

  test(
    'an illustration over the limit is marked missing, not retried',
    () async {
      final byteLimit = ResponseLimits.maxByteBytes;
      ResponseLimits.maxByteBytes = 1000;
      addTearDown(() => ResponseLimits.maxByteBytes = byteLimit);
      handler = (request) => _send(request.response, List.filled(2000, 65));
      final dir = await Directory.systemTemp.createTemp('response_limits_img');
      addTearDown(() => dir.delete(recursive: true));
      final source = BookSource.fromJson({
        'bookSourceName': '插圖',
        'bookSourceUrl': baseUrl,
      });
      final book = Book(bookUrl: '$baseUrl/book/1', origin: baseUrl);
      final src = '$baseUrl/big.png';

      final pending = await SourceNetPolicy.run(
        SourceNetPolicy.forSourceUrl(baseUrl),
        () => IllustrationFetcher.fetch(
          source,
          book,
          '<img src="$src">',
          dir.path,
        ),
      );

      expect(pending, 0, reason: '太大的圖再抓也一樣，不排進下次重試');
      expect(
        File(BookIllustrationStorage.missingPathFor(dir.path, src))
            .existsSync(),
        isTrue,
      );
    },
  );
}

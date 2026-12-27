import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/transfer/receive_transfer_downloader.dart';
import 'package:night_reader/core/transfer/receive_transfer_protocol.dart';

const _token = 'AbCdEfGhIjKlMnOpQrStUv';
final _bytes = Uint8List.fromList(
  List<int>.generate(96 * 1024, (i) => i % 251),
);
final _sha = sha256.convert(_bytes).toString();

ReceiveTransferRequest _request(HttpServer server, {int? size, String? sha}) {
  final url = 'http://127.0.0.1:${server.port}/api/transfer/$_token';
  return ReceiveTransferRequest.parse(
    Uri.parse(
      'nightreader://receive?url=${Uri.encodeComponent(url)}'
      '&name=${Uri.encodeComponent('夜讀測試')}'
      '&author=${Uri.encodeComponent('作者')}'
      '&size=${size ?? _bytes.length}'
      '&sha256=${sha ?? _sha}'
      '&status=unknown&category=&tags=',
    ),
  );
}

Future<void> _sendFile(
  HttpResponse response, {
  String? filename = '夜讀.epub',
}) async {
  response.statusCode = 200;
  response.headers.set('Content-Type', 'application/epub+zip');
  if (filename != null) {
    response.headers.set(
      'Content-Disposition',
      "attachment; filename=\"book.epub\"; "
          "filename*=UTF-8''${Uri.encodeComponent(filename)}",
    );
  }
  response.contentLength = _bytes.length;
  response.add(_bytes);
  await response.close();
}

Future<void> _sendError(HttpResponse response, int status, String code) async {
  response.statusCode = status;
  response.headers.contentType = ContentType.json;
  final body = utf8.encode(jsonEncode({'code': code, 'message': code}));
  response.contentLength = body.length;
  response.add(body);
  await response.close();
}

void main() {
  late Directory tempRoot;

  setUp(() async {
    tempRoot = await Directory.systemTemp.createTemp('nr_receive_test_');
  });

  tearDown(() async {
    if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
  });

  ReceiveTransferDownloader downloader() =>
      ReceiveTransferDownloader(temporaryDir: () async => tempRoot);

  test('串流下載到 .part，驗大小與 SHA-256，成功後改名並可清理', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      await _sendFile(request.response);
    });

    final progress = <int>[];
    final result = await downloader().download(
      _request(server),
      onProgress: (received, total) {
        progress.add(received);
        expect(total, _bytes.length);
      },
    );
    expect(result.fileName, '夜讀.epub');
    expect(result.extension, 'epub');
    expect(result.size, _bytes.length);
    expect(result.sha256, _sha);
    expect(await result.file.readAsBytes(), _bytes);
    expect(progress, isNotEmpty);
    expect(progress.last, _bytes.length);
    expect(await Directory(result.workDir.path).exists(), isTrue);
    await result.cleanup();
    expect(await Directory(result.workDir.path).exists(), isFalse);
  });

  test('SHA-256 不符時失敗並清掉暫存', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async => _sendFile(request.response));

    await expectLater(
      downloader().download(_request(server, sha: List.filled(64, '0').join())),
      throwsA(
        isA<ReceiveTransferException>().having(
          (e) => e.kind,
          'kind',
          ReceiveTransferErrorKind.checksumMismatch,
        ),
      ),
    );
    expect(await tempRoot.list().toList(), isEmpty);
  });

  test('Content-Length 與深鏈 size 不符時失敗並清掉暫存', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async => _sendFile(request.response));

    await expectLater(
      downloader().download(_request(server, size: _bytes.length - 1)),
      throwsA(
        isA<ReceiveTransferException>().having(
          (e) => e.kind,
          'kind',
          ReceiveTransferErrorKind.sizeMismatch,
        ),
      ),
    );
    expect(await tempRoot.list().toList(), isEmpty);
  });

  test('沒有檔名、副檔名不在白名單都拒絕', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    var mode = 0;
    server.listen((request) {
      _sendFile(request.response, filename: mode == 0 ? null : 'book.pdf');
    });

    for (mode in [0, 1]) {
      await expectLater(
        downloader().download(_request(server)),
        throwsA(
          isA<ReceiveTransferException>().having(
            (e) => e.kind,
            'kind',
            ReceiveTransferErrorKind.unsupportedFormat,
          ),
        ),
      );
    }
    expect(await tempRoot.list().toList(), isEmpty);
  });

  test('HTTP 錯誤轉成對應錯誤種類', () async {
    final cases = <(int, String, ReceiveTransferErrorKind, int?)>[
      (404, 'token_not_found', ReceiveTransferErrorKind.notFound, null),
      (410, 'token_expired', ReceiveTransferErrorKind.tokenExpired, 410),
      (410, 'token_used', ReceiveTransferErrorKind.tokenUsed, 410),
      (
        415,
        'extension_not_allowed',
        ReceiveTransferErrorKind.unsupportedFormat,
        null,
      ),
      (413, 'file_too_large', ReceiveTransferErrorKind.tooLarge, null),
      (409, 'not_uploadable', ReceiveTransferErrorKind.server, 409),
      (500, 'boom', ReceiveTransferErrorKind.server, 500),
    ];
    for (final (status, code, kind, statusCode) in cases) {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen(
        (request) async => _sendError(request.response, status, code),
      );

      await expectLater(
        downloader().download(_request(server)),
        throwsA(
          isA<ReceiveTransferException>()
              .having((e) => e.kind, 'kind', kind)
              .having((e) => e.statusCode, 'statusCode', statusCode),
        ),
        reason: '$status $code',
      );
      await server.close(force: true);
      expect(await tempRoot.list().toList(), isEmpty);
    }
  });

  test('已取消的 CancelToken 直接回取消', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async => _sendFile(request.response));

    final cancel = CancelToken()..cancel();
    await expectLater(
      downloader().download(_request(server), cancelToken: cancel),
      throwsA(
        isA<ReceiveTransferException>().having(
          (e) => e.kind,
          'kind',
          ReceiveTransferErrorKind.cancelled,
        ),
      ),
    );
    expect(await tempRoot.list().toList(), isEmpty);
  });
}

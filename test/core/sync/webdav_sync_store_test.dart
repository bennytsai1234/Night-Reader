import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/sync/sync_store.dart';
import 'package:night_reader/core/sync/webdav_sync_store.dart';

/// 記在記憶體裡的 WebDAV 伺服器：檢查帳密、資料夾要先建、PUT 照 If-Match
/// 與 If-None-Match 比對 ETag。
class _FakeWebDav implements HttpClientAdapter {
  final Set<String> folders = {'/dav/'};
  final Map<String, (Uint8List, int)> files = {};
  final List<String> log = [];

  /// 讀寫這些路徑時回 403（只有這幾份被拒絕）。
  final Set<String> forbidden = {};

  /// 一律回這個狀態碼（模擬限流、伺服器故障）；null 時照常。
  int? failWith;
  String auth = 'Basic ${base64.encode(utf8.encode('me:pw'))}';

  /// 這些路徑的 GET／HEAD 回這個 Content-Length（模擬伺服器先說檔案多大，
  /// 內容其實還沒送）。
  final Map<String, int> declaredLengths = {};

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final path = options.uri.path;
    log.add('${options.method} $path');
    if (options.headers['Authorization'] != auth) return _status(401);
    if (forbidden.contains(path)) return _status(403);
    if (failWith case final status?) return _status(status);
    final parent = path.substring(
      0,
      path.lastIndexOf('/', path.length - 2) + 1,
    );
    switch (options.method) {
      case 'PROPFIND':
        return _status(folders.contains(path) ? 207 : 404);
      case 'MKCOL':
        if (folders.contains(path)) return _status(405);
        if (!folders.contains(parent)) return _status(409);
        folders.add(path);
        return _status(201);
      case 'GET' || 'HEAD':
        final file = files[path];
        if (file == null) return _status(404);
        return ResponseBody.fromBytes(
          options.method == 'HEAD' ? Uint8List(0) : file.$1,
          200,
          headers: {
            'etag': ['"${file.$2}"'],
            if (declaredLengths[path] case final length?)
              'content-length': ['$length'],
          },
        );
      case 'PUT':
        final dir = path.substring(0, path.lastIndexOf('/') + 1);
        if (!folders.contains(dir)) return _status(409);
        final current = files[path];
        final ifMatch = options.headers['If-Match'];
        if (ifMatch != null && ifMatch != '"${current?.$2}"') {
          return _status(412);
        }
        if (options.headers['If-None-Match'] == '*' && current != null) {
          return _status(412);
        }
        final body = <int>[];
        await for (final chunk in requestStream!) {
          body.addAll(chunk);
        }
        files[path] = (Uint8List.fromList(body), (current?.$2 ?? 0) + 1);
        return _status(current == null ? 201 : 204);
      case 'DELETE':
        return _status(files.remove(path) == null ? 404 : 204);
    }
    return _status(405);
  }

  ResponseBody _status(int code) => ResponseBody.fromBytes(Uint8List(0), code);

  @override
  void close({bool force = false}) {}
}

/// 回一個串流下載：超限時 store 要取消，[canceled] 才變 true。
class _StreamingServer implements HttpClientAdapter {
  _StreamingServer({this.declaredLength, this.chunks = const []});

  final int? declaredLength;
  final List<Uint8List> chunks;
  bool canceled = false;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final controller = StreamController<Uint8List>();
    unawaited(
      cancelFuture?.then((_) {
        canceled = true;
        controller.close();
      }),
    );
    for (final chunk in chunks) {
      controller.add(chunk);
    }
    return ResponseBody(
      controller.stream,
      200,
      headers: {
        'etag': ['"1"'],
        if (declaredLength case final length?) 'content-length': ['$length'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late _FakeWebDav server;

  WebDavSyncStore store({String password = 'pw'}) => WebDavSyncStore(
    url: 'https://dav.example.com/dav',
    user: 'me',
    password: password,
    dio: Dio()..httpClientAdapter = server,
  );

  setUp(() => server = _FakeWebDav());

  test(
    'check creates the folder; files round-trip with their version',
    () async {
      await store().check();
      expect(server.folders, contains('/dav/NightReader/'));

      expect(await store().read('progress.json'), isNull);
      await store().write('progress.json', '{"中文":1}', ifAbsent: true);
      final file = await store().read('progress.json');
      expect(file!.content, '{"中文":1}');
      expect(file.version, '"1"');
    },
  );

  test(
    'a file over the data limit fails only this file, without reading it',
    () async {
      final limited = WebDavSyncStore(
        url: 'https://dav.example.com/dav',
        user: 'me',
        password: 'pw',
        dio: Dio()..httpClientAdapter = server,
        maxDataFileBytes: 16,
      );
      await limited.write('big.json', 'x' * 17);
      await expectLater(
        limited.read('big.json'),
        throwsA(
          isA<SyncStoreException>()
              .having((error) => error.wholeSpace, 'wholeSpace', isFalse)
              .having((error) => error.message, 'message', contains('太大')),
        ),
      );

      await limited.write('ok.json', 'x' * 16);
      expect((await limited.read('ok.json'))!.content, 'x' * 16);
    },
  );

  test(
    'a declared Content-Length over the limit stops before the body',
    () async {
      final limited = WebDavSyncStore(
        url: 'https://dav.example.com/dav',
        user: 'me',
        password: 'pw',
        dio: Dio()..httpClientAdapter = server,
        maxDataFileBytes: 16,
      );
      await limited.write('early.json', 'x');
      server.declaredLengths['/dav/NightReader/early.json'] = 17;

      await expectLater(
        limited.read('early.json'),
        throwsA(
          isA<SyncStoreException>()
              .having((error) => error.wholeSpace, 'wholeSpace', isFalse)
              .having((error) => error.message, 'message', contains('太大')),
        ),
      );
    },
  );

  test('取消 Content-Length 超限的下載', () async {
    final streamServer = _StreamingServer(declaredLength: 17);
    final limited = WebDavSyncStore(
      url: 'https://dav.example.com/dav',
      user: 'me',
      password: 'pw',
      dio: Dio()..httpClientAdapter = streamServer,
      maxDataFileBytes: 16,
    );

    await expectLater(
      limited.read('big.json'),
      throwsA(isA<SyncStoreException>()),
    );
    await Future<void>.delayed(Duration.zero);

    expect(streamServer.canceled, isTrue);
  });

  test('邊收邊計數超限時也取消下載', () async {
    final streamServer = _StreamingServer(
      chunks: [Uint8List(10), Uint8List(10)],
    );
    final limited = WebDavSyncStore(
      url: 'https://dav.example.com/dav',
      user: 'me',
      password: 'pw',
      dio: Dio()..httpClientAdapter = streamServer,
      maxDataFileBytes: 16,
    );

    await expectLater(
      limited.read('big.json'),
      throwsA(isA<SyncStoreException>()),
    );
    await Future<void>.delayed(Duration.zero);

    expect(streamServer.canceled, isTrue);
  });

  test('a book file over the original limit fails only this file', () async {
    final limited = WebDavSyncStore(
      url: 'https://dav.example.com/dav',
      user: 'me',
      password: 'pw',
      dio: Dio()..httpClientAdapter = server,
      maxOriginalFileBytes: 8,
    );
    await limited.writeBytes('book_big.epub', Uint8List(9));
    await expectLater(
      limited.readBytes('book_big.epub'),
      throwsA(
        isA<SyncStoreException>()
            .having((error) => error.wholeSpace, 'wholeSpace', isFalse)
            .having((error) => error.message, 'message', contains('太大')),
      ),
    );

    await limited.writeBytes('book_ok.epub', Uint8List(8));
    expect(await limited.readBytes('book_ok.epub'), hasLength(8));
  });

  test('the version can be asked without downloading the file', () async {
    expect(await store().version('p.json'), isNull);
    await store().write('p.json', 'one');
    final expected = (await store().read('p.json'))!.version;
    server.log.clear();
    expect(await store().version('p.json'), expected);
    expect(server.log.where((line) => line.startsWith('GET')), isEmpty);
  });

  test('a write over a newer version is a conflict', () async {
    await store().write('p.json', 'one');
    final first = await store().read('p.json');
    await store().write('p.json', 'two', ifVersion: first!.version);
    await expectLater(
      store().write('p.json', 'three', ifVersion: first.version),
      throwsA(isA<SyncConflict>()),
    );
    await expectLater(
      store().write('p.json', 'four', ifAbsent: true),
      throwsA(isA<SyncConflict>()),
    );
    expect((await store().read('p.json'))!.content, 'two');
  });

  test('the folder is created on the first write', () async {
    await store().write('p.json', 'x');
    expect(server.log, [
      'PUT /dav/NightReader/p.json',
      'MKCOL /dav/NightReader/',
      'PUT /dav/NightReader/p.json',
    ]);
  });

  test('a book file is written, read back byte for byte and deleted', () async {
    final bytes = Uint8List.fromList([0, 255, 31, 139, 8, 0]);
    expect(await store().readBytes('book_x.epub'), isNull);

    await store().writeBytes('book_x.epub', bytes);
    expect(await store().readBytes('book_x.epub'), bytes);
    expect(server.log.where((line) => line.startsWith('MKCOL')), hasLength(1));

    await store().delete('book_x.epub');
    expect(await store().readBytes('book_x.epub'), isNull);
    // 本來就沒有也正常結束。
    await store().delete('book_x.epub');
  });

  test('wrong password and missing address are reported plainly', () async {
    await expectLater(
      store(password: 'bad').check(),
      throwsA(
        isA<SyncStoreException>().having(
          (e) => e.message,
          'message',
          '帳號或密碼不對',
        ),
      ),
    );
    server.folders.clear();
    await expectLater(
      store().check(),
      throwsA(
        isA<SyncStoreException>().having(
          (e) => e.message,
          'message',
          '這個網址找不到 WebDAV',
        ),
      ),
    );
  });

  test('one refused file fails alone; a wrong password fails the whole '
      'space', () async {
    server.forbidden.add('/dav/NightReader/p.json');
    await expectLater(
      store().read('p.json'),
      throwsA(
        isA<SyncStoreException>().having(
          (e) => e.wholeSpace,
          'wholeSpace',
          false,
        ),
      ),
    );
    expect(await store().read('q.json'), isNull);

    await expectLater(
      store(password: 'bad').read('q.json'),
      throwsA(
        isA<SyncStoreException>().having(
          (e) => e.wholeSpace,
          'wholeSpace',
          true,
        ),
      ),
    );
  });

  test('rate limiting and a server failure stop the whole round', () async {
    for (final status in [429, 503]) {
      server.failWith = status;
      await expectLater(
        store().readBytes('book_x.epub'),
        throwsA(
          isA<SyncStoreException>().having(
            (e) => e.wholeSpace,
            'wholeSpace',
            true,
          ),
        ),
      );
    }
  });
}

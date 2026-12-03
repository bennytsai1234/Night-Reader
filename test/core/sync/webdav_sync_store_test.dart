import 'dart:async';
import 'dart:convert';
import 'dart:io';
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

  /// 每次 PUT 帶的 Content-Length。
  final List<Object?> putLengths = [];

  /// 每次請求帶的 receiveTimeout。
  final List<Duration?> receiveTimeouts = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final path = options.uri.path;
    log.add('${options.method} $path');
    receiveTimeouts.add(options.receiveTimeout);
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
        putLengths.add(options.headers[Headers.contentLengthHeader]);
        final dir = path.substring(0, path.lastIndexOf('/') + 1);
        if (!folders.contains(dir)) {
          // 真的伺服器在回錯誤前就收完了內容：重試要從頭再讀一次檔。
          await requestStream?.drain<void>();
          return _status(409);
        }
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

/// 上傳時收下前幾段就停住（模擬網路慢），等斷線；[received] 是收到的量。
class _StallingUpload implements HttpClientAdapter {
  int received = 0;
  bool canceled = false;
  final Completer<void> started = Completer<void>();

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final stopped = Completer<void>();
    unawaited(
      cancelFuture?.then((_) {
        canceled = true;
        stopped.complete();
      }),
    );
    late final StreamSubscription<Uint8List> subscription;
    subscription = requestStream!.listen((chunk) {
      received += chunk.length;
      subscription.pause();
      if (!started.isCompleted) started.complete();
    });
    await stopped.future;
    await subscription.cancel();
    return ResponseBody.fromBytes(Uint8List(0), 499);
  }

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

  late Directory dir;

  setUp(() async {
    server = _FakeWebDav();
    dir = await Directory.systemTemp.createTemp('webdav_store_test');
  });
  tearDown(() => dir.delete(recursive: true));

  /// 這台的一個檔，內容是 [bytes]。
  String file(String name, List<int> bytes) =>
      (File('${dir.path}/$name')..writeAsBytesSync(bytes)).path;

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

  test('a book file over the original limit fails only this file and '
      'leaves nothing behind', () async {
    final target = '${dir.path}/got.epub';
    await store().upload('book_big.epub', file('big.epub', Uint8List(9)));
    await expectLater(
      store().download('book_big.epub', target, maxBytes: 8, tooLarge: '太大了'),
      throwsA(
        isA<SyncStoreException>()
            .having((error) => error.wholeSpace, 'wholeSpace', isFalse)
            .having((error) => error.message, 'message', '太大了'),
      ),
    );
    expect(File(target).existsSync(), isFalse);

    await store().upload('book_ok.epub', file('ok.epub', Uint8List(8)));
    expect(
      await store().download(
        'book_ok.epub',
        target,
        maxBytes: 8,
        tooLarge: '太大了',
      ),
      isTrue,
    );
    expect(File(target).lengthSync(), 8);
  });

  test('a book file over the limit while streaming stops the download and '
      'leaves nothing behind', () async {
    final streamServer = _StreamingServer(
      chunks: [Uint8List(10), Uint8List(10)],
    );
    final target = '${dir.path}/got.epub';
    await expectLater(
      WebDavSyncStore(
        url: 'https://dav.example.com/dav',
        user: 'me',
        password: 'pw',
        dio: Dio()..httpClientAdapter = streamServer,
      ).download('book.epub', target, maxBytes: 16, tooLarge: '太大了'),
      throwsA(isA<SyncStoreException>()),
    );
    await Future<void>.delayed(Duration.zero);

    expect(streamServer.canceled, isTrue);
    expect(File(target).existsSync(), isFalse);
  });

  test('cancelling a download drops the connection and leaves nothing '
      'behind', () async {
    final streamServer = _StreamingServer(chunks: [Uint8List(10)]);
    final target = '${dir.path}/got.epub';
    final cancel = Completer<void>();
    final download =
        WebDavSyncStore(
          url: 'https://dav.example.com/dav',
          user: 'me',
          password: 'pw',
          dio: Dio()..httpClientAdapter = streamServer,
        ).download(
          'book.epub',
          target,
          maxBytes: 1 << 20,
          tooLarge: '太大了',
          cancel: cancel.future,
        );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    cancel.complete();

    await expectLater(download, throwsA(isA<SyncCancelled>()));
    expect(streamServer.canceled, isTrue);
    expect(File(target).existsSync(), isFalse);
  });

  test('cancelling an upload drops the connection', () async {
    final stalling = _StallingUpload();
    final cancel = Completer<void>();
    final upload =
        WebDavSyncStore(
          url: 'https://dav.example.com/dav',
          user: 'me',
          password: 'pw',
          dio: Dio()..httpClientAdapter = stalling,
        ).upload(
          'book.epub',
          file('big.epub', Uint8List(1 << 20)),
          cancel: cancel.future,
        );
    await stalling.started.future;
    cancel.complete();

    await expectLater(upload, throwsA(isA<SyncCancelled>()));
    expect(stalling.canceled, isTrue);
    expect(stalling.received, lessThan(1 << 20));
  });

  test('原檔傳輸等伺服器回應標頭給 10 分鐘，下載內文超過閒置上限就斷線不留檔', () async {
    await store().upload('book_x.epub', file('x.epub', Uint8List(8)));
    expect(server.receiveTimeouts.last, syncTransferResponseTimeout);

    server.receiveTimeouts.clear();
    final okTarget = '${dir.path}/ok.epub';
    expect(
      await store().download(
        'book_x.epub',
        okTarget,
        maxBytes: 1 << 20,
        tooLarge: '太大了',
      ),
      isTrue,
    );
    expect(server.receiveTimeouts.single, syncTransferResponseTimeout);

    final streamServer = _StreamingServer(chunks: [Uint8List(10)]);
    final stalledTarget = '${dir.path}/stalled.epub';
    await expectLater(
      WebDavSyncStore(
        url: 'https://dav.example.com/dav',
        user: 'me',
        password: 'pw',
        dio: Dio()..httpClientAdapter = streamServer,
        transferIdle: const Duration(milliseconds: 50),
      ).download(
        'book_x.epub',
        stalledTarget,
        maxBytes: 1 << 20,
        tooLarge: '太大了',
      ),
      throwsA(
        isA<SyncStoreException>().having(
          (e) => e.message,
          'message',
          '連線逾時，稍後再試',
        ),
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(streamServer.canceled, isTrue);
    expect(File(stalledTarget).existsSync(), isFalse);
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

  test('a book file is uploaded from a file, downloaded byte for byte and '
      'deleted', () async {
    final bytes = Uint8List.fromList([
      0,
      255,
      31,
      139,
      8,
      0,
      for (var i = 0; i < 300000; i++) i & 0xFF,
    ]);
    final target = '${dir.path}/got.epub';
    Future<bool> download() => store().download(
      'book_x.epub',
      target,
      maxBytes: 1 << 20,
      tooLarge: '太大了',
    );
    expect(await download(), isFalse);
    expect(File(target).existsSync(), isFalse);

    // 第一次 PUT 時資料夾還沒建（409），建好再送一次：第二次也要從頭送整個檔。
    await store().upload('book_x.epub', file('x.epub', bytes));
    expect(server.log.where((line) => line.startsWith('MKCOL')), hasLength(1));
    expect(server.putLengths, ['${bytes.length}', '${bytes.length}']);
    expect(await download(), isTrue);
    expect(File(target).readAsBytesSync(), bytes);

    await store().delete('book_x.epub');
    File(target).deleteSync();
    expect(await download(), isFalse);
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
        store().download(
          'book_x.epub',
          '${dir.path}/got.epub',
          maxBytes: 1 << 20,
          tooLarge: '太大了',
        ),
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

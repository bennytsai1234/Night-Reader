import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show md5;
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/sync/google_drive_auth.dart';
import 'package:night_reader/core/sync/google_drive_sync_store.dart';
import 'package:night_reader/core/sync/sync_store.dart';

/// 換 token 時遞增；[stale] 的 token 雲端硬碟會拒絕。
class _FakeAuth implements GoogleDriveAuth {
  int issued = 0;
  final Set<String> forgotten = {};

  /// 每次取 token 指定的帳號。
  final Set<String> accounts = {};

  @override
  Future<String> token(String account) async {
    accounts.add(account);
    return 'token-$issued';
  }

  @override
  Future<void> forget(String token) async {
    forgotten.add(token);
    issued++;
  }

  @override
  Future<String> signIn() async => 'me@example.com';

  @override
  Future<void> signOut() async {}
}

/// 記在記憶體裡的雲端硬碟 App 資料夾：列出、下載、更新內容、多段上傳新建。
class _FakeDrive implements HttpClientAdapter {
  final Map<String, ({String name, String content, int version})> files = {};
  Set<String> rejected = {};

  /// 下載這些檔名的檔案時回 403（只有這幾份被拒絕）。
  final Set<String> forbidden = {};

  /// 下載時回這個狀態碼與內容（模擬限流、伺服器故障）；null 時照常。
  (int, Map<String, Object?>)? failure;
  int failureResponsesRemaining = -1;
  int downloadAttempts = 0;

  /// 列檔時回報內容的 MD5。
  bool reportsMd5 = false;

  /// 列檔時先回一頁空的、附上下一頁（雲端硬碟會這樣回）。
  bool emptyFirstPage = false;

  /// 二進位檔的內容（檔案編號 → 位元組），可續傳上傳寫進來的。
  final Map<String, Uint8List> blobs = {};

  /// 列檔時回報的檔案大小（檔案編號 → 位元組）；沒設時照內容算不出來，
  /// 走邊收邊計數。
  final Map<String, int> sizes = {};

  /// 下載這個檔名的檔案時改成串流回傳（測超限取消）。
  String? streamingName;
  List<Uint8List> streamingChunks = const [];
  bool streamingCanceled = false;

  /// 開始收串流回傳的內容時完成。
  final streamingStarted = Completer<void>();

  /// 開好、還沒送檔的上傳工作：更新的是哪個檔（新建時是 null）、檔名。
  final Map<String, ({String? id, String name})> sessions = {};

  /// 下一次送檔（PUT 到上傳網址）先回 401、不收內容（模擬 token 剛好過期）。
  bool rejectNextUpload = false;

  /// 送檔時收下第一段就停住（模擬網路慢），等斷線；收到第一段時完成
  /// [uploadStarted]，斷線時 [uploadCanceled] 變 true。
  bool stallUpload = false;
  final Completer<void> uploadStarted = Completer<void>();
  bool uploadCanceled = false;

  /// 開上傳工作時說的大小、每次送檔帶的 Content-Length。
  final List<Object?> declaredUploads = [];
  final List<Object?> putLengths = [];

  /// 原檔傳輸（resumable PUT、alt=media GET）帶的 receiveTimeout。
  final List<Duration?> transferReceiveTimeouts = [];
  var _nextId = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final auth = options.headers['Authorization'] as String;
    if (rejected.contains(auth.substring(7))) return _json(401, {});
    final uri = options.uri;
    if ((options.method == 'PUT' && uri.queryParameters['upload_id'] != null) ||
        (options.method == 'GET' && uri.queryParameters['alt'] == 'media')) {
      transferReceiveTimeouts.add(options.receiveTimeout);
    }
    if (rejectNextUpload &&
        options.method == 'PUT' &&
        uri.queryParameters['upload_id'] != null) {
      rejectNextUpload = false;
      // 真的伺服器在回錯誤前就收完了內容：重試要從頭再讀一次檔。
      await requestStream?.drain<void>();
      return _json(401, {});
    }
    if (stallUpload &&
        options.method == 'PUT' &&
        uri.queryParameters['upload_id'] != null) {
      final stopped = Completer<void>();
      unawaited(
        cancelFuture?.then((_) {
          uploadCanceled = true;
          stopped.complete();
        }),
      );
      late final StreamSubscription<Uint8List> subscription;
      subscription = requestStream!.listen((chunk) {
        subscription.pause();
        if (!uploadStarted.isCompleted) uploadStarted.complete();
      });
      await stopped.future;
      await subscription.cancel();
      return _json(499, {});
    }
    final body = <int>[];
    if (requestStream != null) {
      await for (final chunk in requestStream) {
        body.addAll(chunk);
      }
    }
    if (uri.path == '/drive/v3/files' && options.method == 'GET') {
      expect(uri.queryParameters['spaces'], 'appDataFolder');
      if (emptyFirstPage && uri.queryParameters['pageToken'] == null) {
        return _json(200, {'files': <Object>[], 'nextPageToken': 'page-2'});
      }
      final q = uri.queryParameters['q'];
      final name = q == null
          ? null
          : RegExp(r"name = '([^']+)'").firstMatch(q)![1];
      return _json(200, {
        'files': [
          for (final entry in files.entries)
            if (name == null || entry.value.name == name)
              {
                'id': entry.key,
                'version': '${entry.value.version}',
                'size': ?sizes[entry.key],
                if (reportsMd5)
                  'md5Checksum': md5
                      .convert(utf8.encode(entry.value.content))
                      .toString(),
              },
        ],
      });
    }
    if (uri.path.startsWith('/drive/v3/files/') && options.method == 'GET') {
      downloadAttempts++;
      final file = files[uri.pathSegments.last];
      if (file == null) return _json(404, {});
      if (forbidden.contains(file.name)) return _json(403, {});
      if (failure case (final status, final body)
          when failureResponsesRemaining != 0) {
        if (failureResponsesRemaining > 0) failureResponsesRemaining--;
        return _json(status, body);
      }
      if (file.name == streamingName) {
        final controller = StreamController<Uint8List>(
          onListen: () {
            if (!streamingStarted.isCompleted) streamingStarted.complete();
          },
        );
        unawaited(
          cancelFuture?.then((_) {
            streamingCanceled = true;
            controller.close();
          }),
        );
        for (final chunk in streamingChunks) {
          controller.add(chunk);
        }
        return ResponseBody(controller.stream, 200);
      }
      final raw = blobs[uri.pathSegments.last];
      return ResponseBody.fromBytes(raw ?? utf8.encode(file.content), 200);
    }
    if (uri.path.startsWith('/drive/v3/files/') && options.method == 'DELETE') {
      final id = uri.pathSegments.last;
      blobs.remove(id);
      return files.remove(id) == null ? _json(404, {}) : _json(204, {});
    }
    // 可續傳上傳：開工作（新建 POST、更新 PATCH）回上傳網址，再 PUT 整個檔。
    if (uri.queryParameters['uploadType'] == 'resumable') {
      declaredUploads.add(options.headers['X-Upload-Content-Length']);
      final metadata = jsonDecode(utf8.decode(body)) as Map;
      final session = 's${sessions.length}';
      if (options.method == 'POST') {
        expect(metadata['parents'], ['appDataFolder']);
        sessions[session] = (id: null, name: metadata['name'] as String);
      } else {
        final id = uri.pathSegments.last;
        sessions[session] = (id: id, name: files[id]!.name);
      }
      return ResponseBody.fromBytes(
        Uint8List(0),
        200,
        headers: {
          'location': [
            'https://www.googleapis.com/upload/drive/v3/files?upload_id=$session',
          ],
        },
      );
    }
    if (uri.queryParameters['upload_id'] case final session?
        when options.method == 'PUT') {
      putLengths.add(options.headers[Headers.contentLengthHeader]);
      final (:id, :name) = sessions.remove(session)!;
      final target = id ?? 'f${_nextId++}';
      files[target] = (
        name: name,
        content: '',
        version: (files[target]?.version ?? 0) + 1,
      );
      blobs[target] = Uint8List.fromList(body);
      return _json(200, {'id': target});
    }
    if (uri.path.startsWith('/upload/drive/v3/files/') &&
        options.method == 'PATCH') {
      final id = uri.pathSegments.last;
      final file = files[id]!;
      files[id] = (
        name: file.name,
        content: utf8.decode(body),
        version: file.version + 1,
      );
      return _json(200, {'id': id});
    }
    if (uri.path == '/upload/drive/v3/files' && options.method == 'POST') {
      final text = utf8.decode(body);
      final parts = text.split('--night_reader_sync_boundary');
      final metadata = jsonDecode(parts[1].split('\r\n\r\n')[1].trim()) as Map;
      expect(metadata['parents'], ['appDataFolder']);
      final content = parts[2].split('\r\n\r\n')[1];
      final id = 'f${_nextId++}';
      files[id] = (
        name: metadata['name'] as String,
        content: content.substring(0, content.length - 2),
        version: 1,
      );
      return _json(200, {'id': id});
    }
    return _json(405, {});
  }

  ResponseBody _json(int status, Object body) => ResponseBody.fromBytes(
    utf8.encode(jsonEncode(body)),
    status,
    headers: {
      Headers.contentTypeHeader: ['application/json'],
    },
  );

  @override
  void close({bool force = false}) {}
}

void main() {
  late _FakeDrive drive;
  late _FakeAuth auth;

  GoogleDriveSyncStore store({
    List<Duration>? waits,
    Future<void> Function(Duration)? retryWait,
  }) => GoogleDriveSyncStore(
    auth: auth,
    account: 'me@example.com',
    dio: Dio()..httpClientAdapter = drive,
    waitBeforeRetry:
        retryWait ??
        (duration) async {
          waits?.add(duration);
        },
  );

  late Directory dir;

  setUp(() async {
    drive = _FakeDrive();
    auth = _FakeAuth();
    dir = await Directory.systemTemp.createTemp('drive_store_test');
  });
  tearDown(() => dir.delete(recursive: true));

  /// 這台的一個檔，內容是 [bytes]。
  String file(String name, List<int> bytes) =>
      (File('${dir.path}/$name')..writeAsBytesSync(bytes)).path;

  /// 下載 [name] 到暫存資料夾，傳回內容；雲端沒有時是 null。
  Future<Uint8List?> download(
    GoogleDriveSyncStore store,
    String name, {
    int maxBytes = 64 << 20,
  }) async {
    final target = '${dir.path}/got';
    if (!await store.download(
      name,
      target,
      maxBytes: maxBytes,
      tooLarge: '太大了',
    )) {
      expect(File(target).existsSync(), isFalse);
      return null;
    }
    final bytes = File(target).readAsBytesSync();
    File(target).deleteSync();
    return bytes;
  }

  test('閱讀進度沒變就不再下載；別台改過的照樣拿到新的', () async {
    drive.reportsMd5 = true;
    final mine = store();
    final other = store();
    await mine.write('progress.json', '{"中文":1}', ifAbsent: true);
    expect((await mine.read('progress.json'))!.content, '{"中文":1}');
    expect(drive.downloadAttempts, 0, reason: '剛寫上去的那份還在手上');

    final seen = await other.read('progress.json');
    expect((await other.read('progress.json'))!.version, seen!.version);
    expect(drive.downloadAttempts, 1);

    await other.write('progress.json', '{"中文":2}', ifVersion: seen.version);
    final changed = await mine.read('progress.json');
    expect(changed!.content, '{"中文":2}');
    expect(drive.downloadAttempts, 2);
    await mine.write('progress.json', '{"中文":3}', ifVersion: changed.version);
    expect((await other.read('progress.json'))!.content, '{"中文":3}');

    // 其他種類的檔可能很大，不留在記憶體。
    await mine.write('sources.json', '{}', ifAbsent: true);
    drive.downloadAttempts = 0;
    await mine.read('sources.json');
    await mine.read('sources.json');
    expect(drive.downloadAttempts, 2);
  });

  test(
    'files round-trip in the hidden app folder with their version',
    () async {
      await store().check();
      expect(await store().read('progress.json'), isNull);
      expect(await store().version('progress.json'), isNull);

      await store().write('progress.json', '{"中文":1}', ifAbsent: true);
      final first = await store().read('progress.json');
      expect(first!.content, '{"中文":1}');
      expect(await store().version('progress.json'), first.version);

      await store().write(
        'progress.json',
        '{"中文":2}',
        ifVersion: first.version,
      );
      expect((await store().read('progress.json'))!.content, '{"中文":2}');
      expect(auth.accounts, {'me@example.com'});
    },
  );

  test(
    'a file over the data limit fails only this file, without reading it',
    () async {
      final limited = GoogleDriveSyncStore(
        auth: auth,
        account: 'me@example.com',
        dio: Dio()..httpClientAdapter = drive,
        maxDataFileBytes: 16,
      );
      // 用原本的額度準備另一台早已寫入、超過本機額度的資料。
      await store().write('big.json', 'x' * 17);
      drive.sizes['f0'] = 17;
      await expectLater(
        limited.read('big.json'),
        throwsA(
          isA<SyncStoreException>()
              .having((error) => error.wholeSpace, 'wholeSpace', isFalse)
              .having((error) => error.message, 'message', contains('太大')),
        ),
      );

      // 列檔沒給大小時，邊收邊計數。
      drive.sizes.remove('f0');
      final spring = GoogleDriveSyncStore(
        auth: auth,
        account: 'me@example.com',
        dio: Dio()..httpClientAdapter = drive,
        maxDataFileBytes: 16,
      );
      await expectLater(
        spring.read('big.json'),
        throwsA(
          isA<SyncStoreException>().having(
            (error) => error.wholeSpace,
            'wholeSpace',
            isFalse,
          ),
        ),
      );

      await limited.write('ok.json', 'x' * 16);
      drive.sizes['f1'] = 16;
      expect((await limited.read('ok.json'))!.content, 'x' * 16);
      await limited.write('ok.json', '𠀀' * 4);
      expect((await limited.read('ok.json'))!.content, '𠀀' * 4);
      // 6 個中文字是 18 個位元組。不得蓋掉原來還讀得回的資料。
      await expectLater(
        limited.write('ok.json', '夜' * 6),
        throwsA(
          isA<SyncStoreException>()
              .having((e) => e.wholeSpace, 'wholeSpace', isFalse)
              .having((e) => e.message, 'message', contains('太大')),
        ),
      );
      expect((await limited.read('ok.json'))!.content, '𠀀' * 4);
    },
  );

  test('a book file over the original limit fails only this file and '
      'leaves nothing behind', () async {
    await store().upload('book_big.epub', file('big.epub', Uint8List(9)));
    await expectLater(
      download(store(), 'book_big.epub', maxBytes: 8),
      throwsA(
        isA<SyncStoreException>()
            .having((error) => error.wholeSpace, 'wholeSpace', isFalse)
            .having((error) => error.message, 'message', '太大了'),
      ),
    );
    expect(File('${dir.path}/got').existsSync(), isFalse);

    await store().upload('book_ok.epub', file('ok.epub', Uint8List(8)));
    expect(await download(store(), 'book_ok.epub', maxBytes: 8), hasLength(8));
  });

  test('a book file over the limit while streaming stops the download and '
      'leaves nothing behind', () async {
    drive.files['f0'] = (name: 'book.epub', content: '', version: 1);
    drive.streamingName = 'book.epub';
    drive.streamingChunks = [Uint8List(10), Uint8List(10)];

    await expectLater(
      download(store(), 'book.epub', maxBytes: 16),
      throwsA(isA<SyncStoreException>()),
    );
    await Future<void>.delayed(Duration.zero);

    expect(drive.streamingCanceled, isTrue);
    expect(File('${dir.path}/got').existsSync(), isFalse);
  });

  test('cancelling a download drops the connection and leaves nothing '
      'behind', () async {
    drive.files['f0'] = (name: 'book.epub', content: '', version: 1);
    drive.streamingName = 'book.epub';
    drive.streamingChunks = [Uint8List(10)];
    final cancel = Completer<void>();
    final target = '${dir.path}/got';
    final download = store().download(
      'book.epub',
      target,
      maxBytes: 1 << 20,
      tooLarge: '太大了',
      cancel: cancel.future,
    );
    // 開始收內容才取消；提早結束就直接看下面的結果，不會一直等。
    await Future.any([drive.streamingStarted.future, download]);
    cancel.complete();

    await expectLater(download, throwsA(isA<SyncCancelled>()));
    expect(drive.streamingCanceled, isTrue);
    expect(File(target).existsSync(), isFalse);
  });

  test('cancelling an upload drops the connection', () async {
    drive.stallUpload = true;
    final cancel = Completer<void>();
    final upload = store().upload(
      'book.epub',
      file('big.epub', Uint8List(1 << 20)),
      cancel: cancel.future,
    );
    await drive.uploadStarted.future;
    cancel.complete();

    await expectLater(upload, throwsA(isA<SyncCancelled>()));
    expect(drive.uploadCanceled, isTrue);
    expect(drive.files, isEmpty);
  });

  test(
    'an upload whose token expires midway is sent again from the start',
    () async {
      final bytes = [for (var i = 0; i < 300000; i++) i & 0xFF];
      drive.rejectNextUpload = true;

      await store().upload('book_x.epub', file('x.epub', bytes));

      expect(auth.forgotten, ['token-0']);
      expect(drive.declaredUploads, ['${bytes.length}']);
      expect(drive.putLengths, ['${bytes.length}']);
      expect(await download(store(), 'book_x.epub'), bytes);
    },
  );

  test('邊收邊計數超限時取消下載', () async {
    drive.files['f0'] = (name: 'big.json', content: '', version: 1);
    drive.streamingName = 'big.json';
    drive.streamingChunks = [Uint8List(10), Uint8List(10)];
    final limited = GoogleDriveSyncStore(
      auth: auth,
      account: 'me@example.com',
      dio: Dio()..httpClientAdapter = drive,
      maxDataFileBytes: 16,
    );

    await expectLater(
      limited.read('big.json'),
      throwsA(isA<SyncStoreException>()),
    );
    await Future<void>.delayed(Duration.zero);

    expect(drive.streamingCanceled, isTrue);
  });

  test('原檔傳輸等伺服器回應標頭給 10 分鐘，下載內文超過閒置上限就斷線不留檔', () async {
    await store().upload('book_x.epub', file('x.epub', Uint8List(8)));
    expect(drive.transferReceiveTimeouts, [syncTransferResponseTimeout]);

    drive.transferReceiveTimeouts.clear();
    expect(await download(store(), 'book_x.epub'), Uint8List(8));
    expect(drive.transferReceiveTimeouts, [syncTransferResponseTimeout]);

    drive.streamingName = 'book_x.epub';
    drive.streamingChunks = [Uint8List(10)];
    final target = '${dir.path}/stalled.epub';
    await expectLater(
      GoogleDriveSyncStore(
        auth: auth,
        account: 'me@example.com',
        dio: Dio()..httpClientAdapter = drive,
        transferIdle: const Duration(milliseconds: 50),
      ).download('book_x.epub', target, maxBytes: 1 << 20, tooLarge: '太大了'),
      throwsA(
        isA<SyncStoreException>().having(
          (e) => e.message,
          'message',
          '連線逾時，稍後再試',
        ),
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(drive.streamingCanceled, isTrue);
    expect(File(target).existsSync(), isFalse);
  });

  test('a book file larger than one plain upload goes up resumably, comes '
      'back byte for byte, is replaced in place and deleted', () async {
    // Drive 一次送完的上傳只收 5 MB 以內。
    final big = Uint8List(6 * 1024 * 1024)..[0] = 31;
    expect(await download(store(), 'book_x.epub'), isNull);

    await store().upload('book_x.epub', file('big.epub', big));
    expect(drive.files, hasLength(1));
    expect(await download(store(), 'book_x.epub'), big);

    final small = Uint8List.fromList([1, 2, 3]);
    await store().upload('book_x.epub', file('small.epub', small));
    expect(drive.files, hasLength(1));
    expect(await download(store(), 'book_x.epub'), small);

    await store().delete('book_x.epub');
    expect(drive.files, isEmpty);
    expect(await download(store(), 'book_x.epub'), isNull);
    await store().delete('book_x.epub');
  });

  test('deleting removes every copy with that name', () async {
    for (var i = 0; i < 6; i++) {
      drive.files['dup$i'] = (name: 'book_x.epub', content: '', version: 1);
    }
    drive.files['other'] = (name: 'p.json', content: '{}', version: 1);

    await store().delete('book_x.epub');

    expect(drive.files.keys, ['other']);
  });

  test('a file behind an empty first page is still found', () async {
    await store().write('p.json', 'one');
    drive.emptyFirstPage = true;
    expect((await store().read('p.json'))!.content, 'one');
    await store().write('p.json', 'two');
    expect(drive.files, hasLength(1));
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

  test('a token Google rejects is dropped and a fresh one is used', () async {
    drive.rejected = {'token-0'};
    await store().write('p.json', 'x');
    expect(auth.forgotten, {'token-0'});
    expect((await store().read('p.json'))!.content, 'x');
  });

  test('access refused after a fresh token says to sign in again', () async {
    drive.rejected = {'token-0', 'token-1'};
    await expectLater(
      store().check(),
      throwsA(
        isA<SyncStoreException>().having(
          (e) => e.message,
          'message',
          contains('重新登入'),
        ),
      ),
    );
  });

  test('one refused file fails alone; a rejected token fails the whole '
      'space', () async {
    await store().write('p.json', 'x');
    drive.forbidden.add('p.json');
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

    drive.rejected = {'token-0', 'token-1'};
    await expectLater(
      store().read('q.json'),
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
    await store().write('p.json', 'x');
    Matcher whole(bool value) => throwsA(
      isA<SyncStoreException>().having(
        (e) => e.wholeSpace,
        'wholeSpace',
        value,
      ),
    );

    drive.failure = (
      403,
      {
        'error': {
          'code': 403,
          'errors': [
            {'reason': 'userRateLimitExceeded'},
          ],
        },
      },
    );
    await expectLater(store().read('p.json'), whole(true));

    drive.failure = (503, {});
    await expectLater(store().read('p.json'), whole(true));

    drive.failure = (400, {});
    await expectLater(store().read('p.json'), whole(false));
  });

  test('temporary 429 and 503 errors recover on read', () async {
    await store().write('p.json', 'ok');
    final waits = <Duration>[];
    drive.failure = (429, {});
    drive.failureResponsesRemaining = 2;
    expect((await store(waits: waits).read('p.json'))?.content, 'ok');
    expect(drive.downloadAttempts, 3);
    expect(waits, hasLength(2));
    expect(waits[0].inMilliseconds, inInclusiveRange(1000, 1249));
    expect(waits[1].inMilliseconds, inInclusiveRange(2000, 2249));

    drive.failure = (503, {});
    drive.failureResponsesRemaining = 1;
    expect((await store(waits: waits).read('p.json'))?.content, 'ok');
    expect(drive.downloadAttempts, 5);
    expect(waits, hasLength(3));
  });

  test('403 rate limit retries, but an ordinary 403 does not', () async {
    await store().write('p.json', 'ok');
    drive.failure = (
      403,
      {
        'error': {
          'errors': [
            {'reason': 'userRateLimitExceeded'},
          ],
        },
      },
    );
    drive.failureResponsesRemaining = 1;
    expect((await store().read('p.json'))?.content, 'ok');
    expect(drive.downloadAttempts, 2);

    drive.failure = (403, {});
    drive.failureResponsesRemaining = -1;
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
    expect(drive.downloadAttempts, 3);
  });

  test('persistent rate limits stop after the retry budget', () async {
    await store().write('p.json', 'ok');
    drive.failure = (429, {});
    final waits = <Duration>[];
    await expectLater(
      store(waits: waits).read('p.json'),
      throwsA(
        isA<SyncStoreException>().having(
          (e) => e.wholeSpace,
          'wholeSpace',
          true,
        ),
      ),
    );
    expect(drive.downloadAttempts, 3);
    expect(waits, hasLength(2));
  });

  test('canceling a download during backoff stops retries', () async {
    await store().write('p.json', 'ok');
    drive.failure = (429, {});
    final cancel = Completer<void>();
    final never = Completer<void>();
    await expectLater(
      store(
        retryWait: (_) {
          cancel.complete();
          return never.future;
        },
      ).download(
        'p.json',
        '${dir.path}/cancelled.json',
        maxBytes: 1024,
        tooLarge: 'too large',
        cancel: cancel.future,
      ),
      throwsA(isA<SyncCancelled>()),
    );
    expect(drive.downloadAttempts, 1);
    expect(File('${dir.path}/cancelled.json').existsSync(), false);
  });
}

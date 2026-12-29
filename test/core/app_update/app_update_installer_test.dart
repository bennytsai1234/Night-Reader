import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/app_update/app_update_installer.dart';
import 'package:night_reader/core/app_update/app_update_service.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;

import '../../support/late_cleanup_dio.dart';

/// 回傳固定內容的 HTTP 轉接器，記下請求次數。
class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this.bytes);

  final List<int> bytes;
  int requests = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests++;
    return ResponseBody(
      Stream.value(Uint8List.fromList(bytes)),
      200,
      headers: {
        Headers.contentLengthHeader: ['${bytes.length}'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

/// 先送第一個位元組就停住，[open] 之後才送完，模擬下載進行中。每個接上這份
/// 下載的人都會收到這一點進度，測試靠它知道誰已經接上（[_Joined]）。
class _GatedAdapter implements HttpClientAdapter {
  _GatedAdapter(this.bytes);

  final List<int> bytes;
  final _gate = Completer<void>();
  int requests = 0;

  void open() => _gate.complete();

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests++;
    late final StreamController<Uint8List> controller;
    controller = StreamController<Uint8List>(
      onListen: () async {
        controller.add(Uint8List.fromList(bytes.sublist(0, 1)));
        await _gate.future;
        // 已被取消的請求不再送內容。
        if (!controller.hasListener) return;
        controller.add(Uint8List.fromList(bytes.sublist(1)));
        await controller.close();
      },
    );
    return ResponseBody(
      controller.stream,
      200,
      headers: {
        Headers.contentLengthHeader: ['${bytes.length}'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

/// 一個等同一份下載的人。下載前要先查好幾次檔案，誰先查完不一定；接上之後
/// 才收得到進度，這時請求已送出、半成品也已經在磁碟上。
class _Joined {
  _Joined(
    AppUpdateInstaller installer,
    UpdateInfo info, {
    CancelToken? cancelToken,
  }) {
    apk = installer.download(
      info,
      cancelToken: cancelToken,
      onProgress: (received, _) {
        progress.add(received);
        if (!_joined.isCompleted) _joined.complete();
      },
    );
    // 沒接上就結束（例如下載失敗）時，等的人拿到原本的錯誤，不會一直等。
    apk.then(
      (_) {
        if (!_joined.isCompleted) _joined.complete();
      },
      onError: (Object error, StackTrace stack) {
        if (!_joined.isCompleted) _joined.completeError(error, stack);
      },
    );
  }

  late final Future<File> apk;
  final progress = <int>[];
  final _joined = Completer<void>();

  Future<void> get joined => _joined.future;
}

UpdateInfo _info({String tag = 'v0.4.0', int size = 4}) => UpdateInfo(
  versionName: tag.substring(1),
  tagName: tag,
  updateLog: '',
  downloadUrl: 'https://example.com/night-reader.apk',
  assetSize: size,
  releasePageUrl: '',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late Directory updates;
  late _FakeAdapter adapter;
  late AppUpdateInstaller installer;

  setUp(() async {
    PackageInfo.setMockInitialValues(
      appName: '夜讀',
      packageName: 'com.inkpage.reader',
      version: '0.4.1-beta.2',
      buildNumber: '1',
      buildSignature: '',
    );
    root = await Directory.systemTemp.createTemp('app_update_installer_');
    updates = Directory(p.join(root.path, 'updates'));
    adapter = _FakeAdapter([1, 2, 3, 4]);
    installer = AppUpdateInstaller(
      dio: Dio()..httpClientAdapter = adapter,
      directoryLoader: () async => updates,
    );
  });

  tearDown(() => root.delete(recursive: true));

  test('downloads the APK and reports progress', () async {
    final progress = <int>[];
    final apk = await installer.download(
      _info(),
      onProgress: (received, _) => progress.add(received),
    );

    expect(p.basename(apk.path), 'night-reader-v0.4.0.apk');
    expect(await apk.readAsBytes(), [1, 2, 3, 4]);
    expect(progress.last, 4);
    expect(updates.listSync().map((e) => p.basename(e.path)), [
      'night-reader-v0.4.0.apk',
    ]);
  });

  test('reuses a completed download of the same version', () async {
    await installer.download(_info());
    await installer.download(_info());

    expect(adapter.requests, 1);
  });

  test('a size mismatch fails and leaves no APK behind', () async {
    await expectLater(
      installer.download(_info(size: 99)),
      throwsA(isA<StateError>()),
    );

    expect(updates.listSync(), isEmpty);
  });

  test('a new version replaces the old APK', () async {
    await installer.download(_info(tag: 'v0.4.0'));
    await installer.download(_info(tag: 'v0.4.1'));

    expect(updates.listSync().map((e) => p.basename(e.path)), [
      'night-reader-v0.4.1.apk',
    ]);
  });

  test('新版完整下載好才清除先前待安裝的檔案，同時保護其他頻道', () async {
    final pending = await installer.download(_info(tag: 'v0.5.0-beta.1'));
    final stable = await installer.download(_info(tag: 'v0.5.0'));
    await expectLater(
      installer.download(_info(tag: 'v0.5.0-beta.2', size: 99)),
      throwsStateError,
    );
    expect(pending.existsSync(), isTrue);
    final next = await installer.download(_info(tag: 'v0.5.0-beta.3'));
    expect(next.existsSync(), isTrue);
    expect(stable.existsSync(), isTrue);
    expect(pending.existsSync(), isFalse);
  });

  test('clearDownloads removes downloaded APKs', () async {
    await installer.download(_info());
    await installer.clearDownloads();

    expect(updates.listSync(), isEmpty);
  });

  File seed(String name, {int ageHours = 0}) {
    final file = File(p.join(updates.path, name))
      ..createSync(recursive: true)
      ..writeAsStringSync('test');
    file.setLastModifiedSync(
      DateTime.now().subtract(Duration(hours: ageHours)),
    );
    return file;
  }

  test('離線只清已裝的版本、舊版與過期半成品，保留新版與未知檔案', () async {
    final remove = [
      seed('night-reader-v0.4.0.apk'),
      seed('night-reader-v0.4.1-beta.1.apk'),
      seed('night-reader-v0.4.1-beta.2.apk'),
      seed('night-reader-v0.5.0.apk.part', ageHours: 25),
    ];
    final keep = [
      seed('night-reader-v0.4.1-beta.10.apk', ageHours: 25),
      seed('night-reader-v0.4.1.apk', ageHours: 25),
      seed('night-reader-v0.5.1.apk.part', ageHours: 23),
      seed('night-reader-v0.4.0.apk.part'),
      seed('night-reader-preview.apk', ageHours: 25),
      seed('night-reader-v0.4.1-beta.99999999999999999999.apk'),
      seed('other.apk.part', ageHours: 25),
      seed('other.apk'),
      seed('other/night-reader-v0.3.0.apk'),
    ];

    await installer.clearDownloads();

    expect(adapter.requests, 0);
    for (final file in keep) {
      expect(file.existsSync(), isTrue, reason: file.path);
    }
    for (final file in remove) {
      expect(file.existsSync(), isFalse, reason: file.path);
    }
  });

  test('更新資料夾指向外部時不沿捷徑清除', () async {
    final outside = Directory(p.join(root.path, 'other'))..createSync();
    final apk = File(p.join(outside.path, 'night-reader-v0.4.0.apk'))
      ..writeAsStringSync('outside');
    Link(updates.path).createSync(outside.path);

    await installer.clearDownloads();
    expect(apk.readAsStringSync(), 'outside');
  }, skip: Platform.isWindows);

  test('不借用或覆寫指向外部的安裝檔與半成品', () async {
    final outside = File(p.join(root.path, 'other'))
      ..writeAsStringSync('outside');
    updates.createSync();
    for (final suffix in ['.apk', '.apk.part']) {
      final link = Link(p.join(updates.path, 'night-reader-v0.4.0$suffix'))
        ..createSync(outside.path);
      await installer.clearDownloads();
      expect(link.existsSync(), isTrue);
      await expectLater(
        installer.download(_info()),
        throwsA(isA<FileSystemException>()),
      );
      expect(outside.readAsStringSync(), 'outside');
      link.deleteSync();
    }
    expect(adapter.requests, 0);
  }, skip: Platform.isWindows);

  test('系統安裝請求尚未回覆時保留檔案，即使更新視窗已關閉', () async {
    const channel = MethodChannel('night_reader/app_installer');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final sent = Completer<void>();
    final reply = Completer<void>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'installApk');
      sent.complete();
      await reply.future;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final apk = await installer.download(_info());
    final installing = installer.install(apk);
    await sent.future;
    try {
      await installer.clearDownloads();
      expect(apk.existsSync(), isTrue);
    } finally {
      reply.complete();
      await installing;
    }
    await installer.clearDownloads();
    expect(apk.existsSync(), isFalse);
  });

  test('還在等待安裝授權時重複清理也要保留，放掉最後一份才可清', () async {
    final apk = await installer.download(_info());
    installer.hold(apk);
    installer.hold(apk);
    final other = AppUpdateInstaller(
      dio: Dio()..httpClientAdapter = adapter,
      directoryLoader: () async => updates,
    );
    try {
      await other.clearDownloads();
      installer.release(apk);
      await other.clearDownloads();
      expect(apk.existsSync(), isTrue);
    } finally {
      installer.release(apk);
    }
    await other.clearDownloads();
    expect(apk.existsSync(), isFalse);
  });

  test('a held APK survives clearing until it is released', () async {
    final apk = await installer.download(_info());
    installer.hold(apk);

    await installer.clearDownloads();
    expect(await apk.exists(), isTrue);

    installer.release(apk);
    await installer.clearDownloads();
    expect(await apk.exists(), isFalse);
  });

  test('a new version keeps the APK a dialog still holds', () async {
    final held = await installer.download(_info(tag: 'v0.4.0'));
    installer.hold(held);
    addTearDown(() => installer.release(held));

    await installer.download(_info(tag: 'v0.4.1'));

    expect(updates.listSync().map((e) => p.basename(e.path)).toSet(), {
      'night-reader-v0.4.0.apk',
      'night-reader-v0.4.1.apk',
    });
  });

  group('a download already in flight', () {
    late _GatedAdapter gated;

    setUp(() {
      gated = _GatedAdapter([1, 2, 3, 4]);
      installer = AppUpdateInstaller(
        dio: Dio()..httpClientAdapter = gated,
        directoryLoader: () async => updates,
      );
    });

    test('is joined instead of downloaded again', () async {
      final first = _Joined(installer, _info());
      // 另一個 installer（例如更新視窗自己建立的）接上同一份下載。
      final second = _Joined(
        AppUpdateInstaller(
          dio: Dio()..httpClientAdapter = gated,
          directoryLoader: () async => updates,
        ),
        _info(),
      );
      await Future.wait([first.joined, second.joined]);
      gated.open();

      final apks = await Future.wait([first.apk, second.apk]);
      expect(apks.map((apk) => apk.path).toSet(), hasLength(1));
      expect(await apks.first.readAsBytes(), [1, 2, 3, 4]);
      expect(gated.requests, 1);
      expect(second.progress.last, 4);
    });

    test('keeps running when one waiter cancels', () async {
      final cancelToken = CancelToken();
      final cancelled = _Joined(installer, _info(), cancelToken: cancelToken);
      final kept = _Joined(installer, _info());
      // 兩個都接上才取消：先取消的話下載已經沒人等，另一個會照設計重新下載。
      await Future.wait([cancelled.joined, kept.joined]);
      cancelToken.cancel();
      await expectLater(
        cancelled.apk,
        throwsA(
          isA<DioException>().having(CancelToken.isCancel, 'isCancel', true),
        ),
      );
      gated.open();

      expect(await (await kept.apk).readAsBytes(), [1, 2, 3, 4]);
      expect(gated.requests, 1);
    });

    test('stops when its only waiter cancels', () async {
      final cancelToken = CancelToken();
      final cancelled = _Joined(installer, _info(), cancelToken: cancelToken);
      await cancelled.joined;
      cancelToken.cancel();
      await expectLater(cancelled.apk, throwsA(isA<DioException>()));

      // 取消後再按更新會重新下載，而不是接上已取消的那份。
      final retried = _Joined(installer, _info());
      await retried.joined;
      gated.open();

      expect(await (await retried.apk).readAsBytes(), [1, 2, 3, 4]);
      expect(gated.requests, 2);
    });

    test('retried right after a cancel keeps its own file', () async {
      final dio = LateCleanupDio(gated);
      installer = AppUpdateInstaller(
        dio: dio,
        directoryLoader: () async => updates,
      );
      final cancelToken = CancelToken();
      final cancelled = _Joined(installer, _info(), cancelToken: cancelToken);
      await cancelled.joined;
      cancelToken.cancel();
      await expectLater(cancelled.apk, throwsA(isA<DioException>()));

      final retried = _Joined(installer, _info());
      await retried.joined;
      dio.cleanUp();
      gated.open();

      expect(await (await retried.apk).readAsBytes(), [1, 2, 3, 4]);
    });

    test('is left alone by clearDownloads', () async {
      final running = _Joined(installer, _info());
      await running.joined;
      final partial = File(
        p.join(updates.path, 'night-reader-v0.4.0.apk.part'),
      );
      expect(await partial.exists(), isTrue);
      // 即使時間看起來已經過期，也不能動到還在下載中的半成品。
      await partial.setLastModified(
        DateTime.now().subtract(const Duration(hours: 25)),
      );

      await installer.clearDownloads();
      expect(await partial.exists(), isTrue);
      gated.open();

      expect(await (await running.apk).readAsBytes(), [1, 2, 3, 4]);
    });

    test(
      'of another version is stopped before its files are removed',
      () async {
        // 例如背景在抓正式版時，使用者切到測試版按了立即更新。
        final stable = _Joined(installer, _info(tag: 'v0.4.0'));
        await stable.joined;

        final beta = _Joined(
          AppUpdateInstaller(
            dio: Dio()..httpClientAdapter = gated,
            directoryLoader: () async => updates,
          ),
          _info(tag: 'v0.5.0-beta.1'),
        );
        await expectLater(
          stable.apk,
          throwsA(
            isA<DioException>().having(CancelToken.isCancel, 'isCancel', true),
          ),
        );
        await beta.joined;
        gated.open();

        expect(await (await beta.apk).readAsBytes(), [1, 2, 3, 4]);
        expect(updates.listSync().map((e) => p.basename(e.path)), [
          'night-reader-v0.5.0-beta.1.apk',
        ]);
      },
    );
  });

  group('isOnUnmeteredNetwork', () {
    const channel = MethodChannel('night_reader/app_installer');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    test('follows the native metered flag', () async {
      var metered = false;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'isActiveNetworkMetered');
        return metered;
      });

      expect(await installer.isOnUnmeteredNetwork(), isTrue);
      metered = true;
      expect(await installer.isOnUnmeteredNetwork(), isFalse);
    });

    test('a missing answer counts as metered', () async {
      messenger.setMockMethodCallHandler(channel, (call) async => null);

      expect(await installer.isOnUnmeteredNetwork(), isFalse);
    });
  });
}

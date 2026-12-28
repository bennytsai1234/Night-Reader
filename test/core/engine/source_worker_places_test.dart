import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/isolate.dart';
import 'package:drift/native.dart';
import 'package:flutter_js/flutter_js.dart' show JsInterruptFlag;
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/engine/js/js_engine.dart';
import 'package:night_reader/core/engine/source_isolate/source_isolate.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/network/network_service.dart';
import 'package:night_reader/core/source_check/source_check_isolate.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../test_helper.dart';

// 臨時 worker 的名額算到 isolate 真的結束（[SourceWorker.maxTemporaryWorkers]）。
// 自己一個檔：別的測試結束的 worker 可能還卡在規則 JS 裡、佔著名額。

/// 告訴主 isolate 開始了，接著同步佔住 worker [busy] 這麼久：被結束時
/// isolate 要等它跑完才真的結束（同規則 JS 卡在原生程式裡）。
Future<void> Function(CancelToken) _holdWorker(Duration busy) => (_) async {
  AppLog.i('worker 被佔住了');
  sleep(busy);
};

/// 寫成無窮迴圈的規則 JS [loop]；開始前告訴主 isolate。
Future<void> Function(CancelToken) _ruleJsLooping(String loop) => (_) async {
  final engine = JsEngine();
  try {
    engine.evaluate('java.toast("worker 被佔住了"); $loop');
  } finally {
    engine.dispose();
  }
};

/// 這個平台的規則 JS 不能中途停下時，跳過的原因。
String? _ruleJsInterruptUnavailableReason() =>
    quickJsUnavailableReason() ??
    (JsInterruptFlag.supported
        ? null
        : '這個平台的 QuickJS 函式庫沒有中斷處理（Windows 測試用的沒有匯出 '
              'JS_SetInterruptHandler），CI 的 Linux 會跑');

// 同一輪搜尋的許多工作共用一個取消訊號。重複對還沒完成的 Future
// 加回呼，工作結束了也會一直留到搜尋取消。
class _SearchCancellation extends CancelToken {
  int subscriptions = 0;

  @override
  Future<DioException> get whenCancel {
    subscriptions++;
    return super.whenCancel;
  }
}

Future<int> _done(CancelToken _) async => 1;

Future<void> _failed(CancelToken _) async => throw StateError('書源失敗');

Future<String> _untilStopped(CancelToken token) async {
  await token.whenCancel;
  return '已停止';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late DriftIsolate databaseIsolate;
  late AppDatabase db;

  setUpAll(() async {
    quickJsUnavailableReason();
    SharedPreferences.setMockInitialValues({});
    await GetIt.instance.reset();
    databaseIsolate = await DriftIsolate.spawn(NativeDatabase.memory);
    db = AppDatabase.connected(await databaseIsolate.connect());
    registerDatabase(db);
    GetIt.instance.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
    await NetworkService().init(ephemeral: true);
  });

  tearDownAll(() async {
    await db.close();
    await databaseIsolate.shutdownAll();
    await GetIt.instance.reset();
  });

  test('常駐書源工作閒置就停止檢查，同一條上還有工作就繼續守著', () async {
    final timers = <Timer>[];
    final active = timers.where((timer) => timer.isActive);
    await runZoned(
      () async {
        SourceIsolate.enabled = true;
        addTearDown(() async {
          await SourceIsolate.stop();
          SourceIsolate.enabled = false;
        });
        SourceIsolate.start(database: Future.value(databaseIsolate));
        for (var i = 0; i < SourceIsolate.workerCount; i++) {
          expect(await SourceIsolate.run(_done), 1);
        }
        // 直接查是否仍排著下一次檢查，不用真的等五秒。
        expect(active, isEmpty);

        final cancel = CancelToken();
        final held = SourceIsolate.run(
          _untilStopped,
          affinity: '同一條',
          cancelToken: cancel,
        );
        await expectLater(
          SourceIsolate.run(_failed, affinity: '同一條'),
          throwsStateError,
        );
        expect(active, hasLength(1));
        cancel.cancel();
        expect(await held, '已停止');
        expect(active, isEmpty);
        expect(await SourceIsolate.run(_done, affinity: '同一條'), 1);
        expect(active, isEmpty);
      },
      zoneSpecification: ZoneSpecification(
        createPeriodicTimer: (self, parent, zone, duration, callback) {
          final timer = parent.createPeriodicTimer(zone, duration, callback);
          if (duration == SourceWorker.watchdogInterval) timers.add(timer);
          return timer;
        },
      ),
    );
  });

  group('temporary workers that have not exited yet', () {
    late int cap;
    late Duration grace;
    late Completer<void> held;

    setUp(() {
      cap = SourceWorker.maxTemporaryWorkers;
      grace = SourceWorker.stuckWorkerGrace;
      SourceWorker.maxTemporaryWorkers = 1;
      held = Completer<void>();
      AppLog.delegate = (message, error, stackTrace, isError) {
        if (message.contains('worker 被佔住了') && !held.isCompleted) {
          held.complete();
        }
      };
    });

    tearDown(() {
      SourceWorker.maxTemporaryWorkers = cap;
      SourceWorker.stuckWorkerGrace = grace;
      AppLog.delegate = null;
    });

    Future<SourceWorker> spawn({CancelToken? cancelToken}) =>
        SourceWorker.spawn(
          debugName: 'Temporary',
          withDictionaries: false,
          database: Future.value(databaseIsolate),
          cancelToken: cancelToken,
        );

    test('共用取消訊號只訂閱一次，完成或失敗後才取消只會停止還在跑的工作', () async {
      final worker = await spawn();
      addTearDown(() => worker.kill(StateError('測試結束')));
      final token = _SearchCancellation();
      final first = worker.run(_untilStopped, cancelToken: token);
      for (var i = 0; i < 10; i++) {
        expect(await worker.run(_done, cancelToken: token), 1);
      }
      await expectLater(
        worker.run(_failed, cancelToken: token),
        throwsStateError,
      );
      final last = worker.run(_untilStopped, cancelToken: token);
      token.cancel();
      expect(await first, '已停止');
      expect(await last, '已停止');
      expect(token.subscriptions, 1);
      expect(await worker.run(_done), 1);
    });

    test('上一輪已取消，工作不再送出', () async {
      final worker = await spawn();
      addTearDown(() => worker.kill(StateError('測試結束')));
      final token = CancelToken()..cancel();
      await expectLater(
        worker.run(_done, cancelToken: token),
        throwsA(
          isA<DioException>().having(
            (e) => e.type,
            '種類',
            DioExceptionType.cancel,
          ),
        ),
      );
    });

    /// 開一個 worker、讓它被佔住 [busy]，再結束它。
    Future<void> stopWhileHeld(Duration busy) async {
      final worker = await spawn();
      unawaited(worker.run(_holdWorker(busy)).then((_) {}, onError: (_) {}));
      await held.future.timeout(const Duration(seconds: 10));
      worker.kill(StateError('已停止'));
    }

    // 校驗逾時就結束 worker、接著開下一個；被結束的那條還卡在規則 JS 裡時
    // 不算數的話，一批裡好幾個這種書源，還在跑的 isolate 就沒有上限。
    test('a stopped worker keeps its place until it really exits', () async {
      await stopWhileHeld(const Duration(seconds: 2));
      final waited = Stopwatch()..start();

      final next = await spawn();
      addTearDown(() => next.kill(StateError('測試結束')));

      expect(waited.elapsed, greaterThan(const Duration(seconds: 1)));
    });

    // 2026-11-11 #358 改成等規則 JS 跑完才結束 worker（不然原生閃退），寫成
    // 無窮迴圈的規則從此停不下來；現在 QuickJS 在檢查點自己停下。包在
    // try／catch 裡的也一樣：停下的錯誤接不住，不然外層迴圈又繞回去。
    for (final (name, loop) in [
      ('a plain loop', 'while (true) {}'),
      (
        'a loop that catches errors',
        'for (;;) { try { while (true) {} } catch (e) {} }',
      ),
    ]) {
      test(
        'a worker stopped in a rule JS loop stops the loop and exits: $name',
        () async {
          final worker = await spawn();
          unawaited(
            worker.run(_ruleJsLooping(loop)).then((_) {}, onError: (_) {}),
          );
          await held.future.timeout(const Duration(seconds: 10));
          await Future<void>.delayed(const Duration(milliseconds: 50));

          worker.kill(StateError('已停止'));

          // 名額只有一個：被結束的那條真的結束了才開得起來。
          final next = await spawn().timeout(const Duration(seconds: 10));
          next.kill(StateError('測試結束'));
        },
        skip: _ruleJsInterruptUnavailableReason(),
      );
    }

    // 停不下來的（iOS 的規則 JS、卡在 Dart 正規表示式裡的）一直佔著名額的
    // 話，累積到上限後校驗、AI 修書源、登入全部停住。
    test(
      'a stopped worker that never exits gives its place back in time',
      () async {
        SourceWorker.stuckWorkerGrace = const Duration(milliseconds: 300);
        await stopWhileHeld(const Duration(seconds: 3));
        final waited = Stopwatch()..start();

        final next = await spawn();
        addTearDown(() => next.kill(StateError('測試結束')));

        expect(waited.elapsed, lessThan(const Duration(seconds: 2)));
      },
    );

    test('waiting for a place can be cancelled', () async {
      SourceWorker.maxTemporaryWorkers = 0;
      final cancel = CancelToken();
      final next = spawn(cancelToken: cancel);
      expect(SourceWorker.waitingForPlace, 1);

      cancel.cancel();

      await expectLater(
        next.timeout(Duration.zero),
        throwsA(
          isA<DioException>().having(
            (e) => e.type,
            'type',
            DioExceptionType.cancel,
          ),
        ),
      );
      expect(SourceWorker.waitingForPlace, 0);
    });

    // 書源校驗等名額時按停止：要立刻結束，不等到有名額才開 worker、跑完。
    test('a source check waiting for a place stops when aborted', () async {
      SourceWorker.maxTemporaryWorkers = 0;
      final handle = await spawnSourceCheck(
        BookSource(bookSourceUrl: 'https://a.example', bookSourceName: '甲'),
        const IsolateCheckConfig(
          keyword: '我的',
          timeoutSeconds: 20,
          checkSearch: true,
          checkDiscovery: false,
          checkInfo: false,
          checkCategory: false,
          checkContent: false,
        ),
        const Duration(seconds: 20),
      );

      expect(SourceWorker.waitingForPlace, 1);
      handle.abort();

      expect(await handle.result.timeout(Duration.zero), isNull);
      // 結果先回傳，等取消通知的微任務清完。
      await Future<void>(() {});
      expect(SourceWorker.waitingForPlace, 0);
    });
  });
}

// 跑真正的規則、時限和書源工作，逾時後必須由同一條工作接下一次請求。
import 'dart:io';
import 'dart:isolate';

import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter_js/flutter_js.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/engine/js/js_engine.dart';
import 'package:night_reader/core/engine/js/rule_js_budget.dart';
import 'package:night_reader/core/engine/source_isolate/source_isolate.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/models/source/book_source.dart';

import '../../support/source_isolate_harness.dart';

const _sourceIsolateAffinity = 'https://rule-time-limit.test';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final isolates = SourceIsolateHarness();
  setUpAll(isolates.start);
  tearDownAll(isolates.stop);

  test(
    '執行太久只停下那條規則，同一個書源工作繼續跑',
    _checkTimeout,
    skip: Platform.isLinux ? false : '需要支援中斷的 QuickJS 函式庫',
  );
}

// 先在真正執行規則的背景工作上載入字典、確認能算出答案，再開始計時。若
// 背景工作開不起來而改在主 isolate 執行，也要失敗。
Future<void> _checkTimeout() async {
  final worker = await SourceIsolate.run(
    _prepare,
    affinity: _sourceIsolateAffinity,
  );
  expect(worker, isNot(Isolate.current.controlPort.hashCode));

  // 時限是主 isolate 設的，書源 isolate 讀不到這個靜態值，靠
  // [RuleJsBudget.limitStage] 帶進去。
  final stoppedOn = ReceivePort();
  addTearDown(stoppedOn.close);
  final elapsed = Stopwatch()..start();
  await expectLater(
    RuleJsBudget.limitStage(
      const Duration(seconds: 2),
      () => SourceIsolate.run(
        _runInfiniteLoopAndReport(stoppedOn.sendPort),
        affinity: _sourceIsolateAffinity,
      ),
    ),
    throwsA(
      isA<RuleJsResourceLimitException>().having(
        (error) => error.limit,
        'limit',
        RuleJsLimit.time,
      ),
    ),
  );
  elapsed.stop();

  // 跑迴圈的書源 isolate 沒有被看門狗換掉，同一條接著跑下一條規則。
  final ranOn =
      await stoppedOn.first.timeout(const Duration(seconds: 5)) as int;
  final next = await SourceIsolate.run(
    _runNextRule,
    affinity: _sourceIsolateAffinity,
  );
  expect(ranOn, worker);
  expect(next[0], ranOn);
  expect(next[1], 2);
  // 規則自己丟出的錯誤照一般錯誤失敗，不會被當成時限。
  expect(next[2], 'RuleJsException');
  expect(
    elapsed.elapsed,
    lessThan(const Duration(seconds: 20)),
    reason: '遠短於看門狗的 30 + 10 秒，這次等了 ${elapsed.elapsed}',
  );
}

Future<int> _prepare(CancelToken _) async {
  if (!JsInterruptFlag.supported) throw StateError('QuickJS 不支援中斷');
  final engine = _diagnosticEngine();
  try {
    if (engine.evaluate('1 + 1') != 2) throw StateError('規則引擎未就緒');
    return Isolate.current.controlPort.hashCode;
  } finally {
    engine.dispose();
  }
}

/// 在書源 isolate 裡跑一條無窮迴圈：被引擎的執行時限停下時，把
/// 這條 isolate 的編號傳回 [stoppedOn]，再讓 [RuleJsBudget.limitStage] 以
/// 執行太久失敗。寫成頂層函式，理由同 [SourceIsolate.run]：只捕捉可以送過去
/// 的資料。
Future<List<Object?>> Function(CancelToken) _runInfiniteLoopAndReport(
  SendPort stoppedOn,
) => (cancelToken) async {
  final engine = _diagnosticEngine();
  try {
    try {
      engine.evaluate('while (true) {}');
    } on RuleJsResourceLimitException {
      stoppedOn.send(Isolate.current.controlPort.hashCode);
    }
  } finally {
    engine.dispose();
  }
  return const [];
};

/// 在書源 isolate 裡跑一條普通的規則、一條自己丟錯的規則，再跑一條普通的
/// 規則；連同這條 isolate 的編號一起傳回。自己丟錯的照一般規則錯誤處理，
/// 不是被時限停下，同一個執行環境接著用。
Future<List<Object?>> _runNextRule(CancelToken cancelToken) async {
  final engine = _diagnosticEngine();
  try {
    String thrown;
    try {
      engine.evaluate('throw new Error("x")');
      thrown = '沒有丟出';
    } on RuleJsException catch (error) {
      thrown = '${error.runtimeType}';
    }
    return [
      Isolate.current.controlPort.hashCode,
      engine.evaluate('1 + 1'),
      thrown,
    ];
  } finally {
    engine.dispose();
  }
}

JsEngine _diagnosticEngine() {
  final engine = JsEngine(
    source: BookSource(
      bookSourceUrl: _sourceIsolateAffinity,
      bookSourceName: '時限',
    ),
  );
  if (!engine.isAvailable) throw StateError('無法啟動規則引擎');
  return engine;
}

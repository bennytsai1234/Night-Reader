// Linux 用 Android 同一套 QuickJS，macOS 指定 iOS 使用的 JavaScriptCore。
// 兩邊都跑真正的規則、時限和書源工作，逾時後必須由同一條工作接下一次請求。
import 'dart:io';
import 'dart:isolate';

import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter_js/flutter_js.dart';
import 'package:flutter_js/javascriptcore/jscore_runtime.dart';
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

  test('執行太久只停下那條規則，同一個書源工作繼續跑', () async {
    if (Platform.isMacOS) {
      expect(JscExecutionTimeLimit.supported, isTrue);
    } else {
      expect(JsInterruptFlag.supported, isTrue);
    }

    // 先叫醒一條 worker：冷啟動要載入繁簡字典，可能比 2 秒的時限久。
    await SourceIsolate.run((_) async => 0, affinity: _sourceIsolateAffinity);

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
    expect(next[0], ranOn);
    expect(next[1], 2);
    // 規則自己丟出的錯誤照一般錯誤失敗，不會被當成時限。
    expect(next[2], 'RuleJsException');
    expect(
      elapsed.elapsed,
      lessThan(const Duration(seconds: 20)),
      reason: '遠短於看門狗的 30 + 10 秒，這次等了 ${elapsed.elapsed}',
    );
  }, skip: !Platform.isLinux && !Platform.isMacOS ? '需要支援中斷的規則引擎' : false);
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
  // runtimeFactory 是 isolate 內的設定，要在工作裡選。不要改到 App 用的引擎。
  if (Platform.isMacOS) {
    JsEngine.runtimeFactory = () =>
        JavascriptCoreRuntime()..enableHandlePromises();
  }
  final engine = JsEngine(
    source: BookSource(
      bookSourceUrl: _sourceIsolateAffinity,
      bookSourceName: '時限',
    ),
  );
  if (!engine.isAvailable) throw StateError('無法啟動規則引擎');
  return engine;
}

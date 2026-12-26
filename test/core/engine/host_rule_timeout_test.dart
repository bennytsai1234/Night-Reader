// Linux 跑 Android 的 QuickJS，有裝 WebKitGTK 時加跑 JavaScriptCore。
// macOS 必須用系統的 JavaScriptCore。
// 兩邊都跑真正的規則、時限和書源工作，逾時後必須由同一條工作接下一次請求。
import 'dart:ffi' show DynamicLibrary;
import 'dart:io';
import 'dart:isolate';

import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter_js/flutter_js.dart';
import 'package:flutter_js/javascriptcore/binding/js_context_ref.dart' as jsc;
import 'package:flutter_js/javascriptcore/binding/jsc_ffi.dart';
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

  const scenario = '執行太久只停下那條規則，同一個書源工作繼續跑';
  if (Platform.isLinux) {
    test('QuickJS $scenario', () => _checkTimeout(_prepareQuickJs));
  }
  test(
    'JavaScriptCore $scenario',
    () => _checkTimeout(_prepareJavaScriptCore),
    skip: !Platform.isMacOS && !Platform.isLinux
        ? '需要系統提供 JavaScriptCore'
        : false,
  );
}

// 每個平台的引擎在真正執行規則的背景工作上選擇。先載入字典、確認能算出
// 答案，再開始計時。若背景工作開不起來而改在主 isolate 執行，也要失敗。
Future<void> _checkTimeout(Future<int?> Function(CancelToken) prepare) async {
  final worker = await SourceIsolate.run(
    prepare,
    affinity: _sourceIsolateAffinity,
  );
  if (worker == null) {
    markTestSkipped('Linux 未安裝 WebKitGTK，發版時仍在 macOS 驗證 JavaScriptCore');
    return;
  }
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

Future<int> _prepareQuickJs(CancelToken _) async {
  JsEngine.runtimeFactory = null;
  JscExecutionTimeLimit.nativesOverride = null;
  if (!JsInterruptFlag.supported) throw StateError('QuickJS 不支援中斷');
  return _warmUp();
}

Future<int?> _prepareJavaScriptCore(CancelToken _) async {
  if (Platform.isLinux) {
    // 用系統函式庫的真實時限函式。只在缺少選用套件時略過，載入後沒有
    // 時限、或規則跑不起來，都要讓測試失敗。
    final library = _webKitGtk();
    if (library == null) return null;
    JscFfi.lib = library;
    JscExecutionTimeLimit.nativesOverride = JscExecutionTimeLimitNatives(
      set: jsc.jSContextGroupSetExecutionTimeLimit!,
      clear: jsc.jSContextGroupClearExecutionTimeLimit,
    );
  }
  if (!JscExecutionTimeLimit.supported) {
    throw StateError('JavaScriptCore 不支援時限');
  }
  JsEngine.runtimeFactory = () =>
      JavascriptCoreRuntime()..enableHandlePromises();
  return _warmUp();
}

DynamicLibrary? _webKitGtk() {
  for (final version in ['4.1.so.0', '6.0.so.1', '4.0.so.18']) {
    try {
      return DynamicLibrary.open('libjavascriptcoregtk-$version');
    } on ArgumentError {
      // 發行版可能只提供其中一個版本。
    }
  }
  return null;
}

int _warmUp() {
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

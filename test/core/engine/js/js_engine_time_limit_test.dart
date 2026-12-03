import 'dart:ffi';

import 'package:flutter_js/flutter_js.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/engine/js/js_engine.dart';
import 'package:night_reader/core/exception/app_exception.dart';

/// 引擎認得「被 JavaScriptCore 的時限停下」的結果（[JsEvalResult.isTimeLimit]）：
/// 和 QuickJS 跑太久一樣以 [RuleJsResourceLimitException] 失敗，丟掉這個執行
/// 環境，下一次執行前重建。
void main() {
  test('時限停下的結果以執行太久失敗，之後同一個引擎重建照跑', () {
    final runtimes = <_FakeRuntime>[];
    JsEngine.runtimeFactory = () {
      final runtime = _FakeRuntime();
      runtimes.add(runtime);
      return runtime;
    };
    addTearDown(() => JsEngine.runtimeFactory = null);

    final engine = JsEngine();
    addTearDown(engine.dispose);
    expect(engine.isAvailable, isTrue);
    expect(engine.evaluate('1 + 1'), 2);
    expect(runtimes, hasLength(1));

    runtimes.single.timeLimitNext = true;
    expect(
      () => engine.evaluate('while (true) {}'),
      throwsA(
        isA<RuleJsResourceLimitException>().having(
          (error) => error.limit,
          'limit',
          RuleJsLimit.time,
        ),
      ),
    );
    expect(runtimes.single.disposed, isTrue);

    // 被停下的環境已經丟掉，下一次執行前重建。
    expect(engine.evaluate('1 + 1'), 2);
    expect(runtimes, hasLength(2));
  });
}

/// 只認得一種結果的執行環境：平常回 2，指定時回報被時限停下。
final class _FakeRuntime extends JavascriptRuntime {
  bool timeLimitNext = false;
  bool disposed = false;

  @override
  void initChannelFunctions() {}

  @override
  JsEvalResult evaluate(String code, {String? sourceUrl}) {
    if (timeLimitNext) {
      timeLimitNext = false;
      return JsEvalResult(
        'ERROR: script execution time limit exceeded',
        nullptr,
        isError: true,
        isTimeLimit: true,
      );
    }
    return JsEvalResult('2', 2);
  }

  @override
  Future<JsEvalResult> evaluateAsync(String code, {String? sourceUrl}) async =>
      evaluate(code, sourceUrl: sourceUrl);

  @override
  JsEvalResult callFunction(Pointer fn, Pointer obj) =>
      JsEvalResult('undefined', null);

  @override
  T? convertValue<T>(JsEvalResult jsValue) => jsValue.rawResult as T?;

  @override
  String jsonStringify(JsEvalResult jsValue) => 'null';

  @override
  int executePendingJob() => 0;

  @override
  String getEngineInstanceId() => 'fake-$hashCode';

  @override
  bool setupBridge(String channelName, void Function(dynamic args) fn) => true;

  @override
  void setInspectable(bool inspectable) {}

  @override
  void dispose() => disposed = true;

  @override
  dynamic dartValueOf(JsEvalResult result) => result.rawResult;
}

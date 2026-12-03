import 'dart:io';

import 'package:flutter_js/javascript_runtime.dart';
import 'package:flutter_js/javascriptcore/jscore_runtime.dart';

import './extensions/fetch.dart';
import './extensions/handle_promises.dart';
import './quickjs/quickjs_runtime2.dart';

export './extensions/fetch.dart' show fetchPolyfillSource;
export './extensions/handle_promises.dart';
export './quickjs/quickjs_runtime2.dart';
export 'javascript_runtime.dart';
export 'javascriptcore/jsc_execution_time_limit.dart'
    show JscExecutionTimeLimit, JscExecutionTimeLimitNatives;
export 'js_eval_result.dart';

/// 建立 JS 執行環境：iOS 用系統內建的 JavaScriptCore，其他平台用 QuickJS
/// （Android 為 App 本身；桌面上的 QuickJS 只供測試使用）。
///
/// [stackSize] 與 [memoryLimit] 轉給 QuickJS；iOS 的 JavaScriptCore 用系統
/// 自己的上限。規則 JS 由 `js_engine.dart` 一處決定這些值。
JavascriptRuntime getJavascriptRuntime({
  bool xhr = true,
  int stackSize = QuickJsRuntime2.defaultStackSize,
  int? memoryLimit,
}) {
  final JavascriptRuntime runtime = Platform.isIOS
      ? JavascriptCoreRuntime()
      : QuickJsRuntime2(stackSize: stackSize, memoryLimit: memoryLimit);
  if (xhr) runtime.enableFetch();
  runtime.enableHandlePromises();
  return runtime;
}

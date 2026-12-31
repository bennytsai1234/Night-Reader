import 'package:flutter_js/javascript_runtime.dart';

import './extensions/fetch.dart';
import './extensions/handle_promises.dart';
import './quickjs/quickjs_runtime2.dart';

export './extensions/handle_promises.dart';
export './quickjs/quickjs_runtime2.dart';
export 'javascript_runtime.dart';
export 'js_eval_result.dart';

/// 建立 QuickJS 執行環境（桌面上的 QuickJS 只供測試使用）。
///
/// [stackSize] 與 [memoryLimit] 轉給 QuickJS。規則 JS 由 `js_engine.dart` 一處決定這些值。
JavascriptRuntime getJavascriptRuntime({
  bool xhr = true,
  int stackSize = QuickJsRuntime2.defaultStackSize,
  int? memoryLimit,
}) {
  final JavascriptRuntime runtime =
      QuickJsRuntime2(stackSize: stackSize, memoryLimit: memoryLimit);
  if (xhr) runtime.enableFetch();
  runtime.enableHandlePromises();
  return runtime;
}

/* START PARTS IMPORT QJS ENGINE */
import 'package:flutter/foundation.dart' show debugPrint;
import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:flutter_js/flutter_js.dart';

import 'ffi.dart';

export 'ffi.dart' show JSEvalFlag, JSRef;

part './isolate.dart';
part './object.dart';
part './wrapper.dart';

/// Handler function to manage js module.
typedef JsModuleHandler = String Function(String name);

/// Handler to manage unhandled promise rejection.
typedef JsHostPromiseRejectionHandler = void Function(dynamic reason);

/// 跨 isolate 共用的停止旗標，放在原生記憶體：一個 isolate 舉起（[raise]），
/// 另一個 isolate 裡正在跑的 QuickJS 在它下一次檢查（每跑一段指令一次）時
/// 丟出不能被接住的錯誤、回到 Dart，連寫成無窮迴圈的 JS 也停得下來；之後
/// 再 evaluate 直接失敗。裝到 runtime 上見 [QuickJsRuntime2.interruptFlag]。
///
/// 由建立它的 isolate 擁有；用它的 isolate 都結束之後才能 [free]，不然
/// 那邊的 QuickJS 會讀到已經釋放的記憶體。
final class JsInterruptFlag {
  JsInterruptFlag() : _flag = calloc<Int32>();

  /// 在另一個 isolate 指到同一個旗標（[address]）。
  JsInterruptFlag.fromAddress(int address)
      : _flag = Pointer<Int32>.fromAddress(address);

  final Pointer<Int32> _flag;

  /// 送到別的 isolate 用（[JsInterruptFlag.fromAddress]）。
  int get address => _flag.address;

  bool get raised => _flag.value != 0;

  void raise() => _flag.value = 1;

  void free() => calloc.free(_flag);

  /// 這個平台的 JS 能不能中途停下：iOS 的 JavaScriptCore 與 Windows 測試用
  /// 的 QuickJS 函式庫不行。
  static bool get supported => !Platform.isIOS && jsInterruptSupported;

  /// 這個平台的 JS 能不能限制記憶體（`memoryLimit`）：iOS 的 JavaScriptCore
  /// 與 Windows 測試用的 QuickJS 函式庫不行。
  static bool get memoryLimitSupported =>
      !Platform.isIOS && jsMemoryLimitSupported;
}

/// 一個 isolate 裡正在跑的 JS 最晚該在什麼時候停下（[stopBy]）與它屬於
/// 哪件工作（[owner]），放在原生記憶體：跑 JS 的 isolate 寫，另一個 isolate
/// 讀。那個 isolate 卡在 JS 裡時傳不出任何訊息，讀的一邊照樣看得到；停不下
/// JS 的平台（iOS 的 JavaScriptCore）靠它在時間過了很久之後換掉整條
/// isolate。
///
/// 由建立它的 isolate 擁有；用它的 isolate 都結束之後才能 [free]。
final class JsRunWatch {
  JsRunWatch() : _cells = calloc<Int64>(2);

  /// 在另一個 isolate 指到同一份（[address]）。
  JsRunWatch.fromAddress(int address)
      : _cells = Pointer<Int64>.fromAddress(address);

  final Pointer<Int64> _cells;

  /// 送到別的 isolate 用（[JsRunWatch.fromAddress]）。
  int get address => _cells.address;

  /// 正在跑的 JS 最晚該停的時間（從 1970 年起的微秒）；沒在跑是 null。
  int? get stopBy {
    // 只讀一次：另一個 isolate 可能剛好在兩次讀之間寫成 0。
    final value = _cells[0];
    return value == 0 ? null : value;
  }

  /// 正在跑的 JS 屬於哪件工作（寫的一邊自己定的編號）。
  int get owner => _cells[1];

  /// 開始或繼續跑 [owner] 這件工作的 JS，最晚 [stopBy] 該停。
  void running({required int stopBy, required int owner}) {
    _cells[1] = owner;
    _cells[0] = stopBy;
  }

  /// 沒在跑 JS（停下來等別的、或跑完了）。
  void idle() => _cells[0] = 0;

  void free() => calloc.free(_cells);
}

/// 這個 isolate 裡跑的 JS 的截止時間：過了之後，正在跑的 QuickJS 在下一個
/// 檢查點丟出不能被接住的錯誤、回到 Dart（同 [JsInterruptFlag]），之後的
/// evaluate 直接失敗，到 [clear] 為止。iOS 的 JavaScriptCore 用系統的執行
/// 時限（[JscExecutionTimeLimit]）：時限到就無條件停下正在跑的 JS；函式庫
/// 沒有那個私有符號時（[JscExecutionTimeLimit.supported] 為 false），只擋得住
/// 之後的 evaluate，正在跑的 JS 照舊由看門狗換掉整條書源 isolate。
abstract final class JsDeadline {
  /// 從現在起再過 [remaining] 就停。JavaScriptCore 的時限也是這個 isolate
  /// 裡全部活著的執行環境一起設。
  static void set(Duration remaining) {
    jsInterruptDeadline =
        jsClock.elapsedMicroseconds + remaining.inMicroseconds;
    JscExecutionTimeLimit.apply(remaining);
  }

  static void clear() {
    jsInterruptDeadline = null;
    JscExecutionTimeLimit.apply(null);
  }

  static bool get passed {
    final deadline = jsInterruptDeadline;
    return deadline != null && jsClock.elapsedMicroseconds >= deadline;
  }
}

/// Quickjs engine for flutter.
class QuickJsRuntime2 extends JavascriptRuntime {
  /// 這個 isolate 之後建的 runtime 都裝上這個旗標（[JsInterruptFlag]）；
  /// null 時不裝。
  static JsInterruptFlag? interruptFlag;

  /// 這個 isolate 之後建的 runtime 裝不裝中斷處理（看 [interruptFlag] 與
  /// [JsDeadline]）。中斷處理是 QuickJS 跑 JS 時一直回頭呼叫的 Dart 函式；
  /// 這時 isolate 被 `Isolate.kill(priority: Isolate.immediate)` 結束，整個
  /// 程序會中止（Dart 不能在結束中的 isolate 裡再進原生回呼，#358）。會被這樣
  /// 結束的 isolate 設成 false：那裡的 JS 停不下來，也沒有時間上限。
  static bool interruptible = true;

  /// 這個 runtime 建立時裝上的 [interruptFlag]。
  JsInterruptFlag? _interrupt;

  Pointer<JSRuntime>? _rt;
  Pointer<JSContext>? _ctx;

  /// QuickJS 的預設堆疊上限：512 KiB。宿主執行緒的堆疊（Dart 的 isolate 與
  /// Android 的 pthread）只有 1 MiB，設到 1 MiB 時深遞迴還沒碰到 QuickJS
  /// 自己的檢查就先撞穿原生堆疊，整個程序閃退；512 KiB 留一半給 Dart 與
  /// FFI，QuickJS 深遞迴時丟出 JavaScript 接得住的 `InternalError: stack
  /// overflow`。
  static const int defaultStackSize = 512 * 1024;

  /// Max stack size for quickjs.
  int stackSize;

  /// Max stack size for quickjs.
  final int? timeout;

  /// Max memory for quickjs.
  final int? memoryLimit;

  /// Message Port for event loop. Close it to stop dispatching event loop.
  ReceivePort port = ReceivePort();

  /// Handler function to manage js module.
  final JsModuleHandler? moduleHandler;

  /// Handler function to manage js module.
  final JsHostPromiseRejectionHandler? hostPromiseRejectionHandler;

  QuickJsRuntime2({
    this.moduleHandler,
    this.stackSize = defaultStackSize,
    this.timeout,
    this.memoryLimit,
    this.hostPromiseRejectionHandler,
  }) {
    init();
  }

  void _ensureEngine() {
    if (_rt != null) return;
    final rt = jsNewRuntime((ctx, type, ptr) {
      try {
        switch (type) {
          case JSChannelType.METHON:
            final pdata = ptr.cast<Pointer<JSValue>>();
            final argc = pdata[1].cast<Int32>().value;
            final pargs = [];
            for (var i = 0; i < argc; ++i) {
              pargs.add(_jsToDart(
                ctx,
                Pointer.fromAddress(
                  pdata[2].address + sizeOfJSValue * i,
                ),
              ));
            }
            final JSInvokable func = _jsToDart(
              ctx,
              pdata[3],
            );
            return _dartToJs(
                ctx,
                func.invoke(
                  pargs,
                  _jsToDart(ctx, pdata[0]),
                ));
          case JSChannelType.MODULE:
            if (moduleHandler == null) throw JSError('No ModuleHandler');
            final ret = moduleHandler!(
              ptr.cast<Utf8>().toDartString(),
            ).toNativeUtf8();
            Future.microtask(() {
              malloc.free(ret);
            });
            return ret.cast();
          case JSChannelType.PROMISE_TRACK:
            final err = _parseJSException(ctx, ptr);
            if (hostPromiseRejectionHandler != null) {
              hostPromiseRejectionHandler!(err);
            } else {
              debugPrint('unhandled promise rejection: $err');
            }
            return nullptr;
          case JSChannelType.FREE_OBJECT:
            final rt = ctx.cast<JSRuntime>();
            _DartObject.fromAddress(rt, ptr.address)?.free();
            return nullptr;
        }
        throw JSError('call channel with wrong type');
      } catch (e) {
        if (type == JSChannelType.FREE_OBJECT) {
          debugPrint('DartObject release error: $e');
          return nullptr;
        }
        if (type == JSChannelType.MODULE) {
          debugPrint('host Promise Rejection Handler error: $e');
          return nullptr;
        }
        final throwObj = _dartToJs(ctx, e);
        final err = jsThrow(ctx, throwObj);
        jsFreeValue(ctx, throwObj);
        if (type == JSChannelType.MODULE) {
          jsFreeValue(ctx, err);
          return nullptr;
        }
        return err;
      }
    }, timeout ?? 0, port);
    final stackSize = this.stackSize;
    if (stackSize > 0) jsSetMaxStackSize(rt, stackSize);
    final memoryLimit = this.memoryLimit ?? 0;
    if (memoryLimit > 0) jsSetMemoryLimit(rt, memoryLimit);
    final interrupt = interruptible ? interruptFlag : null;
    if (interruptible) jsSetInterruptHandler(rt, interrupt?._flag);
    _interrupt = interrupt;
    _rt = rt;
    _ctx = jsNewContext(rt);
  }

  /// Free Runtime and Context which can be recreate when evaluate again.
  void close() {
    final rt = _rt;
    final ctx = _ctx;
    _rt = null;
    _ctx = null;
    if (ctx != null) jsFreeContext(ctx);
    if (rt == null) return;
    _executePendingJob();
    try {
      for (final obj in localContext.values) {
        JSRef.freeRecursive(obj);
      }
      jsFreeRuntime(rt);
    } on String catch (e) {
      throw JSError(e);
    }
  }

  void _executePendingJob() {
    final rt = _rt;
    final ctx = _ctx;
    if (rt == null || ctx == null) return;
    while (true) {
      int err = jsExecutePendingJob(rt);
      if (err <= 0) {
        if (err < 0) debugPrint(_parseJSException(ctx));
        break;
      }
    }
  }

  /// Dispatch JavaScript Event loop.
  Future<void> dispatch() async {
    //await for (final _ in port) {
    _executePendingJob();
    //}
  }

  @override
  void setInspectable(bool inspectable) {
    // Nothing to do.
  }

  /// Evaluate js script.
  @override
  JsEvalResult evaluate(
    String command, {
    String? name,
    int? evalFlags,
    String? sourceUrl,
  }) {
    _ensureEngine();
    // 已經要停了：不再開始跑，不然短的程式一段段都跑完才輪到檢查。
    if ((_interrupt?.raised ?? false) || JsDeadline.passed) {
      final interrupted = JSError('InternalError: interrupted', '');
      return JsEvalResult(interrupted.toString(), interrupted, isError: true);
    }
    final ctx = _ctx!;
    final jsval = jsEval(
      ctx,
      command,
      name ?? '<eval>',
      evalFlags ?? JSEvalFlag.GLOBAL,
    );

    if (jsIsException(jsval) != 0) {
      jsFreeValue(ctx, jsval);
      // 規則丟的不一定是 Error（`throw "請先登入"`）：只留它的文字。
      final thrown = _parseJSException(ctx);
      final exception = thrown is JSError ? thrown : JSError(thrown, "");
      return JsEvalResult(exception.toString(), exception, isError: true);
    }
    final result = _jsToDart(ctx, jsval);
    jsFreeValue(ctx, jsval);
    return JsEvalResult(result?.toString() ?? "null", result);
  }

  @override
  JsEvalResult callFunction(Pointer<NativeType> fn, Pointer<NativeType> obj) {
    throw UnimplementedError();
  }

  @override
  T? convertValue<T>(JsEvalResult jsValue) {
    return true as T;
  }

  @override
  void dispose() {
    // Drop the channel handlers so their closures can be collected.
    JavascriptRuntime.channelFunctionsRegistered.remove(getEngineInstanceId());
    try {
      port.close(); // stop dispatch loop
      close(); // close engine
    } on JSError catch (e) {
      debugPrint('$e'); // catch reference leak exception
    }
  }

  @override
  Future<JsEvalResult> evaluateAsync(String code, {String? sourceUrl}) {
    return Future.value(evaluate(code, sourceUrl: sourceUrl));
  }

  @override
  int executePendingJob() {
    dispatch();
    return 0;
  }

  @override
  String getEngineInstanceId() {
    return hashCode.toString();
  }

  @override
  void initChannelFunctions() {
    JavascriptRuntime.channelFunctionsRegistered[getEngineInstanceId()] = {};
    final setToGlobalObject =
        evaluate("(key, val) => { this[key] = val; }").rawResult;
    localContext['setToGlobalObject'] = setToGlobalObject;
    (setToGlobalObject as JSInvokable).invoke([
      'sendMessage',
      (String channelName, String message) {
        final channelFunctions = JavascriptRuntime
            .channelFunctionsRegistered[getEngineInstanceId()]!;

        if (channelFunctions.containsKey(channelName)) {
          return channelFunctions[channelName]!.call(jsonDecode(message));
        } else {
          debugPrint('No channel $channelName registered');
        }
        if (JavascriptRuntime.debugEnabled) {
          debugPrint('CHANNEL: $channelName - Message: $message');
        }
      }
    ]);
  }

  @override
  String jsonStringify(JsEvalResult jsValue) {
    throw UnimplementedError();
  }

  @override
  bool setupBridge(String channelName, void Function(dynamic args) fn) {
    final channelFunctionCallbacks =
        JavascriptRuntime.channelFunctionsRegistered[getEngineInstanceId()]!;

    if (channelFunctionCallbacks.keys.contains(channelName)) return false;

    channelFunctionCallbacks[channelName] = fn;

    return true;
  }
}

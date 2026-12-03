import 'package:flutter/foundation.dart' show debugPrint;
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:flutter_js/javascript_runtime.dart';
import 'package:flutter_js/javascriptcore/binding/js_object_ref.dart'
    as jsObject;
import 'package:flutter_js/javascriptcore/flutter_jscore.dart';
import 'package:flutter_js/javascriptcore/jsc_execution_time_limit.dart';
import 'package:flutter_js/javascriptcore/jscore_bindings.dart';
import 'package:flutter_js/js_eval_result.dart';

class JavascriptCoreRuntime extends JavascriptRuntime {
  late Pointer _contextGroup;
  late Pointer _globalContext;
  late JSContext context;
  late Pointer _globalObject;

  /// 這個執行環境被執行時限停下過（[JsEvalResult.isTimeLimit]）：JS 全域停在
  /// 半路，不再執行；下次執行前由引擎丟掉重建。
  bool _terminated = false;

  bool _disposed = false;

  static final JsEvalResult _timeLimitResult = JsEvalResult(
    'ERROR: script execution time limit exceeded',
    nullptr,
    isError: true,
    isTimeLimit: true,
  );

  @override
  int executePendingJob() {
    evaluate('(function(){})();');
    return 0;
  }

  String? onMessageFunctionName;
  String? sendMessageFunctionName;

  JavascriptCoreRuntime() {
    _contextGroup = jSContextGroupCreate();
    _globalContext = jSGlobalContextCreateInGroup(_contextGroup, nullptr);
    _globalObject = jSContextGetGlobalObject(_globalContext);
    JscExecutionTimeLimit.register(_contextGroup);

    context = JSContext(_globalContext);

    // 原生回呼是 static 的；依呼叫端的全域 context 找回所屬的實例，同一個
    // isolate 裡同時有多個引擎時才不會送錯對象。
    _byGlobalContext[_globalContext.address] = this;

    Pointer<Utf8> funcNameCString = 'sendMessage'.toNativeUtf8();
    var functionObject = jSObjectMakeFunctionWithCallback(
        _globalContext,
        jSStringCreateWithUTF8CString(funcNameCString),
        Pointer.fromFunction(sendMessageBridgeFunction));
    jSObjectSetProperty(
        _globalContext,
        _globalObject,
        jSStringCreateWithUTF8CString(funcNameCString),
        functionObject,
        jsObject.JSPropertyAttributes.kJSPropertyAttributeNone,
        nullptr);
    calloc.free(funcNameCString);

    init();
  }

  @override
  void initChannelFunctions() {
    JavascriptRuntime.channelFunctionsRegistered[getEngineInstanceId()] = {};
  }

  @override
  JsEvalResult evaluate(String js, {String? sourceUrl}) {
    // 被時限停下過：JS 全域停在半路，這個執行環境不再跑；下次執行前由引擎
    // 丟掉重建（JsEngine 看到上限就重建）。
    if (_terminated) return _timeLimitResult;

    // 每段 script 進 VM 前照剩下的時間重設：JavaScriptCore 的看門狗每次進
    // VM 都重新起算。
    JscExecutionTimeLimit.arm(_contextGroup);

    Pointer<Utf8> scriptCString = js.toNativeUtf8();
    Pointer<Utf8>? sourceUrlCString = sourceUrl?.toNativeUtf8();

    JSValuePointer exception = JSValuePointer();
    var jsValueRef = jSEvaluateScript(
        _globalContext,
        jSStringCreateWithUTF8CString(scriptCString),
        nullptr,
        sourceUrlCString != null
            ? jSStringCreateWithUTF8CString(sourceUrlCString)
            : nullptr,
        1,
        exception.pointer);
    calloc.free(scriptCString);
    if (sourceUrlCString != null) {
      calloc.free(sourceUrlCString as Pointer<NativeType>);
    }

    // JSEvaluateScript 有例外時回 NULL；不能把 NULL 交給 _getJsValue（會原生
    // 當掉）。時限到時 JSC 丟的是不能接住的終止例外（`TerminationError`
    // 符號），規則自己丟出的錯誤多半是 Error 物件或字串。讀例外內容前
    // 先清掉時限，讀完照剩下的時間裝回去。
    final JSValue exceptionValue = exception.getValue(context);
    if (jsValueRef == nullptr) {
      final remaining = JscExecutionTimeLimit.remaining;
      JscExecutionTimeLimit.apply(null);
      // JSC 的終止例外是 Symbol，但規則自己也能丟 Symbol：截止時間也要到了
      // 才算（JSC 的看門狗可能早幾毫秒觸發）。
      if (exceptionValue.isSymbol &&
          remaining != null &&
          remaining <= JscExecutionTimeLimit.earlyTolerance) {
        // 時限一到，這個 isolate 裡活著的執行環境都清掉，之後由引擎重建。
        _terminated = true;
        return _timeLimitResult;
      }
      // 規則自己的錯誤：巢狀規則可能接住它，外層照跑，時限要裝回去。
      if (remaining != null) JscExecutionTimeLimit.apply(remaining);
      if (exceptionValue.isObject) {
        final error = exceptionValue.toObject();
        return JsEvalResult(
          'ERROR: ${error.getProperty("message").string} \n  at ${error.getProperty("stack").string}',
          error.pointer,
          isError: true,
        );
      }
      return JsEvalResult(
        'ERROR: ${_getJsValue(exceptionValue.pointer)}',
        exceptionValue.pointer,
        isError: true,
      );
    }

    String result;
    bool isPromise = false;
    if (exceptionValue.isObject) {
      result =
          'ERROR: ${exceptionValue.toObject().getProperty("message").string} \n  at ${exceptionValue.toObject().getProperty("stack").string}';
    } else {
      result = _getJsValue(jsValueRef);
      JSValue resultValue = JSValuePointer(jsValueRef).getValue(context);

      isPromise = resultValue.isObject &&
          resultValue.toObject().getProperty('then').isObject &&
          resultValue.toObject().getProperty('catch').isObject;
    }

    return JsEvalResult(
      result,
      exceptionValue.isObject ? exceptionValue.toObject().pointer : jsValueRef,
      isError: result.startsWith('ERROR:'),
      isPromise: isPromise,
    );
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    // 先從活著的集合移除再釋放：不對已釋放的 context group 設時限。
    JscExecutionTimeLimit.unregister(_contextGroup);
    _byGlobalContext.remove(_globalContext.address);
    JavascriptRuntime.channelFunctionsRegistered.remove(getEngineInstanceId());
    jSGlobalContextRelease(_globalContext);
    jSContextGroupRelease(_contextGroup);
  }

  /// [evaluate] 的 rawResult 是原生的 `JSValueRef`（Promise 與函式呼叫要用），
  /// 這裡轉成與 QuickJS 相同的 Dart 值：字串、數字、布林、null、List、Map。
  /// 必須在下一次執行前取用，之後原生值可能已被回收。
  @override
  dynamic dartValueOf(JsEvalResult result) {
    if (result.isError) return result.stringResult;
    final Pointer value = result.rawResult;
    if (jSValueIsUndefined(_globalContext, value) == 1 ||
        jSValueIsNull(_globalContext, value) == 1) {
      return null;
    }
    if (jSValueIsString(_globalContext, value) == 1) return _getJsValue(value);
    if (jSValueIsBoolean(_globalContext, value) == 1) {
      return jSValueToBoolean(_globalContext, value) == 1;
    }
    if (jSValueIsNumber(_globalContext, value) == 1) {
      final number = jSValueToNumber(_globalContext, value, nullptr);
      // QuickJS 對整數回傳 int。
      return number.isFinite && number == number.truncateToDouble()
          ? number.toInt()
          : number;
    }
    // 物件與陣列經 JSON 轉成 Map／List；函式等無法序列化的退回文字。
    try {
      return jsonDecode(jsonStringify(result));
    } catch (_) {
      return result.stringResult;
    }
  }

  @override
  String getEngineInstanceId() => hashCode.abs().toString();

  /// Works only for iOS & MacOS.
  @override
  void setInspectable(bool inspectable) {
    if (Platform.isIOS || Platform.isMacOS) {
      try {
        context.setInspectable(inspectable);
      } on Error {
        debugPrint('Could not set inspectable to $inspectable');
      }
    }
  }

  @override
  bool setupBridge(String channelName, Function(dynamic args) fn) {
    final channelFunctionCallbacks =
        JavascriptRuntime.channelFunctionsRegistered[getEngineInstanceId()]!;

    if (channelFunctionCallbacks.keys.contains(channelName)) return false;

    channelFunctionCallbacks[channelName] = fn;

    return true;
  }

  static Pointer sendMessageBridgeFunction(
      Pointer ctx,
      Pointer function,
      Pointer thisObject,
      int argumentCount,
      Pointer<Pointer> arguments,
      Pointer<Pointer> exception) {
    final runtime = _byGlobalContext[jSContextGetGlobalContext(ctx).address];
    if (runtime == null) return nullptr;
    return runtime._sendMessage(
        ctx, function, thisObject, argumentCount, arguments, exception);
  }

  String _getJsValue(Pointer jsValueRef) {
    // NULL 是例外（JSEvaluateScript 有例外時回 NULL），交給這裡讀會原生當掉。
    if (jsValueRef == nullptr) return 'undefined';
    if (jSValueIsNull(_globalContext, jsValueRef) == 1) {
      return 'null';
    } else if (jSValueIsUndefined(_globalContext, jsValueRef) == 1) {
      return 'undefined';
    }
    var resultJsString =
        jSValueToStringCopy(_globalContext, jsValueRef, nullptr);
    if (resultJsString == nullptr) return 'undefined';
    var resultCString = jSStringGetCharactersPtr(resultJsString);
    int resultCStringLength = jSStringGetLength(resultJsString);
    if (resultCString == nullptr) {
      return 'null';
    }
    String result = String.fromCharCodes(Uint16List.view(
        resultCString.cast<Uint16>().asTypedList(resultCStringLength).buffer,
        0,
        resultCStringLength));
    jSStringRelease(resultJsString);
    return result;
  }

  static final Map<int, JavascriptCoreRuntime> _byGlobalContext = {};

  Pointer _sendMessage(
      Pointer ctx,
      Pointer function,
      Pointer thisObject,
      int argumentCount,
      Pointer<Pointer> arguments,
      Pointer<Pointer> exception) {
    final channelFunctions =
        JavascriptRuntime.channelFunctionsRegistered[getEngineInstanceId()]!;

    String channelName = _getJsValue(arguments[0]);
    String message = _getJsValue(arguments[1]);

    if (channelFunctions.containsKey(channelName)) {
      final result = channelFunctions[channelName]!.call(jsonDecode(message));
      try {
        if (result is Future) {
          return _constructPromiseFor(result);
        }
        final encoded = json.encode(result);
        return JSValue.makeFromJSONString(context, encoded).pointer;
      } catch (err) {
        debugPrint(
            'Could not encode return value of message on channel $channelName to json... returning null');
      }
    } else {
      debugPrint('No channel $channelName registered');
    }

    return nullptr;
  }

  Pointer<NativeType> _constructPromiseFor(Future future) {
    final id = future.hashCode;
    Pointer<Utf8> scriptCString = ('var __JSC_promise_result$id = {};'
            'new Promise(function(resolve, reject) { __JSC_promise_result$id.resolve = resolve;'
            ' __JSC_promise_result$id.reject = reject;});')
        .toNativeUtf8();

    var jsValueRef = jSEvaluateScript(
        _globalContext,
        jSStringCreateWithUTF8CString(scriptCString),
        nullptr,
        nullptr,
        1,
        nullptr);
    calloc.free(scriptCString);

    future.then((value) {
      final encoded = json.encode(value);
      evaluate(
          '__JSC_promise_result$id.resolve($encoded); __JSC_promise_result$id = null;');
    }).catchError((error) {
      evaluate(
          '__JSC_promise_result$id.reject("$error"); __JSC_promise_result$id = null;');
    });
    return jsValueRef;
  }

  @override
  JsEvalResult callFunction(Pointer<NativeType>? fn, Pointer<NativeType>? obj) {
    JSValue fnValue = JSValuePointer(fn).getValue(context);
    JSObject functionObj = fnValue.toObject();
    JSValuePointer exception = JSValuePointer();
    JSValue result = functionObj.callAsFunction(
      functionObj,
      JSValuePointer(obj),
      exception: exception,
    );
    JSValue exceptionValue = exception.getValue(context);
    bool isPromise = false;

    if (exceptionValue.isObject) {
      throw Exception(
          'ERROR: ${exceptionValue.toObject().getProperty("message").string}');
    } else {
      isPromise = result.isObject &&
          result.toObject().getProperty('then').isObject &&
          result.toObject().getProperty('catch').isObject;
    }

    return JsEvalResult(
      _getJsValue(result.pointer),
      exceptionValue.isObject
          ? exceptionValue.toObject().pointer
          : result.pointer,
      isPromise: isPromise,
    );
  }

  @override
  T? convertValue<T>(JsEvalResult jsValue) {
    if (jSValueIsNull(_globalContext, jsValue.rawResult) == 1) {
      return null;
    } else if (jSValueIsString(_globalContext, jsValue.rawResult) == 1) {
      return _getJsValue(jsValue.rawResult) as T;
    } else if (jSValueIsBoolean(_globalContext, jsValue.rawResult) == 1) {
      return (_getJsValue(jsValue.rawResult) == "true") as T;
    } else if (jSValueIsNumber(_globalContext, jsValue.rawResult) == 1) {
      String valueString = _getJsValue(jsValue.rawResult);

      if (valueString.contains(".")) {
        try {
          return double.parse(valueString) as T;
        } on TypeError {
          debugPrint('Failed to cast $valueString... returning null');
          return null;
        }
      } else {
        try {
          return int.parse(valueString) as T;
        } on TypeError {
          debugPrint('Failed to cast $valueString... returning null');
          return null;
        }
      }
    } else if (jSValueIsObject(_globalContext, jsValue.rawResult) == 1 ||
        jSValueIsArray(_globalContext, jsValue.rawResult) == 1) {
      JSValue objValue = JSValuePointer(jsValue.rawResult).getValue(context);
      String serialized = objValue.createJSONString().string!;
      return jsonDecode(serialized);
    } else {
      return null;
    }
  }

  @override
  String jsonStringify(JsEvalResult jsValue) {
    JSValue objValue = JSValuePointer(jsValue.rawResult).getValue(context);
    return objValue.createJSONString().string!;
  }

  @override
  Future<JsEvalResult> evaluateAsync(String code, {String? sourceUrl}) {
    return Future.value(evaluate(code, sourceUrl: sourceUrl));
  }
}

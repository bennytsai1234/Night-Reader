class JsEvalResult {
  final String stringResult;
  final dynamic rawResult;
  final bool isPromise;
  final bool isError;

  /// 被 JavaScriptCore 的執行時限停下（`JSContextGroupSetExecutionTimeLimit`，
  /// 時限到時 JSC 會丟出不能接住的終止例外）。[isError] 也是 true。其他引擎
  /// 不會用到。
  final bool isTimeLimit;

  JsEvalResult(this.stringResult, this.rawResult,
      {this.isError = false, this.isPromise = false, this.isTimeLimit = false});

  @override
  toString() => stringResult;
}

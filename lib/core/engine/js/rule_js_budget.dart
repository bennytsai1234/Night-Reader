import 'dart:async';
import 'dart:io' as io;

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_js/flutter_js.dart' show JsDeadline;
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/exception/app_exception.dart';

/// 一次規則執行的時間與次數上限：最外層的規則，連同它經 `java.getString`
/// 這類巢狀跑的規則（不論在哪個 [JsEngine]）共用一份。每個 isolate 同時只有
/// 一份（規則 JS 同步執行）。
///
/// 兩種時間分開算：
/// - 純 JS 計算（[computeLimit]）：停住等網路、等使用者、`java.sleep` 不算，
///   擋寫成無窮迴圈或算不完的程式。QuickJS 在檢查點自己停下（[JsDeadline]）。
/// - 整條規則（[totalLimit]）：連等網路一起算，加上要等的呼叫次數
///   （[maxWaits]），擋 `while (true) { java.ajax(...) }`。等網路時剩下的時間
///   交給網路 isolate，到了就取消請求、叫醒停住的書源 isolate
///   （`BlockingCall`）。等使用者（登入、網頁驗證）的時間不算。
///
/// 搜尋、書源校驗這類一段只等幾秒的工作（[limitStage]）裡，兩種時間都不超過
/// 那一段剩下的時間：呼叫端不等了，規則就不再佔著書源 isolate。在等網站時
/// 到了（[waitTimedOut]），或這一段從開始到現在大半時間不在跑 JS（規則之前
/// 的請求就用掉了），算網站太慢；不然算書源程式執行太久。
///
/// iOS 的 JavaScriptCore 用系統的執行時限（`JSContextGroupSetExecutionTimeLimit`）
/// 在純 JS 的時限到時停下，和 QuickJS 一樣以 [RuleJsResourceLimitException]
/// 失敗；這個私有符號找不到時退回看門狗（`SourceWorker`，經 [onCompute]）
/// 換掉整條書源 isolate。手動停止校驗（`SourceWorker.kill`）時 iPhone 仍要
/// 等這次的時限到：JavaScriptCore 沒有 QuickJS 那種可以從外面舉起的中斷旗標。
final class RuleJsBudget {
  RuleJsBudget._(this._stage) {
    _syncDeadline();
  }

  /// 現在的時間：這一段工作（[limitStage]）的開始與結束照它算，測試換成
  /// 假的時鐘。
  @visibleForTesting
  static DateTime Function() clock = DateTime.now;

  /// 規則開始或繼續跑純 JS 時傳入純 JS 還剩多久，停下來等網路、等使用者或
  /// 規則結束時傳入 null。書源 isolate 拿它告訴主 isolate 的看門狗
  /// （`SourceWorker`）：JavaScriptCore 的時限符號找不到時，跑過時間太久的
  /// 整條 isolate 由主 isolate 換掉。
  static void Function(Duration? computeLeft)? onCompute;

  /// 純 JS 計算最多多久。ADR 0028 量到帶 JS 的 3000 章目錄整份約 1.7 秒，
  /// 低階手機抓五倍也不到 10 秒；照 issue 的量級取 30 秒。
  static const Duration defaultComputeLimit = Duration(seconds: 30);

  /// 整條規則（含等網路）最多多久。網路請求各自 15 秒逾時，加一次背景的
  /// Cloudflare 檢查，連續三四個慢請求也在 60 秒內；照 issue 的量級。
  static const Duration defaultTotalLimit = Duration(seconds: 60);

  /// 一條規則最多幾次要等的呼叫（`java.ajax`、`cache.get` 這類）。常見書源
  /// 一條規則 1～5 次、分頁目錄逐頁抓的十幾次，取十倍以上。
  static const int defaultMaxWaits = 128;

  @visibleForTesting
  static Duration computeLimit = defaultComputeLimit;

  @visibleForTesting
  static Duration totalLimit = defaultTotalLimit;

  @visibleForTesting
  static int maxWaits = defaultMaxWaits;

  static RuleJsBudget? _current;

  /// 這個 isolate 正在跑的規則的預算；沒在跑規則時是 null。
  static RuleJsBudget? get current => _current;

  final Duration _totalLimit = totalLimit;
  final _Stage? _stage;
  final Stopwatch _total = Stopwatch()..start();
  final Stopwatch _compute = Stopwatch()..start();
  int _depth = 1;
  int _waits = 0;

  /// 碰到的上限；碰到之後這次規則一律以它失敗。
  RuleJsLimit? get exceeded => _exceeded;
  RuleJsLimit? _exceeded;

  /// 規則碰到的網路回應大小上限（#693）；碰到之後這次規則一律以它失敗。
  ResourceLimitException? _responseLimit;

  /// 規則抓到的回應超過大小上限（`BlockingCall`）：記下來（第一次的為準），
  /// 之後 [check] 一律以它失敗。規則自己接住、改成空的結果也一樣。
  void stopResponseLimit(ResourceLimitException error) {
    _responseLimit ??= error;
    _stage?.recordResponseLimit(error);
  }

  /// 等網路時這一段工作（[limitStage]）的時間到了（[waitTimedOut]）：網站
  /// 太慢，不是書源程式的錯，這次規則以 [RuleJsStageTimeoutException] 失敗。
  bool _stageTimedOut = false;

  /// 這次等網路的上限是這一段工作（[limitStage]）剩下的時間，不是整條規則
  /// 的（[beginWait] 記下）。等到上限被叫醒時照它歸類，不再看時鐘：網路
  /// isolate 的計時器和 [clock] 不是同一個，叫醒時 [clock] 可能還差一點。
  bool _waitBoundByStage = false;

  /// 進入一次規則執行：最外層的開一份新的，巢狀的沿用。和 [exit] 成對。
  static RuleJsBudget enter() {
    final current = _current;
    if (current != null) {
      current._depth++;
      return current;
    }
    return _current = RuleJsBudget._(Zone.current[_stageKey] as _Stage?);
  }

  /// 離開一次規則執行；最外層的離開時拿掉截止時間。
  void exit() {
    if (--_depth > 0) return;
    if (identical(_current, this)) _current = null;
    _stage?.addCompute(_compute.elapsed);
    JsDeadline.clear();
    onCompute?.call(null);
  }

  /// 已經碰到上限時丟出 [RuleJsResourceLimitException]。純 JS 跑超過時間
  /// 但沒被停下（JavaScriptCore 的時限符號找不到時、或剛好在檢查點之間
  /// 跑完）也算，包括跑過了這一段工作的時間。等網站等過了這一段的時間
  /// （[waitTimedOut]）時丟出 [RuleJsStageTimeoutException]。
  void check() {
    if (_responseLimit case final error?) throw error;
    if (_stageTimedOut) throw RuleJsStageTimeoutException();
    if (_exceeded == null &&
        (JsDeadline.passed || _timeLeft() <= Duration.zero)) {
      // 這一段工作的時間到了，這一段大半時間不在跑 JS（在等網站，或規則
      // 之前的請求就用掉了）：網站太慢。
      if (_stageRanOut() && !_stageMostlyJs()) _timeOutStage();
      exceed(RuleJsLimit.time);
    }
    if (_exceeded case final limit?) {
      throw RuleJsResourceLimitException(limit);
    }
  }

  /// 碰到上限 [limit]：記下來（第一次的為準）、叫正在跑的 JS 停下，並丟出
  /// [RuleJsResourceLimitException]。
  Never exceed(RuleJsLimit limit) {
    stop(limit);
    throw RuleJsResourceLimitException(limit);
  }

  /// 同 [exceed]，只是不丟出：規則結束時 [check] 照樣以它失敗。給錯誤不能丟
  /// 過橋的呼叫用（`runtime.onMessage` 註冊的，JavaScriptCore 接不住），
  /// 它們接著傳回空的結果。
  void stop(RuleJsLimit limit) {
    if (_exceeded == null) {
      _exceeded = limit;
      AppLog.w('規則 JS 碰到上限：${limit.reason}');
      _stage?.record(limit);
    }
    JsDeadline.set(Duration.zero);
  }

  /// 正在跑的規則碰到上限 [limit]（[exceed]）；不在規則裡時直接丟出。
  static Never exceedCurrent(RuleJsLimit limit) {
    _current?.exceed(limit);
    throw RuleJsResourceLimitException(limit);
  }

  /// 正在跑的規則碰到上限 [limit]，不丟出（[stop]）。
  static void stopCurrent(RuleJsLimit limit) => _current?.stop(limit);

  /// 要停住等網路（[forUser] 時是等使用者）之前呼叫：算一次要等的呼叫、
  /// 停掉純 JS 的計時，傳回最多能等多久（整條規則與這一段工作剩下的時間
  /// 取短的；等使用者時是 null，不限）。已經碰到上限、或這次超過次數時丟出
  /// [RuleJsResourceLimitException]。和 [endWait] 成對。
  Duration? beginWait({bool forUser = false}) {
    check();
    if (!forUser && ++_waits > maxWaits) exceed(RuleJsLimit.time);
    _compute.stop();
    onCompute?.call(null);
    // JavaScriptCore 的時限是牆上的時鐘，停下來等網路時照樣在跑；等完
    // [endWait] 再照剩下的時間重設。
    JsDeadline.clear();
    if (forUser) {
      _total.stop();
      _waitBoundByStage = false;
      return null;
    }
    final totalLeft = _totalLimit - _total.elapsed;
    final stageLeft = _stageLeft();
    _waitBoundByStage = stageLeft != null && stageLeft < totalLeft;
    return _shorter(totalLeft, stageLeft);
  }

  /// 等網路等到 [beginWait] 給的時間用完、被叫醒（`BlockingCall`）。整條
  /// 規則的時間用完時算執行太久；這一段工作（[limitStage]）的時間先到時是
  /// 網站太慢：叫 JS 停下，以 [RuleJsStageTimeoutException] 失敗，不算書源程式的錯
  /// （書源校驗標「校驗超時」，不隔離）。
  Never waitTimedOut() {
    if (!_waitBoundByStage && !_stageRanOut()) exceed(RuleJsLimit.time);
    _timeOutStage();
  }

  /// 這一段工作（[limitStage]）的時間到了，純 JS 與整條規則的都還沒到。
  bool _stageRanOut() {
    final stage = _stageLeft();
    return stage != null &&
        stage <= Duration.zero &&
        _total.elapsed < _totalLimit &&
        _compute.elapsed < computeLimit;
  }

  /// 這一段工作到現在，跑 JS 的時間（之前的規則加上這一條）佔了一半以上。
  bool _stageMostlyJs() {
    final stage = _stage!;
    final js = stage.computed + _compute.elapsed;
    return js * 2 >= clock().difference(stage.start);
  }

  Never _timeOutStage() {
    _stageTimedOut = true;
    _stage?.recordTimeout();
    JsDeadline.set(Duration.zero);
    throw RuleJsStageTimeoutException();
  }

  void endWait() {
    _compute.start();
    _total.start();
    _syncDeadline();
  }

  /// 純 JS 還能跑多久（不看這一段工作的時間）。
  Duration get _computeLeft => computeLimit - _compute.elapsed;

  /// `java.sleep`：最多睡到整條規則的時間用完，睡不滿時算執行太久。
  void sleep(Duration duration) {
    final left = beginWait()!;
    try {
      _sleep(duration < left ? duration : left);
    } finally {
      endWait();
    }
    if (duration >= left) exceed(RuleJsLimit.time);
  }

  static void _sleep(Duration duration) {
    if (duration > Duration.zero) io.sleep(duration);
  }

  /// 純 JS、整條規則與這一段工作剩下的時間，取最短的。
  Duration _timeLeft() => _shorter(
    _shorter(computeLimit - _compute.elapsed, _totalLimit - _total.elapsed),
    _stageLeft(),
  );

  /// 這一段工作（[limitStage]）剩下的時間；不在這樣的一段裡是 null。
  Duration? _stageLeft() => _stage?.deadline.difference(clock());

  static Duration _shorter(Duration a, Duration? b) =>
      b != null && b < a ? b : a;

  void _syncDeadline() {
    final left = _timeLeft();
    JsDeadline.set(left > Duration.zero ? left : Duration.zero);
    onCompute?.call(_computeLeft);
  }

  /// 在只等 [limit] 的一段工作裡執行 [body]（搜尋一個書源、校驗的一段）：
  /// 裡面跑的規則，時間都不超過這一段剩下的；送進書源 isolate 的工作照樣
  /// （`SourceWorker.run`）。外層也有一段時取比較早結束的。
  ///
  /// 這段工作裡有規則碰到上限時，[body] 就以那個 [RuleJsResourceLimitException]
  /// 失敗；有規則等網站等過了這一段的時間時，以 [RuleJsStageTimeoutException]
  /// 失敗。不論它把規則的錯誤接住、改成空的結果（例如只拿到一部分的目錄）
  /// 還是別的錯誤。
  static Future<T> limitStage<T>(Duration limit, Future<T> Function() body) {
    final start = clock();
    return untilDeadline((start: start, deadline: start.add(limit)), body);
  }

  /// [limitStage]，用開始與結束的時間 [window] 指定（從主 isolate 帶到書源
  /// isolate 的一段，[stageWindow]）。
  static Future<T> untilDeadline<T>(
    StageWindow window,
    Future<T> Function() body,
  ) async {
    final outer = Zone.current[_stageKey] as _Stage?;
    final stage = _Stage(
      window.start,
      outer != null && outer.deadline.isBefore(window.deadline)
          ? outer.deadline
          : window.deadline,
      outer,
    );
    final T result;
    try {
      result = await runZoned(body, zoneValues: {_stageKey: stage});
    } catch (_) {
      stage.throwIfFailed();
      rethrow;
    }
    stage.throwIfFailed();
    return result;
  }

  /// 現在這段工作（[limitStage]）的開始與結束時間；不在這樣的一段裡是 null。
  static StageWindow? get stageWindow => switch (Zone.current[_stageKey]) {
    final _Stage stage => (start: stage.start, deadline: stage.deadline),
    _ => null,
  };

  static final Object _stageKey = Object();
}

/// 一段只等一定時間的工作的開始與結束時間（[RuleJsBudget.limitStage]）。
typedef StageWindow = ({DateTime start, DateTime deadline});

/// 一段只等一定時間的工作（[RuleJsBudget.limitStage]）。
final class _Stage {
  _Stage(this.start, this.deadline, this._outer);

  final DateTime start;
  final DateTime deadline;
  final _Stage? _outer;

  /// 這段工作裡的規則碰到的上限（第一次的）。
  RuleJsLimit? hit;

  /// 這段工作裡的規則碰到網路回應的大小上限（第一次的）。
  ResourceLimitException? responseLimit;

  /// 這段工作裡有規則等網站等過了時間（[RuleJsBudget.waitTimedOut]）。
  bool timedOut = false;

  /// 這段工作裡跑完的規則跑 JS 的時間加總。
  Duration computed = Duration.zero;

  void record(RuleJsLimit limit) {
    hit ??= limit;
    _outer?.record(limit);
  }

  void recordResponseLimit(ResourceLimitException error) {
    responseLimit ??= error;
    _outer?.recordResponseLimit(error);
  }

  void recordTimeout() {
    timedOut = true;
    _outer?.recordTimeout();
  }

  void addCompute(Duration compute) {
    computed += compute;
    _outer?.addCompute(compute);
  }

  void throwIfFailed() {
    if (responseLimit case final error?) throw error;
    if (hit case final limit?) throw RuleJsResourceLimitException(limit);
    if (timedOut) throw RuleJsStageTimeoutException();
  }
}

/// 規則等網站等過了這一段工作（[RuleJsBudget.limitStage]）的時間：網站太慢，
/// 不是書源程式的錯。規則被中途停下，和碰到上限一樣規則自己接不住。
final class RuleJsStageTimeoutException extends TimeoutException {
  RuleJsStageTimeoutException() : super('等網站回應超過這一段的時限');
}

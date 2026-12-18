import 'dart:async';
import 'dart:ui' show DartPerformanceMode, PlatformDispatcher;

import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';

/// 有動畫在播、或手指拖著畫面在動時，請 Dart 延後舊生區的記憶體回收（低延遲
/// 模式，`DartPerformanceMode.latency`），畫面靜止一段時間後才放開，讓 Dart 在
/// 靜止時補做（ADR 0036、0037）。全 App 只有這一個開關，開 App 的進場也經它
/// （[request]）。
///
/// 每一幀畫完、離下一幀還有空檔時，Flutter 通知 Dart「空閒」，Dart 趁這時
/// 開始舊生區的標記，也在這時收尾；收尾的時間不照空檔算，一次停住主執行緒
/// 十幾毫秒，落在動畫裡下一幀就趕不上。低延遲模式開著時 Flutter 不通知空閒，
/// 用量超過門檻也不開始標記；放開那一刻 Dart 補做（可能當場開始標記）。已經
/// 開始的標記照樣會收尾，新生區的回收也照常。
///
/// 框架的 [SchedulerBinding.requestPerformanceMode] 只在框架裡記有幾個人要，
/// 不會告訴 Dart（Flutter 3.47，`TransitionRoute` 換頁與返回手勢拖動時要的也
/// 只是記數），所以一律用 [request]：拿到記數再直接通知 Dart；記數全部放掉時
/// 框架自己會通知 Dart 回到一般模式。
///
/// 包在整個 App 外面一次。每一幀畫的時候看畫面有沒有在動，有就開著：有動畫要
/// 下一幀（[SchedulerBinding.transientCallbackCount]），或手指按著移動過（上一幀
/// 之後收到 [PointerMoveEvent]；拖著捲清單、拖著閱讀器正文、返回手勢拖動都是手指
/// 一格一格推著走，沒有動畫在跑，[SchedulerBinding.transientCallbackCount] 是
/// 0）。每隔 [AppMotion.latencySettle] 看一次，這段時間裡畫面沒在動的幀就放開
/// （畫面停了之後 [AppMotion.latencySettle] 到兩倍之間）。動畫在幀外被停掉、
/// 之後沒有再畫，照樣放得開。兩段動畫之間的預留停頓（[AppMotion.stillGap]）比
/// [AppMotion.latencySettle] 短，放開不落在那裡：放開時開始的標記要在下一段
/// 動畫前收尾。持續的動作等停穩才放開。畫面隱藏或有記憶體壓力時立即放開。
class AnimationLatency extends StatefulWidget {
  const AnimationLatency({super.key, required this.child});

  final Widget child;

  /// 進場的靜止準備也共用同一份要求，回傳結束這段準備的函式。
  static VoidCallback? request() => _AnimationLatencyState._active?._begin();

  @visibleForTesting
  static bool get debugHolding =>
      _AnimationLatencyState._active?._handle != null;

  @override
  State<AnimationLatency> createState() => _AnimationLatencyState();
}

class _AnimationLatencyState extends State<AnimationLatency>
    with WidgetsBindingObserver {
  // 持續的幀回呼無法移除，只登記一次，拆掉時清空接收端。
  static _AnimationLatencyState? _active;
  static bool _registered = false;

  PerformanceModeRequestHandle? _handle;
  Timer? _check;
  int _preparing = 0;
  bool _animated = false;
  bool _fingerMoved = false;
  bool _underPressure = false;

  static bool _visible(AppLifecycleState? state) =>
      state == null ||
      state == AppLifecycleState.resumed ||
      state == AppLifecycleState.inactive;

  @override
  void initState() {
    super.initState();
    _active = this;
    WidgetsBinding.instance.addObserver(this);
    GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
    if (!_registered) {
      _registered = true;
      SchedulerBinding.instance.addPersistentFrameCallback(
        (_) => _active?._onFrame(),
      );
    }
  }

  VoidCallback _begin() {
    _preparing++;
    _hold();
    return () => _preparing--;
  }

  void _onPointer(PointerEvent event) {
    if (event is PointerMoveEvent) _fingerMoved = true;
  }

  void _onFrame() {
    final fingerMoved = _fingerMoved;
    _fingerMoved = false;
    if (!fingerMoved && SchedulerBinding.instance.transientCallbackCount == 0) {
      return;
    }
    _animated = true;
    _hold();
  }

  void _hold() {
    if (_handle != null ||
        _underPressure ||
        !_visible(WidgetsBinding.instance.lifecycleState)) {
      return;
    }
    final handle = SchedulerBinding.instance.requestPerformanceMode(
      DartPerformanceMode.latency,
    );
    if (handle == null) return;
    _handle = handle;
    PlatformDispatcher.instance.requestDartPerformanceMode(
      DartPerformanceMode.latency,
    );
    _armCheck();
  }

  void _armCheck() {
    _animated = false;
    _check = Timer(AppMotion.latencySettle, _onCheck);
  }

  void _onCheck() {
    if (_animated || _preparing > 0) {
      _armCheck();
      return;
    }
    _check = null;
    _underPressure = false;
    _drop();
  }

  @override
  void didHaveMemoryPressure() {
    // 即使第一幀還沒到，也要等畫面停穩才重新要求延後回收。
    _underPressure = true;
    _drop();
    if (_visible(WidgetsBinding.instance.lifecycleState)) {
      _check?.cancel();
      _armCheck();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_visible(state)) {
      _reset();
    } else if (_underPressure && _check == null) {
      _armCheck();
    } else if (_preparing > 0) {
      _hold();
    }
  }

  void _drop() {
    _handle?.dispose();
    _handle = null;
  }

  void _reset() {
    _check?.cancel();
    _check = null;
    _fingerMoved = false;
    _animated = false;
    _drop();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_onPointer);
    if (identical(_active, this)) _active = null;
    _reset();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

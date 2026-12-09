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
/// 動畫前收尾。一直在動的畫面（網路慢時的骨架呼吸、漫畫自動捲動）開著最多
/// [AppMotion.latencyMaxHold] 就放開，之後直到畫面靜止滿
/// [AppMotion.latencySettle] 都不再開：Dart 說這個模式不能一直開，開著時舊生區
/// 只長不收。
class AnimationLatency extends StatefulWidget {
  const AnimationLatency({super.key, required this.child});

  final Widget child;

  /// 開低延遲模式，放掉回傳的那一個才算不要了；別人要了別的模式時回傳 null。
  static PerformanceModeRequestHandle? request() {
    final handle = SchedulerBinding.instance.requestPerformanceMode(
      DartPerformanceMode.latency,
    );
    if (handle != null) {
      PlatformDispatcher.instance.requestDartPerformanceMode(
        DartPerformanceMode.latency,
      );
    }
    return handle;
  }

  /// 這個開關現在是不是開著（自己拿著記數）。框架的記數也含別人要的（換頁的路由），
  /// 看不出 Dart 有沒有被通知。
  @visibleForTesting
  static bool get debugHolding =>
      _AnimationLatencyState._active?._handle != null;

  @override
  State<AnimationLatency> createState() => _AnimationLatencyState();
}

class _AnimationLatencyState extends State<AnimationLatency> {
  /// 每一幀畫的時候通知的那一個；持續的幀回呼登記了就拿不掉，換成 null。
  static _AnimationLatencyState? _active;
  static bool _registered = false;

  PerformanceModeRequestHandle? _handle;

  /// 開著或剛開滿 [AppMotion.latencyMaxHold] 時，每隔
  /// [AppMotion.latencySettle] 看一次這段時間畫面有沒有在動的幀（[_animated]）。
  Timer? _check;
  bool _animated = false;
  Timer? _cap;

  /// 開滿 [AppMotion.latencyMaxHold] 放開過，靜止滿一段
  /// [AppMotion.latencySettle] 前不再開。
  bool _capped = false;

  /// 上一幀之後手指按著移動過；下一幀畫的時候看過就清掉。
  bool _fingerMoved = false;

  @override
  void initState() {
    super.initState();
    _active = this;
    GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
    if (!_registered) {
      _registered = true;
      SchedulerBinding.instance.addPersistentFrameCallback(
        (_) => _active?._onFrame(),
      );
    }
  }

  /// 只看按著的移動；滑鼠懸停是 [PointerHoverEvent]，不算。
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
    if (_handle != null || _capped) return;
    _handle = AnimationLatency.request();
    _cap = Timer(AppMotion.latencyMaxHold, () {
      _capped = true;
      _drop();
    });
    _check?.cancel();
    _armCheck();
  }

  void _armCheck() {
    _animated = false;
    _check = Timer(AppMotion.latencySettle, _onCheck);
  }

  void _onCheck() {
    if (_animated) {
      _armCheck();
      return;
    }
    _check = null;
    _capped = false;
    _drop();
  }

  /// 放開：Dart 當場補做延後的回收（開始標記）。
  void _drop() {
    _cap?.cancel();
    _cap = null;
    _handle?.dispose();
    _handle = null;
  }

  @override
  void dispose() {
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_onPointer);
    if (identical(_active, this)) _active = null;
    _check?.cancel();
    _drop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

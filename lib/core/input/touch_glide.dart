import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// 一次已經拖動清單的觸控。短暫缺少座標時，只推進這個清單，
/// 不合成手指事件，也不變更翻頁、面板和返回手勢看到的速度。
final class TouchGlide {
  /// 最多先走多遠（邏輯像素）。猜錯時文字只多走這一小段。
  static const double _limit = 4.5;

  /// 走到上限前，每秒至少還留多少可走（邏輯像素）。快滑時一下就會碰到上限，
  /// 留一點慢慢走，等放開的這段時間文字不會整個停住。
  static const double _creep = 60;

  ScrollPositionWithSingleContext? _owner;
  BuildContext? _context;
  Simulation? _curve;
  double _advanced = 0;

  /// 已經走到曲線上的哪個時刻，和上一格看到的時間，單位是微秒。先走受限時
  /// 前者比較慢，放手後從這裡接著走，不補跳也不重走。
  double _at = 0;
  int _seen = 0;
  bool _finished = false;

  /// 前一段走在手指前面的距離。新座標到時分幾格還給手指，不反向修正。
  double _credit = 0;

  void received() {
    _curve = null;
    _advanced = 0;
    _at = 0;
    _seen = 0;
    _finished = false;
  }

  double drag(ScrollMetrics metrics, double delta) {
    if (metrics is! ScrollPositionWithSingleContext ||
        metrics.axis != Axis.vertical ||
        delta == 0) {
      return delta;
    }
    if (metrics != _owner) {
      _owner = metrics;
      _context = metrics.context.storageContext;
      _credit = 0;
      received();
    }
    if (_credit == 0) return delta;
    // 同向時至少跟上一半，回拉時每格最多多走四分之一，避免一次跳回。
    final share = delta.sign == _credit.sign ? .25 : .5;
    final paid = math.min(delta.abs() * share, _credit.abs()) * _credit.sign;
    _credit -= paid;
    return delta + paid;
  }

  bool get started => _curve != null;

  /// 已經走到曲線的哪個時刻，放手從這裡接下去。還沒先走是零。
  Duration get reached => Duration(microseconds: _at.round());

  bool get active => _owner != null && !_finished;

  void stop() {
    _finished = true;
  }

  /// 沒有下一筆座標時，只借用捲動中的自由滑行曲線。碰到邊界就停。
  ///
  /// [elapsed] 是最後的移動走完多久，超過 [window] 才放手就不再滑行。
  bool advance(int elapsed, int window, Offset Function() speed) {
    final owner = _owner;
    if (owner == null || _finished) return false;
    final context = _context!;
    if (!context.mounted ||
        context is! StatefulElement ||
        context.state is! ScrollableState ||
        (context.state as ScrollableState).position != owner ||
        !owner.isScrollingNotifier.value ||
        owner.outOfRange) {
      stop();
      return false;
    }
    if (_curve == null) {
      if (_credit != 0) return false;
      final box = context.findRenderObject();
      if (box is! RenderBox || !box.attached) return false;
      final local = box.globalToLocal(speed()) - box.globalToLocal(Offset.zero);
      final physics = owner.physics;
      if (local.dy.abs() < physics.minFlingVelocity) return false;
      final velocity =
          (owner.axisDirection == AxisDirection.up ? local.dy : -local.dy)
              .clamp(-physics.maxFlingVelocity, physics.maxFlingVelocity);
      final curve = physics.createBallisticSimulation(owner, velocity);
      if (curve is! ClampingScrollSimulation &&
          curve is! BouncingScrollSimulation) {
        return false;
      }
      _curve = curve;
    }
    final curve = _curve!;
    double travel(double at) =>
        curve.x(at / Duration.microsecondsPerSecond / timeDilation) -
        curve.x(0);
    final left = math.max(0, window - elapsed);
    final most = _limit - _creep * left / Duration.microsecondsPerSecond;
    var at = _at + math.max(0, elapsed - _seen);
    _seen = math.max(_seen, elapsed);
    if (travel(at).abs() > most) {
      // 照上限倒推走到曲線的哪裡。曲線只往一個方向走，對半找就好。
      var low = _at;
      for (var i = 0; i < 20; i++) {
        final middle = (low + at) / 2;
        if (travel(middle).abs() > most) {
          at = middle;
        } else {
          low = middle;
        }
      }
      at = low;
    }
    _at = at;
    final next = travel(at);
    final delta = next - _advanced;
    final before = owner.pixels;
    final target = (before + delta).clamp(
      owner.minScrollExtent,
      owner.maxScrollExtent,
    );
    if (target != before && delta.sign == next.sign) {
      owner.applyUserOffset(before - target);
      _credit += owner.pixels - before;
      _advanced = next;
    }
    _finished =
        (left == 0 && next.abs() > _limit - .001) ||
        curve.isDone(at / Duration.microsecondsPerSecond / timeDilation) ||
        owner.atEdge;
    return !_finished;
  }

  /// 放手沿原曲線接續，不從已預走的位置再滑一次。
  Simulation? curveFor(BuildContext context) =>
      _context == context ? _curve : null;
}

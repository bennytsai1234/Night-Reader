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

  /// 沿曲線先走了多遠，不含清單自己補的位置。
  double _advanced = 0;

  /// 已經走到曲線上的第幾秒。先走受限時比實際經過的時間少。
  double _at = 0;

  /// 上一格看到的時間，單位是微秒。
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
    final left = math.max(0, window - elapsed);
    final passed = math.max(0, elapsed - _seen);
    _seen += passed;
    _at = timeAt(
      curve,
      _limit - _creep * left / Duration.microsecondsPerSecond,
      from: _at,
      to: _at + passed / Duration.microsecondsPerSecond / timeDilation,
    );
    final next = curve.x(_at) - curve.x(0);
    final delta = next - _advanced;
    final before = owner.pixels;
    final target = (before + delta).clamp(
      owner.minScrollExtent,
      owner.maxScrollExtent,
    );
    if (target != before && delta.sign == next.sign) {
      owner.applyUserOffset(before - target);
      _credit += target - before;
      _advanced = next;
    }
    _finished =
        (left == 0 && next.abs() > _limit - .001) ||
        curve.isDone(_at) ||
        owner.atEdge;
    return !_finished;
  }

  /// [context] 這個清單沿曲線先走了多遠。放手從這裡接下去，不再滑一次。
  double advancedIn(BuildContext context) =>
      _context == context ? _advanced : 0;

  /// [curve] 走了 [distance] 遠是在 [from] 到 [to] 之間的第幾秒，走不到就是
  /// [to]。曲線只往一個方向走，對半找就好。
  static double timeAt(
    Simulation curve,
    double distance, {
    required double to,
    double from = 0,
  }) {
    bool within(double time) => (curve.x(time) - curve.x(0)).abs() <= distance;
    if (within(to)) return to;
    for (var i = 0; i < 20; i++) {
      final middle = (from + to) / 2;
      if (within(middle)) {
        from = middle;
      } else {
        to = middle;
      }
    }
    return from;
  }
}

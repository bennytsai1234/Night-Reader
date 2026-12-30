import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// 一次已經拖動清單的觸控。短暫缺少座標時，只推進這個清單，
/// 不合成手指事件，也不變更翻頁、面板和返回手勢看到的速度。
final class TouchGlide {
  static const double _limit = 4.5;
  ScrollPositionWithSingleContext? _owner;
  BuildContext? _context;
  Simulation? _curve;
  double _advanced = 0;
  bool _finished = false;

  /// 前一段走在手指前面的距離。新座標到時分幾格還給手指，不反向修正。
  double _credit = 0;

  void received() {
    _curve = null;
    _advanced = 0;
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
  // 放手本身的時間可能早於上一格送達。是否已走到上限只看觸控時間。
  bool reachedLimit(int elapsed) {
    final curve = _curve;
    if (curve == null) return false;
    final t = elapsed / Duration.microsecondsPerSecond / timeDilation;
    return (curve.x(t) - curve.x(0)).abs() >= _limit;
  }

  bool get active => _owner != null && !_finished;

  void stop() {
    _finished = true;
  }

  /// 沒有下一筆座標時，只借用捲動中的自由滑行曲線。碰到邊界就停。
  bool advance(int elapsed, Offset Function() speed) {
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
    final time = elapsed / Duration.microsecondsPerSecond / timeDilation;
    final travel = curve.x(time) - curve.x(0);
    final next = travel.clamp(-_limit, _limit);
    final delta = next - _advanced;
    final before = owner.pixels;
    final target = (before + delta).clamp(
      owner.minScrollExtent,
      owner.maxScrollExtent,
    );
    if (target != before && delta.sign == travel.sign) {
      owner.applyUserOffset(before - target);
      _credit += owner.pixels - before;
      _advanced = next;
    }
    _finished = travel.abs() >= _limit || curve.isDone(time) || owner.atEdge;
    return !_finished;
  }

  /// 放手沿原曲線接續，不從已預走的位置再滑一次。
  Simulation? curveFor(BuildContext context) =>
      _context == context ? _curve : null;
}

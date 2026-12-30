import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:night_reader/core/input/native_touch.dart';

/// 全 App 的捲動方式：照平台預設，放手那一格接著滑，不先停一格；觸控被系統
/// 收走時停在原地，不當成甩出去。
///
/// 自己指定 `physics` 的清單蓋過這裡給的那一份，改用 [ReleaseFlingPhysics]
/// 包起來，或混入 [ReleaseFling]。
class AppScrollBehavior extends MaterialScrollBehavior {
  const AppScrollBehavior();

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) =>
      ReleaseFlingPhysics(parent: super.getScrollPhysics(context));

  @override
  GestureVelocityTrackerBuilder velocityTrackerBuilder(BuildContext context) {
    final build = super.velocityTrackerBuilder(context);
    return (event) => _ReleaseVelocityTracker(event, build(event), context);
  }
}

/// 照原本的方式估計速度；手指離開時記下是哪一個清單接手，被取消的沒有速度。
class _ReleaseVelocityTracker extends VelocityTracker {
  _ReleaseVelocityTracker(PointerEvent event, this._tracker, this._scrollable)
    : _pointer = event.pointer,
      super.withKind(event.kind);

  final int _pointer;
  final VelocityTracker _tracker;
  final BuildContext _scrollable;

  // 只記各方向最近一步的起點，沿用平台實際採用的估速時段。
  // 看整段淨位移會擋住放手前真的往回甩，看最後一步則會誤判停住的手指。
  Offset? _last;
  Duration? _time;
  Duration? _left, _right, _up, _down;

  @override
  void addPosition(Duration time, Offset position) {
    _tracker.addPosition(time, position);
    if (kind != PointerDeviceKind.touch) return;
    final last = _last;
    if (last != null) {
      if (position.dx < last.dx) _left = _time;
      if (position.dx > last.dx) _right = _time;
      if (position.dy < last.dy) _up = _time;
      if (position.dy > last.dy) _down = _time;
    }
    _last = position;
    _time = time;
  }

  @override
  VelocityEstimate? getVelocityEstimate() {
    final release = TouchRelease.current;
    if (release != null && release.pointer == _pointer) {
      release.scrollable = _scrollable;
      if (release.canceled) return null;
    }
    final estimate = _tracker.getVelocityEstimate();
    final time = _time;
    if (estimate == null ||
        time == null ||
        estimate.duration <= Duration.zero) {
      return estimate;
    }

    // 單向減速時，擬合曲線末端可能反彎。只取消這段時間完全沒走過的
    // 反向慣性，保留另一軸、真實反向、邊界回彈與翻頁吸附。
    final start = time - estimate.duration;
    double checked(
      double speed,
      double travel,
      Duration? negative,
      Duration? positive,
    ) {
      if (speed * travel >= 0) return speed;
      final lastStep = speed < 0 ? negative : positive;
      return lastStep != null && lastStep >= start ? speed : 0;
    }

    final speed = estimate.pixelsPerSecond;
    final dx = checked(speed.dx, estimate.offset.dx, _left, _right);
    final dy = checked(speed.dy, estimate.offset.dy, _up, _down);
    if (dx == speed.dx && dy == speed.dy) return estimate;
    return VelocityEstimate(
      pixelsPerSecond: Offset(dx, dy),
      confidence: estimate.confidence,
      duration: estimate.duration,
      offset: estimate.offset,
    );
  }
}

/// 放手後的慣性從手指最後移動的那一刻算起。
///
/// 慣性在畫這一格的當下才開始，時間從零起算：這一格只剩手指最後的一小截，
/// 看起來像停了一下。把已經過去的時間補回去，速度、距離與終點都不變。
mixin ReleaseFling on ScrollPhysics {
  @override
  Simulation? createBallisticSimulation(
    ScrollMetrics position,
    double velocity,
  ) {
    final simulation = super.createBallisticSimulation(position, velocity);
    if (velocity == 0 || position is! ScrollPosition) return simulation;
    // 翻頁的吸附有自己的節奏，只補慣性。
    if (simulation is! ClampingScrollSimulation &&
        simulation is! BouncingScrollSimulation) {
      return simulation;
    }
    final lead =
        TouchRelease.current?.takeLead(position.context.storageContext) ??
        Duration.zero;
    if (lead == Duration.zero) return simulation;
    return _StartedSimulation(
      simulation!,
      lead.inMicroseconds / Duration.microsecondsPerSecond / timeDilation,
    );
  }
}

/// 把 [ReleaseFling] 套在另一份物理外面。
class ReleaseFlingPhysics extends ScrollPhysics with ReleaseFling {
  const ReleaseFlingPhysics({super.parent});

  @override
  ReleaseFlingPhysics applyTo(ScrollPhysics? ancestor) =>
      ReleaseFlingPhysics(parent: buildParent(ancestor));
}

/// 已經走了 [_lead] 秒的 [_simulation]。
class _StartedSimulation extends Simulation {
  _StartedSimulation(this._simulation, this._lead)
    : super(tolerance: _simulation.tolerance);

  final Simulation _simulation;
  final double _lead;

  @override
  double x(double time) => _simulation.x(time + _lead);

  @override
  double dx(double time) => _simulation.dx(time + _lead);

  @override
  bool isDone(double time) => _simulation.isDone(time + _lead);
}

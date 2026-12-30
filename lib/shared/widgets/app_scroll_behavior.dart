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
    return (event) => _ReleaseVelocityTracker(event, build, context);
  }
}

/// 手指離開時記下是哪一個清單接手，速度照 [TouchRelease.estimate]。不是觸控
/// 放開的，照平台原本的方式估計。
class _ReleaseVelocityTracker extends VelocityTracker {
  _ReleaseVelocityTracker(this._down, this._build, this._scrollable)
    : _tracker = _build(_down),
      super.withKind(_down.kind);

  final PointerEvent _down;
  final GestureVelocityTrackerBuilder _build;
  final VelocityTracker _tracker;
  final BuildContext _scrollable;

  @override
  void addPosition(Duration time, Offset position) =>
      _tracker.addPosition(time, position);

  @override
  VelocityEstimate? getVelocityEstimate() {
    final release = TouchRelease.current;
    if (release == null || release.pointer != _down.pointer) {
      return _tracker.getVelocityEstimate();
    }
    release.scrollable = _scrollable;
    return _local(release.estimate(_build(_down)));
  }

  /// 觸控是整個畫面的座標，清單可能放在縮放或旋轉過的畫面裡。
  VelocityEstimate _local(VelocityEstimate estimate) {
    final box = _scrollable.findRenderObject();
    if (box is! RenderBox || !box.attached) return estimate;
    final origin = box.globalToLocal(Offset.zero);
    Offset local(Offset global) => box.globalToLocal(global) - origin;
    return VelocityEstimate(
      pixelsPerSecond: local(estimate.pixelsPerSecond),
      confidence: estimate.confidence,
      duration: estimate.duration,
      offset: local(estimate.offset),
    );
  }
}

/// 放手後的慣性從手指最後移動的那一刻算起。
///
/// 慣性在畫這一格的當下才開始，時間從零起算：這一格只剩手指最後的一小截，
/// 看起來像停了一下。把已經過去的時間補回去，放手前已經停下的部分則從慣性扣掉。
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
    final fling = TouchRelease.current?.takeFling(
      position.context.storageContext,
    );
    if (fling == null) return simulation;
    // 超出邊界要回彈。範圍內的自由滑行才依放手前的停留縮短。
    final motion = fling.strength < 1 && !position.outOfRange
        ? super.createBallisticSimulation(position, velocity * fling.strength)
        : simulation;
    if (motion == null || fling.lead == Duration.zero) return motion;
    return _StartedSimulation(
      motion,
      fling.lead.inMicroseconds / Duration.microsecondsPerSecond / timeDilation,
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

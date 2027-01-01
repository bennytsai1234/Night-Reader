import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:night_reader/core/input/native_touch.dart';
import 'package:night_reader/core/input/touch_glide.dart';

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
      super.withKind(_down.kind) {
    TouchTrack.glideOf(_down.pointer)?.onRelease(_scrollable, _speed);
  }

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
    return _estimate(release);
  }

  VelocityEstimate _estimate(TouchRelease release) =>
      _local(release.estimate(_build(_down)));

  /// 清單的手勢拿到這個估計會怎麼判斷，和 [VerticalDragGestureRecognizer] 相同。
  double _speed(TouchRelease release, ScrollPhysics physics) {
    final estimate = _estimate(release);
    final dy = estimate.pixelsPerSecond.dy;
    if (dy.abs() <= physics.minFlingVelocity ||
        estimate.offset.dy.abs() <= physics.minFlingDistance) {
      return 0;
    }
    return dy.clamp(-physics.maxFlingVelocity, physics.maxFlingVelocity);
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
/// 看起來像停了一下。把已經過去的時間補回去，放手前先走過的不再滑一次。
mixin ReleaseFling on ScrollPhysics {
  @override
  double applyPhysicsToUserOffset(ScrollMetrics position, double offset) {
    double apply() => super.applyPhysicsToUserOffset(position, offset);
    final drag = TouchTrack.dragging;
    if (drag == null || position is! ScrollPosition) return apply();
    return drag.drag(position, apply);
  }

  /// 手指離開前常先慢下來，慣性接手又變快，中間那一格特別短。沿慣性多走一點，
  /// 讓這一格不短於前一格，也不超過慣性的第一格。終點不變，只早到不到兩格。
  double _filled(
    ScrollPosition position,
    Simulation fling,
    ReleaseSteps steps,
  ) {
    final box = position.context.storageContext.findRenderObject();
    if (box is! RenderBox || !box.attached) return 0;
    final origin = box.globalToLocal(Offset.zero);
    final period =
        steps.period.inMicroseconds /
        Duration.microsecondsPerSecond /
        timeDilation;
    final first = fling.x(period) - fling.x(0);
    final way = axisDirectionIsReversed(position.axisDirection)
        ? first.sign
        : -first.sign;
    // 沿慣性的方向走了多少內容座標。
    double along(Offset step) {
      final local = box.globalToLocal(step) - origin;
      return way * (position.axis == Axis.vertical ? local.dy : local.dx);
    }

    final now = along(steps.now);
    final short = math.min(along(steps.before), first.abs()) - now;
    if (now < 0 || short <= 0) return 0;
    return TouchGlide.timeAt(fling, short, to: period * 2);
  }

  @override
  Simulation? createBallisticSimulation(
    ScrollMetrics position,
    double velocity,
  ) {
    final simulation = super.createBallisticSimulation(position, velocity);
    if (velocity == 0 || position is! ScrollPosition) return simulation;
    // 翻頁的吸附有自己的節奏，只補慣性。
    if (simulation == null ||
        simulation is! ClampingScrollSimulation &&
            simulation is! BouncingScrollSimulation) {
      return simulation;
    }
    final fling = TouchRelease.current?.takeFling(
      position.context.storageContext,
    );
    if (fling == null) return simulation;
    if (position.outOfRange) return simulation;
    if (fling.stop) return super.createBallisticSimulation(position, 0);
    final lead =
        fling.lead.inMicroseconds /
        Duration.microsecondsPerSecond /
        timeDilation;
    if (fling.advanced != 0 && fling.advanced.sign == velocity.sign) {
      // 用現在的位置和速度重建，才帶得到途中補過的位置和連滑累積的速度。
      // 起點退回先走之前，從走到這裡的那一刻接下去，總共滑的距離不變。
      final at = TouchGlide.timeAt(simulation, fling.advanced.abs(), to: .1);
      final start = position.pixels - (simulation.x(at) - simulation.x(0));
      final from = position.copyWith(pixels: start);
      if (!from.outOfRange) {
        final motion = super.createBallisticSimulation(from, velocity);
        if (motion != null) return _StartedSimulation(motion, at + lead);
      }
    }
    final started = switch (fling.steps) {
      final steps? => math.max(lead, _filled(position, simulation, steps)),
      null => lead,
    };
    return started == 0 ? simulation : _StartedSimulation(simulation, started);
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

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
    final pixel = 1 / View.of(context).devicePixelRatio;
    return (event) =>
        _ReleaseVelocityTracker(event, build(event), context, pixel);
  }
}

/// 照原本的方式估計速度；手指離開時記下是哪一個清單接手，被取消的沒有速度。
class _ReleaseVelocityTracker extends VelocityTracker {
  _ReleaseVelocityTracker(
    PointerEvent event,
    this._tracker,
    this._scrollable,
    this._pixel,
  ) : _pointer = event.pointer,
      super.withKind(event.kind);

  final int _pointer;
  final VelocityTracker _tracker;
  final BuildContext _scrollable;

  final double _pixel;

  // 保留平台估速最多用到的 20 筆。重用原本就收到的時間和位置，
  // 拖動途中不配置新的樣本，也不為了判斷方向重新估速。
  static const _capacity = 20;
  final _times = List<Duration?>.filled(_capacity, null);
  final _positions = List<Offset>.filled(_capacity, Offset.zero);
  int _next = 0;

  @override
  void addPosition(Duration time, Offset position) {
    _tracker.addPosition(time, position);
    if (kind != PointerDeviceKind.touch) return;
    _times[_next] = time;
    _positions[_next] = position;
    _next = (_next + 1) % _capacity;
  }

  @override
  VelocityEstimate? getVelocityEstimate() {
    final release = TouchRelease.current;
    if (release != null && release.pointer == _pointer) {
      release.scrollable = _scrollable;
      if (release.canceled) return null;
    }
    final estimate = _tracker.getVelocityEstimate();
    if (estimate == null || estimate.duration <= Duration.zero) return estimate;
    final last = (_next - 1) % _capacity;
    final time = _times[last];
    if (time == null) return estimate;
    final speed = estimate.pixelsPerSecond;
    var checkX = speed.dx * estimate.offset.dx < 0;
    var checkY = speed.dy * estimate.offset.dy < 0;
    if (!checkX && !checkY) return estimate;

    // 單向減速時，估速曲線末端可能反彎。只在速度和位移相反的軸，
    // 確認放手位置確實從這段軌跡往回移了超過一個實體像素。
    // 逐筆很小的回拉也能累計，減速途中短暫偏一下不算。
    final start = time - estimate.duration;
    final end = _positions[last];
    for (var i = 1; i < _capacity; i++) {
      final index = (last - i) % _capacity;
      final at = _times[index];
      if (at == null || at < start) break;
      final point = _positions[index];
      if ((end.dx - point.dx) * speed.dx.sign > _pixel) checkX = false;
      if ((end.dy - point.dy) * speed.dy.sign > _pixel) checkY = false;
      if (!checkX && !checkY) return estimate;
    }
    final dx = checkX ? 0.0 : speed.dx;
    final dy = checkY ? 0.0 : speed.dy;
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

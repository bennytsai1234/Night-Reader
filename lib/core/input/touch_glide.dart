import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:night_reader/core/input/native_touch.dart';

/// 放開 [release] 這根手指時，接手勢的清單會用多快的速度滑：沿清單的方向，每秒
/// 多少內容座標，往下為正，不算甩就是零。[physics] 是清單的捲動方式。
typedef ReleaseSpeed = double Function(
  TouchRelease release,
  ScrollPhysics physics,
);

/// 一次拖動。拖的是哪一個清單、先走了多遠、還差手指多少都記在這裡，跟著這根
/// 手指走，和清單包了幾層物理、途中換成哪一份清單無關。
///
/// 短暫缺少座標時，只推進這個清單，不合成手指事件，也不變更翻頁、面板和返回
/// 手勢看到的速度。
final class TouchGlide {
  /// 最多先走多遠（畫面上的邏輯像素，放大過也一樣）。猜錯時文字只多走這一小段。
  static const double _limit = 3.5;

  /// 走到上限前，每秒至少還留多少可走（邏輯像素）。不在前兩格就用完，等放開的
  /// 這段時間文字不會整個停住。
  static const double _creep = 115;

  ScrollPositionWithSingleContext? _owner;
  BuildContext? _context;

  /// 手勢由哪一個清單接著。途中換了一份時和 [_context] 不同。
  BuildContext? _home;
  bool _applying = false;

  /// 手指按到的每個清單各自怎麼放手，按下時就登記好。先走和真的放手問同一份，
  /// 不會一邊停住、另一邊又滑出去。
  final Map<BuildContext, ReleaseSpeed> _speeds = {};
  Simulation? _curve;

  /// 畫面上的一個邏輯像素是多少內容座標。
  double _unit = 1;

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

  /// 手指讓 [position] 走一步。[apply] 照清單自己的物理算出要走多少，裡面可能
  /// 又包著幾層同樣的物理，只有最外面這一次還先走的距離。
  double drag(ScrollPosition position, double Function() apply) {
    if (_applying) return apply();
    _applying = true;
    final double delta;
    try {
      delta = apply();
    } finally {
      _applying = false;
    }
    if (position is! ScrollPositionWithSingleContext ||
        position.axis != Axis.vertical ||
        delta == 0) {
      return delta;
    }
    if (position != _owner) {
      _owner = position;
      final context = position.context.storageContext;
      if (context != _context) _context = _home = context;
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

  /// 拖到一半，畫面上的 [from] 換成 [to]，同一根手指接著拖。先走的照算。
  void handOver(ScrollPosition from, ScrollPositionWithSingleContext to) {
    final context = from.context.storageContext;
    if (_context != null && _context != context) return;
    _home ??= context;
    _context = to.context.storageContext;
    // 還沒拖動清單的手指（包括按著別處的）不能推它。
    if (_owner != null) _owner = to;
  }

  /// 這根手指由 [context] 接著的話，放手的速度照 [speed] 算。
  void onRelease(BuildContext context, ReleaseSpeed speed) =>
      _speeds[context] = speed;

  /// 接著手勢的清單 [context] 放手時，實際要滑的是哪一個。
  BuildContext heldBy(BuildContext context) =>
      context == _home ? _context! : context;

  bool get started => _curve != null;

  bool get active => _owner != null && !_finished;

  void stop() {
    _finished = true;
  }

  /// 沒有下一筆座標時，只借用捲動中的自由滑行曲線。碰到邊界就停。
  ///
  /// [elapsed] 是最後的移動走完多久，超過 [window] 才放手就不再滑行。[release]
  /// 是現在就放手的話會收到的那一次，手指往 [direction] 走。
  bool advance(
    int elapsed,
    int window,
    TouchRelease Function() release, {
    required double direction,
  }) {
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
      final speed = _speeds[_home];
      if (speed == null || !_home!.mounted) return false;
      final physics = owner.physics;
      final along = speed(release(), physics);
      if (along == 0) return false;
      final unit =
          (box.globalToLocal(const Offset(0, 1)) -
                  box.globalToLocal(Offset.zero))
              .dy;
      if (along.sign != direction * unit.sign) return false;
      _unit = unit.abs();
      final velocity = owner.axisDirection == AxisDirection.up ? along : -along;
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
      _unit * (_limit - _creep * left / Duration.microsecondsPerSecond),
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
        (left == 0 && next.abs() > _unit * _limit - .001) ||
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

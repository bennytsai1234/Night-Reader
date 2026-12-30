import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import '../../theme/app_tokens.dart';

/// 一個數值的彈簧。每一步直接算出 [step] 那麼久之後的位置與速度，螢幕 60 或
/// 120 Hz、中間漏了幾格，走的都是同一條路；中途換目標時速度接著走。
class LensSpring {
  LensSpring([this.value = 0]);

  double value;
  double velocity = 0;

  /// 往 [target] 走 [seconds] 秒。[omega] 越大越快，[damping] 1 是不過頭。
  void step(
    double target,
    double seconds, {
    required double omega,
    required double damping,
  }) {
    final from = value - target;
    if (damping >= 1) {
      final push = velocity + omega * from;
      final left = math.exp(-omega * seconds);
      value = target + (from + push * seconds) * left;
      velocity = (velocity - push * omega * seconds) * left;
      return;
    }
    final swing = omega * math.sqrt(1 - damping * damping);
    final side = (velocity + damping * omega * from) / swing;
    final left = math.exp(-damping * omega * seconds);
    final cos = math.cos(swing * seconds);
    final sin = math.sin(swing * seconds);
    value = target + left * (from * cos + side * sin);
    velocity =
        left *
        ((side * swing - damping * omega * from) * cos -
            (from * swing + damping * omega * side) * sin);
  }

  void rest(double at) {
    value = at;
    velocity = 0;
  }

  /// 朝 [target] 的速度不超過彈簧自己收得住的，到位時不衝過頭。
  void keepFromOvershooting(double target, {required double omega}) {
    final reach = (target - value) * omega;
    velocity = reach >= 0
        ? math.min(velocity, reach)
        : math.max(velocity, reach);
  }
}

/// 選取膠囊的動作：切換島（[FloatingTabBar]）與分段切換（[GlassSegmented]）
/// 共用。膠囊像一塊有重量的鏡片：按下浮起、跟著手指走、照加速度拉長壓扁，
/// 停下時彈回（參考 Telegram iOS 的 LiquidLens）。
///
/// 位置以格為單位（第一格是 0）。鏡片跟著一個來源走：手指或頁面用 [track]，
/// 來源移動多少鏡片就移動多少；換來源或換目標用 [moveTo]，鏡片留在當下的位置、
/// 帶著當下的速度，用彈簧過去，任何時候都不跳。
///
/// 只算數字，不管時間：擁有它的元件每一格呼叫 [tick]，傳回 true 時已經靜止，
/// 所有數值都剛好等於靜止的樣子。
class LensMotion extends ChangeNotifier {
  LensMotion({double at = 0, this.flexibility = 1}) : _anchor = at;

  /// 一格多寬；拉長壓扁照實際的像素速度算。
  double extent = 1;

  /// 形變的強弱：切換島是 1，小的膠囊比較輕。
  final double flexibility;

  double _anchor;
  final LensSpring _gap = LensSpring();
  final LensSpring _lift = LensSpring();
  final LensSpring _pull = LensSpring();
  final LensSpring _flex = LensSpring();
  final LensSpring _lag = LensSpring();
  final _LensSpeed _speed = _LensSpeed();
  bool _tracking = false;
  double _response = 1;
  bool _lifted = false;
  bool _landing = false;

  /// 鏡片中心在第幾格。
  double get position => _anchor + _gap.value;

  /// 鏡片最後要停的地方；跟著手指或頁面時就是它們的位置。
  double get target => _anchor;

  /// 浮起多少，0 是貼平、1 是完全浮起。
  double get lift => _lift.value.clamp(0.0, 1.0);

  /// 直接放到 [at]，貼平、不動。
  void place(double at) {
    _lifted = false;
    _landing = false;
    _settle(at);
    notifyListeners();
  }

  /// 來源移到 [at]，鏡片跟著移動一樣多。[pull] 是手指拉過頭多少像素（往左是
  /// 負的）：鏡片留在邊上微微壓扁，越拉越費力。[gentle] 是跟著頁面走，形變
  /// 只留一點。
  void track(double at, {double pull = 0, bool gentle = false}) {
    if (_tracking && _anchor == at && pull == 0 && _pull.value == 0) return;
    _tracking = true;
    _response = gentle ? AppMotion.lensSwipeFlex : 1;
    _anchor = at;
    final reach = pull.abs() / extent;
    _pull.rest(pull.sign * reach / (reach + 0.6));
    notifyListeners();
  }

  /// 改去 [at]。[velocity] 是放手時手指的速度（每秒幾格）；沒給就照鏡片當下
  /// 的速度接著走。
  void moveTo(double at, {double? velocity}) {
    final carried =
        velocity ??
        (_tracking ? _speed.velocity / extent + _gap.velocity : _gap.velocity);
    _gap
      ..value = position - at
      ..velocity = carried
      ..keepFromOvershooting(0, omega: AppMotion.lensOmega);
    _anchor = at;
    _tracking = false;
    _response = 1;
    notifyListeners();
  }

  /// 放手後停到 [at]：浮著的鏡片一路浮著滑過去，剩 [AppMotion.lensTouchdown]
  /// 格才落下。點一下和按住拖過去放手，走的是同一段。
  void landAt(double at, {double? velocity}) {
    _landing = _lifted;
    moveTo(at, velocity: velocity);
  }

  /// 按下浮起、放開落下。
  set lifted(bool value) {
    _landing = false;
    if (_lifted == value) return;
    _lifted = value;
    notifyListeners();
  }

  /// 往前走 [seconds] 秒；傳回是不是已經靜止。
  bool tick(double seconds) {
    if (seconds <= 0) return false;
    void spring(LensSpring part, double target) => part.step(
      target,
      seconds,
      omega: AppMotion.lensOmega,
      damping: AppMotion.lensDamping,
    );
    spring(_gap, 0);
    if (_landing && _gap.value.abs() < AppMotion.lensTouchdown) {
      _landing = false;
      _lifted = false;
    }
    spring(_lift, _lifted ? 1 : 0);
    if (!_tracking) spring(_pull, 0);

    _speed.add(position * extent, seconds);
    final flex = _speed.flex * _response;
    void flexSpring(LensSpring part, double target) => part.step(
      target,
      seconds,
      omega: AppMotion.lensFlexOmega,
      damping: AppMotion.lensFlexDamping,
    );
    flexSpring(_flex, flex);
    // 前緣留在鏡片的位置，拉長的部分落在後面。
    flexSpring(_lag, -_lengthened(flex) * _speed.velocity.sign);

    final resting = _isResting;
    if (resting) _settle(_anchor);
    notifyListeners();
    return resting;
  }

  /// 形變 [flex] 時長度多了幾分之幾，縮短時是負的。
  static double _lengthened(double flex) =>
      flex * (flex > 0 ? AppMotion.lensStretch : AppMotion.lensSquash);

  bool get _isResting {
    bool still(LensSpring part, double target) =>
        (part.value - target).abs() < 0.002 && part.velocity.abs() < 0.02;
    return (_gap.value * extent).abs() < 0.02 &&
        (_gap.velocity * extent).abs() < 1 &&
        still(_lift, _lifted ? 1 : 0) &&
        (_tracking || still(_pull, 0)) &&
        still(_flex, 0) &&
        still(_lag, 0) &&
        _speed.isStill;
  }

  void _settle(double at) {
    _anchor = at;
    _gap.rest(0);
    _lift.rest(_lifted ? 1 : 0);
    if (!_tracking) _pull.rest(0);
    _flex.rest(0);
    _lag.rest(0);
    _speed.reset();
  }

  /// 鏡片在 [bounds]（島或軌道）裡的樣子。每一格 [extent] 寬，離邊緣 [inset]；
  /// 完全浮起時四邊各往外長 [rise]。不論怎麼拉都不超出浮起時離邊緣最近的
  /// 那條線。[mirrored] 是從右到左排版，第一格在右邊。
  ///
  /// 靜止時就是第 [position] 格的方框，沒有任何誤差。
  Rect rectIn(
    Size bounds, {
    required double inset,
    required double rise,
    bool mirrored = false,
  }) {
    final flex = _flex.value.clamp(-1.0, 1.0);
    final pull = _pull.value;
    const squash = AppMotion.lensSquash;
    // 拉長時變扁；縮短時長高，但只長一半。
    final long = _lengthened(flex) - squash * pull.abs();
    final tall =
        -flex * (flex > 0 ? squash : squash / 2) + squash / 2 * pull.abs();
    final height = bounds.height - inset * 2;
    final growX = extent * long * flexibility + rise * 2 * lift;
    final growY = height * tall * flexibility + rise * 2 * lift;
    // 後緣落後；拉過頭時貼著邊的那一側不動。
    final shift = extent * flexibility * (_lag.value + squash * pull) / 2;
    final edge = inset - rise;
    final left = inset + position * extent + shift - growX / 2;
    final top = inset - growY / 2;
    final rect = Rect.fromLTRB(
      left.clamp(edge, bounds.width - edge),
      math.max(edge, top),
      (left + extent + growX).clamp(edge, bounds.width - edge),
      math.min(bounds.height - edge, top + height + growY),
    );
    return mirrored
        ? Rect.fromLTRB(
            bounds.width - rect.right,
            rect.top,
            bounds.width - rect.left,
            rect.bottom,
          )
        : rect;
  }

  /// 放手後停在哪一格：從 [at] 照 [velocity]（每秒幾格）再往前估
  /// [AppMotion.lensThrow] 那麼久，最多比最近的那一格多一格。
  static int landing(double at, double velocity, {required int count}) {
    final nearest = at.round();
    final thrown =
        at +
        velocity *
            AppMotion.lensThrow.inMicroseconds /
            Duration.microsecondsPerSecond;
    return thrown.round().clamp(nearest - 1, nearest + 1).clamp(0, count - 1);
  }

  /// 鏡片在 [at] 時算在哪一格；過了中線還要再多一點才算跨過去，停在線上微微
  /// 抖動時不來回跳。
  static int cellAt(double at, {required int from}) =>
      (at - from).abs() > 0.5 + AppMotion.lensCrossMargin ? at.round() : from;
}

/// 由每一格的位置估出鏡片的速度與加速度，再換成要拉長還是壓扁。位置、速度、
/// 加速度各取移動平均，照經過的時間算，掉一格也不變（數字照 Telegram iOS 的
/// LiquidLensMotion）。
class _LensSpeed {
  /// 每 1/120 秒留下多少舊的值。
  static const double _keep = 0.7;

  /// 速度每秒改變多少像素時形變接近最大。
  static const double _full = 2200;

  /// 手指本身的微抖不算在加速裡。
  static const double _ignored = 0.15;

  double? _position;
  double velocity = 0;
  double _acceleration = 0;

  bool get isStill => velocity.abs() < 1 && _acceleration.abs() < 40;

  void reset() {
    _position = null;
    velocity = 0;
    _acceleration = 0;
  }

  void add(double position, double seconds) {
    final last = _position;
    if (last == null) {
      _position = position;
      return;
    }
    final weight = 1 - math.pow(_keep, seconds * 120).toDouble();
    final moved = (position - last) * weight;
    final before = velocity;
    velocity += (moved / seconds - velocity) * weight;
    _acceleration +=
        ((velocity.abs() - before.abs()) / seconds - _acceleration) * weight;
    _position = last + moved;
  }

  /// 正的是正在加速（拉長），負的是正在慢下來（壓扁），在 -1 與 1 之間。
  double get flex {
    final amount = _acceleration.abs() / _full - _ignored;
    if (amount <= 0) return 0;
    final e = math.exp(-2 * amount);
    return _acceleration.sign * (1 - e) / (1 + e);
  }
}

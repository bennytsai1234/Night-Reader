import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/glass/lens_motion.dart';

/// 按住切換島拖著切換時，主頁的分頁像底片一樣跟著膠囊走。
///
/// 膠囊在分頁中央附近時頁面定住，兩個分頁之間平滑通過（[pageUnder]）；頁面再
/// 落後 [AppMotion.lensPageLag] 跟上，手指的微抖放大到頁面上之前就吃掉。剛接手
/// 時頁面可能離膠囊很遠，從當下的位置用彈簧補上，不跳。放手後 [settle] 帶著
/// 當下的速度滑到選定的分頁，和膠囊用同一條彈簧，一起停妥。點分頁用
/// [glideTo]，和按住那個分頁不動時走的一模一樣。
///
/// 是分頁（[ScrollPosition]）的一段捲動：這段期間頁面算在捲動中。頁面被手指或別的捲動接走
/// 時通知 [onInterrupted]。
class TabScrub extends ScrollActivity {
  TabScrub(
    super.delegate, {
    required TickerProvider vsync,
    required double page,
    required this.viewport,
    required this.onSettled,
    required this.onInterrupted,
  }) : _page = LensSpring(page) {
    _ticker = vsync.createTicker(_onTick);
  }

  /// 一頁多寬。
  final ValueGetter<double> viewport;

  /// 放手後停妥了；頁面剛好在選定的分頁上。
  final VoidCallback onSettled;
  final VoidCallback onInterrupted;

  late final Ticker _ticker;
  Duration _tickedAt = Duration.zero;

  final LensSpring _page;
  final LensSpring _behind = LensSpring();
  double? _under;

  /// 要停在哪個分頁；還按著時是 null。
  int? _landing;

  static final double _followOmega =
      2 * Duration.microsecondsPerSecond / AppMotion.lensPageLag.inMicroseconds;

  /// 膠囊在 [lens] 時頁面該在哪裡，都以分頁為單位。
  static double pageUnder(double lens) {
    final from = lens.floorToDouble();
    const rest = AppMotion.lensPageRest;
    final t = ((lens - from - rest) / (1 - rest * 2)).clamp(0.0, 1.0);
    return from + t * t * (3 - 2 * t);
  }

  /// 膠囊走到 [lens]。
  void follow(double lens) {
    final under = pageUnder(lens);
    // 剛接手，或放手、點了之後又按住：差的那一段用彈簧補。
    if (_under == null || _landing != null) _catchUpTo(under);
    _landing = null;
    _under = under;
    _wake();
  }

  /// 點了第 [index] 個分頁：和按住它不動一樣滑過去，然後停妥。
  void glideTo(int index) {
    _catchUpTo(index.toDouble());
    _landing = index;
    _wake();
  }

  /// 改跟 [under]，從現在正要去的地方、帶著當下的速度用彈簧補上。
  void _catchUpTo(double under) {
    if (_under case final before?) {
      _behind.value += before - under;
    } else {
      _behind
        ..value = _page.value - under
        ..velocity = _page.velocity;
    }
    _behind.keepFromOvershooting(0, omega: AppMotion.lensOmega);
    _under = under;
  }

  /// 放手，停到第 [index] 個分頁。
  void settle(int index) {
    _under = null;
    _landing = index;
    _page.keepFromOvershooting(index.toDouble(), omega: AppMotion.lensOmega);
    _wake();
  }

  void _wake() {
    if (_ticker.isActive) return;
    _tickedAt = Duration.zero;
    _ticker.start();
  }

  void _onTick(Duration elapsed) {
    final passed = elapsed - _tickedAt;
    _tickedAt = elapsed;
    if (passed <= Duration.zero) return;
    final seconds = passed.inMicroseconds / Duration.microsecondsPerSecond;
    final double target;
    if (_under case final under?) {
      _behind.step(0, seconds, omega: AppMotion.lensOmega, damping: 1);
      target = under + _behind.value;
      _page.step(target, seconds, omega: _followOmega, damping: 1);
    } else {
      target = _landing!.toDouble();
      _page.step(target, seconds, omega: AppMotion.lensOmega, damping: 1);
    }
    final width = viewport();
    final resting =
        ((_page.value - target) * width).abs() < 0.1 &&
        (_page.velocity * width).abs() < 4 &&
        (_under == null || (_behind.value * width).abs() < 0.1);
    if (resting) {
      _behind.rest(0);
      _page.rest(_under ?? target);
      _ticker.stop();
    }
    delegate.setPixels(_page.value * width);
    if (resting && _landing != null) onSettled();
  }

  /// 手指按著島時頁面不接觸控；放手後和一般滑動停下前一樣，點不到內容、
  /// 手指可以直接接走頁面。
  @override
  bool get shouldIgnorePointer => true;

  @override
  bool get isScrolling => true;

  @override
  double get velocity => _page.velocity * viewport();

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
    onInterrupted();
  }
}

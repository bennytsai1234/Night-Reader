import 'package:flutter/widgets.dart';

/// 換配色時蓋在最上層的舊畫面（`ThemeRevealScope`）。整張蓋著、圓還沒開始
/// 暈開的這幾格看不到底下，畫面上的卡片分批換（`ThemeWhenShown.batch`），
/// 不全擠在點下去的那一格（ADR 0037 策略一）。全部換完圓才開始暈。
abstract interface class ThemeCover {
  /// 第 [batch] 批這一格是不是還要留著舊配色；回傳 true 就是在等，
  /// 圓會等到它換完。
  bool holds(int batch);

  /// 換配色走到哪了。
  ThemeCoverStage get stage;

  /// [work] 從現在起跟著換配色讓路；不再需要時 [detach]。
  void attach(RecolorWork work);
  void detach(RecolorWork work);
}

/// 換配色的四段。
enum ThemeCoverStage {
  /// 沒在換配色。
  idle,

  /// 蓋圖整張蓋著，畫面正在分批換。
  changing,

  /// 都換完了，蓋圖多留幾格給 [RecolorWork] 做看得到的部分。
  lingering,

  /// 圓正在暈開。
  revealing,
}

/// 換了配色要重做、不做也已經是新顏色的重工作（閱讀器把正文照新字色重排）。
/// 換色與暈開的那幾格都不做，不和畫面搶時間（ADR 0037 策略一）。
abstract interface class RecolorWork {
  /// 看得到的部分還沒做完；蓋圖為它多留幾格，留的時間有上限。
  bool get visiblePending;

  /// 走到 [stage]：[ThemeCoverStage.changing] 與 [ThemeCoverStage.revealing]
  /// 停下，[ThemeCoverStage.lingering] 只做看得到的，
  /// [ThemeCoverStage.idle] 做剩下的。
  void onThemeCover(ThemeCoverStage stage);
}

/// 把 [cover] 交給底下的 `ThemeWhenShown`；[released] 變了（又放行一批）時
/// 叫它們重問。
class ThemeCoverScope extends InheritedWidget {
  const ThemeCoverScope({
    super.key,
    required this.cover,
    required this.released,
    required super.child,
  });

  final ThemeCover cover;

  /// 已經放行到第幾批；沒在換配色時是 null。
  final int? released;

  static ThemeCover? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ThemeCoverScope>()?.cover;

  /// 同 [of]，但又放行一批時不跟著重建。
  static ThemeCover? peek(BuildContext context) =>
      context.getInheritedWidgetOfExactType<ThemeCoverScope>()?.cover;

  @override
  bool updateShouldNotify(ThemeCoverScope oldWidget) =>
      released != null && released != oldWidget.released;
}

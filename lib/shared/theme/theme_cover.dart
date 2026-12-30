import 'package:flutter/widgets.dart';

/// 換配色時蓋在最上層的舊畫面（`ThemeRevealScope`）。整張蓋著、圓還沒開始
/// 暈開的這幾格看不到底下，畫面上的卡片分批換（`ThemeWhenShown.batch`），
/// 不全擠在點下去的那一格（ADR 0037 策略一）。全部換完圓才開始暈。
abstract interface class ThemeCover {
  /// 第 [batch] 批這一格是不是還要留著舊配色；回傳 true 就是在等，
  /// 圓會等到它換完。
  bool holds(int batch);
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

  @override
  bool updateShouldNotify(ThemeCoverScope oldWidget) =>
      released != null && released != oldWidget.released;
}

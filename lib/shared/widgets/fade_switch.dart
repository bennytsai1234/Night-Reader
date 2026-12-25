import 'package:flutter/material.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';

/// 載入、內容、空狀態與錯誤之間整片淡入淡出（[AppMotion.fade]，ADR 0025）：
/// 內容一格冒出來會像是跳變。系統關閉動畫時直接到位。
class FadeSwitch extends StatelessWidget {
  const FadeSwitch({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return AnimatedSwitcher(
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : AppMotion.fade,
      switchInCurve: AppMotion.fadeCurve,
      switchOutCurve: AppMotion.fadeCurve,
      child: child,
    );
  }
}

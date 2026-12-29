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

/// 同一個位置照 [value] 換內容：每換一次就算新的一份，短時間內換過去又換回來
/// （停止、上一筆）時，還在退場的那份不會和新的撞名。系統關閉動畫時直接到位。
class SwapSwitcher extends StatefulWidget {
  const SwapSwitcher({
    super.key,
    required this.value,
    required this.child,
    this.duration = AppMotion.fade,
    this.reverseDuration,
    this.inCurve = AppMotion.fadeCurve,
    this.outCurve = AppMotion.fadeCurve,
    this.transition,
    this.alignment = Alignment.center,
    this.stretch = false,
  });

  final Object? value;
  final Widget child;
  final Duration duration;
  final Duration? reverseDuration;
  final Curve inCurve;
  final Curve outCurve;

  /// 進場的樣子，預設淡入；退場一律淡出。
  final Widget Function(Widget child, Animation<double> progress)? transition;
  final AlignmentGeometry alignment;

  /// 外框只照現在這份的大小，退場的那份疊在同一塊、不撐開；寬度照外框。
  final bool stretch;

  @override
  State<SwapSwitcher> createState() => _SwapSwitcherState();
}

class _SwapSwitcherState extends State<SwapSwitcher> {
  int _turn = 0;

  @override
  void didUpdateWidget(SwapSwitcher oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value) _turn++;
  }

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.disableAnimationsOf(context);
    return AnimatedSwitcher(
      duration: still ? Duration.zero : widget.duration,
      reverseDuration: still ? Duration.zero : widget.reverseDuration,
      switchInCurve: widget.inCurve,
      switchOutCurve: widget.outCurve,
      transitionBuilder: (child, progress) =>
          child.key == ValueKey(_turn) && widget.transition != null
          ? widget.transition!(child, progress)
          : FadeTransition(opacity: progress, child: child),
      layoutBuilder: (current, previous) => Stack(
        alignment: widget.alignment,
        children: [
          for (final gone in previous)
            widget.stretch ? _layer(gone, gone: true) : gone,
          if (current != null)
            widget.stretch ? _layer(current, gone: false) : current,
        ],
      ),
      child: KeyedSubtree(key: ValueKey(_turn), child: widget.child),
    );
  }

  /// 現在這份與退場的那份包一樣的層：退場時原地沿用，不整份重建。
  static Widget _layer(Widget child, {required bool gone}) => Positioned(
    key: ValueKey(child.key),
    left: gone ? 0 : null,
    right: gone ? 0 : null,
    top: gone ? 0 : null,
    child: Align(
      alignment: AlignmentDirectional.topStart,
      widthFactor: gone ? null : 1,
      heightFactor: 1,
      child: child,
    ),
  );
}

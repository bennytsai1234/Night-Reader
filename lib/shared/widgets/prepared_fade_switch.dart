import 'dart:async';

import 'package:flutter/material.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';

import 'skeleton/cover_reveal.dart';

/// 和 `FadeSwitch` 一樣整片淡入淡出，新的那一片先在舊的底下備好才開始淡：
/// 裡面較重的幾塊（[CoverRevealSlot]）一格建一塊，都好了兩片才一起動，不管
/// 手機多忙，看得見的那幾格都不缺內容。
///
/// 換不換看 [child] 的 key。備的時候畫面還是舊的那一片，最多備 [longestWait]，
/// 到了就把剩下的一次補完。系統關閉動畫時直接到位。
class PreparedFadeSwitch extends StatefulWidget {
  const PreparedFadeSwitch({super.key, required this.child});

  static const Duration longestWait = Duration(milliseconds: 50);

  final Widget child;

  @override
  State<PreparedFadeSwitch> createState() => _PreparedFadeSwitchState();
}

/// 一片：[child] 從備著、淡入到淡出。
class _Layer {
  _Layer(this.child, TickerProvider vsync, {required double value})
    : controller = AnimationController(
        vsync: vsync,
        duration: AppMotion.fade,
        value: value,
      );

  final UniqueKey key = UniqueKey();
  Widget child;

  /// 備的時候給裡面排隊用的；一開始就在的那一片沒有。
  CoverReveal? reveal;
  final AnimationController controller;
  late final CurvedAnimation opacity = CurvedAnimation(
    parent: controller,
    curve: AppMotion.fadeCurve,
  );

  void dispose() {
    opacity.dispose();
    controller.dispose();
  }
}

class _PreparedFadeSwitchState extends State<PreparedFadeSwitch>
    with TickerProviderStateMixin {
  /// 正在淡出的幾片，舊的在下面。
  final List<_Layer> _leaving = [];
  late _Layer _shown = _Layer(widget.child, this, value: 1);

  /// 還在底下備著的那一片。
  _Layer? _next;

  @override
  void didUpdateWidget(PreparedFadeSwitch oldWidget) {
    super.didUpdateWidget(oldWidget);
    final target = _next ?? _shown;
    if (Widget.canUpdate(target.child, widget.child)) {
      target.child = widget.child;
      return;
    }
    _next?.dispose();
    final next = _next = _Layer(widget.child, this, value: 0);
    if (MediaQuery.disableAnimationsOf(context)) {
      _shown.dispose();
      _shown = next..controller.value = 1;
      _next = null;
      return;
    }
    final reveal = next.reveal = CoverReveal(
      CoverWait.brief,
      within: PreparedFadeSwitch.longestWait,
    );
    unawaited(
      reveal.settle().whenComplete(() {
        if (mounted && identical(_next, next)) _swap(next);
      }),
    );
  }

  void _swap(_Layer next) {
    final old = _shown;
    setState(() {
      _leaving.add(old);
      _shown = next;
      _next = null;
    });
    unawaited(next.controller.forward());
    unawaited(
      old.controller.reverse().whenComplete(() {
        if (!mounted) return;
        setState(() => _leaving.remove(old));
        old.dispose();
      }),
    );
  }

  @override
  void dispose() {
    for (final layer in [..._leaving, _shown, ?_next]) {
      layer.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(
    alignment: Alignment.center,
    children: [
      for (final layer in [..._leaving, _shown, ?_next])
        KeyedSubtree(
          key: layer.key,
          child: FadeTransition(
            opacity: layer.opacity,
            child: IgnorePointer(
              ignoring: identical(layer, _next),
              child: ExcludeSemantics(
                excluding: identical(layer, _next),
                child: switch (layer.reveal) {
                  null => layer.child,
                  final reveal => CoverRevealScope(
                    reveal: reveal,
                    child: layer.child,
                  ),
                },
              ),
            ),
          ),
        ),
    ],
  );
}

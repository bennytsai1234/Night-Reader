import 'package:flutter/material.dart';

import '../../theme/app_chrome.dart';
import '../../theme/app_tokens.dart';

/// 清單編輯模式的圓形勾選圈（Telegram 編輯清單左側的圓圈）。
///
/// 選取時填色與外框一起淡入，勾號在選取的第一幀就出現。淡的是填色那一層
/// 的透明度，圓本身畫在獨立的繪製層裡：一幀同時有好幾個圓圈在動時，每一幀
/// 只換圖層的透明度，不重建、不重畫圓（ADR 0037 策略二）。
class SelectionCircle extends StatelessWidget {
  const SelectionCircle({super.key, required this.selected});

  static const double size = 22;

  final bool selected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final chrome = AppChrome.of(context);
    return Align(
      alignment: Alignment.centerLeft,
      child: SizedBox.square(
        dimension: size,
        child: Stack(
          fit: StackFit.expand,
          children: [
            // 未選取的外框一直在，選取的填色與外框疊在上面淡入。
            DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: chrome.sectionText, width: 1.5),
              ),
            ),
            SelectionFill(
              selected: selected,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: scheme.primary,
                  border: Border.all(color: scheme.primary, width: 1.5),
                ),
              ),
            ),
            if (selected)
              Icon(Icons.check_rounded, size: 16, color: scheme.onPrimary),
          ],
        ),
      ),
    );
  }
}

/// 選取時淡入、取消時淡出的那一層：[child] 畫在獨立的繪製層裡，只換圖層的
/// 透明度。系統關閉動畫時直接到位。
class SelectionFill extends StatefulWidget {
  const SelectionFill({super.key, required this.selected, required this.child});

  final bool selected;
  final Widget child;

  @override
  State<SelectionFill> createState() => _SelectionFillState();
}

class _SelectionFillState extends State<SelectionFill>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: AppMotion.menu,
    value: widget.selected ? 1 : 0,
  );
  late final Animation<double> _fill = CurvedAnimation(
    parent: _controller,
    curve: AppMotion.menuCurve,
  );

  @override
  void didUpdateWidget(SelectionFill oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selected == oldWidget.selected) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.value = widget.selected ? 1 : 0;
    } else if (widget.selected) {
      _controller.forward();
    } else {
      _controller.reverse();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: _fill,
    child: RepaintBoundary(child: widget.child),
  );
}

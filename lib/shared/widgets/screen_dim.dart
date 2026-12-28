import 'dart:async';

import 'package:flutter/material.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';

/// 疊在整個 App 最上面的一層黑：背光已經最低、還要更暗時用。
///
/// 放在 Navigator 外面，頁面、底部面板、動作表、選單、提示框與底部提示一起
/// 暗；疊在頁面裡的話，從頁面打開的彈出層蓋在黑色上面，還是全亮。要多暗由
/// 露在畫面上的閱讀器決定（`ReaderWindowSettings`），和視窗背光一起套用、
/// 一起恢復。
class ScreenDim extends StatefulWidget {
  const ScreenDim({super.key, required this.child});

  final Widget child;

  /// 最近一層的 [ScreenDimState]；不隨它重建。
  static ScreenDimState? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_ScreenDimScope>()?.state;

  @override
  State<ScreenDim> createState() => ScreenDimState();
}

class ScreenDimState extends State<ScreenDim>
    with SingleTickerProviderStateMixin {
  late final AnimationController _dim = AnimationController(
    vsync: this,
    duration: AppMotion.fade,
  );

  /// 黑色的不透明度（0–1）立刻換成 [dim]：跟著手指拖亮度條時用。
  void jumpTo(double dim) => _dim.value = dim;

  /// 淡到 [dim]：閱讀器露出、離開或被整頁蓋住時用。
  void fadeTo(double dim) =>
      unawaited(_dim.animateTo(dim, curve: AppMotion.fadeCurve));

  @override
  void dispose() {
    _dim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _ScreenDimScope(
    state: this,
    child: Stack(
      fit: StackFit.passthrough,
      children: [
        widget.child,
        // 只重畫這一層，底下的畫面不跟著重建或重畫。
        Positioned.fill(
          child: IgnorePointer(
            child: RepaintBoundary(
              child: CustomPaint(painter: _DimPainter(_dim)),
            ),
          ),
        ),
      ],
    ),
  );
}

class _ScreenDimScope extends InheritedWidget {
  const _ScreenDimScope({required this.state, required super.child});

  final ScreenDimState state;

  @override
  bool updateShouldNotify(_ScreenDimScope oldWidget) => false;
}

class _DimPainter extends CustomPainter {
  _DimPainter(this.dim) : super(repaint: dim);

  final Animation<double> dim;

  @override
  void paint(Canvas canvas, Size size) {
    if (dim.value <= 0) return;
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = Colors.black.withValues(alpha: dim.value),
    );
  }

  @override
  bool shouldRepaint(_DimPainter oldDelegate) => oldDelegate.dim != dim;
}

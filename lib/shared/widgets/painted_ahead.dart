import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// 照 [curve] 淡入，還全透明的那幾格改成看不出來的一點點（[unseen]）：全透明的
/// 內容引擎不畫，字第一次用到時字形要現做，會全擠在開始看得到的那一格。先畫好
/// 的內容包 [InertUntilSeen]。
class PaintedAhead extends Curve {
  const PaintedAhead(this.curve);

  /// 到這個不透明度為止都當成還看不到（256 階裡最淡的一階）。
  static const double unseen = 1 / 255;

  final Curve curve;

  @override
  double transformInternal(double t) => math.max(unseen, curve.transform(t));
}

/// 淡入到看得見之前（[PaintedAhead.unseen]），讀屏念不到、也按不到 [child]。
class InertUntilSeen extends SingleChildRenderObjectWidget {
  const InertUntilSeen({super.key, required this.fade, required super.child});

  /// 外面那層淡化現在用的不透明度，和它的 `opacity` 給同一個。
  final Animation<double> fade;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderInertUntilSeen(fade);

  @override
  void updateRenderObject(
    BuildContext context,
    // ignore: library_private_types_in_public_api
    _RenderInertUntilSeen renderObject,
  ) => renderObject.fade = fade;
}

class _RenderInertUntilSeen extends RenderProxyBox {
  _RenderInertUntilSeen(this._fade);

  Animation<double> _fade;
  bool _seen = true;

  set fade(Animation<double> value) {
    if (value == _fade) return;
    if (attached) {
      _fade.removeListener(_look);
      value.addListener(_look);
    }
    _fade = value;
    if (attached) _look();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _fade.addListener(_look);
    _look();
  }

  @override
  void detach() {
    _fade.removeListener(_look);
    super.detach();
  }

  void _look() {
    final seen = _fade.value > PaintedAhead.unseen;
    if (seen == _seen) return;
    _seen = seen;
    markNeedsSemanticsUpdate();
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) =>
      _seen && super.hitTest(result, position: position);

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    if (_seen) super.visitChildrenForSemantics(visitor);
  }
}

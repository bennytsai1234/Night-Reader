import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// 子元件可點的範圍往外多出一圈，畫出來的大小與版面都不變。
///
/// 點在多出來的那一圈，等於點在子元件最近的邊上同一個位置，所以子元件裡
/// 那一側邊上有什麼就點到什麼（按鈕、膠囊、整列的點擊），邊上沒有可點的東
/// 西（內距、空白）就不算點到，穿過去給底下的元件。
///
/// 多出來的範圍要在所有上層元件自己的範圍內才收得到點擊：上層比子元件小
/// （例如剛好一樣高的一列、一個固定高度的框）時，超出上層的部分點不到，要
/// 把 [HitSlop] 放到夠大的那一層外面。相鄰的可點元件各自的圈不要互相重疊，
/// 圈的大小以相鄰間隔的一半為上限。
class HitSlop extends SingleChildRenderObjectWidget {
  /// 四邊各多出 [inflate]；[minSize] 見 [HitSlop.toMinSize]，兩個都給時每邊
  /// 取大的。
  const HitSlop({
    super.key,
    this.inflate = EdgeInsets.zero,
    this.minSize = Size.zero,
    super.child,
  });

  /// 子元件小於 [minSize] 的那一軸，兩側各補不足的一半（例如補到 44）；
  /// 已經夠大的那一軸不補。
  const HitSlop.toMinSize(this.minSize, {super.key, super.child})
    : inflate = EdgeInsets.zero;

  final EdgeInsets inflate;
  final Size minSize;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      RenderHitSlop(inflate: inflate, minSize: minSize);

  @override
  void updateRenderObject(BuildContext context, RenderHitSlop renderObject) {
    renderObject
      ..inflate = inflate
      ..minSize = minSize;
  }
}

class RenderHitSlop extends RenderProxyBox {
  RenderHitSlop({required this.inflate, required this.minSize});

  EdgeInsets inflate;
  Size minSize;

  /// 點進多出的那一圈時，換算成子元件邊上的位置時往裡縮的量（範圍是左閉
  /// 右開）。
  static const double _edge = 0.001;

  Rect get _reach {
    final horizontal = math.max(0.0, (minSize.width - size.width) / 2);
    final vertical = math.max(0.0, (minSize.height - size.height) / 2);
    final slop = EdgeInsets.fromLTRB(
      math.max(inflate.left, horizontal),
      math.max(inflate.top, vertical),
      math.max(inflate.right, horizontal),
      math.max(inflate.bottom, vertical),
    );
    return slop.inflateRect(Offset.zero & size);
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (size.contains(position) || size.isEmpty) {
      return super.hitTest(result, position: position);
    }
    if (!_reach.contains(position)) return false;
    final edged = Offset(
      position.dx.clamp(0.0, size.width - _edge),
      position.dy.clamp(0.0, size.height - _edge),
    );
    return result.addWithRawTransform(
      transform: Matrix4.translationValues(
        edged.dx - position.dx,
        edged.dy - position.dy,
        0,
      ),
      position: position,
      hitTest: (result, transformed) =>
          super.hitTest(result, position: transformed),
    );
  }
}

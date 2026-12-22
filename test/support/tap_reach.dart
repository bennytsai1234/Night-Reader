import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// 點 [position] 時，點擊會不會落在 [target] 這個元件裡面（含它底下的任何
/// 元件，例如按鈕裡的手勢偵測）。只做點擊判定、不真的點，量點擊範圍時邊緣內外
/// 各問一次。
bool tapReaches(WidgetTester tester, Offset position, Finder target) =>
    tapReachesObject(tester, position, tester.renderObject(target.first));

/// 同 [tapReaches]，已經有畫面物件時直接給 [root]。
bool tapReachesObject(
  WidgetTester tester,
  Offset position,
  RenderObject root,
) => tester
    .hitTestOnBinding(position)
    .path
    .map((entry) => entry.target)
    .whereType<RenderObject>()
    .any((hit) => _inside(hit, root));

/// 點 [position] 時最先接到點擊的那個手勢偵測；沒有就是 null。只管拖動的
/// （放不下的字可以拖著看）不算。
RenderObject? tapListenerAt(WidgetTester tester, Offset position) => tester
    .hitTestOnBinding(position)
    .path
    .map((entry) => entry.target)
    .whereType<RenderPointerListener>()
    .where(_takesTap)
    .firstOrNull;

bool _takesTap(RenderPointerListener listener) {
  final creator = listener.debugCreator;
  if (creator is! DebugCreator) return false;
  return creator.element
          .findAncestorWidgetOfExactType<RawGestureDetector>()
          ?.gestures
          .containsKey(TapGestureRecognizer) ??
      false;
}

bool _inside(RenderObject node, RenderObject root) {
  for (RenderObject? at = node; at != null; at = at.parent) {
    if (at == root) return true;
  }
  return false;
}

/// 在 [rect] 外圍每一邊各 [probe] 處、中點，問點擊是否落在 [target]。回傳
/// 往外延伸到哪一邊還點得到，順序 左、上、右、下；用來量單邊點擊範圍。
({double left, double top, double right, double bottom}) reach(
  WidgetTester tester,
  Rect rect,
  Finder target, {
  double max = 40,
  double step = 0.5,
}) {
  double along(Offset Function(double d) at) {
    var last = 0.0;
    for (var d = step; d <= max; d += step) {
      if (!tapReaches(tester, at(d), target)) break;
      last = d;
    }
    return last;
  }

  return (
    left: along((d) => rect.centerLeft - Offset(d, 0)),
    top: along((d) => rect.topCenter - Offset(0, d)),
    right: along((d) => rect.centerRight + Offset(d, 0)),
    bottom: along((d) => rect.bottomCenter + Offset(0, d)),
  );
}

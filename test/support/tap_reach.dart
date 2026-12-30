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

/// 分頁列自己的辨識器：手指一碰到整條就接手，照位置判斷點到哪個分頁
/// （`floating_tab_bar.dart`）。改了名字，分頁列的按鈕會被量成太小。
const _tabBarRecognizer = '_LensTouchRecognizer';

bool _takesTap(RenderPointerListener listener) => _recognizers(
  listener,
).any((type) => type == TapGestureRecognizer || '$type' == _tabBarRecognizer);

/// [listener] 照手指位置決定點到哪一個（分頁列）：它自己的框之外一定點不到
/// 裡面的按鈕。
bool tapDispatchesByPosition(RenderObject? listener) =>
    listener is RenderPointerListener &&
    _recognizers(listener).any((type) => '$type' == _tabBarRecognizer);

Iterable<Type> _recognizers(RenderPointerListener listener) {
  final creator = listener.debugCreator;
  if (creator is! DebugCreator) return const [];
  return creator.element
          .findAncestorWidgetOfExactType<RawGestureDetector>()
          ?.gestures
          .keys ??
      const [];
}

/// 點 [position] 時，接到的是不是浮在 [target] 那片直向捲動內容上面的東西
/// （浮動按鈕、分頁列）：不在捲動範圍裡、也不是包著它的外層。整片捲不動時
/// [target] 躲不開，不算。
bool tapFloatsOver(WidgetTester tester, Offset position, Element target) {
  final scroll = Scrollable.maybeOf(target, axis: Axis.vertical)?.position;
  if (scroll == null || scroll.maxScrollExtent <= scroll.minScrollExtent) {
    return false;
  }
  final viewport = RenderAbstractViewport.maybeOf(target.renderObject);
  final hit = tester
      .hitTestOnBinding(position)
      .path
      .map((entry) => entry.target)
      .whereType<RenderObject>()
      .firstOrNull;
  if (viewport == null || hit == null) return false;
  return !_inside(hit, viewport) && !_inside(viewport, hit);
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

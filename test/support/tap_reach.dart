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

/// 點 [position] 被浮在 [target] 那片直向捲動內容上面的東西（浮動按鈕、分頁
/// 列）擋住，而且把內容捲一捲能讓 [want]（[target] 該有的點擊範圍）整個露在
/// 它上面或下面時，回傳略過它之後內容裡接到點擊的東西；否則是 null。
List<RenderObject>? tapPathUnderFloating(
  WidgetTester tester,
  Offset position,
  Element target,
  Rect want,
) {
  final scrollable = Scrollable.maybeOf(target, axis: Axis.vertical);
  if (scrollable == null || !_userCanScroll(scrollable.position)) return null;
  // [target] 往上到這個捲動元件之間最外面的那個，才是它自己的範圍；橫向清單
  // 放在裡面時，裡面那一層不是。
  final outer = scrollable.context.findRenderObject();
  RenderBox? viewport;
  for (var at = target.renderObject; at != null && at != outer;) {
    if (at is RenderBox && at is RenderAbstractViewport) viewport = at;
    at = at.parent;
  }
  if (viewport == null || _pinned(target.renderObject, viewport)) return null;

  bool floats(Offset at) {
    final hit = tester
        .hitTestOnBinding(at)
        .path
        .map((entry) => entry.target)
        .whereType<RenderObject>()
        .firstOrNull;
    return hit != null && !_inside(hit, viewport!) && !_inside(viewport, hit);
  }

  if (!floats(position)) return null;
  final view = MatrixUtils.transformRect(
    viewport.getTransformTo(null),
    Offset.zero & viewport.size,
  );
  final scroll = scrollable.position;
  var downRoom = scroll.pixels - scroll.minScrollExtent;
  var upRoom = scroll.maxScrollExtent - scroll.pixels;
  if (scrollable.axisDirection == AxisDirection.up) {
    (downRoom, upRoom) = (upRoom, downRoom);
  }

  // 內容往 [way] 捲（1 是往下），找不找得到 [want] 整段都沒被蓋的位置：落點
  // 又在另一條浮動列底下時接著往同一邊找，直到捲不動或出了範圍。
  bool clears(double way, double room) {
    var shift = 0.0;
    while (shift <= room) {
      final at = want.shift(Offset(0, way * shift));
      if (way > 0 ? at.bottom > view.bottom : at.top < view.top) return false;
      double? blocked;
      for (var y = at.top + 0.5; y < at.bottom; y += 1) {
        if (!floats(Offset(position.dx, y))) continue;
        blocked = y;
        // 往上捲要躲最上面的那一點，往下捲躲最下面的。
        if (way < 0) break;
      }
      if (blocked == null) {
        return at.top >= view.top && at.bottom <= view.bottom;
      }
      shift = 0.5 + (way > 0 ? blocked - want.top : want.bottom - blocked);
    }
    return false;
  }

  if (!clears(1, downRoom) && !clears(-1, upRoom)) return null;
  final result = BoxHitTestResult();
  viewport.hitTest(result, position: viewport.globalToLocal(position));
  return [
    for (final entry in result.path)
      if (entry.target case final RenderObject hit) hit,
  ];
}

bool _userCanScroll(ScrollPosition position) {
  for (ScrollPhysics? at = position.physics; at != null; at = at.parent) {
    if (at is NeverScrollableScrollPhysics) return false;
  }
  return position.physics.shouldAcceptUserOffset(position);
}

/// [node] 是不是在釘住不跟著捲的那一段裡（固定頁首）：這種段落會回報自己佔掉
/// 多少捲動區域。分不出來時當作釘住，照樣報。
bool _pinned(RenderObject? node, RenderObject viewport) {
  for (var at = node; at != null && at != viewport; at = at.parent) {
    if (at is RenderSliver &&
        (at.geometry?.maxScrollObstructionExtent ?? 0) > 0) {
      return true;
    }
  }
  return false;
}

/// [path] 裡有沒有 [root] 或它底下的東西，或最先接到點擊的就是 [listener]。
bool tapPathReaches(
  List<RenderObject> path,
  RenderObject root,
  RenderObject? listener,
) =>
    path.any((hit) => _inside(hit, root)) ||
    (listener != null &&
        path.whereType<RenderPointerListener>().where(_takesTap).firstOrNull ==
            listener);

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

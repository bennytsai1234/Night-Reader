import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// 清單的列平均多高，新的一份還沒排過時照它推算從哪一列開始（`ListSwap`
/// 前後兩份共用）；還沒排過是 0。
class ListRowExtent {
  double value = 0;

  /// 外面共用的那一份；沒有就自己一份。
  static ListRowExtent of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<ListRowExtentScope>()
          ?.rowExtent ??
      ListRowExtent();
}

/// 把 [rowExtent] 交給底下的清單。
class ListRowExtentScope extends InheritedWidget {
  const ListRowExtentScope({
    super.key,
    required this.rowExtent,
    required super.child,
  });

  final ListRowExtent rowExtent;

  @override
  bool updateShouldNotify(ListRowExtentScope oldWidget) =>
      !identical(rowExtent, oldWidget.rowExtent);
}

/// 逐列建的清單，捲在深處時換掉整份（搜尋、篩選、排序），從畫面附近的列開始排。
///
/// [RenderSliverList] 從第一個知道自己排在哪裡的列往下接。兩種情形會從第一列
/// 一路建到捲到的地方，捲過一百多列時那一幀要停 200 毫秒以上：
///
/// - 結果變少、捲到的地方超過新的底：畫面上的列都沒了，要從頭數到底在哪裡。
/// - 第一列一直留著（進場時先建好的列），從它開始接，畫面附近的列反而沒用上。
///
/// 還沒排過就要從深處開始的新清單（[ListRowExtent]）也一樣。
///
/// 前者照畫面上的平均列高推算，後者照原本的位置。推算的和真正的位置有差，捲回
/// 最上面時補（[_settleTop]）：捲動的數字變，畫面上的列不動。
abstract class RenderRestartingList extends RenderSliverList {
  RenderRestartingList({required super.childManager, required this.rowExtent});

  final ListRowExtent rowExtent;
  double get _rowExtent => rowExtent.value;

  /// 上次排版時捲到哪裡。換清單的同時另外指定了位置（捲到某一列）就照原本的
  /// 排，那個位置要準。
  double? _lastOffset;

  bool _childrenChanged = false;

  /// 列的位置是推算的，還沒接到第一列。
  bool _guessed = false;

  /// 清單的內容可能換了，下一次排版要看接不接得上。
  void childrenChanged() => _childrenChanged = true;

  @override
  void performLayout() {
    final changed = _childrenChanged;
    _childrenChanged = false;
    final fresh = firstChild == null && constraints.scrollOffset > 0;
    if ((fresh || changed && constraints.scrollOffset == _lastOffset) &&
        _rowExtent > 0 &&
        !_continueNearby() &&
        _restart()) {
      return;
    }
    if (_guessed && _settleTop()) return;
    super.performLayout();
    _remember();
  }

  /// 畫面附近還有知道位置的列：拿掉它前面離得很遠的，從它接著排。
  bool _continueNearby() {
    var leading = 0;
    for (var row = firstChild; row != null; row = childAfter(row)) {
      final at = childScrollOffset(row);
      if (at != null &&
          (constraints.scrollOffset - at).abs() <=
              constraints.viewportMainAxisExtent) {
        if (leading > 0) collectGarbage(leading, 0);
        return true;
      }
      leading++;
    }
    return false;
  }

  /// 一列都接不上：從推算的那一列開始。回傳這一趟是不是已經排好了。
  bool _restart() {
    final count = childManager.childCount;
    final screen = constraints.viewportMainAxisExtent;
    // 只有幾個畫面長，從第一列排也沒多少。
    if (count * _rowExtent < screen * 3) return false;
    if (firstChild != null) collectGarbage(childCount, 0);
    _guessed = true;
    if (constraints.scrollOffset + screen < count * _rowExtent) {
      final from = constraints.scrollOffset + constraints.cacheOrigin;
      final index = math.max(0, from ~/ _rowExtent);
      addInitialChild(index: index, layoutOffset: index * _rowExtent);
      return false;
    }
    // 超過底了：只排最後一列、回報總長，捲動位置照平常的規則停到底，再從這一列
    // 往上補滿畫面。自己改捲動位置的話，差一點就會被當成捲過頭而彈回來。
    final last = count - 1;
    addInitialChild(index: last, layoutOffset: last * _rowExtent);
    final row = firstChild!
      ..layout(constraints.asBoxConstraints(), parentUsesSize: true);
    final end = last * _rowExtent + paintExtentOf(row);
    if (end >= constraints.scrollOffset) return false;
    geometry = SliverGeometry(scrollExtent: end, maxPaintExtent: end);
    return true;
  }

  /// 往上捲，補上面的列；推算的位置多了或少了，差多少就把列和捲動位置一起挪
  /// 多少。[RenderSliverList] 自己補的時候，位置多出來的會少捲一段，看起來頓
  /// 一下。回傳這一趟是不是只改了捲動位置、要再排一次。
  bool _settleTop() {
    var first = firstChild;
    var at = first == null ? null : childScrollOffset(first);
    if (first == null || at == null) return false;
    final from = constraints.scrollOffset + constraints.cacheOrigin;
    while (at! > from && indexOf(first!) > 0) {
      first = insertAndLayoutLeadingChild(
        constraints.asBoxConstraints(),
        parentUsesSize: true,
      );
      if (first == null) return false;
      at -= paintExtentOf(first);
      (first.parentData! as SliverMultiBoxAdaptorParentData).layoutOffset = at;
    }
    final top = indexOf(first!) == 0;
    if (top) _guessed = false;
    if (top ? at.abs() < precisionErrorTolerance : at >= 0) return false;
    for (var row = firstChild; row != null; row = childAfter(row)) {
      final data = row.parentData! as SliverMultiBoxAdaptorParentData;
      if (data.layoutOffset case final offset?) data.layoutOffset = offset - at;
    }
    _lastOffset = constraints.scrollOffset - at;
    geometry = SliverGeometry(scrollOffsetCorrection: -at);
    return true;
  }

  void _remember() {
    _lastOffset = constraints.scrollOffset;
    final (first, last) = (firstChild, lastChild);
    if (first == null || last == null || geometry!.paintExtent <= 0) return;
    rowExtent.value =
        (childScrollOffset(last)! +
            paintExtentOf(last) -
            childScrollOffset(first)!) /
        childCount;
  }
}

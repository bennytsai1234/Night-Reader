import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// 由小到大的 [values] 裡有幾個比 [target] 小（[orEqual] 時一樣大的也算）。
int countBelow(List<double> values, double target, {bool orEqual = false}) {
  var lo = 0;
  var hi = values.length;
  while (lo < hi) {
    final mid = (lo + hi) >> 1;
    if (values[mid] < target || (orEqual && values[mid] == target)) {
      lo = mid + 1;
    } else {
      hi = mid;
    }
  }
  return lo;
}

/// 每一塊的高度已經量好、累計好的清單。[SliverVariedExtentList] 每次排版都從
/// 第一塊往下加，連續讀很多話時越後面越慢；這裡直接查累計表。
class MeasuredSliverList extends SliverMultiBoxAdaptorWidget {
  const MeasuredSliverList({
    super.key,
    required this.offsets,
    required super.delegate,
  });

  /// 第 i 塊從 offsets[i] 開始，最後一個是總高。
  final List<double> offsets;

  @override
  _RenderMeasuredSliverList createRenderObject(BuildContext context) =>
      _RenderMeasuredSliverList(
        childManager: context as SliverMultiBoxAdaptorElement,
        offsets: offsets,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderMeasuredSliverList renderObject,
  ) => renderObject.offsets = offsets;
}

class _RenderMeasuredSliverList extends RenderSliverVariedExtentList {
  _RenderMeasuredSliverList({
    required super.childManager,
    required this._offsets,
  }) : super(itemExtentBuilder: (_, _) => null);

  List<double> _offsets;
  set offsets(List<double> value) {
    if (identical(value, _offsets)) return;
    _offsets = value;
    markNeedsLayout();
  }

  int get _count => _offsets.length - 1;

  @override
  ItemExtentBuilder get itemExtentBuilder =>
      (index, _) =>
          index < _count ? _offsets[index + 1] - _offsets[index] : null;

  @override
  double indexToLayoutOffset(double itemExtent, int index) =>
      _offsets[math.min(index, _count)];

  @override
  int getMinChildIndexForScrollOffset(double scrollOffset, double itemExtent) =>
      _indexAt(scrollOffset);

  @override
  int getMaxChildIndexForScrollOffset(double scrollOffset, double itemExtent) =>
      _indexAt(scrollOffset);

  int _indexAt(double scrollOffset) => (countBelow(_offsets, scrollOffset) - 1)
      .clamp(0, math.max(0, _count - 1));

  @override
  double computeMaxScrollOffset(
    SliverConstraints constraints,
    double itemExtent,
  ) => _offsets.last;
}

import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// 清單的列平均多高，新的一份還沒排過時照它推算從哪一列開始（`ListSwap` 換看法
/// 時從舊的那份抄過去）；還沒排過是 0。
class ListRowExtent extends ChangeNotifier {
  ListRowExtent({this.value = 0, this.rough = false});

  double value;

  /// 還沒輪到的列可以照 [value] 佔位，不必照字排出真正的高度：列的位置本來就是
  /// 推算的，或停在最上面、上面沒有別的列。從第一列往下排到畫面的位置要準，
  /// 不能這樣佔——還沒換成真的高度就捲出去的列，差的會留在位置裡，往回捲頓一下。
  bool rough;

  /// 清單要捲了，照平均佔的改成真正的高度。
  void measure() {
    if (!rough) return;
    rough = false;
    notifyListeners();
  }

  /// 外面共用的那一份；不在 [ListRowExtentScope] 底下是 null。
  static ListRowExtent? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<ListRowExtentScope>()
      ?.rowExtent;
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

/// 認得清單校正位置的捲動（`ListSwap`）。
abstract interface class RestartingOffset {
  /// 剛跳到現在的位置，還沒排版：和原本的畫面不相連。
  bool get jumped;

  /// 程式正播著捲回最上面。
  bool get headingToTop;

  /// 手指按著或慣性帶著：換清單的那一格捲了一點，不是另外指定了位置。
  bool get carried;
}

/// 換清單前的一列：第幾列、排在哪裡、多高。
typedef _PlacedRow = ({RenderBox row, int index, double at, double extent});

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
/// 前者照畫面上的平均列高推算，後者照原本的位置，加上這次移到它前面、從前面
/// 移走的列高（[_continueNearby]）。推算的和真正的位置有差，捲回最上面時補
/// （[_settleTop]）：捲動的數字變，畫面上的列不動。
///
/// 捲動的數字會變，程式自己捲動（點狀態列回頂端、拖到邊緣自動捲）時，捲動的那
/// 一方要認得這種校正（`ListSwap` 的捲動位置），所以沒有給 [rowExtent] 的清單照
/// [RenderSliverList] 原本的做法。
abstract class RenderRestartingList extends RenderSliverList {
  RenderRestartingList({required super.childManager, required this.rowExtent});

  final ListRowExtent? rowExtent;
  double get _rowExtent => rowExtent?.value ?? 0;

  /// 上次排版時捲到哪裡。換清單的同時另外指定了位置（捲到某一列）就照原本的
  /// 排，那個位置要準。
  double? _lastOffset;

  /// 列的位置是推算的，還沒接到第一列。
  bool _guessed = false;

  /// 換過清單，還沒接到第一列：上面看不到的那一段可能也變了，補的時候要校正
  /// （[_settleTop]）。
  bool _unsettled = false;

  /// 推算之後排過的列一共多高、幾列。
  double _seenExtent = 0;
  int _seenRows = 0;

  /// 換清單前排好的列；內容沒換是 null。換了兩次才排版時是第一次換之前的。
  List<_PlacedRow>? _before;

  /// 清單的內容要換了（還沒換）：記下現在每一列在哪裡，下一次排版照它接。
  void childrenChanged() {
    if (_before != null) return;
    final before = _before = [];
    for (var row = firstChild; row != null; row = childAfter(row)) {
      final at = childScrollOffset(row);
      if (at == null || !row.hasSize) continue;
      before.add((
        row: row,
        index: indexOf(row),
        at: at,
        extent: paintExtentOf(row),
      ));
    }
  }

  @override
  void performLayout() {
    final before = _before;
    _before = null;
    final offset = _offset;
    if (constraints.scrollOffset > 0 &&
        _rowExtent > 0 &&
        (firstChild == null ||
            before != null &&
                (constraints.scrollOffset == _lastOffset ||
                    (offset?.carried ?? false))) &&
        !_continueNearby(before) &&
        _restart()) {
      return;
    }
    if ((offset?.jumped ?? false) &&
        (_guessed ||
            _unsettled &&
                constraints.scrollOffset <
                    constraints.viewportMainAxisExtent)) {
      _restartAt(constraints.scrollOffset);
    }
    if (_unsettled && _settleTop(offset)) return;
    super.performLayout();
    // 往上接到第一列才發現差了一點，要挪捲動位置；跳過來的停在指定的位置，不挪，
    // 改從那裡重新推算。
    if (geometry!.scrollOffsetCorrection != null && (offset?.jumped ?? false)) {
      _restartAt(constraints.scrollOffset);
      super.performLayout();
    }
    _remember();
  }

  /// 畫面附近還留著換之前就在的列：算出它現在該在哪裡，拿掉它前面的，從它接著
  /// 排。
  ///
  /// 換完之後每一列記著的位置是同一格上一位住戶的，不能直接用。一列的新位置是
  /// 原本的位置，加上移到它前面的列高、減掉從它前面移走的；這些列都排過時和從
  /// 第一列排下來一樣準，有沒排過的就照平均列高補。
  bool _continueNearby(List<_PlacedRow>? before) {
    if (before == null) return false;
    ({RenderBox row, double at, bool exact})? found;
    for (final placed in before) {
      final row = placed.row;
      if (row.parent != this || _keptAlive(row)) continue;
      final index = indexOf(row);
      var at = placed.at;
      var unknown = index - placed.index;
      for (final other in before) {
        if (identical(other.row, row)) continue;
        final was = other.index < placed.index;
        final now = other.row.parent == this && indexOf(other.row) < index;
        if (was == now) continue;
        at += now ? other.extent : -other.extent;
        unknown += now ? -1 : 1;
      }
      // 差了好幾個畫面的列：整份換過順序，照捲到的位置重新推算比較省。
      if (unknown.abs() > before.length) continue;
      at += unknown * _rowExtent;
      if (at < constraints.scrollOffset - constraints.viewportMainAxisExtent ||
          at > constraints.scrollOffset + constraints.remainingCacheExtent) {
        continue;
      }
      if (unknown == 0) {
        found = (row: row, at: at, exact: true);
        break;
      }
      // 都不準就用離畫面上緣最近的那一列，不必往上多補。
      final gap = (constraints.scrollOffset - at).abs();
      if (found == null || gap < (constraints.scrollOffset - found.at).abs()) {
        found = (row: row, at: at, exact: false);
      }
    }
    found ??= _sameSlot(before);
    if (found == null) return false;
    var leading = 0;
    for (var row = firstChild; row != found.row; row = childAfter(row!)) {
      leading++;
    }
    if (leading > 0) collectGarbage(leading, 0);
    _data(found.row).layoutOffset = found.at;
    if (!found.exact) _guess();
    _unsettled = true;
    return true;
  }

  /// 整份換過（換成別的書源、反轉）：原本那幾列都不在附近了，同一格現在的列就當
  /// 作還在原本的位置。
  ({RenderBox row, double at, bool exact})? _sameSlot(List<_PlacedRow> before) {
    final rows = {
      for (var row = firstChild; row != null; row = childAfter(row))
        indexOf(row): row,
    };
    final top = constraints.scrollOffset;
    ({RenderBox row, double at, bool exact})? found;
    for (final placed in before) {
      final row = rows[placed.index];
      final gap = (top - placed.at).abs();
      if (row == null || gap > constraints.viewportMainAxisExtent) continue;
      if (found == null || gap < (top - found.at).abs()) {
        found = (row: row, at: placed.at, exact: false);
      }
    }
    return found;
  }

  static SliverMultiBoxAdaptorParentData _data(RenderBox row) =>
      row.parentData! as SliverMultiBoxAdaptorParentData;

  static bool _keptAlive(RenderBox row) => _data(row).keptAlive;

  /// 一列都接不上：從推算的那一列開始。回傳這一趟是不是已經排好了。
  bool _restart() {
    final count = childManager.childCount;
    final screen = constraints.viewportMainAxisExtent;
    // 只有幾個畫面長，從第一列排也沒多少。
    if (count * _rowExtent < screen * 3) {
      if (firstChild != null) _guess();
      return false;
    }
    if (constraints.scrollOffset + screen < count * _rowExtent) {
      _restartAt(constraints.scrollOffset);
      return false;
    }
    if (firstChild != null) collectGarbage(childCount, 0);
    _guess();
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

  void _guess() {
    rowExtent?.rough = true;
    _guessed = _unsettled = true;
    _seenExtent = 0;
    _seenRows = 0;
  }

  /// 從推算排在 [offset] 的那一列開始；離最上面不到一個畫面就從第一列，位置是
  /// 準的。
  void _restartAt(double offset) {
    if (firstChild != null) collectGarbage(childCount, 0);
    final index = offset < constraints.viewportMainAxisExtent
        ? 0
        : math.min(
            childManager.childCount - 1,
            (offset + constraints.cacheOrigin) ~/ _rowExtent,
          );
    if (index > 0) {
      _guess();
    } else {
      _guessed = _unsettled = false;
    }
    addInitialChild(index: index, layoutOffset: index * _rowExtent);
  }

  RestartingOffset? get _offset =>
      switch (RenderAbstractViewport.maybeOf(this)) {
        RenderViewportBase(offset: final RestartingOffset offset) => offset,
        _ => null,
      };

  /// 往上捲，補上面的列；推算的位置多了或少了，差多少就把列和捲動位置一起挪
  /// 多少。[RenderSliverList] 自己補的時候，位置多出來的會少捲一段，看起來頓
  /// 一下。回傳這一趟是不是只改了捲動位置、要再排一次。
  ///
  /// 程式播著捲回最上面時照這一路看過的列高隨時修正還剩多遠：動畫的時間固定，
  /// 等到最後才發現上面還有很多列，會捲不完。
  bool _settleTop(RestartingOffset? offset) {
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
      _data(first).layoutOffset = at;
      _seenExtent += paintExtentOf(first);
      _seenRows++;
    }
    final index = indexOf(first!);
    if (index == 0) _guessed = _unsettled = false;
    if (index == 0 && at.abs() < precisionErrorTolerance) return false;
    final jumped = offset?.jumped ?? false;
    if (index > 0) {
      final left = _guessed && _seenRows > 0 && (offset?.headingToTop ?? false)
          ? index * _seenExtent / _seenRows
          : at;
      if ((left - at).abs() > constraints.viewportMainAxisExtent / 2) {
        at -= left;
      } else if (at >= 0) {
        return false;
      }
      if (jumped) {
        _restartAt(constraints.scrollOffset);
        return false;
      }
    }
    for (var row = firstChild; row != null; row = childAfter(row)) {
      final data = _data(row);
      if (data.layoutOffset case final offset?) data.layoutOffset = offset - at;
    }
    // 跳過來的停在指定的位置，只挪列。已經在最上面的不能再往回捲：位置沒變就不會
    // 重排，照樣要求的話每一趟都是同一個要求，最後整個清單空白。
    final atTop = constraints.scrollOffset < precisionErrorTolerance;
    if (jumped || atTop && at > 0) return false;
    _lastOffset = constraints.scrollOffset - at;
    geometry = SliverGeometry(scrollOffsetCorrection: -at);
    return true;
  }

  void _remember() {
    _lastOffset = constraints.scrollOffset;
    final (first, last) = (firstChild, lastChild);
    if (first == null || last == null || geometry!.paintExtent <= 0) return;
    rowExtent?.value =
        (childScrollOffset(last)! +
            paintExtentOf(last) -
            childScrollOffset(first)!) /
        childCount;
  }
}

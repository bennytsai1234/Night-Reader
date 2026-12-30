import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:night_reader/shared/navigation/app_page_transition.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/lists/later_row.dart';
import 'package:night_reader/shared/widgets/loading_spinner.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';

/// 整份內容剛掛上、還看不到時，把列分幾格建（ADR 0037 策略一）：這一格只建
/// 前幾列，其餘的先佔真正的高度（[GroupedItemShape]，和骨架同一份算法），之後
/// 每格由上往下補幾列。高度第一格就定下，捲動範圍與滑入的軌跡和一次建完時
/// 一樣。底部面板（[AppBottomSheet]）與書源編輯的分頁共用。
///
/// 在滑入的底部面板裡，第一格整個面板都在畫面下緣之外：一列都不建，不和面板的
/// 外框擠在同一格。之後那一格會露出來的列當下建完，不管排到第幾格
/// （[RowBatch.showExposed]）：手機忙、每格隔得久時也看不到空著的列。還沒補完就
/// 捲清單也一樣，捲進來的那幾列當下建完。
///
/// 系統關閉動畫時第一格就到定位，整份一次建完。開著讀屏照樣分格：Android 上
/// 任何無障礙服務（自動點擊、隨選朗讀、密碼管理）讀過一次畫面，引擎就把
/// `accessibleNavigation` 開著（AccessibilityBridge.java:804，
/// `createAccessibilityNodeInfo`），看它的話這些手機整套不分格；列幾格內就
/// 補齊，讀屏拿得到每一列。
class PacedRows extends StatefulWidget {
  const PacedRows({
    super.key,
    this.unseen = isBeforeFirstShown,
    required this.builder,
    this.first = 4,
    this.perFrame = 3,
    this.tabEdge,
  });

  /// 掛上的這一格，內容是不是還看不到；不是的話整份一次建完。平常只有正要打開的
  /// 那一格看不到。
  final bool Function(BuildContext context) unseen;

  /// 不在滑入的底部面板裡時第一格建的列數，與之後每格補的列數：要趕在畫面把
  /// 它露出來之前。
  final int first;
  final int perFrame;

  /// 內容在左右滑的分頁裡時給：頁面露出這麼寬就看得到列，還沒建的在那一格一次
  /// 建完。
  final double? tabEdge;

  final Widget Function(BuildContext context, RowPace pace) builder;

  @override
  State<PacedRows> createState() => _PacedRowsState();
}

class _PacedRowsState extends State<PacedRows> {
  RowPace? _pace;

  /// 正在滑入的底部面板，與推動它的動畫。
  Element? _sheet;
  Animation<double>? _slide;

  /// 正在左右滑的分頁（[PacedRows.tabEdge]），與這一頁是其中的第幾頁。
  ScrollPosition? _tabs;
  int _tab = 0;

  /// 這一格捲了多遠：捲動已經算好、列還沒重排，位置停在上一格。
  double _scrolled = 0;

  /// 還沒補完就捲清單：捲進來的列也是這一格就會露到的。
  bool _onScroll(ScrollUpdateNotification notification) {
    if (_slide == null || notification.metrics.axis != Axis.vertical) {
      return false;
    }
    if (_scrolled == 0) {
      SchedulerBinding.instance.addPostFrameCallback((_) => _scrolled = 0);
    }
    _scrolled += notification.scrollDelta ?? 0;
    _showExposed();
    return false;
  }

  void _stopWatching() {
    _slide?.removeListener(_showExposed);
    _slide = null;
    _sheet = null;
    _tabs?.removeListener(_showTab);
    _tabs = null;
  }

  @override
  void dispose() {
    _stopWatching();
    super.dispose();
  }

  /// 面板由上往下露出：露了多高照動畫算，列離面板上緣多遠每一格都一樣。多留
  /// 1 px：列上面的分隔線先露出來。
  void _showExposed() {
    final sheet = _sheet!.findRenderObject();
    if (sheet is! RenderBox || !sheet.hasSize) return;
    final shown =
        sheet.size.height * AppMotion.sheetCurve.transform(_slide!.value);
    _pace!._batch!.showExposed(
      top: (row) => row.localToGlobal(Offset.zero, ancestor: sheet).dy,
      shown: shown + 1 + math.max(0, _scrolled),
    );
  }

  /// 這一頁露出的寬度過了 [PacedRows.tabEdge]。照這一頁離目前捲到的位置多遠算：
  /// 一格隔得久時，頁面一出現就快到、或已經到定位。
  bool get _tabShown {
    final tabs = _tabs;
    if (tabs == null || !tabs.hasPixels || !tabs.hasViewportDimension) {
      return false;
    }
    final width = tabs.viewportDimension;
    return width - (tabs.pixels - _tab * width).abs() > widget.tabEdge!;
  }

  int _tabIndex() {
    var index = 0;
    context.visitAncestorElements((element) {
      final place = element is RenderObjectElement
          ? element.renderObject.parentData
          : null;
      if (place is! SliverMultiBoxAdaptorParentData) return true;
      index = place.index!;
      return false;
    });
    return index;
  }

  void _showTab() {
    if (_tabShown) _pace!._batch!.showExposed(top: (_) => 0, shown: 1);
  }

  /// 正在滑入的底部面板；不在裡面、或已經到定位時沒有。
  void _watchSheet() => context.visitAncestorElements((element) {
    final widget = element.widget;
    if (widget is! BottomSheet) return true;
    final slide = widget.animationController;
    if (slide != null && !slide.isCompleted) {
      _sheet = element;
      _slide = slide..addListener(_showExposed);
    }
    return false;
  });

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_pace != null) return;
    if (MediaQuery.disableAnimationsOf(context) || !widget.unseen(context)) {
      _pace = RowPace._(null);
      return;
    }
    if (widget.tabEdge != null) {
      _tabs = Scrollable.maybeOf(context, axis: Axis.horizontal)?.position;
      if (_tabs != null) _tab = _tabIndex();
      if (_tabShown) {
        _tabs = null;
        _pace = RowPace._(null);
        return;
      }
      _tabs?.addListener(_showTab);
    }
    _watchSheet();
    final batch = RowBatch(
      first: _slide == null ? widget.first : 0,
      perFrame: widget.perFrame,
    )..begin();
    unawaited(_finish(_pace = RowPace._(batch)));
  }

  Future<void> _finish(RowPace pace) async {
    await SchedulerBinding.instance.endOfFrame;
    for (var i = pace._queued ~/ widget.perFrame; i >= 0 && mounted; i--) {
      await SchedulerBinding.instance.endOfFrame;
    }
    pace._done = true;
    _stopWatching();
  }

  @override
  Widget build(BuildContext context) =>
      NotificationListener<ScrollUpdateNotification>(
        onNotification: _onScroll,
        child: widget.builder(context, _pace!),
      );
}

/// [PacedRows] 這一次的隊伍。
class RowPace {
  RowPace._(this._batch);

  /// 一次建完時是 null。
  final RowBatch? _batch;

  /// 排進隊伍的列數。
  int _queued = 0;

  /// 都建好了：不必再算佔位的高度。
  bool _done = false;

  /// 清單的項目，[width] 是清單的寬度：一組裡的每一列各自排隊。
  ///
  /// 清單最高只到 [maxHeight] 時給它：前面的列加起來已經超過，後面的一定在
  /// 下緣以外，先佔一列的高度，不排它的字。
  List<Widget> items(
    BuildContext context,
    List<Widget> items,
    double width, {
    double maxHeight = double.infinity,
  }) {
    if (_batch == null) return items;
    var room = maxHeight;
    Widget paced(Widget child, double width) {
      if (!_measurable(child)) return child;
      final height = _done
          ? 0.0
          : room > 0
          ? _heightOf(context, child, width)
          : AppGrouped.rowMinHeight;
      room -= height;
      return _later(child, height);
    }

    return [
      for (final item in items)
        if (item is GroupedSection && item.children.any(_measurable))
          item.withRows([
            for (final child in item.children)
              paced(child, width - item.marginOf(context).horizontal),
          ])
        else
          item,
    ];
  }

  /// 一列，[width] 是卡片的寬度。只有高度算得準的列（[_measurable]）排隊，
  /// 其他的照舊馬上建。
  Widget row(BuildContext context, Widget row, double width) =>
      _batch == null || !_measurable(row)
      ? row
      : _later(row, _done ? 0 : _heightOf(context, row, width));

  static double _heightOf(BuildContext context, Widget row, double width) =>
      GroupedItemShape.sizesOnly(
        () => GroupedItemShape.of(row, context: context, width: width).height,
      );

  Widget _later(Widget row, double height) {
    if (!_done) _queued++;
    return LaterRow(
      key: row.key == null ? null : ValueKey<Key>(row.key!),
      batch: _batch!,
      height: height,
      child: row,
    );
  }

  /// 高度和實際畫出來一樣的列：一般的列、開關與勾選（列首與右側是認得的
  /// 小元件）、不會一打開就要焦點的輸入框，和標明自己可以晚建的列。
  static bool _measurable(Widget row) => switch (row) {
    PaceableRow() => true,
    GroupedRow(
      titleWidget: null,
      titleMark: null,
      :final leading,
      :final trailing,
    ) =>
      _isPart(leading) && _isPart(trailing),
    GroupedSwitchRow(:final leading) ||
    GroupedCheckRow(:final leading) => _isPart(leading),
    // 外面給的焦點可能一打開就用，這一格就要接得到。
    GroupedTextFieldRow(autofocus: false, focusNode: null) => true,
    _ => false,
  };

  static bool _isPart(Widget? part) =>
      part == null ||
      part is Icon ||
      part is GroupedIconTile ||
      part is GroupedSwitch ||
      part is LoadingSpinner;
}

/// 高度算得準、也不急著第一格就在的列（不會一打開就要焦點），[PacedRows]
/// 可以晚幾格建。
abstract interface class PaceableRow implements GroupedSkeletonItem {}

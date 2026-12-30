import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';

import '../../theme/app_chrome.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_tokens.dart';
import '../skeleton/grouped_list_skeleton.dart';
import 'grouped_section.dart';
import 'render_restarting_list.dart';

/// 放下時的結果：[id] 這一項移到 [next] 前面；後面沒有東西時 [next] 是
/// null，接在 [previous] 後面。
///
/// 只記「排在誰旁邊」，不記第幾格：畫面上可能只有整份清單的一部分（篩選、
/// 分組），拖的途中清單也可能被背景工作換過，照鄰居才換算得對。
@immutable
class ReorderMove {
  const ReorderMove(this.id, {this.next, this.previous});

  final Object id;
  final Object? next;
  final Object? previous;

  /// 整份 [all] 照這次移動排好的新清單；[all] 可以比畫面上的多。鄰居都不在
  /// 了，或 [id] 已經不在時照原樣。
  List<T> applyTo<T>(List<T> all, Object Function(T item) idOf) {
    final from = all.indexWhere((item) => idOf(item) == id);
    if (from < 0) return List.of(all);
    final rest = List.of(all)..removeAt(from);
    final to = _slotIn([for (final item in rest) idOf(item)]);
    return to == null ? List.of(all) : (rest..insert(to, all[from]));
  }

  /// 拿掉 [id] 之後的清單裡，要插在第幾格。
  int? _slotIn(List<Object> rest) {
    final before = next == null ? -1 : rest.indexOf(next!);
    if (before >= 0) return before;
    final after = previous == null ? -1 : rest.indexOf(previous!);
    return after >= 0 ? after + 1 : null;
  }
}

/// 固定大小的網格：[columns] 欄，相鄰兩格的左上角差 [stride]。
@immutable
class DragReorderGrid {
  const DragReorderGrid({required this.columns, required this.stride});

  final int columns;
  final Offset stride;

  Offset _slot(int index) =>
      Offset(index % columns * stride.dx, index ~/ columns * stride.dy);

  @override
  bool operator ==(Object other) =>
      other is DragReorderGrid &&
      other.columns == columns &&
      other.stride == stride;

  @override
  int get hashCode => Object.hash(columns, stride);
}

/// 一項長什麼樣子，決定拿起來時浮起的範圍、讓位時怎麼接起來。
@immutable
class DragReorderLook {
  /// 每一項自己就是一張卡片（書架的書卡、網格的封面）。[inset] 是項目外框
  /// 到卡片的距離，陰影照卡片畫。
  const DragReorderLook.card({
    this.inset = EdgeInsets.zero,
    this.radius = AppGrouped.cardRadius,
  }) : _separatorIndent = null,
       _slices = false,
       _sliceIndent = null,
       _roundTop = false,
       _roundBottom = false;

  /// [GroupedSection] 裡的列：圓角由組裁好，列與列之間的髮絲線由這裡跟著列
  /// 畫，從 [separatorIndent] 起。組的分隔線不會跟著列讓位，那一組的
  /// `separatorIndent` 要給 [sectionSeparator]。
  const DragReorderLook.section({this._separatorIndent = AppGrouped.rowPadding})
    : inset = EdgeInsets.zero,
      radius = AppGrouped.cardRadius,
      _slices = false,
      _sliceIndent = null,
      _roundTop = false,
      _roundBottom = false;

  /// 一列一列各自畫出卡片一段的清單（[GroupedSliceItem]、書源列、併成一面
  /// 的書架）：讓位後排到頭尾的列在這裡補上圓角。能拖的列不是卡片的頭或尾
  /// 時（上面還有固定的列），[roundTop]、[roundBottom] 給 false。第一列沒有
  /// 自己的分隔線，讓位到後面時從 [separatorIndent] 起替它補一條；不給就不補。
  const DragReorderLook.slices({
    this.inset = const EdgeInsets.symmetric(horizontal: AppGrouped.margin),
    this._roundTop = true,
    this._roundBottom = true,
    double? separatorIndent,
  }) : _sliceIndent = separatorIndent,
       radius = AppGrouped.cardRadius,
       _separatorIndent = null,
       _slices = true;

  /// 放拖曳列的 [GroupedSection] 用的分隔線縮排：縮到看不見，只留那一條的
  /// 高度，線由 [DragReorderLook.section] 畫。
  static const double sectionSeparator = double.infinity;

  final EdgeInsets inset;
  final BorderRadius radius;
  final double? _separatorIndent;

  /// 第一列讓位到後面時補的分隔線縮排。
  final double? _sliceIndent;
  final bool _slices;
  final bool _roundTop;
  final bool _roundBottom;

  /// 列本身是方的，拿起來時要裁出圓角。
  bool get _squareRows => _slices || _separatorIndent != null;

  double get _gap => _separatorIndent == null ? 0 : AppGlass.hairline;

  @override
  bool operator ==(Object other) =>
      other is DragReorderLook &&
      other.inset == inset &&
      other.radius == radius &&
      other._separatorIndent == _separatorIndent &&
      other._slices == _slices &&
      other._sliceIndent == _sliceIndent &&
      other._roundTop == _roundTop &&
      other._roundBottom == _roundBottom;

  @override
  int get hashCode => Object.hash(
    inset,
    radius,
    _separatorIndent,
    _slices,
    _sliceIndent,
    _roundTop,
    _roundBottom,
  );
}

/// 直接拖著排的清單：長按一項拿起來，拖到新位置放下；拿起來沒移動就放開，
/// 照舊開那一項的長按選單（[DragReorderItem.onHold]）。
///
/// 包在捲動清單外面，不管裡面怎麼排（直排、網格、分組卡片、底部面板），每
/// 一項包 [DragReorderItem]。讓位、浮起與捲動都只動繪製與 [Overlay]，拖的
/// 途中清單不重建、不重新排版。
///
/// 放下那一刻就呼叫 [onReorder]，換好 [ids] 後每一項從當下的位置接著滑到
/// 定位。[onReorder] 傳回 Future 時，寫完之前一律照放下後的順序畫：途中清單
/// 重讀帶回舊的順序也不跳回去；寫完 [ids] 還是舊的（沒寫成）才滑回原位。
///
/// 拖的途中 [ids] 換了（背景同步、檢查更新），照鄰居重新對位；拖著的那一項
/// 不見了，或畫面大小、欄數變了、App 切到背景，就放回去不算數。
///
/// 不是拖的也一樣滑過去（[slidesChanges]）：選單與讀屏把一項移到別處、少了
/// 幾項時，留在畫面上的從原本的位置滑到新位置。
class DragReorder extends StatefulWidget {
  const DragReorder({
    super.key,
    required this.ids,
    required this.onReorder,
    this.enabled = true,
    this.holdToDrag = true,
    this.grid,
    this.look = const DragReorderLook.card(),
    this.slidesChanges = false,
    required this.child,
  });

  /// 能拖的項目，照畫面上的順序。
  final List<Object> ids;

  final FutureOr<void> Function(ReorderMove move) onReorder;

  /// 現在能不能換順序；false 時把手與讀屏的移動動作也一起停用。
  final bool enabled;

  /// 能不能長按整項拿起（多選時給 false）；把手與讀屏的移動動作不受影響。
  final bool holdToDrag;

  /// 網格的排法；null 是由上而下一項一列，每列高度可以不同。
  final DragReorderGrid? grid;
  final DragReorderLook look;

  /// 不是拖的，[ids] 裡一項換了位置、或少了幾項時，其他項滑到新位置；一次
  /// 換好幾項、多了新的項目時直接到位。只給由上而下、拼成一張卡片的清單。
  /// 頁面自己播換位動畫（書架），或這份清單正照篩選、分組顯示時給 false。
  final bool slidesChanges;
  final Widget child;

  static bool hasSlices(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<_DragScope>()
          ?.area
          .widget
          .look
          ._slices ??
      false;

  /// 給清單 `findChildIndexCallback` 用：項目以 `ValueKey(id)` 當 key 時，換
  /// 順序只搬動建好的元件、不重建。
  static int? Function(Key key) indexFinder(
    List<Object> ids, {
    int leading = 0,
  }) => (key) {
    if (key is! ValueKey) return null;
    final index = ids.indexOf(key.value as Object);
    return index < 0 ? null : index + leading;
  };

  @override
  State<DragReorder> createState() => _DragReorderState();
}

/// 逐列建立的直向清單。讓位只動繪製位置，所以拖動時把已排好的緩衝列也畫出來，
/// 交給視窗裁切。否則原本在視窗外、讓位後進入畫面的列會被提前略過。
class DragReorderSliverList extends SliverList {
  const DragReorderSliverList({super.key, required super.delegate});

  DragReorderSliverList.builder({
    super.key,
    required super.itemBuilder,
    required super.itemCount,
    super.findChildIndexCallback,
  }) : super.builder();

  @override
  RenderSliverList createRenderObject(BuildContext context) => _RenderDragList(
    childManager: context as SliverMultiBoxAdaptorElement,
    rowExtent: ListRowExtent.maybeOf(context),
  )..paintBuffer = _ItemBox._areaOf(context)._paintBuffer;

  @override
  void updateRenderObject(BuildContext context, RenderSliverList renderObject) {
    (renderObject as _RenderDragList)
      ..paintBuffer = _ItemBox._areaOf(context)._paintBuffer
      ..childrenChanged();
  }
}

class _RenderDragList extends RenderRestartingList {
  _RenderDragList({required super.childManager, required super.rowExtent});

  ValueListenable<bool>? _paintBuffer;
  set paintBuffer(ValueListenable<bool> value) {
    if (identical(value, _paintBuffer)) return;
    _paintBuffer?.removeListener(markNeedsPaint);
    _paintBuffer = value..addListener(markNeedsPaint);
    markNeedsPaint();
  }

  @override
  void dispose() {
    _paintBuffer?.removeListener(markNeedsPaint);
    super.dispose();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (!_paintBuffer!.value ||
        constraints.axisDirection != AxisDirection.down ||
        constraints.growthDirection != GrowthDirection.forward) {
      super.paint(context, offset);
      return;
    }
    for (var row = firstChild; row != null; row = childAfter(row)) {
      context.paintChild(row, offset + Offset(0, childMainAxisPosition(row)));
    }
  }
}

/// [DragReorder] 裡的一項。[id] 不在 [DragReorder.ids] 裡的是固定列（例如
/// 分組卡片最後的「新增分組」）：不能拖，只跟著畫分隔線。
///
/// 長按由拖曳接走，裡面的元件自己的 `onLongPress` 只剩讀屏用得到。
class DragReorderItem extends StatelessWidget
    implements GroupedSkeletonItem, GroupedRowLike, GroupedRowHost {
  const DragReorderItem({
    super.key,
    required this.id,
    this.onHold,
    this.lifted,
    required this.child,
  });

  final Object id;

  /// 拿起來沒移動就放開；參數是卡片在螢幕上的範圍（扣掉
  /// [DragReorderLook.inset]），交給 `showContextPreviewMenu` 時已經浮起。
  final ValueChanged<Rect>? onHold;

  /// 浮起來畫的樣子，沒給就是 [child]。給了的話 [child] 由呼叫端自己成一個
  /// 繪製層（[RepaintBoundary]）。
  final Widget? lifted;
  final Widget child;

  @override
  bool get hasLeading => groupedRowHasLeading(child);

  @override
  Widget wrapRow(Widget Function(Widget row) wrap) => DragReorderItem(
    key: key,
    id: id,
    onHold: onHold,
    lifted: switch (lifted) {
      final lifted? => wrap(lifted),
      null => null,
    },
    child: wrap(child),
  );

  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) => GroupedItemShape.of(child, context: context, width: width);

  @override
  Widget build(BuildContext context) => _ItemBox(
    id: id,
    onHold: onHold,
    lifted: lifted ?? child,
    child: lifted == null ? RepaintBoundary(child: child) : child,
  );
}

/// 項目裡的拖曳把手：按住就能拖，不用等長按。
class DragReorderHandle extends StatelessWidget {
  const DragReorderHandle({
    super.key,
    this.enabled = true,
    required this.child,
  });

  final bool enabled;
  final Widget child;

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: enabled
        ? (event) {
            final item = context.findAncestorRenderObjectOfType<_RenderItem>();
            item?._area._pressed(event, item, handle: true);
          }
        : null,
    child: child,
  );
}

class _DragScope extends InheritedWidget {
  const _DragScope({required this.area, required super.child});

  final _DragReorderState area;

  @override
  bool updateShouldNotify(_DragScope oldWidget) =>
      !identical(area, oldWidget.area);
}

/// 一項讓位時的滑動：從 [from] 滑到 [to]，[begin] 是開始的時刻。
class _Slide {
  _Slide(this.from, this.to, this.begin);

  final Offset from;
  final Offset to;
  final Duration begin;

  Offset at(Duration now) => Offset.lerp(
    from,
    to,
    AppMotion.springCurve.transform(_progress(now, begin, AppMotion.spring)),
  )!;
}

double _progress(Duration now, Duration begin, Duration length) =>
    ((now - begin).inMicroseconds / length.inMicroseconds).clamp(0.0, 1.0);

/// 拿起來的那一項。
class _Lifted {
  _Lifted({
    required _RenderItem item,
    required Rect rect,
    required this.pointer,
    required this.begin,
    required this.free,
  }) : id = item.id,
       size = rect.size,
       rest = rect,
       grab = pointer - rect.topLeft,
       pressed = pointer,
       child = item.lifted,
       onHold = item.onHold;

  final Object id;
  final Size size;

  /// 拿起來時在螢幕上的範圍。
  final Rect rest;
  final Offset grab;
  final Offset pressed;
  final Widget child;
  final ValueChanged<Rect>? onHold;
  final Duration begin;

  /// 網格跟著手指到處走；由上而下的清單只上下動。
  final bool free;

  Offset pointer;

  /// 手指離按下處最遠的距離；不超過觸控容差就當成長按。
  double travel = 0;

  /// 放開後從哪裡、什麼時候開始滑回定位；還拿著時是 null。
  ({Offset from, Duration begin})? drop;

  Offset get topLeft =>
      Offset(free ? pointer.dx - grab.dx : rest.left, pointer.dy - grab.dy);
}

class _DragReorderState extends State<DragReorder>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  final OverlayPortalController _portal = OverlayPortalController();
  final _paintBuffer = ValueNotifier(false);
  final _Repaint _proxyChanged = _Repaint();
  final Set<_RenderItem> _items = {};
  final Map<Object, _Slide> _slides = {};

  /// 只在有東西在動時跑；停下再開時時間從零算起，用 [_base] 接續。
  late final Ticker _ticker = createTicker(_tick);
  Duration _base = Duration.zero;
  Duration _now = Duration.zero;

  Map<Object, int> _indexes = {};
  _Lifted? _lifted;

  /// 目前（或剛放下、還在寫）的移動；null 是沒有在讓位。
  ReorderMove? _move;

  /// [_move] 在目前的 [DragReorder.ids] 裡從第幾格到第幾格；一樣時不讓位。
  int _from = 0;
  int _to = 0;

  /// 由上而下的清單裡，拿走 [_move] 那一項會空出多高。
  double _extent = 0;

  /// 清單自己換了、還沒排版：每一項換之前畫在哪裡（這個元件的座標），以及
  /// 卡片的下緣（少了幾列時才有；最後幾列還沒建時是建好的最後一列）。排好版第一次畫時換成 [_slides]。
  ({Map<Object, Offset> origins, double? end})? _before;

  /// 不是拖的，一項換到別格時跨過的範圍：從第幾格到第幾格。滑到定位之前這幾
  /// 列會交錯，底下先鋪一整塊卡片底色。
  (int, int)? _crossed;

  /// [_slides] 裡卡片下緣的那一筆：最後幾列不見了，卡片跟著收上來。
  static final Object _cardEnd = Object();

  /// 最近拿起來的是哪一項。
  Object? _picked;

  /// 放下後還沒寫完。
  Object? _writing;

  EdgeDraggingAutoScroller? _scroller;
  final List<MultiDragGestureRecognizer> _recognizers = [];
  int? _recognizingPointer;
  Size? _screen;

  static bool _holds(DragReorder widget) => widget.enabled && widget.holdToDrag;

  bool get _dragging => _lifted != null && _lifted!.drop == null;

  /// 有項目不在原位、或有一項浮著。
  bool get _active =>
      _lifted != null || _move != null || _before != null || _slides.isNotEmpty;

  bool get _still => MediaQuery.maybeDisableAnimationsOf(context) ?? false;

  double get _slop =>
      MediaQuery.maybeGestureSettingsOf(context)?.touchSlop ?? kTouchSlop;

  @override
  void initState() {
    super.initState();
    _indexes = _indexesOf(widget.ids);
    WidgetsBinding.instance.addObserver(this);
  }

  static Map<Object, int> _indexesOf(List<Object> ids) => {
    for (final (index, id) in ids.indexed) id: index,
  };

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final screen = MediaQuery.maybeSizeOf(context);
    // 轉了螢幕：每一格的位置都不一樣了，拖到一半的放回去。
    if (_screen != null && screen != _screen) _abandon();
    _screen = screen;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_dragging &&
        state != AppLifecycleState.resumed &&
        state != AppLifecycleState.inactive) {
      _cancel();
    }
  }

  @override
  void didUpdateWidget(DragReorder oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.grid != widget.grid) _abandon();
    if (_dragging && _holds(oldWidget) && !_holds(widget)) _cancel();
    final reordered = !listEquals(oldWidget.ids, widget.ids);
    if (reordered) _idsChanged(oldWidget);
    if (reordered || oldWidget.look != widget.look) _repaintItems();
    if (reordered || oldWidget.enabled != widget.enabled) {
      for (final item in _items) {
        item.markNeedsSemanticsUpdate();
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _scroller?.stopAutoScroll();
    for (final recognizer in _recognizers) {
      recognizer.dispose();
    }
    _ticker.dispose();
    _paintBuffer.dispose();
    _proxyChanged.dispose();
    super.dispose();
  }

  // ─── 清單換了 ───────────────────────────────────────────────────────

  /// 清單換成 [DragReorder.ids]。畫出來的順序沒變時（放下後資料跟上來，或寫
  /// 完之前又讀回舊的），排版位置挪動多少、讓位的距離就差多少：每一項把還沒
  /// 滑完的那一段接著滑完，畫面上看不出換過。畫出來的順序也變了就對不上，直
  /// 接到位。
  void _idsChanged(DragReorder oldWidget) {
    final before = oldWidget.ids;
    if (_lifted == null && _move == null) {
      final slides = !_still && oldWidget.slidesChanges && widget.slidesChanges;
      return _settle(before, slides: slides);
    }
    List<Object> shown(List<Object> ids) =>
        _move?.applyTo(ids, (id) => id) ?? ids;
    final remaining = <Object, Offset>{
      if (listEquals(shown(before), shown(widget.ids)))
        for (final id in _slides.keys) id: _shiftOf(id) - _targetOf(id),
    };
    _indexes = _indexesOf(widget.ids);
    _slides.clear();
    final id = _move?.id ?? _lifted?.id;
    if (id != null && !_indexes.containsKey(id)) return _reset();
    _locate();
    for (final MapEntry(key: id, value: offset) in remaining.entries) {
      if (offset != Offset.zero) {
        final to = _targetOf(id);
        _slides[id] = _Slide(to + offset, to, _now);
      }
    }
    if (_slides.isNotEmpty) _run();
  }

  /// 不是拖的換了清單。這時還沒重新排版：先記下每一項畫在哪裡，排好版再看
  /// 各差多少（[_measure]）。直接量前後的位置，每列高度不同、清單變短而捲動
  /// 位置跟著改時也對得上。
  void _settle(List<Object> before, {required bool slides}) {
    final crossed = slides ? _movedOne(before, widget.ids) : null;
    // 分組的面板少了一列時整張跟著變矮，裡面的列不另外滑。
    final fewer =
        slides && widget.look._slices && _onlyFewer(before, widget.ids);
    final area = context.findRenderObject();
    ({Map<Object, Offset> origins, double? end})? places;
    if (crossed != null || fewer) {
      final placed = _placed();
      places = (
        origins: {
          for (final item in placed)
            item.id: item._originIn(area) + _shiftOf(item.id),
        },
        end: fewer && placed.isNotEmpty
            ? placed.last._originIn(area).dy +
                  placed.last.size.height +
                  (_slides[_cardEnd]?.at(_now).dy ?? 0)
            : null,
      );
    }
    _indexes = _indexesOf(widget.ids);
    _slides.clear();
    _picked = null;
    _crossed = crossed;
    _before = places;
    if (places == null) return;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _measure();
      if (_slides.isEmpty) _crossed = null;
      _paintBuffer.value = _active;
      _run();
    });
  }

  /// [before] 只有一項換到別格就是 [after] 時，跨過的範圍；不是就是 null。
  static (int, int)? _movedOne(List<Object> before, List<Object> after) {
    if (before.length != after.length) return null;
    var first = 0;
    while (first < before.length && before[first] == after[first]) {
      first++;
    }
    if (first == before.length) return null;
    var last = before.length - 1;
    while (before[last] == after[last]) {
      last--;
    }
    bool same(int from, int to) => listEquals(
      before.sublist(from, from + last - first),
      after.sublist(to, to + last - first),
    );
    // 往下移：中間的都往前一格；往上移：都往後一格。
    final down = before[first] == after[last] && same(first + 1, first);
    final up = before[last] == after[first] && same(first, first + 1);
    return down || up ? (first, last) : null;
  }

  /// [after] 是 [before] 拿掉幾項，留下的順序不變。
  static bool _onlyFewer(List<Object> before, List<Object> after) {
    if (after.isEmpty || after.length >= before.length) return false;
    var at = 0;
    for (final id in before) {
      if (at < after.length && after[at] == id) at++;
    }
    return at == after.length;
  }

  /// 排好版了：每一項從換之前畫的位置滑到新位置。
  void _measure() {
    final before = _before;
    if (before == null) return;
    _before = null;
    final area = context.findRenderObject();
    final placed = _placed();
    if (placed.isEmpty) return;
    // 原本還沒建的列跟著前一列一起動；開頭就沒建過的是清單變短、從上面補進
    // 來的，跟著第一個量得到的一起動。換位置時開頭那幾列本來就不動。
    var shift = Offset.zero;
    if (_crossed == null) {
      for (final item in placed) {
        if (before.origins[item.id] case final from?) {
          shift = Offset(0, from.dy - item._originIn(area).dy);
          break;
        }
      }
    }
    for (final item in placed) {
      final from = before.origins[item.id];
      if (from != null) {
        shift = Offset(0, from.dy - item._originIn(area).dy);
      }
      if (shift.dy.abs() >= 0.5) {
        _slides[item.id] = _Slide(shift, Offset.zero, _now);
      }
    }
    // 清單變短、整份往下補滿時，第一列上面的內容已經到位，往下滑會蓋住它；
    // 第一列的上緣在畫面外時上面沒有東西，照樣滑。
    final first = placed.first;
    if (_indexes[first.id] == 0 &&
        _shiftOf(first.id).dy < 0 &&
        first._originIn(area).dy > 0) {
      _slides.clear();
      return;
    }
    final last = placed.last;
    if (before.end case final end? when last.id == widget.ids.last) {
      final gone = end - last._originIn(area).dy - last.size.height;
      if (gone >= 0.5) {
        _slides[_cardEnd] = _Slide(Offset(0, gone), Offset.zero, _now);
      }
    }
  }

  /// 把 [_move] 換算成目前清單裡的格數。
  void _locate() {
    final move = _move;
    if (move == null) {
      _from = _to = 0;
      return;
    }
    _from = _indexes[move.id]!;
    _to = move._slotIn([...widget.ids]..removeAt(_from)) ?? _from;
  }

  // ─── 每一項畫在哪裡 ─────────────────────────────────────────────────

  /// [id] 這一項現在離排版位置多遠。
  Offset _shiftOf(Object id) => _slides[id]?.at(_now) ?? _targetOf(id);

  /// [id] 這一項讓位後要離排版位置多遠。
  Offset _targetOf(Object id) {
    final index = _indexes[id];
    if (index == null || _from == _to) return Offset.zero;
    final slot = _slotOf(index);
    if (slot == index) return Offset.zero;
    if (widget.grid case final grid?) {
      return grid._slot(slot) - grid._slot(index);
    }
    if (index != _from) return Offset(0, slot < index ? -_extent : _extent);
    // 已經放定、清單卻還是（或又讀回）舊的順序：跨過中間那幾項。
    final (first, last) = slot > index ? (index + 1, slot) : (slot, index - 1);
    var crossed = 0.0;
    for (final item in _items) {
      final at = _indexes[item.id];
      if (at != null && at >= first && at <= last && item.hasSize) {
        crossed += item.size.height + widget.look._gap;
      }
    }
    return Offset(0, slot > index ? crossed : -crossed);
  }

  /// 已經放下的那一項畫在別列中間：寫完之前又讀回舊的順序，或沒寫成正在滑
  /// 回去。這時畫出來的先後和排版的先後不一樣。
  bool get _crossing =>
      _lifted == null &&
      _indexes.containsKey(_picked) &&
      _shiftOf(_picked!).dy.abs() > _extent / 2;

  /// 第 [index] 項讓位後在第幾格。
  int _slotOf(int index) {
    if (index == _from) return _to;
    if (index > _from && index <= _to) return index - 1;
    if (index < _from && index >= _to) return index + 1;
    return index;
  }

  /// 排版過、看得到位置的項目，照順序。
  List<_RenderItem> _placed() => [
    for (final item in _items)
      if (_indexes.containsKey(item.id) && item._placed) item,
  ]..sort((a, b) => _indexes[a.id]!.compareTo(_indexes[b.id]!));

  /// 拿起來的那一項放下後該在的位置（螢幕座標）；附近的項目都還沒建時是
  /// null。
  Offset? _restingPlace() {
    final id = _lifted!.id;
    final from = _indexes[id];
    if (from == null) return null;
    final placed = _placed();
    if (widget.grid case final grid?) {
      final any = placed.firstOrNull;
      if (any == null) return null;
      return any._origin +
          grid._slot(_from == _to ? from : _to) -
          grid._slot(_indexes[any.id]!);
    }
    if (_from == _to) {
      return placed.where((item) => item.id == id).firstOrNull?._origin;
    }
    // 排在後一項的上緣，沒有後一項就接在前一項的下緣；往下移時它們排版的
    // 位置還包含原本空出來的那一格。
    final gone = _to > _from ? _extent : 0.0;
    for (final item in placed) {
      if (item.id != id && _slotOf(_indexes[item.id]!) == _to + 1) {
        return item._origin - Offset(0, gone);
      }
    }
    for (final item in placed) {
      if (item.id != id && _slotOf(_indexes[item.id]!) == _to - 1) {
        return item._origin +
            Offset(0, item.size.height + widget.look._gap - gone);
      }
    }
    return null;
  }

  /// 照浮起那一項現在的位置，找出放下會排在第幾格。
  void _aim() {
    final lifted = _lifted!;
    final from = _indexes[lifted.id]!;
    final placed = _placed();
    if (placed.isEmpty) return;
    final int to;
    if (widget.grid case final grid?) {
      final origin =
          placed.first._origin - grid._slot(_indexes[placed.first.id]!);
      final at = lifted.topLeft - origin;
      final column = (at.dx / grid.stride.dx).round();
      final row = (at.dy / grid.stride.dy).round();
      to = (row * grid.columns + column.clamp(0, grid.columns - 1)).clamp(
        0,
        widget.ids.length - 1,
      );
    } else {
      // 先當作拿起來的那一格已經收掉，看浮起的上緣過了誰的一半。
      int? slot;
      for (final item in placed) {
        final index = _indexes[item.id]!;
        if (index == from) continue;
        final rest = index > from ? index - 1 : index;
        final top = item._origin.dy - (index > from ? _extent : 0);
        if (lifted.topLeft.dy < top + item.size.height / 2) {
          slot = rest;
          break;
        }
        slot = rest + 1;
      }
      to = slot ?? from;
    }
    _moveTo(from, to);
  }

  void _moveTo(int from, int to) {
    if (_move != null && _from == from && _to == to) return;
    final before = {for (final item in _items) item.id: _shiftOf(item.id)};
    final rest = [...widget.ids]..removeAt(from);
    _move = ReorderMove(
      widget.ids[from],
      next: to < rest.length ? rest[to] : null,
      previous: to > 0 ? rest[to - 1] : null,
    );
    _from = from;
    _to = to;
    _slideFrom(before);
  }

  /// 每一項從 [before] 的位置滑到新的讓位位置；[before] 沒有的（還沒建）
  /// 直接在新位置。
  void _slideFrom(Map<Object, Offset> before) {
    _slides.clear();
    if (!_still) {
      for (final MapEntry(key: id, value: from) in before.entries) {
        final to = _targetOf(id);
        if ((from - to).distance >= 0.5) _slides[id] = _Slide(from, to, _now);
      }
    }
    _repaintItems();
    _run();
  }

  void _repaintItems() {
    _paintBuffer.value = _active;
    for (final item in _items) {
      item.markNeedsPaint();
    }
  }

  // ─── 手勢 ───────────────────────────────────────────────────────────

  /// 按下一項（或它的把手）：先認手勢，認到了才拿起來。
  void _pressed(
    PointerDownEvent event,
    _RenderItem item, {
    bool handle = false,
  }) {
    if (_dragging || !(handle ? widget.enabled : _holds(widget))) return;
    if (!_indexes.containsKey(item.id)) return;
    // 又按下另一根手指：前一根還沒拿起來的不算了。
    if (_recognizingPointer != event.pointer) {
      for (final recognizer in _recognizers) {
        recognizer.dispose();
      }
      _recognizers.clear();
      _recognizingPointer = event.pointer;
    }
    final recognizer = handle
        ? ImmediateMultiDragGestureRecognizer(debugOwner: this)
        : DelayedMultiDragGestureRecognizer(
            debugOwner: this,
            delay: _holdDelay,
          );
    _recognizers.add(recognizer);
    recognizer
      ..gestureSettings = MediaQuery.maybeGestureSettingsOf(context)
      ..onStart = ((position) => _lift(item, position))
      ..addPointer(event);
  }

  /// 項目裡的元件自己也有長按（讀屏要用、不能拿掉）；兩邊同時到點時裡面的
  /// 先贏，所以這裡早一點點到。
  static final Duration _holdDelay =
      kLongPressTimeout - const Duration(milliseconds: 10);

  Drag? _lift(_RenderItem item, Offset position) {
    // 上一次放下的還沒寫完（看得到的順序還沒存好）時不接著拿。
    if (!mounted || _writing != null || !item._placed) return null;
    if (!_indexes.containsKey(item.id)) return null;
    // 還在滑時用把手拿起：從畫面上看到的位置浮起來。
    final at = item._origin + _shiftOf(item.id);
    _reset();
    _lifted = _Lifted(
      item: item,
      rect: at & item.size,
      pointer: position,
      begin: _now,
      free: widget.grid != null,
    );
    _picked = item.id;
    _extent = item.size.height + widget.look._gap;
    _scroller = switch (item.context
        .findAncestorStateOfType<ScrollableState>()) {
      final scrollable? => EdgeDraggingAutoScroller(
        scrollable,
        onScrollViewScrolled: _scrolled,
        velocityScalar: _scrollVelocity,
      ),
      null => null,
    };
    AppHaptics.lift();
    _portal.show();
    _repaintItems();
    _run();
    return _ReorderDrag(this, _lifted!);
  }

  /// 每秒捲過邊緣深度的幾倍（同 Flutter 的 [ReorderableListView]）。
  static const double _scrollVelocity = 50;

  /// 手指離看得到的邊緣多近開始捲。
  static const double _scrollEdge = AppGlass.buttonSize;

  void _dragged(Offset delta) {
    final lifted = _lifted!;
    lifted.pointer += delta;
    lifted.travel = math.max(
      lifted.travel,
      (lifted.pointer - lifted.pressed).distance,
    );
    _proxyChanged.notify();
    if (lifted.travel <= _slop) return;
    _aim();
    _scrollNearEdge();
  }

  void _scrolled() {
    if (!mounted || !_dragging) return;
    _aim();
    _scrollNearEdge();
  }

  /// 手指靠近清單看得到的上下緣就捲：頁首、分頁列蓋住的那一段不算看得到。
  void _scrollNearEdge() {
    final scroller = _scroller;
    if (scroller == null || !scroller.scrollable.mounted) return;
    final box = scroller.scrollable.context.findRenderObject()! as RenderBox;
    final view = box.localToGlobal(Offset.zero) & box.size;
    final screen = MediaQuery.sizeOf(context);
    final padding = MediaQuery.paddingOf(context);
    final finger = _lifted!.pointer;
    final double top;
    final double bottom;
    if (finger.dy < view.center.dy) {
      final covered = math.max(0.0, padding.top - view.top);
      top = finger.dy - _scrollEdge - covered;
      bottom = math.min(finger.dy, top + view.height);
    } else {
      final covered = math.max(
        0.0,
        view.bottom - (screen.height - padding.bottom),
      );
      bottom = finger.dy + _scrollEdge + covered;
      top = math.max(finger.dy, bottom - view.height);
    }
    scroller.startAutoScrollIfNecessary(
      Rect.fromLTRB(
        view.center.dx,
        math.min(top, bottom),
        view.center.dx + 1,
        math.max(top, bottom),
      ),
    );
  }

  void _dropped() {
    final lifted = _lifted!;
    _letGo();
    if (lifted.travel <= _slop) {
      lifted.onHold?.call(widget.look.inset.deflateRect(lifted.rest));
      return;
    }
    AppHaptics.snap();
    if (_from != _to) _commit(_move!);
  }

  /// 放回去，不算數。
  void _cancel() {
    if (!_dragging) return;
    final before = {for (final item in _items) item.id: _shiftOf(item.id)};
    _move = null;
    _from = _to = 0;
    _slideFrom(before);
    _letGo();
  }

  void _letGo() {
    _scroller?.stopAutoScroll();
    _scroller = null;
    final lifted = _lifted!;
    lifted.drop = (from: lifted.topLeft, begin: _now);
    _run();
  }

  /// 交給頁面換順序；寫完之前 [_move] 留著，畫面照放下後的順序。
  void _commit(ReorderMove move) {
    final writing = _writing = Object();
    Future<void> write() async => widget.onReorder(move);
    unawaited(
      write().whenComplete(() {
        // 頁面讀到的新順序下一幀才排好：等那一幀過了再看有沒有換成。
        SchedulerBinding.instance
          ..addPostFrameCallback((_) {
            if (mounted && identical(_writing, writing)) _written();
          })
          ..ensureVisualUpdate();
      }),
    );
  }

  void _written() {
    _writing = null;
    if (_from != _to) {
      // 沒寫成：滑回原位。
      final before = {for (final item in _items) item.id: _shiftOf(item.id)};
      _move = null;
      _from = _to = 0;
      if (_lifted case final lifted?) {
        lifted.drop = (from: _proxyTopLeft(), begin: _now);
      }
      _slideFrom(before);
    } else {
      _move = null;
      _run();
    }
  }

  /// 讀屏的「往上移」「移到最前」這些動作。
  void _moveBySemantics(Object id, int Function(int index) target) {
    // 上一次移動還在滑時照樣接，從當下的位置接著滑。
    if (_lifted != null || _move != null || !_indexes.containsKey(id)) return;
    final from = _indexes[id]!;
    final to = target(from).clamp(0, widget.ids.length - 1);
    if (from == to) return;
    final rest = [...widget.ids]..removeAt(from);
    final move = ReorderMove(
      id,
      next: to < rest.length ? rest[to] : null,
      previous: to > 0 ? rest[to - 1] : null,
    );
    unawaited(Future.sync(() => widget.onReorder(move)));
  }

  // ─── 播放 ───────────────────────────────────────────────────────────

  void _run() {
    if (_ticker.isActive || !_active) return;
    _base = _now;
    unawaited(_ticker.start());
  }

  void _tick(Duration elapsed) {
    _now = _base + elapsed;
    if (_slides.isNotEmpty) {
      // 一段一段的卡片：旁邊那一列在動，補的空格也跟著變。
      final all = widget.look._slices;
      for (final item in _items) {
        if (all || _slides.containsKey(item.id)) item.markNeedsPaint();
      }
      _slides.removeWhere((_, slide) => _now - slide.begin >= AppMotion.spring);
      if (_slides.isEmpty) _crossed = null;
    }
    final lifted = _lifted;
    if (lifted != null) {
      _proxyChanged.notify();
      final drop = lifted.drop;
      // 還沒寫完時浮著的那一項停在定位上等，它底下的格子還沒換過來。
      if (drop != null &&
          _from == _to &&
          (_still || _now - drop.begin >= AppMotion.spring)) {
        _land();
      }
    }
    final settling =
        lifted != null &&
        (lifted.drop != null || _now - lifted.begin < AppMotion.menu);
    _paintBuffer.value = _active;
    if (_slides.isEmpty && !settling) _ticker.stop();
  }

  void _land() {
    _lifted = null;
    if (_writing == null) _move = null;
    _portal.hide();
    _repaintItems();
  }

  /// 立刻回到平常的樣子。
  void _reset() {
    _scroller?.stopAutoScroll();
    _scroller = null;
    _lifted = null;
    _move = null;
    _writing = null;
    _from = _to = 0;
    _before = null;
    _crossed = null;
    _slides.clear();
    if (_ticker.isActive) _ticker.stop();
    _hidePortal();
    _repaintItems();
  }

  /// 建構途中（清單換了、轉螢幕）不能動 [OverlayPortal]，等這一幀畫完。
  void _hidePortal() {
    if (!_portal.isShowing) return;
    if (SchedulerBinding.instance.schedulerPhase !=
        SchedulerPhase.persistentCallbacks) {
      _portal.hide();
      return;
    }
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (mounted && _lifted == null && _portal.isShowing) _portal.hide();
    });
  }

  void _abandon() {
    if (_active) _reset();
  }

  // ─── 浮起來的那一項 ─────────────────────────────────────────────────

  /// 0 是平放，1 是拿起來。
  double get _raised {
    final lifted = _lifted;
    if (lifted == null) return 0;
    if (_still) return lifted.drop == null ? 1 : 0;
    double eased(Duration begin) =>
        AppMotion.menuCurve.transform(_progress(_now, begin, AppMotion.menu));
    final up = eased(lifted.begin);
    final drop = lifted.drop;
    return drop == null ? up : up * (1 - eased(drop.begin));
  }

  Offset _proxyTopLeft() {
    final lifted = _lifted!;
    final drop = lifted.drop;
    if (drop == null) return lifted.topLeft;
    final to = _restingPlace();
    if (to == null) return drop.from;
    return Offset.lerp(
      drop.from,
      to,
      _still
          ? 1
          : AppMotion.springCurve.transform(
              _progress(_now, drop.begin, AppMotion.spring),
            ),
    )!;
  }

  Widget _buildProxy(BuildContext context) {
    final lifted = _lifted;
    if (lifted == null) return const SizedBox.shrink();
    final look = widget.look;
    // 列的底色可能是整組卡片畫的，浮起來要自己帶著。
    final child = look._squareRows
        ? ClipRRect(
            clipper: _CardClip(look),
            child: Material(
              color: AppChrome.of(context).groupedSurface,
              child: lifted.child,
            ),
          )
        : Material(type: MaterialType.transparency, child: lifted.child);
    return IgnorePointer(
      child: ExcludeSemantics(
        child: Flow.unwrapped(
          delegate: _ProxyPlace(this, Overlay.of(context).context),
          children: [
            RepaintBoundary(
              child: CustomPaint(
                painter: _LiftShadow(this, AppChrome.liftShadowOf(context)),
                child: RepaintBoundary(child: child),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => _DragScope(
    area: this,
    child: OverlayPortal(
      controller: _portal,
      overlayChildBuilder: _buildProxy,
      child: widget.child,
    ),
  );
}

class _Repaint extends ChangeNotifier {
  void notify() => notifyListeners();
}

class _ReorderDrag extends Drag {
  _ReorderDrag(this._area, this._lifted);

  final _DragReorderState _area;
  final _Lifted _lifted;

  /// 途中已經放回去（清單換了、切到背景）：手指之後的動作都不理。
  bool get _live =>
      _area.mounted && identical(_area._lifted, _lifted) && _area._dragging;

  @override
  void update(DragUpdateDetails details) {
    if (_live) _area._dragged(details.delta);
  }

  @override
  void end(DragEndDetails details) {
    if (_live) _area._dropped();
  }

  @override
  void cancel() {
    if (_live) _area._cancel();
  }
}

/// 浮起來的那一項放在哪裡。位置在繪製時才量：清單換順序的那一幀，要等它排
/// 好版才知道定位在哪。
class _ProxyPlace extends FlowDelegate {
  _ProxyPlace(this.area, this.overlay) : super(repaint: area._proxyChanged);

  final _DragReorderState area;
  final BuildContext overlay;

  @override
  BoxConstraints getConstraintsForChild(int i, BoxConstraints constraints) =>
      BoxConstraints.tight(area._lifted?.size ?? Size.zero);

  @override
  void paintChildren(FlowPaintingContext context) {
    final lifted = area._lifted;
    if (lifted == null) return;
    final at = (overlay.findRenderObject()! as RenderBox).globalToLocal(
      area._proxyTopLeft(),
    );
    final scale = 1 + _liftScale * area._raised;
    final center = lifted.size.center(Offset.zero);
    context.paintChild(
      0,
      transform:
          Matrix4.translationValues(at.dx + center.dx, at.dy + center.dy, 0)
            ..scaleByDouble(scale, scale, 1, 1)
            ..translateByDouble(-center.dx, -center.dy, 0, 1),
    );
  }

  @override
  bool shouldRepaint(_ProxyPlace oldDelegate) =>
      oldDelegate.area != area || oldDelegate.overlay != overlay;
}

/// 拿起來放大多少。
const double _liftScale = 0.03;

/// 拿起來的列裁成卡片的樣子；上下各少一條髮絲，列自己帶的分隔線不跟著浮起來。
class _CardClip extends CustomClipper<RRect> {
  const _CardClip(this.look);

  final DragReorderLook look;

  @override
  RRect getClip(Size size) => look.radius.toRRect(
    EdgeInsets.symmetric(vertical: AppGlass.hairline)
        .deflateRect(look.inset.deflateRect(Offset.zero & size)),
  );

  @override
  bool shouldReclip(_CardClip oldClipper) => oldClipper.look != look;
}

class _LiftShadow extends CustomPainter {
  _LiftShadow(this.area, this.color) : super(repaint: area._proxyChanged);

  final _DragReorderState area;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final raised = area._raised;
    if (raised <= 0) return;
    final look = area.widget.look;
    final shadow = BoxShadow(
      color: color.withValues(alpha: color.a * raised),
      blurRadius: 16 * raised,
      offset: Offset(0, 4 * raised),
    );
    canvas.drawRRect(
      look.radius
          .toRRect(look.inset.deflateRect(Offset.zero & size))
          .shift(shadow.offset),
      shadow.toPaint(),
    );
  }

  @override
  bool shouldRepaint(_LiftShadow oldDelegate) =>
      oldDelegate.area != area || oldDelegate.color != color;
}

class _ItemBox extends SingleChildRenderObjectWidget {
  const _ItemBox({
    required this.id,
    required this.onHold,
    required this.lifted,
    required super.child,
  });

  final Object id;
  final ValueChanged<Rect>? onHold;
  final Widget lifted;

  static _DragReorderState _areaOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_DragScope>()!.area;

  @override
  _RenderItem createRenderObject(BuildContext context) =>
      _RenderItem(context, _areaOf(context))
        ..id = id
        ..onHold = onHold
        ..lifted = lifted
        ..chrome = AppChrome.of(context)
        ..labels = WidgetsLocalizations.of(context);

  @override
  void updateRenderObject(BuildContext context, _RenderItem renderObject) {
    renderObject
      ..area = _areaOf(context)
      ..id = id
      ..onHold = onHold
      ..lifted = lifted
      ..chrome = AppChrome.of(context)
      ..labels = WidgetsLocalizations.of(context);
  }
}

class _RenderItem extends RenderProxyBox {
  _RenderItem(this.context, this._area);

  final BuildContext context;
  late Object id;
  ValueChanged<Rect>? onHold;
  late Widget lifted;
  late WidgetsLocalizations labels;

  AppChrome? _chrome;
  AppChrome get chrome => _chrome!;
  set chrome(AppChrome value) {
    if (identical(value, _chrome)) return;
    _chrome = value;
    markNeedsPaint();
  }

  _DragReorderState _area;
  set area(_DragReorderState value) {
    if (identical(value, _area)) return;
    if (attached) {
      _area._items.remove(this);
      value._items.add(this);
    }
    _area = value;
    markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _area._items.add(this);
  }

  @override
  void detach() {
    _area._items.remove(this);
    super.detach();
  }

  /// 排版過、有位置可量：捲出畫面後只是留著沒拆的項目（[KeepAlive]）沒有
  /// 位置。
  bool get _placed {
    if (!attached || !hasSize) return false;
    RenderObject? node = this;
    while (node != null && node is! RenderAbstractViewport) {
      final data = node.parentData;
      if (data is SliverMultiBoxAdaptorParentData && data.keptAlive) {
        return false;
      }
      node = node.parent;
    }
    return true;
  }

  Offset get _origin => localToGlobal(Offset.zero);

  Offset _originIn(RenderObject? ancestor) =>
      localToGlobal(Offset.zero, ancestor: ancestor);

  bool get _isLifted => _area._lifted?.id == id;

  @override
  void handleEvent(PointerEvent event, HitTestEntry entry) {
    if (event is PointerDownEvent) _area._pressed(event, this);
  }

  /// 拖的途中別的手指點不到項目（清單照樣能捲）；放下後還在滑的也先不接：
  /// 清單照排版位置分派點擊，畫在別格的收不到自己的點擊。少了幾列的滑動
  /// 各列不重疊，畫出來的位置和自己的格子重疊的那一段照樣接，接著刪下一列時
  /// 不會按了沒反應；換位置時兩列交錯，看到的和格子裡的不是同一列，不接。
  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (_area._dragging || _isLifted) return false;
    final shift = _area._active ? _area._shiftOf(id) : Offset.zero;
    if (shift == Offset.zero) return super.hitTest(result, position: position);
    // [_picked] 還在：拖的、放下後的，或沒寫成正滑回原位。
    if (_area._picked != null || _area._crossed != null) return false;
    return result.addWithPaintOffset(
      offset: shift,
      position: position,
      hitTest: (result, position) => super.hitTest(result, position: position),
    );
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    if (!_area._active) return;
    final shift = _area._shiftOf(id);
    transform.translateByDouble(shift.dx, shift.dy, 0, 1);
  }

  final LayerHandle<ClipRRectLayer> _clip = LayerHandle<ClipRRectLayer>();

  @override
  void dispose() {
    _clip.layer = null;
    super.dispose();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final child = this.child;
    if (child == null) return;
    _area._measure();
    final look = _area.widget.look;
    final index = _area._indexes[id];
    if (!_area._active || index == null) {
      _clip.layer = null;
      _paintSeparator(
        context,
        offset,
        look,
        first: index == 0 || _area._indexes.isEmpty,
      );
      context.paintChild(child, offset);
      return;
    }
    // 浮起來的那一項原本的位置空著，等放到定位才畫回來。
    if (_isLifted) {
      _clip.layer = null;
      return;
    }
    final at = offset + _area._shiftOf(id);
    final slot = _area._slotOf(index);
    if (_area._crossed case (final first, final last)
        when index >= first && index <= last) {
      _paintCrossing(context, offset, look, index, first, last);
      return;
    }
    _paintSeparator(context, at, look, first: slot == 0);
    if (!look._slices) {
      context.paintChild(child, at);
      return;
    }
    _paintGaps(context, offset, look, index);
    _paintSlice(context, at, look, index: index, slot: slot);
  }

  void _paintSeparator(
    PaintingContext context,
    Offset at,
    DragReorderLook look, {
    required bool first,
  }) {
    final indent = look._separatorIndent;
    if (indent == null || first) return;
    context.canvas.drawRect(
      Rect.fromLTRB(
        at.dx + indent,
        at.dy - AppGlass.hairline,
        at.dx + size.width,
        at.dy,
      ),
      Paint()..color = chrome.separator,
    );
  }

  /// 讓位途中空出來的地方補上卡片底色，整張卡片不會斷開。每一列補自己到下
  /// 一列之間，畫在這兩列底下（後一列一定後畫）；頭尾的列補到卡片的邊。
  void _paintGaps(
    PaintingContext context,
    Offset offset,
    DragReorderLook look,
    int index,
  ) {
    // 相鄰的不再是上下一列，補了會蓋住別列；這時每一格都有列在，不用補。
    if (_area._crossing) return;
    final ids = _area.widget.ids;
    final lifted = _area._indexes[_area._lifted?.id];
    // 相鄰的下一列；拿起來的那一項跳過，它的高度還留在排版裡。
    final before = index - 1 == lifted ? index - 2 : index - 1;
    final after = index + 1 == lifted ? index + 2 : index + 1;
    final shift = _area._shiftOf(id).dy;
    final top = shift;
    final bottom = shift + size.height;
    final cardTop = index - 1 == lifted ? -_area._extent : 0.0;
    final cardBottom =
        size.height +
        (index + 1 == lifted ? _area._extent : 0.0) +
        (after >= ids.length
            ? _area._slides[_DragReorderState._cardEnd]?.at(_area._now).dy ??
                  0.0
            : 0.0);
    void fill(double from, double to, {Radius? above, Radius? below}) {
      final rect = look.inset.deflateRect(
        Rect.fromLTRB(0, from, size.width, to),
      );
      context.canvas.drawRRect(
        RRect.fromRectAndCorners(
          rect.shift(offset),
          topLeft: above ?? Radius.zero,
          topRight: above ?? Radius.zero,
          bottomLeft: below ?? Radius.zero,
          bottomRight: below ?? Radius.zero,
        ),
        Paint()..color = chrome.groupedSurface,
      );
    }

    // 多蓋住圓角的高度，頭尾那一列自己的圓角外面才不會露出頁面。
    final corner = look.radius.topLeft;
    if (before < 0 && top > cardTop) {
      fill(cardTop, top + corner.y, above: look._roundTop ? corner : null);
    }
    if (after >= ids.length) {
      if (bottom < cardBottom) {
        fill(
          bottom - corner.y,
          cardBottom,
          below: look._roundBottom ? corner : null,
        );
      }
      return;
    }
    // 前後各多蓋一點，兩列停在半個像素上時接縫也不透。
    final next = cardBottom + _area._shiftOf(ids[after]).dy;
    if (next > bottom - 1) fill(bottom - 1, next + 1);
  }

  /// 一項換到別格，和跨過的那幾列（[first] 到 [last]）交錯滑過去：整段由最前
  /// 面那一列先鋪一塊卡片底色，每一列都裁在這一段裡，頭尾的圓角不變。
  void _paintCrossing(
    PaintingContext context,
    Offset offset,
    DragReorderLook look,
    int index,
    int first,
    int last,
  ) {
    // 正被移出畫面的列還會再畫一次，這時已經量不到位置（不是有限的數字）。
    final home = _origin.dy;
    if (!home.isFinite) return;
    var base = Offset.zero & size;
    var leads = true;
    for (final item in _area._placed()) {
      final at = _area._indexes[item.id]!;
      if (at < first || at > last) continue;
      if (at < index) leads = false;
      final top = item._origin.dy - home;
      if (!top.isFinite) continue;
      base = base.expandToInclude(
        Rect.fromLTWH(0, top, size.width, item.size.height),
      );
    }
    final radius = look.radius;
    final top = look._slices && look._roundTop && first == 0;
    final bottom =
        look._slices &&
        look._roundBottom &&
        last == _area.widget.ids.length - 1;
    final card = RRect.fromRectAndCorners(
      look._slices ? look.inset.deflateRect(base) : base,
      topLeft: top ? radius.topLeft : Radius.zero,
      topRight: top ? radius.topRight : Radius.zero,
      bottomLeft: bottom ? radius.bottomLeft : Radius.zero,
      bottomRight: bottom ? radius.bottomRight : Radius.zero,
    );
    final surface = Paint()..color = chrome.groupedSurface;
    if (leads) context.canvas.drawRRect(card.shift(offset), surface);
    _clip.layer = context.pushClipRRect(
      needsCompositing,
      offset,
      card.outerRect,
      card,
      (context, offset) {
        final at = offset + _area._shiftOf(id);
        // 列本身透明時（底色是整組卡片畫的）墊一塊，交錯的字才不會疊在一起。
        if (!look._slices) context.canvas.drawRect(at & size, surface);
        _paintSeparator(context, at, look, first: index == 0);
        context.paintChild(child!, at);
      },
      oldLayer: _clip.layer,
    );
  }

  /// 列自己照原本的位置帶著圓角：讓位後不在頭尾的補滿，換到頭尾的裁圓。
  void _paintSlice(
    PaintingContext context,
    Offset at,
    DragReorderLook look, {
    required int index,
    required int slot,
  }) {
    final last = _area.widget.ids.length - 1;
    final top = look._roundTop && slot == 0;
    final bottom = look._roundBottom && slot == last;
    final wasTop = look._roundTop && index == 0;
    final wasBottom = look._roundBottom && index == last;
    final rect = look.inset.deflateRect(Offset.zero & size);
    RRect rounded(Rect rect) => RRect.fromRectAndCorners(
      rect,
      topLeft: top ? look.radius.topLeft : Radius.zero,
      topRight: top ? look.radius.topRight : Radius.zero,
      bottomLeft: bottom ? look.radius.bottomLeft : Radius.zero,
      bottomRight: bottom ? look.radius.bottomRight : Radius.zero,
    );
    if ((wasTop && !top) || (wasBottom && !bottom)) {
      context.canvas.drawRRect(
        rounded(rect).shift(at),
        Paint()..color = chrome.groupedSurface,
      );
    }
    if ((index == 0 && slot != 0, look._sliceIndent) case (
      true,
      final indent?,
    )) {
      context.canvas.drawRect(
        Rect.fromLTRB(
          rect.left + indent,
          -AppGlass.hairline,
          rect.right,
          0,
        ).shift(at),
        Paint()..color = chrome.separator,
      );
    }
    if ((top && !wasTop) || (bottom && !wasBottom)) {
      _clip.layer = context.pushClipRRect(
        needsCompositing,
        at,
        Offset.zero & size,
        // 列自己帶的分隔線在新的頭尾上不畫。
        rounded(
          Rect.fromLTRB(
            rect.left,
            rect.top + (top && !wasTop ? AppGlass.hairline : 0),
            rect.right,
            rect.bottom - (bottom && !wasBottom ? AppGlass.hairline : 0),
          ),
        ),
        (context, offset) => context.paintChild(child!, offset),
        oldLayer: _clip.layer,
      );
      return;
    }
    _clip.layer = null;
    context.paintChild(child!, at);
  }

  @override
  void describeSemanticsConfiguration(SemanticsConfiguration config) {
    super.describeSemanticsConfiguration(config);
    if (!_area.widget.enabled || _area._indexes.length < 2) return;
    if (!_area._indexes.containsKey(id)) return;
    void move(int Function(int index) target) =>
        _area._moveBySemantics(id, target);
    config
      ..isSemanticBoundary = true
      ..customSemanticsActions = {
        CustomSemanticsAction(label: labels.reorderItemToStart): () =>
            move((_) => 0),
        CustomSemanticsAction(label: labels.reorderItemUp): () =>
            move((index) => index - 1),
        CustomSemanticsAction(label: labels.reorderItemDown): () =>
            move((index) => index + 1),
        CustomSemanticsAction(label: labels.reorderItemToEnd): () =>
            move((_) => _area.widget.ids.length - 1),
      };
  }
}

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:super_sliver_list/super_sliver_list.dart' show ListController;

import '../../theme/app_tokens.dart';
import '../skeleton/grouped_list_skeleton.dart';
import 'grouped_row.dart';
import 'grouped_section.dart';
import 'later_row.dart';

/// 一段列正在拉開或收起。
class _Motion {
  _Motion(this.controller)
    : size = CurvedAnimation(
        parent: controller,
        curve: AppMotion.menuCurve,
        reverseCurve: AppMotion.menuCurve.flipped,
      ),
      tail = GroupedTail(controller);

  final AnimationController controller;

  /// 拉開與收起都是一開始快、停下時慢，按下去馬上看得到在動；中途反悔時照
  /// 原來那條曲線走回去，不跳。
  final CurvedAnimation size;
  final GroupedTail tail;

  void dispose() {
    size.dispose();
    controller.dispose();
  }
}

/// 幾段列的拉開與收起（閱讀紀錄的週月年、已隱藏的書、AI 的經過、目錄的
/// 分卷共用）：列停在原位，下緣往下拉開，底下的內容跟著讓開；收起是倒著走。
///
/// 上千列也只動畫面放得下的那幾列（[headRows]）：拉到底時已經滿出畫面，
/// 其餘的列才接在後面。誰展開由使用的地方記：
/// - 一次建出整張卡片的，用 [ExpandableRows] 包好的 [ExpandableRows.rowsOf]。
/// - 每一列都是清單裡的一項、要能算出捲到哪一列的（目錄），動畫中清單只留
///   那一段的前 [headRows] 列，每一列用 [reveal] 包著，播完再換成全部。
class RowMotion<K> {
  RowMotion({required this.vsync});

  final TickerProvider vsync;
  final Map<K, _Motion> _moving = {};

  /// 最矮的列也填得滿一個畫面，拉到底時看不出後面還沒接上。[title] 是那一段
  /// 上面那一列：給了就只算它下面剩的高度，動到一半往下捲也有幾列可接。
  static int headRows(BuildContext context, {BuildContext? title}) {
    var room = MediaQuery.sizeOf(context).height;
    if (title?.findRenderObject() case final RenderBox box) {
      room -= box.localToGlobal(Offset(0, box.size.height)).dy;
    }
    return (math.max(0, room) / AppGrouped.rowMinHeight).ceil() +
        (title == null ? 0 : _spareRows);
  }

  static const int _spareRows = 3;

  /// 開始拉開或收起 [key]；正在動的從現在的位置接著走。播完呼叫 [onDone]。
  /// 拉開而且 [whole] 時全部的列本來就都在，停著就是最後的樣子，不呼叫。
  /// 系統關閉動畫時不動，回傳 false。
  bool run(
    BuildContext context,
    K key, {
    required bool opening,
    required bool Function() whole,
    required VoidCallback onDone,
  }) {
    if (MediaQuery.disableAnimationsOf(context)) {
      _drop(key);
      return false;
    }
    final motion = _moving[key] ??= _Motion(
      AnimationController(
        vsync: vsync,
        duration: AppMotion.sheetIn,
        reverseDuration: AppMotion.sheetOut,
        value: opening ? 0 : 1,
      ),
    );
    final done = opening
        ? motion.controller.forward()
        : motion.controller.reverse();
    done.then((_) {
      if (_moving[key] != motion || (opening && whole())) return;
      _drop(key);
      onDone();
    });
    return true;
  }

  /// 沒播完也直接到位。
  void clear() => _moving.keys.toList().forEach(_drop);

  void _drop(K key) {
    final motion = _moving.remove(key);
    if (motion == null) return;
    motion.controller.stop();
    // 這一格的列還拿著動畫，下一格換掉之後才收。
    WidgetsBinding.instance.addPostFrameCallback((_) => motion.dispose());
  }

  /// 箭頭轉到哪裡：0 是收起、1 是展開。
  Animation<double> turnOf(K key, {required bool open}) =>
      _moving[key]?.size ?? AlwaysStoppedAnimation(open ? 1 : 0);

  /// [key] 正在動時，給它上面那一列接圓角用（[GroupedSliceItem.tail]）。
  GroupedTail? tailOf(K key) => _moving[key]?.tail;

  /// [key] 這一段的第 [index] 列，動的時候清單裡放了它的前 [head] 列；null 是
  /// 沒在動。每一列都要一樣高。[rounded] 是這一段在卡片最底下，下緣是圓角。
  Widget reveal(
    K key, {
    required int index,
    required int? head,
    bool rounded = false,
    required Widget child,
  }) => _RowReveal(
    motion: head == null ? null : _moving[key],
    index: index,
    head: head ?? 0,
    rounded: rounded,
    child: child,
  );

  /// 收完或中途到位時，清單忘掉那一段從 [first] 起的 [count] 列量到的高度：
  /// 那幾列只剩一點高，接著補上來的是別的列。
  static void forgetRows(
    ListController list,
    ScrollController scroll, {
    required int first,
    required int count,
  }) {
    if (!list.isAttached || first + count > list.numberOfItems) return;
    final shown = list.visibleRange;
    // 已經捲到那一段下面了：拿掉它剩下的高度，畫面上的列留在原位。
    if (shown != null && shown.$1 >= first + count && scroll.hasClients) {
      var left = 0.0;
      for (var i = first; i < first + count; i++) {
        left += list.extentForIndex(i).$1;
      }
      scroll.position.correctBy(-left);
    }
    for (var i = 0; i < count; i++) {
      list.removeItem(first);
    }
  }

  /// 拉到底時，清單把那一段從 [first] 起的 [count] 列的高度換回預估的（每列
  /// 一樣高的清單，預估就是準的）：拉開途中排過、還沒露出來就離開畫面附近的
  /// 列，記著的是當時的高度。
  static void restoreRows(
    ListController list,
    ScrollController scroll, {
    required int first,
    required int count,
  }) {
    if (!list.isAttached || first + count > list.numberOfItems) return;
    final top = list.visibleRange?.$1 ?? 0;
    var above = 0.0;
    for (var i = first; i < first + count; i++) {
      final stale = list.extentForIndex(i).$1;
      list
        ..removeItem(i)
        ..addItem(i);
      if (i < top) above += list.extentForIndex(i).$1 - stale;
    }
    if (above != 0 && scroll.hasClients) scroll.position.correctBy(above);
  }

  void dispose() {
    for (final motion in _moving.values) {
      motion.dispose();
    }
    _moving.clear();
  }
}

/// 卡片裡可以收起的幾段列：記著誰展開，並把那一段接進 [GroupedSection] 或
/// [GroupedSliceItem]。拉開的列裝在一塊裡只改高度，展開後那一塊留著，最後
/// 一格就是靜止的樣子，不換元件、不重建。
class ExpandableRows<K> {
  ExpandableRows({required TickerProvider vsync, required this.changed})
    : _motion = RowMotion(vsync: vsync);

  /// 開始與播完時重建清單（`setState`）。
  final VoidCallback changed;

  final RowMotion<K> _motion;
  final Set<K> _open = {};

  /// 開頭那一塊就裝得下全部的段：拉到底不必再接列，也就不重建清單。
  final Set<K> _whole = {};

  bool isOpen(K key) => _open.contains(key);

  /// 沒有動畫直接展開（第一次進頁面就展開的那一段）。
  void open(K key) => _open.add(key);

  /// 不在了的段直接收掉，正在動的也不播完。
  void retainWhere(bool Function(K key) test) {
    _open.removeWhere((key) => !test(key));
    _motion._moving.keys
        .where((key) => !test(key))
        .toList()
        .forEach(_motion._drop);
  }

  Animation<double> turnOf(K key) => _motion.turnOf(key, open: isOpen(key));

  void toggle(BuildContext context, K key) {
    final opening = _open.add(key);
    if (!opening) _open.remove(key);
    _motion.run(
      context,
      key,
      opening: opening,
      whole: () => _whole.contains(key),
      onDone: changed,
    );
    changed();
  }

  /// 這一段要放進卡片的列：收起時沒有；[count] 是總列數。
  List<Widget> rowsOf(
    BuildContext context,
    K key, {
    required int count,
    required Widget Function(int index) row,
    double separatorIndent = AppGrouped.rowPadding,
  }) {
    final moving = _motion._moving[key];
    if ((!isOpen(key) && moving == null) || count == 0) return const [];
    final head = math.min(count, RowMotion.headRows(context));
    head == count ? _whole.add(key) : _whole.remove(key);
    return [
      _ExpandingRows(
        key: ValueKey(('expanding', key)),
        size: moving?.size,
        tail: moving?.tail,
        separatorIndent: separatorIndent,
        children: [for (var i = 0; i < head; i++) row(i)],
      ),
      if (moving == null || moving.controller.isCompleted)
        for (var i = head; i < count; i++) row(i),
    ];
  }

  void dispose() => _motion.dispose();
}

class _ExpandingRows extends StatefulWidget
    implements GroupedTailRow, GroupedSkeletonItem {
  const _ExpandingRows({
    super.key,
    required this.size,
    required this.tail,
    required this.separatorIndent,
    required this.children,
  });

  /// 高度，已經套上曲線；null 是停著、完全展開。
  final Animation<double>? size;
  @override
  final GroupedTail? tail;
  final double separatorIndent;
  final List<Widget> children;

  // 外層卡片已算進第一條分隔線。只量包在這裡的前幾列和列間的線，
  // 後面的列仍由外層清單量到畫面底為止。
  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) => GroupedItemShape.of(
    GroupedSection(topGap: 0, margin: EdgeInsets.zero, children: children),
    context: context,
    width: width,
  );

  @override
  State<_ExpandingRows> createState() => _ExpandingRowsState();
}

class _ExpandingRowsState extends State<_ExpandingRows> {
  /// 拉開的第一格高度是 0，看不到任何一列：先建一半，其餘的下一格補完，那一格
  /// 才開始露出來。自己排隊晚點建的列（[LaterRow]）第一格就全部掛上，它們照露出
  /// 多少決定建到哪一列，少掛一半會算錯而露出空白。
  late bool _all =
      widget.size?.value != 0 || widget.children.any((row) => row is LaterRow);

  @override
  void initState() {
    super.initState();
    if (_all) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _all = true);
    });
  }

  @override
  Widget build(BuildContext context) {
    final children = widget.children;
    return _TailHeight(
      tail: widget.tail,
      child: SizeTransition(
        sizeFactor: widget.size ?? kAlwaysCompleteAnimation,
        alignment: AlignmentDirectional.topStart,
        child: RepaintBoundary(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final row
                  in _all
                      ? children
                      : children.take((children.length / 2).ceil())) ...[
                InsetSeparator(indent: widget.separatorIndent),
                row,
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 每次排完把高度記進 [GroupedTail]。
class _TailHeight extends SingleChildRenderObjectWidget {
  const _TailHeight({required this.tail, required super.child});

  final GroupedTail? tail;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderTailHeight(tail);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderTailHeight renderObject,
  ) {
    if (renderObject.tail == tail) return;
    renderObject.tail = tail;
    if (renderObject.hasSize) tail?.height = renderObject.size.height;
  }
}

class _RenderTailHeight extends RenderProxyBox {
  _RenderTailHeight(this.tail);

  GroupedTail? tail;

  @override
  void performLayout() {
    super.performLayout();
    tail?.height = size.height;
  }
}

/// 清單裡的一列：整段露出多高，這一列就露出它分到的那一截。
class _RowReveal extends SingleChildRenderObjectWidget {
  const _RowReveal({
    required this.motion,
    required this.index,
    required this.head,
    required this.rounded,
    required super.child,
  });

  final _Motion? motion;
  final int index;
  final int head;
  final bool rounded;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderRowReveal(motion, index, head, rounded);

  @override
  void updateRenderObject(BuildContext context, _RenderRowReveal renderObject) {
    renderObject.update(motion, index, head, rounded);
  }
}

class _RenderRowReveal extends RenderProxyBox {
  _RenderRowReveal(this._motion, this._index, this._head, this._rounded);

  _Motion? _motion;
  int _index;
  int _head;
  bool _rounded;

  /// 完整的列高。
  double _full = 0;

  void update(_Motion? motion, int index, int head, bool rounded) {
    if (_motion != motion) {
      if (attached) {
        _motion?.size.removeListener(_tick);
        motion?.size.addListener(_tick);
      }
      _motion = motion;
      markNeedsLayout();
    }
    if (_index != index || _head != head) {
      _index = index;
      _head = head;
      markNeedsLayout();
    }
    if (_rounded != rounded) {
      _rounded = rounded;
      markNeedsPaint();
    }
  }

  /// 這一列的上緣到整段下緣有多高；停著或拉到底時是 null。
  double? get _below {
    final size = _motion?.size;
    if (size == null || size.isCompleted) return null;
    return (size.value * _head - _index) * _full;
  }

  double get _extent => _below?.clamp(0.0, _full) ?? _full;

  /// 只有下緣經過的那一兩列要重排。
  void _tick() {
    _reportTail();
    if (_extent != size.height) {
      markNeedsLayout();
    } else if (_rounded && size.height > 0) {
      markNeedsPaint();
    }
  }

  void _reportTail() {
    if (_index == 0) _motion?.tail.height = _below ?? _head * _full;
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _motion?.size.addListener(_tick);
  }

  @override
  void detach() {
    _motion?.size.removeListener(_tick);
    super.detach();
  }

  @override
  void performLayout() {
    final child = this.child!..layout(constraints, parentUsesSize: true);
    _full = child.size.height;
    size = constraints.constrain(Size(child.size.width, _extent));
    _reportTail();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final below = _below;
    final corner = _rounded ? AppGrouped.radius : 0.0;
    if (below == null || below >= _full + corner) {
      layer = null;
      super.paint(context, offset);
      return;
    }
    if (size.height == 0) {
      layer = null;
      return;
    }
    // 卡片最底下的圓角會落在下緣上面那幾列，照整張卡的下緣裁。
    final margin = _rounded ? AppGrouped.margin : 0.0;
    layer = context.pushClipRRect(
      needsCompositing,
      offset,
      Offset.zero & size,
      RRect.fromLTRBAndCorners(
        margin,
        -corner,
        size.width - margin,
        below,
        bottomLeft: Radius.circular(corner),
        bottomRight: Radius.circular(corner),
      ),
      super.paint,
      oldLayer: layer as ClipRRectLayer?,
    );
  }

  @override
  Rect? describeApproximatePaintClip(RenderObject child) =>
      _below == null ? null : Offset.zero & size;

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    if (size.height > 0) super.visitChildrenForSemantics(visitor);
  }
}

/// 展開列右邊的箭頭：朝下，展開時轉到朝上。
///
/// [turn] 是拉開途中轉到哪裡；展開由別的動畫負責、只知道開了沒的（發現頁的
/// 分類）用 [ExpandChevron.expanded]，自己轉過去。
class ExpandChevron extends StatelessWidget implements GroupedSkeletonItem {
  const ExpandChevron({super.key, required Animation<double> this.turn})
    : _expanded = false;

  const ExpandChevron.expanded(this._expanded, {super.key}) : turn = null;

  static const double size = GroupedRow.chevronSize;

  /// 字形往右畫到哪裡（[TrailingGlyph.new]）；朝上朝下左右對稱，右緣一樣。
  static const double drawnTo = 17.6;

  final Animation<double>? turn;
  final bool _expanded;

  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) => const TrailingGlyph(
    size: size,
    drawnTo: drawnTo,
    child: SizedBox.shrink(),
  ).skeletonShape(context, width: width);

  @override
  Widget build(BuildContext context) {
    final icon = Icon(
      Icons.keyboard_arrow_down_rounded,
      size: size,
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );
    final turning = switch (turn) {
      final turn? => RotationTransition(
        turns: turn.drive(Tween(begin: 0, end: 0.5)),
        child: icon,
      ),
      null => AnimatedRotation(
        turns: _expanded ? 0.5 : 0,
        duration: AppMotion.menu,
        curve: AppMotion.menuCurve,
        child: icon,
      ),
    };
    return TrailingGlyph(size: size, drawnTo: drawnTo, child: turning);
  }
}

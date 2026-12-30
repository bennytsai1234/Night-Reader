import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:night_reader/shared/widgets/painted_ahead.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';

/// 同一格要冒出很多列時，分幾格建：[begin] 之後那一格新建的列照建出來的先後
/// 編號，前 [first] 列馬上建，之後每格 [perFrame] 列（[LaterRow]）。全部擠在
/// 同一格，按下去會慢一拍才動。
///
/// 只在新的列一定還看不到時叫 [begin]：正在淡入、還全透明，在拉開的那一段
/// 下緣以下，或整塊藏著先備好。平常捲進來的列照舊馬上建。
///
/// 晚建的列照格數補，露出它們的動畫卻照時間走：手機忙時兩格隔 30～50 毫秒，
/// 補到之前就滑進來了。從上往下露出的內容（面板、選單）在動畫每一格叫
/// [showExposed]，這一格會露到的當下建完，露不到的才照格數慢慢建。整塊淡入的
/// 內容包一層 [RowsReadyWhenSeen]。
class RowBatch {
  RowBatch({required this.first, required this.perFrame, this.withinFrames});

  final int first;
  final int perFrame;

  /// 晚建的列最多分幾格補完；列數多到補不完時一格多建幾列。null 是不限。
  final int? withinFrames;

  int? _built;
  late int _first = first;
  int _generation = 0;
  late int _pace = perFrame;

  /// 下一次畫的那一格（正在建的話就是這一格）是一整批新的列。那一格畫完時
  /// 回報：還要幾格，最後一列才建好。系統關閉動畫時內容立刻就看得到，照舊
  /// 一次建完。
  ///
  /// 不看 `accessibleNavigation`：Android 上任何無障礙服務（自動點擊、隨選
  /// 朗讀）讀過一次畫面，它就一直是真的，不代表有人在用讀屏。
  ///
  /// [first] 是這一批前幾列馬上建，沒給就照平常的：看得到幾列每次不同時
  /// （上面還蓋著面板）由呼叫的地方算。
  Future<int> begin({int? first}) {
    if (SchedulerBinding
        .instance
        .platformDispatcher
        .accessibilityFeatures
        .disableAnimations) {
      return Future.value(0);
    }
    _built = 0;
    _first = first ?? this.first;
    _pace = perFrame;
    final generation = ++_generation;
    return SchedulerBinding.instance.endOfFrame.then((_) {
      if (generation != _generation) return 0;
      final later = _built! - _first;
      _built = null;
      if (later <= 0) return 0;
      final frames = withinFrames;
      if (frames != null) _pace = math.max(perFrame, (later / frames).ceil());
      return _framesFor(later - 1);
    });
  }

  /// 這一列是晚建的第幾列；null 是馬上建。
  int? _take() {
    final built = _built;
    if (built == null) return null;
    _built = built + 1;
    return built < _first ? null : built - _first;
  }

  /// 晚建的第 [index] 列要等幾格；這一批有幾列在第一格畫完才知道。
  int _framesFor(int index) => index ~/ _pace + 1;

  /// 還沒輪到的列。
  final Set<_LaterRowState> _waiting = {};

  /// 露到 [shown] 為止：上緣（[top]，照上一格排好的位置）在這之上的列不等了，
  /// 現在就建。在畫面更新前（動畫的通知裡）叫。
  void showExposed({
    required double Function(RenderBox row) top,
    required double shown,
  }) {
    for (final row in _waiting.toList()) {
      final box = row.context.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) continue;
      if (top(box) < shown) row._show();
    }
  }
}

/// 照 [fade] 淡入的一塊，裡面的列照 [rows] 分幾格建。淡化照時間走，手機忙、每格
/// 隔得久時還沒補完就看得見了：開始看得見的那一格，畫面上放得下的當下建完，
/// 畫面外的照格數慢慢建。補得完時什麼都不做，每格的工作不變。
///
/// [fade] 給正在淡入的這一塊自己的進度；淡出的那一塊不補。清單的每一列各自
/// 淡入時逐列包。
class RowsReadyWhenSeen extends StatefulWidget {
  const RowsReadyWhenSeen({
    super.key,
    required this.fade,
    required this.rows,
    this.unseen = PaintedAhead.unseen,
    required this.child,
  });

  final Animation<double> fade;
  final RowBatch rows;

  /// 不透明度到這裡為止都當成還看不到。淡入前面沒有一段靜止的內容，第一格就
  /// 露出一點點，給大一點才不會全部擠在那一格建。
  final double unseen;
  final Widget child;

  @override
  State<RowsReadyWhenSeen> createState() => _RowsReadyWhenSeenState();
}

class _RowsReadyWhenSeenState extends State<RowsReadyWhenSeen> {
  @override
  void initState() {
    super.initState();
    widget.fade.addListener(_look);
  }

  @override
  void didUpdateWidget(RowsReadyWhenSeen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.fade == widget.fade) return;
    oldWidget.fade.removeListener(_look);
    widget.fade.addListener(_look);
  }

  @override
  void dispose() {
    widget.fade.removeListener(_look);
    super.dispose();
  }

  void _look() {
    final fade = widget.fade;
    if (widget.rows._waiting.isEmpty ||
        fade.value <= widget.unseen ||
        !fade.isForwardOrCompleted) {
      return;
    }
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;
    var top = double.negativeInfinity;
    var bottom = box.localToGlobal(Offset(0, box.size.height)).dy;
    // 包的是清單裡的一列時，清單先備在畫面外的列還露不出來。
    if (RenderAbstractViewport.maybeOf(box) case final RenderBox list) {
      top = list.localToGlobal(Offset.zero).dy;
      bottom = math.min(bottom, top + list.size.height);
    }
    widget.rows.showExposed(
      top: (row) {
        final at = row.localToGlobal(Offset.zero).dy;
        return at + row.size.height > top ? at : double.infinity;
      },
      shown: bottom,
    );
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// 照 [batch] 排隊建的一列：還沒輪到時先佔 [height] 高。
class LaterRow extends StatefulWidget implements GroupedSkeletonItem {
  const LaterRow({
    super.key,
    required this.batch,
    required this.height,
    required this.child,
  });

  final RowBatch batch;
  final double height;
  final Widget child;

  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) => GroupedItemShape.of(child, context: context, width: width);

  @override
  State<LaterRow> createState() => _LaterRowState();
}

class _LaterRowState extends State<LaterRow> {
  bool _ready = true;

  @override
  void initState() {
    super.initState();
    final index = widget.batch._take();
    if (index == null) return;
    _ready = false;
    widget.batch._waiting.add(this);
    _wait(index);
  }

  @override
  void dispose() {
    widget.batch._waiting.remove(this);
    super.dispose();
  }

  void _show() {
    widget.batch._waiting.remove(this);
    setState(() => _ready = true);
  }

  Future<void> _wait(int index) async {
    await SchedulerBinding.instance.endOfFrame;
    if (!mounted || _ready) return;
    final frames = widget.batch._framesFor(index);
    for (var i = 1; i < frames; i++) {
      if (!mounted || _ready) return;
      await SchedulerBinding.instance.endOfFrame;
    }
    if (!mounted || _ready) return;
    _show();
  }

  @override
  Widget build(BuildContext context) =>
      _ready ? widget.child : SizedBox(height: widget.height);
}

import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';

/// 同一格要冒出很多列時，分幾格建：[begin] 之後那一格新建的列照建出來的先後
/// 編號，前 [first] 列馬上建，之後每格 [perFrame] 列（[LaterRow]）。全部擠在
/// 同一格，按下去會慢一拍才動。
///
/// 只在新的列一定還看不到時叫 [begin]：正在淡入、還全透明，在拉開的那一段
/// 下緣以下，或整塊藏著先備好。平常捲進來的列照舊馬上建。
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
    _wait(index);
  }

  Future<void> _wait(int index) async {
    await SchedulerBinding.instance.endOfFrame;
    if (!mounted) return;
    final frames = widget.batch._framesFor(index);
    for (var i = 1; i < frames; i++) {
      if (!mounted) return;
      await SchedulerBinding.instance.endOfFrame;
    }
    if (!mounted) return;
    setState(() => _ready = true);
  }

  @override
  Widget build(BuildContext context) =>
      _ready ? widget.child : SizedBox(height: widget.height);
}

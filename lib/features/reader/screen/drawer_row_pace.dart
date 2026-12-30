import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// 目錄面板打開一次，各份清單的列照什麼順序建：一格只建一兩列
/// （ADR 0037 策略一、二、四）。整頁的目錄和看不到的書籤、標註擠在同一格建，
/// 點下去會頓一下。
///
/// 1. 面板還在左邊外面時，先建目錄看得到的那幾列，一格 [visiblePerFrame]
///    列；都好了 [ready] 完成，面板才滑出來。
/// 2. 面板滑到位、停著（[rest]）時，建目錄看不到的列，再掛上一份份書籤、標註清單
///    （[marks]）、建它們的列，一格一列。滑出途中不建。
///
/// [ready] 之後才捲到的目錄列照平常直接建，不分格：拖捲動條時每一格都換一批，
/// 分格會整路空白。面板跟著手指出來時也不分格（[showNow]）。
class DrawerRowPace {
  DrawerRowPace({required this.visibleRows, required this._markLists}) {
    _schedule();
  }

  static const int visiblePerFrame = 2;

  /// 目錄現在看得到第幾列到第幾列（含）；沒有列時為 null。
  final ({int first, int last})? Function() visibleRows;

  final int _markLists;
  final Set<_PacedDrawerRowState> _waiting = {};
  final Completer<void> _ready = Completer();
  final ValueNotifier<int> _marks = ValueNotifier(0);
  final ValueNotifier<bool> _warming = ValueNotifier(false);
  bool _resting = false;
  bool _done = false;
  bool _scheduled = false;

  /// 目錄看得到的列都建好了，或這次打開作廢。
  Future<void> get ready => _ready.future;

  /// 可以掛上幾份書籤、標註清單，照分頁的順序。
  ValueListenable<int> get marks => _marks;

  /// 正在建書籤與標註的列：這段時間它們墊在目錄底下跟著畫，每一列的字在
  /// 建好的那一格就畫過，不留到切過去時整頁一起畫。
  ValueListenable<bool> get warming => _warming;

  /// 面板停著（[still]）才接著建看不到的；又動起來就先停下。
  void rest(bool still) {
    if (_done) return;
    _resting = still;
    _warming.value = still && _marks.value > 0;
    if (still) _schedule();
  }

  /// 面板跟著手指露出來了，等不到分格：目錄看得到的列現在一次建完。看不到
  /// 的列、書籤與標註照樣等面板停穩（[rest]）。
  void showNow() {
    if (_ready.isCompleted) return;
    _ready.complete();
    _buildAll(_visibleWaiting());
  }

  /// 不再分格：還沒建的下一格一次建完（還沒輪到就點了書籤或標註）。
  void finish() {
    if (_done) return;
    _done = true;
    _marks.value = _markLists;
    _warming.value = false;
    if (!_ready.isCompleted) _ready.complete();
    _buildAll(_waiting.toList());
  }

  void _buildAll(Iterable<_PacedDrawerRowState> rows) {
    for (final row in rows) {
      _waiting.remove(row);
      row._build();
    }
  }

  /// 目錄看得到、還沒建的列。
  List<_PacedDrawerRowState> _visibleWaiting() {
    final window = visibleRows();
    if (window == null) return [];
    return [
      for (final row in _waiting)
        if (row.widget.list == 0 &&
            row.widget.index >= window.first &&
            row.widget.index <= window.last)
          row,
    ];
  }

  /// 這次打開作廢（又打開一次，或面板拆掉）：沒建的不再建。
  void dispose() {
    _done = true;
    _waiting.clear();
    if (!_ready.isCompleted) _ready.complete();
    _marks.dispose();
    _warming.dispose();
  }

  void _schedule() {
    if (_scheduled || _done) return;
    _scheduled = true;
    SchedulerBinding.instance
      ..addPostFrameCallback(_next)
      ..ensureVisualUpdate();
  }

  void _next(Duration _) {
    _scheduled = false;
    if (_done) return;
    var next = _visibleWaiting();
    // 滑出之後還看得到沒建的，是剛捲到的。
    var count = _ready.isCompleted ? next.length : visiblePerFrame;
    if (next.isEmpty) {
      // 剛捲到目前這章時，那裡的列下一格才掛上。
      if (!_ready.isCompleted) {
        if (_awaitingLayout) {
          _awaitingLayout = false;
          _schedule();
          return;
        }
        _ready.complete();
      }
      if (!_resting) return;
      next = _waiting.toList();
      count = 1;
      if (next.isEmpty) {
        if (_marks.value < _markLists) {
          _marks.value++;
          _warming.value = true;
          _schedule();
        } else {
          _done = true;
          _warming.value = false;
        }
        return;
      }
    }
    _awaitingLayout = false;
    next.sort(
      (a, b) => a.widget.list != b.widget.list
          ? a.widget.list.compareTo(b.widget.list)
          : a.widget.index.compareTo(b.widget.index),
    );
    _buildAll(next.take(count));
    _schedule();
  }

  /// 第一格排好後才捲到目前這章，再下一格那裡的列才掛上。
  bool _awaitingLayout = true;
}

/// 目錄面板裡的一列：輪到才建 [builder]，之前留 [extent] 高的空白。
class PacedDrawerRow extends StatefulWidget {
  const PacedDrawerRow({
    super.key,
    required this.pace,
    required this.list,
    required this.index,
    required this.extent,
    required this.builder,
  });

  /// 沒給就直接建。
  final DrawerRowPace? pace;

  /// 第幾份清單：0 是目錄，書籤與標註接在後面。
  final int list;
  final int index;
  final double extent;
  final WidgetBuilder builder;

  @override
  State<PacedDrawerRow> createState() => _PacedDrawerRowState();
}

class _PacedDrawerRowState extends State<PacedDrawerRow> {
  bool _built = false;

  @override
  void initState() {
    super.initState();
    _join();
  }

  @override
  void didUpdateWidget(PacedDrawerRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.pace, widget.pace)) return;
    oldWidget.pace?._waiting.remove(this);
    _join();
  }

  void _join() {
    final pace = widget.pace;
    _built =
        pace == null ||
        pace._done ||
        (widget.list == 0 && pace._ready.isCompleted);
    if (_built) return;
    pace!
      .._waiting.add(this)
      .._schedule();
  }

  void _build() => setState(() => _built = true);

  @override
  void dispose() {
    widget.pace?._waiting.remove(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      _built ? widget.builder(context) : SizedBox(height: widget.extent);
}

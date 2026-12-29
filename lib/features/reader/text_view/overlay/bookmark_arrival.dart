import 'package:flutter/animation.dart';

import 'package:night_reader/features/reader/text_view/overlay/bookmark_marks.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';

/// 剛加或剛刪的書籤在正文旁的動靜：加的時候短線由中間往上下長出來，那一句
/// 亮一下再退掉，看得出留的是哪一句；刪掉（復原）時短線縮回去。
///
/// 每個書籤各走各的：前一個還在亮時再加一個，兩個都播完。本來就有的書籤
/// （打開書時讀出來的）、一次變了好幾個（同步、還原備份）和系統關閉動畫時
/// 直接到位。
final class BookmarkArrival {
  BookmarkArrival({
    required this._vsync,
    required this._onSettled,
    required List<ReaderMark>? marks,
  }) : _known = marks,
       _drawn = marks ?? const [];

  final TickerProvider _vsync;

  /// 有一個播完了：要畫的東西變了。
  final void Function() _onSettled;
  final Map<int, _Move> _moves = {};

  /// 目前有的書籤；還沒讀出來時是 null。
  List<ReaderMark>? _known;
  List<ReaderMark> _drawn;

  /// 要畫短線的書籤，含正在縮回去的。沒有變動時是同一份清單。
  List<ReaderMark> get drawn => _drawn;

  /// [id] 的短線長到幾成；沒在動的是 null。
  Animation<double>? growthOf(int id) => _moves[id]?.grown;

  /// 正在亮的那幾句。
  Iterable<({ReaderMark mark, Animation<double> glow})> get glowing => _moves
      .values
      .where((move) => move.arriving || move.glow.value > 0)
      .map((move) => (mark: move.mark, glow: move.glow));

  /// 書籤換成 [marks]；[still] 是系統關閉了動畫。
  void update(List<ReaderMark>? marks, {required bool still}) {
    final before = _known;
    _known = marks;
    final now = {
      for (final mark in marks ?? const <ReaderMark>[]) mark.id: mark,
    };
    final had = {
      for (final mark in before ?? const <ReaderMark>[]) mark.id: mark,
    };
    final changed = [
      for (final mark in now.values)
        if (!had.containsKey(mark.id)) mark,
      for (final mark in had.values)
        if (!now.containsKey(mark.id)) mark,
    ];
    if (still || before == null || marks == null || changed.length > 1) {
      _stopAll();
    } else {
      // 位置重算過（目錄讀出來了）的，還在動的跟著換。
      for (final move in _moves.values) {
        move.mark = now[move.mark.id] ?? move.mark;
      }
      if (changed.firstOrNull case final mark?) {
        _start(mark, arriving: now.containsKey(mark.id));
      }
    }
    _redraw();
  }

  void _start(ReaderMark mark, {required bool arriving}) {
    final interrupted = _moves.remove(mark.id);
    final grown = interrupted?.grown.value ?? (arriving ? 0.0 : 1.0);
    final glow = interrupted?.glow.value ?? 0.0;
    interrupted?.run.dispose();
    final run = AnimationController(
      vsync: _vsync,
      duration: arriving ? AppMotion.bookmarkArrive : AppMotion.menu,
    );
    final move = _moves[mark.id] = _Move(
      mark,
      run,
      arriving: arriving,
      grown: arriving
          ? Tween(
              begin: grown,
              end: 1.0,
            ).chain(CurveTween(curve: AppMotion.bookmarkGrowCurve)).animate(run)
          : Tween(
              begin: grown,
              end: 0.0,
            ).chain(CurveTween(curve: AppMotion.menuCurve)).animate(run),
      glow: arriving
          ? _Glow(run, from: glow)
          : Tween(
              begin: glow,
              end: 0.0,
            ).chain(CurveTween(curve: AppMotion.menuCurve)).animate(run),
    );
    run
      ..addStatusListener((status) {
        if (!status.isCompleted || !identical(_moves[mark.id], move)) return;
        _moves.remove(mark.id);
        _redraw();
        _onSettled();
        run.dispose();
      })
      ..forward();
  }

  void _redraw() {
    final known = _known ?? const <ReaderMark>[];
    final leaving = [
      for (final move in _moves.values)
        if (!move.arriving) move.mark,
    ];
    _drawn = leaving.isEmpty ? known : [...known, ...leaving];
  }

  void _stopAll() {
    for (final move in _moves.values) {
      move.run.dispose();
    }
    _moves.clear();
  }

  void dispose() => _stopAll();
}

final class _Move {
  _Move(
    this.mark,
    this.run, {
    required this.arriving,
    required this.grown,
    required this.glow,
  });

  ReaderMark mark;
  final AnimationController run;
  final bool arriving;
  final Animation<double> grown;
  final Animation<double> glow;
}

/// 先亮起來、再慢慢退到剛好 0；[from] 是接手前已經亮到幾成。
final class _Glow extends Animation<double>
    with AnimationWithParentMixin<double> {
  _Glow(this.parent, {required this.from});

  @override
  final Animation<double> parent;
  final double from;

  @override
  double get value {
    final lit = AppMotion.bookmarkGlowInCurve.transform(parent.value);
    final faded = AppMotion.bookmarkGlowOutCurve.transform(parent.value);
    return (from + (1 - from) * lit) * (1 - faded);
  }
}

import 'dart:ui' show lerpDouble;

import 'package:flutter/widgets.dart';

import 'package:night_reader/features/reader/features/tts/reader_tts_highlight.dart';
import 'package:night_reader/features/reader/text_view/core/text_view_types.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';

import 'mark_shape.dart';
import 'tts_highlight_overlay.dart';

/// 朗讀高亮與換句的動畫。
///
/// 念到相鄰的下一句（或跳上一句）時，底色順著文字流過去：前緣先走到新句的
/// 結尾，後緣跟著離開舊句。不相鄰的（跳到別處、換章、開始與結束朗讀）舊的
/// 淡出、新的淡入。動畫到一半又換句，從當下的位置與深淺接著走。系統關閉動畫
/// 時直接換。
final class TtsHighlightLayer extends StatefulWidget {
  const TtsHighlightLayer({
    super.key,
    required this.highlight,
    required this.linesOf,
    required this.scroll,
    required this.color,
  });

  final ReaderTtsHighlight? highlight;

  /// 每一句在 viewport 上的行框，照傳入的順序。
  final List<List<LineBox>> Function(List<ReaderTtsHighlight> sentences)
  linesOf;

  /// 正文的捲動；有高亮時跟著重建。
  final Listenable scroll;

  /// 鋪底色，已含使用者設定的深淺（不透明度）。
  final Color color;

  @override
  State<TtsHighlightLayer> createState() => _TtsHighlightLayerState();
}

/// 底色蓋住的一段：[MarkShape.between] 的單位。
typedef _Span = ({double tail, double head});

/// 一塊底色：[span] 蓋住 [path] 的哪一段、[opacity] 多深；[target] 是 [path]
/// 裡代表它的那一句。
typedef _Shape = ({
  List<ReaderTtsHighlight> path,
  _Span span,
  int target,
  double opacity,
});

class _TtsHighlightLayerState extends State<TtsHighlightLayer>
    with SingleTickerProviderStateMixin {
  /// 換句的動畫；停著時在 1。
  late final AnimationController _change = AnimationController(
    vsync: this,
    value: 1,
  )..addStatusListener(_onStatus);

  /// 底色經過的句子，照閱讀順序相鄰；停著時只有目前這句。
  List<ReaderTtsHighlight> _path = const [];
  _Span _from = _whole;
  _Span _to = _whole;

  /// 這次換句 [_path] 從多深開始；淡入從 0，接著流的從當下的深淺。
  double _appearFrom = 1;

  /// 正在淡出的底色：換句那一刻畫面上的樣子。
  List<_Shape> _leaving = const [];

  static const _Span _whole = (tail: 0, head: 1);

  @override
  void initState() {
    super.initState();
    if (_validOf(widget) case final current?) _path = [current];
  }

  @override
  void didUpdateWidget(TtsHighlightLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    final previous = _validOf(oldWidget);
    final next = _validOf(widget);
    if (previous == next) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _path = [?next];
      _change.value = 1;
      _settle();
      return;
    }
    final shapes = _shapes;
    final opacity = _opacity;
    final flows = next != null && _flowTo(next);
    if (flows) {
      shapes.removeLast();
      _appearFrom = opacity;
    } else {
      _path = [?next];
      _from = _to = _whole;
      _appearFrom = 0;
    }
    _leaving = shapes;
    _change
      ..duration = flows ? AppMotion.sentenceFlow : AppMotion.fade
      ..forward(from: 0);
  }

  @override
  void dispose() {
    _change.dispose();
    super.dispose();
  }

  static ReaderTtsHighlight? _validOf(TtsHighlightLayer layer) =>
      switch (layer.highlight) {
        final highlight? when highlight.isValid => highlight,
        _ => null,
      };

  /// 從目前的位置流到 [next]；和經過的句子都不相鄰時回傳 false。
  bool _flowTo(ReaderTtsHighlight next) {
    if (_path.isEmpty) return false;
    var span = _span;
    var path = _path;
    var target = path.indexOf(next);
    if (target < 0) {
      if (_follows(path.last, next)) {
        path = [...path, next];
        target = path.length - 1;
      } else if (_follows(next, path.first)) {
        path = [next, ...path];
        span = (tail: span.tail + 1, head: span.head + 1);
        target = 0;
      } else {
        return false;
      }
    }
    // 後緣已經離開的句子不再留著。
    final passed = span.tail.floor().clamp(0, target);
    _path = path.sublist(passed);
    _from = (tail: span.tail - passed, head: span.head - passed);
    target -= passed;
    _to = (tail: target.toDouble(), head: target + 1.0);
    return true;
  }

  /// [next] 緊接在 [sentence] 後面：句與句之間只隔空白與換行。
  static bool _follows(ReaderTtsHighlight sentence, ReaderTtsHighlight next) {
    final gap = next.sentenceStart - sentence.sentenceEnd;
    return next.chapterIndex == sentence.chapterIndex &&
        gap >= 0 &&
        gap <= _maxGap;
  }

  static const int _maxGap = 8;

  _Span get _span {
    final lead = AppMotion.sentenceFlowLead.transform(_change.value);
    final trail = AppMotion.sentenceFlowTrail.transform(_change.value);
    final forward = _to.head >= _from.head;
    return (
      tail: lerpDouble(_from.tail, _to.tail, forward ? trail : lead)!,
      head: lerpDouble(_from.head, _to.head, forward ? lead : trail)!,
    );
  }

  /// 這一刻畫面上的每一塊；正在念的在最後。
  List<_Shape> get _shapes => [
    for (final gone in _leaving)
      (
        path: gone.path,
        span: gone.span,
        target: gone.target,
        opacity: gone.opacity * (1 - _progress),
      ),
    if (_path.isNotEmpty)
      (path: _path, span: _span, target: _to.tail.toInt(), opacity: _opacity),
  ];

  double get _progress => AppMotion.fadeCurve.transform(_change.value);

  double get _opacity => lerpDouble(_appearFrom, 1, _progress)!;

  void _onStatus(AnimationStatus status) {
    if (status.isCompleted) setState(_settle);
  }

  void _settle() {
    _path = [?_validOf(widget)];
    _from = _to = _whole;
    _appearFrom = 1;
    _leaving = const [];
  }

  @override
  Widget build(BuildContext context) {
    if (_path.isEmpty && _leaving.isEmpty) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: Listenable.merge([widget.scroll, _change]),
      builder: (context, _) {
        final shapes = _shapes;
        final lines = widget.linesOf([
          for (final shape in shapes) ...shape.path,
        ]);
        var start = 0;
        return Stack(
          fit: StackFit.expand,
          children: [
            for (final (:path, :span, :target, :opacity) in shapes)
              _overlay(
                lines.sublist(start, start += path.length),
                span,
                target,
                opacity,
              ),
          ],
        );
      },
    );
  }

  Widget _overlay(
    List<List<LineBox>> sentences,
    _Span span,
    int target,
    double opacity,
  ) => TtsHighlightOverlay(
    sentence: sentences[target],
    rows: MarkShape.between(
      [for (final sentence in sentences) MarkShape.rowsOf(sentence)],
      tail: span.tail,
      head: span.head,
    ),
    color: widget.color.withValues(alpha: widget.color.a * opacity),
  );
}

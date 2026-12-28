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
/// 淡出、新的淡入。流到一半又換句就從當下的位置接著走。系統關閉動畫時直接
/// 換。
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

  /// 正在淡出的那一句；null 時這次換句是用流的。
  bool _fades = false;
  ReaderTtsHighlight? _leaving;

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
    if (previous == null || next == null || !_flowTo(next)) {
      _path = [?next];
      _from = _to = _whole;
      _fades = true;
      _leaving = previous;
    }
    _change
      ..duration = _fades ? AppMotion.fade : AppMotion.sentenceFlow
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
    _fades = false;
    _leaving = null;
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
    if (_fades) return _to;
    final lead = AppMotion.sentenceFlowLead.transform(_change.value);
    final trail = AppMotion.sentenceFlowTrail.transform(_change.value);
    final forward = _to.head >= _from.head;
    return (
      tail: lerpDouble(_from.tail, _to.tail, forward ? trail : lead)!,
      head: lerpDouble(_from.head, _to.head, forward ? lead : trail)!,
    );
  }

  void _onStatus(AnimationStatus status) {
    if (status.isCompleted) setState(_settle);
  }

  void _settle() {
    _path = [?_validOf(widget)];
    _from = _to = _whole;
    _fades = false;
    _leaving = null;
  }

  @override
  Widget build(BuildContext context) {
    if (_path.isEmpty && _leaving == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: Listenable.merge([widget.scroll, _change]),
      builder: (context, _) {
        final shown = AppMotion.fadeCurve.transform(_change.value);
        final leaving = _leaving;
        final lines = widget.linesOf([?leaving, ..._path]);
        final path = leaving == null ? lines : lines.sublist(1);
        final span = _span;
        return Stack(
          fit: StackFit.expand,
          children: [
            if (leaving != null)
              TtsHighlightOverlay(
                sentence: lines.first,
                rows: MarkShape.rowsOf(lines.first),
                color: _faded(1 - shown),
              ),
            if (path.isNotEmpty)
              TtsHighlightOverlay(
                sentence: path[_to.tail.toInt()],
                rows: MarkShape.between(
                  [for (final sentence in path) MarkShape.rowsOf(sentence)],
                  tail: span.tail,
                  head: span.head,
                ),
                color: _faded(_fades ? shown : 1),
              ),
          ],
        );
      },
    );
  }

  Color _faded(double opacity) =>
      widget.color.withValues(alpha: widget.color.a * opacity);
}

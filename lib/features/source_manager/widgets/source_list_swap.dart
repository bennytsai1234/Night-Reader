import 'dart:async';

import 'package:flutter/material.dart';
import 'package:night_reader/shared/widgets/skeleton/cover_reveal.dart';
import 'package:night_reader/shared/widgets/skeleton/painted_when.dart';

/// 換一種看法（搜尋、篩選、排序）時，新的清單先在舊的底下一幀建一列，畫面
/// 上的列都建好才整份換上去。整份在選下去的那一幀一起建的話，畫面要停好幾
/// 幀才有反應（ADR 0018、0037 策略一）。
///
/// [view] 沒變（開關一筆、刪除、拖動排序）時照舊直接更新畫面上這一份。
/// 新的那份還沒建好又換了看法，建到一半的作廢，只建最後要看的。
class SourceListSwap extends StatefulWidget {
  const SourceListSwap({super.key, required this.view, required this.builder});

  /// 現在是哪一種看法；照值比較。
  final Object view;

  /// 照現在的清單建。捲動用給的 controller：新的那份從畫面上捲到的位置開始。
  final Widget Function(BuildContext context, ScrollController controller)
  builder;

  @override
  State<SourceListSwap> createState() => _SourceListSwapState();
}

/// 一份清單。[reveal] 給一幀一列地排隊；一開始就在畫面上的那份沒有。
class _Layer {
  _Layer(this.view, {double offset = 0, this.reveal})
    : controller = ScrollController(initialScrollOffset: offset);

  final Object view;
  final CoverReveal? reveal;
  final ScrollController controller;
  final Key key = UniqueKey();
  late Widget child;
}

class _SourceListSwapState extends State<SourceListSwap> {
  late _Layer _shown = _build(_Layer(widget.view));

  /// 正在底下建的那一份。
  _Layer? _next;

  @override
  void didUpdateWidget(SourceListSwap oldWidget) {
    super.didUpdateWidget(oldWidget);
    final latest = _next ?? _shown;
    if (latest.view == widget.view) {
      _build(latest);
      return;
    }
    _retire(_next);
    final controller = _shown.controller;
    final reveal = CoverReveal(CoverWait.brief);
    final next = _next = _build(
      _Layer(
        widget.view,
        offset: controller.hasClients ? controller.offset : 0,
        reveal: reveal,
      ),
    );
    unawaited(
      reveal.settle().whenComplete(() {
        if (!mounted || !identical(_next, next)) return;
        setState(() {
          _retire(_shown);
          _shown = next;
          _next = null;
        });
      }),
    );
  }

  _Layer _build(_Layer layer) {
    final builder = widget.builder;
    final content = Builder(
      builder: (context) => builder(context, layer.controller),
    );
    final reveal = layer.reveal;
    layer.child = reveal == null
        ? content
        : CoverRevealScope(reveal: reveal, child: content);
    return layer;
  }

  /// 清單從畫面上拿掉之後才放掉它的 controller。
  void _retire(_Layer? layer) {
    if (layer == null) return;
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => layer.controller.dispose(),
    );
  }

  @override
  void dispose() {
    _shown.controller.dispose();
    _next?.controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      for (final layer in [?_next, _shown])
        IgnorePointer(
          key: layer.key,
          ignoring: !identical(layer, _shown),
          child: ExcludeSemantics(
            excluding: !identical(layer, _shown),
            child: PaintedWhen(
              shown: identical(layer, _shown),
              child: layer.child,
            ),
          ),
        ),
    ],
  );
}

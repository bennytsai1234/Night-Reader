import 'dart:async';

import 'package:flutter/material.dart';
import 'package:night_reader/shared/widgets/skeleton/cover_reveal.dart';
import 'package:night_reader/shared/widgets/skeleton/painted_when.dart';

/// 長清單換一種看法（搜尋、篩選、排序）時，新的清單先在舊的底下一幀建一列，畫面
/// 上的列都建好才整份換上去。整份在選下去的那一幀一起建的話，畫面要停好幾
/// 幀才有反應（ADR 0018、0037 策略一）。
///
/// 每一列自己包 [CoverRevealSlot]；清單進場時已經另外排隊的，包 [ListSwapSlot]。
/// [view] 沒變（開關一筆、刪除、拖動排序）時照舊直接更新畫面上這一份。
/// 新的那份還沒建好又換了看法，建到一半的作廢，只建最後要看的。
///
/// 只有停在頂端時這樣換。捲下去之後直接更新畫面上這一份：底下那份要從第一列
/// 一路排到捲到的地方，捲得越深換得越慢；結果變少時位置也要在同一幀停到新的
/// 底，不往回滑一段。
class ListSwap extends StatefulWidget {
  const ListSwap({
    super.key,
    required this.view,
    this.fromBlank = false,
    this.onSwapped,
    required this.builder,
  });

  /// 現在是哪一種看法；照值比較。
  final Object view;

  /// 第一份也先在底下排好：畫面動著時才掛上的清單（第一次切到的分頁）給
  /// true，排好前留白。平常第一份直接建，進場的排隊由頁面自己管。
  final bool fromBlank;

  /// 底下排好的那一份換上了。
  final VoidCallback? onSwapped;

  /// 照現在的清單建，捲動用給的 controller。
  final Widget Function(BuildContext context, ScrollController controller)
  builder;

  @override
  State<ListSwap> createState() => _ListSwapState();
}

/// 一份清單。[reveal] 給一幀一列地排隊；一開始就在畫面上的那份沒有。
class _Layer {
  _Layer(this.view, {this.reveal});

  Object view;
  final CoverReveal? reveal;
  final _LayerController controller = _LayerController();
  final Key key = UniqueKey();
  late Widget child;
}

/// 還沒有清單時的看法，和哪一種都不一樣。
class _Blank {
  const _Blank();
}

/// 一份清單自己的捲動。畫面上的那份同時掛在頁面的 [PrimaryScrollController]，
/// iOS 點狀態列照樣捲回頂端。
class _LayerController extends ScrollController {
  ScrollController? _primary;

  /// 換到 [value] 底下；null 是不掛。
  set primary(ScrollController? value) {
    if (identical(_primary, value)) return;
    for (final position in positions) {
      _primary?.detach(position);
      value?.attach(position);
    }
    _primary = value;
  }

  @override
  void attach(ScrollPosition position) {
    super.attach(position);
    _primary?.attach(position);
  }

  @override
  void detach(ScrollPosition position) {
    _primary?.detach(position);
    super.detach(position);
  }
}

class _ListSwapState extends State<ListSwap> {
  late _Layer _shown;

  /// 正在底下建的那一份。
  _Layer? _next;

  ScrollController? _primary;

  @override
  void initState() {
    super.initState();
    if (widget.fromBlank) {
      _shown = _Layer(const _Blank())..child = const SizedBox.shrink();
      _prepare();
    } else {
      _shown = _build(_Layer(widget.view));
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _primary = PrimaryScrollController.maybeOf(context);
    _shown.controller.primary = _primary;
  }

  @override
  void didUpdateWidget(ListSwap oldWidget) {
    super.didUpdateWidget(oldWidget);
    final latest = _next ?? _shown;
    if (latest.view == widget.view) {
      _build(latest);
      return;
    }
    if (_scrolled) {
      _update();
    } else {
      _prepare();
    }
  }

  /// 畫面上那份離開頂端了。
  bool get _scrolled {
    final controller = _shown.controller;
    return controller.hasClients && controller.offset > 0;
  }

  /// 不另外排，畫面上這一份直接換成現在的看法。
  void _update() {
    _retire(_next);
    _next = null;
    _build(_shown..view = widget.view);
  }

  /// 在底下排好現在的看法，排好就換上。
  void _prepare() {
    _retire(_next);
    final reveal = CoverReveal(CoverWait.brief);
    final next = _next = _build(_Layer(widget.view, reveal: reveal));
    unawaited(
      reveal.settle().whenComplete(() {
        if (!mounted || !identical(_next, next)) return;
        setState(() {
          // 排的時候捲下去了：留在捲到的地方，直接更新。
          if (_scrolled) return _update();
          _retire(_shown);
          _shown = next..controller.primary = _primary;
          _next = null;
        });
        widget.onSwapped?.call();
      }),
    );
  }

  _Layer _build(_Layer layer) {
    final builder = widget.builder;
    final content = Builder(
      builder: (context) => builder(context, layer.controller),
    );
    final reveal = layer.reveal;
    layer.child = _Paced(
      paced: reveal != null,
      child: reveal == null
          ? content
          : CoverRevealScope(reveal: reveal, child: content),
    );
    return layer;
  }

  /// 清單從畫面上拿掉之後才放掉它的 controller。
  void _retire(_Layer? layer) {
    if (layer == null) return;
    layer.controller.primary = null;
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

/// 這一份是不是先在底下一幀一列地建。
class _Paced extends InheritedWidget {
  const _Paced({required this.paced, required super.child});

  final bool paced;

  @override
  bool updateShouldNotify(_Paced oldWidget) => paced != oldWidget.paced;
}

/// 清單進場時已經逐列排隊的列（`GroupedListView`）：進場照原本的排，只有換
/// 看法時才在這裡排隊。
class ListSwapSlot extends StatelessWidget {
  const ListSwapSlot({
    super.key,
    required this.placeholderBuilder,
    required this.child,
  });

  /// 還沒輪到時佔位（[CoverRevealSlot.placeholderBuilder]）。
  final WidgetBuilder placeholderBuilder;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final paced =
        context.dependOnInheritedWidgetOfExactType<_Paced>()?.paced ?? false;
    return paced
        ? CoverRevealSlot(placeholderBuilder: placeholderBuilder, child: child)
        : child;
  }
}

import 'package:flutter/material.dart';

/// [AnimatedSwitcher] 淡換時的每一層，由下往上：正要淡出的與換上的。淡出的那一格
/// 沿用原本那個，不拆掉重建一份：新舊由 [place] 包同一種外層，帶同一個鍵。
///
/// 一次淡換還沒完就換回來（甲、乙、甲），同一個鍵會有兩層，只有最新的那層帶著
/// 鍵。淡出的不接新的觸控、不給讀屏念；手指正按著的當下取消，放開時不會按到
/// 已經換掉的那個。
List<Widget> fadeLayers(
  Widget? current,
  List<Widget> previous, {
  required Widget Function(Key? key, Widget child, {required bool gone}) place,
}) {
  final taken = <Key>{};
  Widget layer(Widget child, {required bool gone}) {
    final key = child.key;
    return place(
      key == null || taken.add(key) ? key : null,
      _FadeLayer(gone: gone, child: child),
      gone: gone,
    );
  }

  final front = current == null ? null : layer(current, gone: false);
  final back = [
    for (final child in previous.reversed) layer(child, gone: true),
  ];
  return [...back.reversed, ?front];
}

class _FadeLayer extends StatefulWidget {
  const _FadeLayer({required this.gone, required this.child});

  final bool gone;
  final Widget child;

  @override
  State<_FadeLayer> createState() => _FadeLayerState();
}

class _FadeLayerState extends State<_FadeLayer> {
  /// 按在上面的手指。
  final Set<int> _touches = {};

  /// 開始淡出時手指還按著就換一份：按到一半的手勢跟著原本那份拿掉。
  int _copy = 0;

  @override
  void didUpdateWidget(_FadeLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.gone && !oldWidget.gone && _touches.isNotEmpty) _copy++;
  }

  void _lift(PointerEvent event) => _touches.remove(event.pointer);

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: (event) => _touches.add(event.pointer),
    onPointerUp: _lift,
    onPointerCancel: _lift,
    child: IgnorePointer(
      ignoring: widget.gone,
      child: ExcludeSemantics(
        excluding: widget.gone,
        child: KeyedSubtree(key: ValueKey(_copy), child: widget.child),
      ),
    ),
  );
}

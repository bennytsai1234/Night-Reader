import 'package:flutter/widgets.dart';

/// 監聽 [listenable]，只有 [select] 選到的值變了才重建。
///
/// 和 provider 的 `Selector` 同一個作法，用在沒有 provider 的控制器上：
/// 字號、亮度、朗讀這類小訊號各自只讓用到它的那一塊重建（ADR 0029 做法 3）。
class ListenSelect<T> extends StatefulWidget {
  const ListenSelect({
    super.key,
    required this.listenable,
    required this.select,
    required this.builder,
    this.child,
  });

  final Listenable listenable;
  final T Function() select;
  final Widget Function(BuildContext context, T value, Widget? child) builder;

  /// 不隨 [listenable] 重建的固定子樹。
  final Widget? child;

  @override
  State<ListenSelect<T>> createState() => _ListenSelectState<T>();
}

class _ListenSelectState<T> extends State<ListenSelect<T>> {
  late T _value = widget.select();

  @override
  void initState() {
    super.initState();
    widget.listenable.addListener(_sync);
  }

  @override
  void didUpdateWidget(ListenSelect<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.listenable != widget.listenable) {
      oldWidget.listenable.removeListener(_sync);
      widget.listenable.addListener(_sync);
    }
    // 父層重建時選到的值可能跟著換（例如畫面寬度）；下一次 build 會用到。
    _value = widget.select();
  }

  @override
  void dispose() {
    widget.listenable.removeListener(_sync);
    super.dispose();
  }

  void _sync() {
    if (!mounted) return;
    final value = widget.select();
    if (value == _value) return;
    setState(() => _value = value);
  }

  @override
  Widget build(BuildContext context) =>
      widget.builder(context, _value, widget.child);
}

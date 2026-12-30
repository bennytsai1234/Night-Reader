import 'package:flutter/widgets.dart';

/// 照 [listenable] 目前的內容（[select]）畫；看不見時內容變了先不重建，
/// 露出來的那一格、畫出來之前才換成最新的。
///
/// 看不見是指被別的頁面整頁蓋住，或在別的分頁：Flutter 這時停掉底下的動畫
/// （[TickerMode]），返回、切分頁、往右拖返回一開始就恢復，同一格建完才畫，
/// 不會先看到舊的。對話框與底部面板遮不住整頁，照常馬上換。
class HeldWhileHidden<T> extends StatefulWidget {
  const HeldWhileHidden({
    super.key,
    required this.listenable,
    required this.select,
    required this.changed,
    this.canHold,
    required this.builder,
  });

  final Listenable listenable;
  final T Function() select;

  /// 畫面上的 [before] 和最新的 [after] 不一樣，要重建。
  final bool Function(T before, T after) changed;

  /// 這一次的變動看不見時能不能先記著；null 是都能。
  final bool Function(T before, T after)? canHold;
  final Widget Function(BuildContext context, T value) builder;

  @override
  State<HeldWhileHidden<T>> createState() => _HeldWhileHiddenState<T>();
}

class _HeldWhileHiddenState<T> extends State<HeldWhileHidden<T>> {
  late T _shown = widget.select();
  bool _visible = true;

  /// 內容沒變時沿用同一個元件，露出與蓋住都不重建。
  Widget? _child;

  @override
  void initState() {
    super.initState();
    widget.listenable.addListener(_onChanged);
  }

  @override
  void didUpdateWidget(HeldWhileHidden<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.listenable != widget.listenable) {
      oldWidget.listenable.removeListener(_onChanged);
      widget.listenable.addListener(_onChanged);
    }
    _shown = widget.select();
    _child = null;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visible = TickerMode.valuesOf(context).enabled;
    _refresh();
  }

  @override
  void dispose() {
    widget.listenable.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (_refresh()) setState(() {});
  }

  /// 換成最新的內容；沒變或先記著時回傳 false。
  bool _refresh() {
    final latest = widget.select();
    if (!widget.changed(_shown, latest)) return false;
    if (!_visible && (widget.canHold?.call(_shown, latest) ?? true)) {
      return false;
    }
    _shown = latest;
    _child = null;
    return true;
  }

  @override
  Widget build(BuildContext context) =>
      _child ??= Builder(builder: (context) => widget.builder(context, _shown));
}

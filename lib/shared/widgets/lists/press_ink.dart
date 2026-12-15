import 'package:flutter/material.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';

/// 點擊區：按下時在所在的 [Material] 上畫一層高亮，點了呼叫 [onTap]。
///
/// 清單按下只畫淡墨高亮。觸感由選取、開預覽等實際動作負責，長按不重複震動。
/// 不建立鍵盤焦點與滑鼠懸停元件，降低大量清單列的建立成本（ADR 0029）；
/// 讀屏走 [Semantics] 的點擊與長按動作。
class PressInk extends StatefulWidget {
  const PressInk({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.highlightColor,
    this.borderRadius,
    this.customBorder,
  });

  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  /// 按下的高亮；null 時用主題的 [ThemeData.highlightColor]（和 InkWell
  /// 一樣）。
  final Color? highlightColor;
  final BorderRadius? borderRadius;
  final ShapeBorder? customBorder;

  @override
  State<PressInk> createState() => _PressInkState();
}

class _PressInkState extends State<PressInk>
    with AutomaticKeepAliveClientMixin<PressInk> {
  InkHighlight? _highlight;

  bool get _enabled => widget.onTap != null || widget.onLongPress != null;

  /// 高亮還在（按著或正在淡出）時，清單捲動也不拆掉這一列。
  @override
  bool get wantKeepAlive => _highlight != null;

  void _setPressed(bool pressed) {
    final highlight = _highlight;
    if (pressed == (highlight != null && highlight.active)) return;
    if (!pressed) {
      highlight!.deactivate();
      return;
    }
    if (highlight != null) {
      highlight.activate();
      return;
    }
    final referenceBox = context.findRenderObject()! as RenderBox;
    _highlight = InkHighlight(
      controller: Material.of(context),
      referenceBox: referenceBox,
      color: widget.highlightColor ?? Theme.of(context).highlightColor,
      borderRadius: widget.borderRadius,
      customBorder: widget.customBorder,
      onRemoved: () {
        _highlight = null;
        updateKeepAlive();
      },
      textDirection: Directionality.of(context),
      fadeDuration: AppMotion.inkFade,
    );
    updateKeepAlive();
  }

  void _handleTap() {
    _setPressed(false);
    widget.onTap?.call();
  }

  /// 讀屏的點擊：照手指點的樣子閃一下高亮再點。
  void _simulateTap() {
    _setPressed(true);
    _handleTap();
  }

  @override
  void didUpdateWidget(PressInk oldWidget) {
    super.didUpdateWidget(oldWidget);
    final highlight = _highlight;
    if (highlight == null) return;
    highlight
      ..color = widget.highlightColor ?? Theme.of(context).highlightColor
      ..customBorder = widget.customBorder;
    if (!_enabled) _setPressed(false);
  }

  @override
  void deactivate() {
    _highlight?.dispose();
    _highlight = null;
    super.deactivate();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final enabled = _enabled;
    return Semantics(
      onTap: widget.onTap == null ? null : _simulateTap,
      onLongPress: widget.onLongPress,
      child: GestureDetector(
        onTapDown: enabled ? (_) => _setPressed(true) : null,
        onTap: enabled ? _handleTap : null,
        onTapCancel: enabled ? () => _setPressed(false) : null,
        onLongPress: widget.onLongPress,
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        child: widget.child,
      ),
    );
  }
}

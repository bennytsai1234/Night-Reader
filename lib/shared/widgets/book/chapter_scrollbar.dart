import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/core/chinese/ui_language.dart';

/// 長目錄的快速捲軸（取法 Telegram Android 的 fast scroller）：清單捲動時
/// 右緣浮出一顆細長的拖曳鈕，停下一會兒後淡出；按住拖動時依位置跳到對應的
/// 章節，左邊浮出那一章的名稱。目錄不到幾個畫面長時不出現。
///
/// 只聽 [child] 最外層的捲動；位置一律以章節序號換算（目錄前面還有其他
/// 內容時，拖到最上面就是第一章）。清單自己回報現在在哪一列（[position]），
/// 和 [onJumpTo] 跳過去的是同一條線，所以按住不動清單不會動；拖曳鈕平時照
/// 清單的位置畫，按下去那一刻也重讀，不沿用上次記下的值。
class ChapterScrollbar extends StatefulWidget {
  const ChapterScrollbar({
    super.key,
    required this.itemCount,
    required this.position,
    required this.onJumpTo,
    required this.labelFor,
    required this.child,
    this.padding = EdgeInsets.zero,
    this.opening = 0,
  });

  final int itemCount;

  /// 清單現在的位置；目錄還沒排出來時為 null。
  final ChapterScrollPosition? Function() position;

  /// 把第 [index] 列捲到 [position] 量的那條線上；捲不到（最後一頁）時停在底。
  final ValueChanged<int> onJumpTo;
  final String Function(int index) labelFor;
  final Widget child;

  /// 拖曳軌道上下讓出的距離（玻璃頁首、底部浮動鈕、系統手勢列）。
  final EdgeInsets padding;

  /// 第幾次打開（收著又再打開的面板）：換了的那一格，拖曳鈕直接是現在的
  /// 顏色，不從收起前的顏色漸變過來。捲動位置與拖動不受影響。
  final int opening;

  @override
  State<ChapterScrollbar> createState() => _ChapterScrollbarState();
}

/// 清單的位置，以列計：[row] 是停在對齊線上的那一列（含捲進的小數），
/// [end] 是捲到底時對齊線上的那一列。對齊線就是 [ChapterScrollbar.onJumpTo]
/// 把列放上去的地方。
typedef ChapterScrollPosition = ({double row, double end});

class _ChapterScrollbarState extends State<ChapterScrollbar>
    with SingleTickerProviderStateMixin {
  /// 清單至少這麼多個畫面長才出現；更短的目錄直接滑就到了。
  static const double _minScreens = 4;

  /// 停止捲動後多久淡出，同 Telegram Android。
  static const Duration _hideDelay = Duration(milliseconds: 1500);
  static const double _thumbHeight = 44;
  static const double _thumbWidth = 6;
  static const double _touchWidth = 32;

  bool _long = false;
  bool _visible = false;
  bool _dragging = false;

  /// 拖曳時手指在軌道上的位置（0 頂、1 底）；章名泡泡也照它放。
  double _fraction = 0;

  /// 清單捲了或手指拖了：拖曳鈕重畫一次。
  final _Repaint _moved = _Repaint();
  int _dragIndex = 0;
  Timer? _hideTimer;

  /// 章名泡泡是玻璃，不淡：按下時從靠拖曳鈕的那一側由 0 長大，放開時縮
  /// 回去（ADR 0022），時長與曲線同跳出的玻璃選單（`showGlassMenu`）。
  late final AnimationController _bubble =
      AnimationController(
        vsync: this,
        duration: AppMotion.menu,
        reverseDuration: AppMotion.glassMenuExit,
      )..addStatusListener((status) {
        // 縮完才拿掉泡泡。
        if (status == AnimationStatus.dismissed && mounted) setState(() {});
      });
  late final Animation<double> _bubbleScale = CurvedAnimation(
    parent: _bubble,
    curve: AppMotion.menuCurve,
    reverseCurve: AppMotion.exitReverseCurve,
  );

  /// 目錄換了（檢查更新拿掉了後面的章）時，按著或收回中的泡泡還照舊的
  /// 序號取章名：夾進新目錄；目錄空了就收掉捲軸。
  @override
  void didUpdateWidget(ChapterScrollbar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.itemCount == oldWidget.itemCount) return;
    if (widget.itemCount <= 1) {
      _hideTimer?.cancel();
      _long = false;
      _visible = false;
      _dragging = false;
      _dragIndex = 0;
      _bubble.value = 0;
      return;
    }
    _dragIndex = _dragIndex.clamp(0, widget.itemCount - 1);
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _bubble.dispose();
    _moved.dispose();
    super.dispose();
  }

  void _showBubble(bool shown) {
    if (MediaQuery.disableAnimationsOf(context)) {
      _bubble.value = shown ? 1 : 0;
    } else if (shown) {
      _bubble.forward();
    } else {
      _bubble.reverse();
    }
  }

  /// 拖曳鈕照清單現在的位置該在軌道的哪裡。
  double _fractionOf(ChapterScrollPosition? position) {
    if (position == null || position.end <= 0) return 0;
    return (position.row / position.end).clamp(0.0, 1.0);
  }

  /// 拖曳鈕畫在哪：拖曳中跟手指，平時照清單現在的位置。
  double _thumbFraction() =>
      _dragging ? _fraction : _fractionOf(widget.position());

  /// 這次拖曳的最後一列：按下時讀一次，拖動中清單跳來跳去也不變。
  double _dragEnd = 0;

  /// 軌道上的 [fraction] 對到第幾列；拖到底就是最後一頁。
  int _indexAt(double fraction) {
    final index = fraction >= 1
        ? _dragEnd.ceil()
        : (fraction * _dragEnd).round();
    return index.clamp(0, widget.itemCount - 1);
  }

  bool _handleScroll(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    final metrics = notification.metrics;
    final long =
        widget.itemCount > 1 &&
        metrics.maxScrollExtent > metrics.viewportDimension * _minScreens;
    if (long != _long) setState(() => _long = long);
    if (!long || _dragging) return false;
    if (notification is ScrollUpdateNotification) {
      if (!_visible) setState(() => _visible = true);
      _moved.notify();
      _scheduleHide();
    }
    return false;
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(_hideDelay, () {
      if (mounted && !_dragging) setState(() => _visible = false);
    });
  }

  void _dragTo(double fraction) {
    final clamped = fraction.clamp(0.0, 1.0).toDouble();
    final index = _indexAt(clamped);
    setState(() {
      _fraction = clamped;
      _dragIndex = index;
    });
    _moved.notify();
    widget.onJumpTo(index);
  }

  @override
  Widget build(BuildContext context) {
    return NotificationListener<ScrollNotification>(
      onNotification: _handleScroll,
      child: Stack(
        children: [
          widget.child,
          if (_long)
            Positioned(
              top: widget.padding.top,
              bottom: widget.padding.bottom,
              right: 0,
              left: 0,
              child: IgnorePointer(
                ignoring: !_visible,
                child: AnimatedOpacity(
                  opacity: _visible ? 1 : 0,
                  duration: AppMotion.fade,
                  curve: AppMotion.fadeCurve,
                  child: LayoutBuilder(builder: _buildThumb),
                ),
              ),
            ),
          // 章名泡泡是玻璃，放在淡入的拖曳鈕外面（ADR 0022）：拖曳鈕還在淡入
          // 時就開始拖，泡泡也不會到淡入結束才突然糊上。
          if (_long && (_dragging || !_bubble.isDismissed))
            Positioned(
              key: const ValueKey('bubble'),
              top: widget.padding.top,
              bottom: widget.padding.bottom,
              right: 0,
              left: 0,
              child: IgnorePointer(child: LayoutBuilder(builder: _buildBubble)),
            ),
        ],
      ),
    );
  }

  Widget _buildBubble(BuildContext context, BoxConstraints constraints) {
    final scheme = Theme.of(context).colorScheme;
    final travel = math.max(0.0, constraints.maxHeight - _thumbHeight);
    final top = travel * _fraction;
    return Stack(
      children: [
        Positioned(
          top: top + (_thumbHeight - AppGlass.buttonSize) / 2,
          right: _touchWidth + AppSpacing.xs,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: math.min(260, constraints.maxWidth * 0.7),
            ),
            child: ScaleTransition(
              scale: _bubbleScale,
              alignment: Alignment.centerRight,
              child: SizedBox(
                height: AppGlass.buttonSize,
                child: GlassSurface(
                  borderRadius: AppRadius.pillShape,
                  grouped: false,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.lg,
                    ),
                    child: Center(
                      widthFactor: 1,
                      // 泡泡只在按住捲軸時出現、不接觸控，拖不動：章名放不下
                      // 照舊加「…」。
                      // 章名是書的資料，照閱讀偏好的繁簡轉換（ADR 0066）。
                      child: UiText(
                        widget.labelFor(_dragIndex),
                        translate: false,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyles.uiMd.copyWith(
                          color: scheme.onSurface,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildThumb(BuildContext context, BoxConstraints constraints) {
    final scheme = Theme.of(context).colorScheme;
    final travel = math.max(0.0, constraints.maxHeight - _thumbHeight);
    return _ThumbTrack(
      fraction: _thumbFraction,
      repaint: _moved,
      child: SizedBox(
        width: _touchWidth,
        height: _thumbHeight,
        child: Semantics(
          label: UiLanguageText.convert(context, '快速捲動目錄'),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onVerticalDragStart: (_) {
              _hideTimer?.cancel();
              // 從清單現在真正的位置接手，不沿用上一次記下的。
              final position = widget.position();
              _dragEnd = position?.end ?? (widget.itemCount - 1).toDouble();
              setState(() {
                _dragging = true;
                _fraction = _fractionOf(position);
                _dragIndex = _indexAt(_fraction);
              });
              _moved.notify();
              _showBubble(true);
            },
            onVerticalDragUpdate: (details) {
              if (travel <= 0) return;
              _dragTo(_fraction + details.delta.dy / travel);
            },
            onVerticalDragEnd: (_) => _endDrag(),
            onVerticalDragCancel: _endDrag,
            child: Center(
              child: AnimatedContainer(
                key: ValueKey(widget.opening),
                duration: AppMotion.menu,
                curve: AppMotion.menuCurve,
                width: _dragging ? _thumbWidth + 2 : _thumbWidth,
                height: _thumbHeight,
                decoration: BoxDecoration(
                  color: _dragging
                      ? scheme.primary
                      : scheme.onSurfaceVariant.withValues(alpha: 0.5),
                  borderRadius: AppRadius.pillShape,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _endDrag() {
    if (!_dragging) return;
    setState(() => _dragging = false);
    _moved.notify();
    _showBubble(false);
    _scheduleHide();
  }
}

class _Repaint extends ChangeNotifier {
  void notify() => notifyListeners();
}

/// 拖曳鈕的軌道：鈕靠右，畫在 [fraction] 的高度。位置在畫的時候才讀：捲動
/// 通知比清單排版早，清單排版時自己修正的位置（例如估計列高後的修正）也
/// 要等排完才知道，畫的時候讀到的就是這一幀清單真正的位置。
class _ThumbTrack extends SingleChildRenderObjectWidget {
  const _ThumbTrack({
    required this.fraction,
    required this.repaint,
    required Widget super.child,
  });

  final double Function() fraction;
  final Listenable repaint;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderThumbTrack(fraction, repaint);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderThumbTrack renderObject,
  ) {
    renderObject
      ..fraction = fraction
      ..repaint = repaint;
  }
}

class _RenderThumbTrack extends RenderProxyBox {
  _RenderThumbTrack(this._fraction, this._repaint);

  double Function() _fraction;
  set fraction(double Function() value) {
    if (value == _fraction) return;
    _fraction = value;
    markNeedsPaint();
  }

  Listenable _repaint;
  set repaint(Listenable value) {
    if (value == _repaint) return;
    if (attached) _repaint.removeListener(_moved);
    _repaint = value;
    if (attached) _repaint.addListener(_moved);
  }

  /// 鈕上次畫在哪；點擊與無障礙的位置照這個。
  Offset _childOffset = Offset.zero;

  void _moved() {
    markNeedsPaint();
    markNeedsSemanticsUpdate();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _repaint.addListener(_moved);
  }

  @override
  void detach() {
    _repaint.removeListener(_moved);
    super.detach();
  }

  @override
  void performLayout() {
    size = constraints.biggest;
    child?.layout(constraints.loosen(), parentUsesSize: true);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final child = this.child;
    if (child == null) return;
    final travel = math.max(0.0, size.height - child.size.height);
    _childOffset = Offset(
      size.width - child.size.width,
      travel * _fraction().clamp(0.0, 1.0),
    );
    context.paintChild(child, offset + _childOffset);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    final child = this.child;
    if (child == null) return false;
    return result.addWithPaintOffset(
      offset: _childOffset,
      position: position,
      hitTest: (result, transformed) =>
          child.hitTest(result, position: transformed),
    );
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    transform.translateByDouble(_childOffset.dx, _childOffset.dy, 0, 1);
  }
}

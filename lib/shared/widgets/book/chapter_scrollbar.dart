import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/glass/glass_menu.dart';
import 'package:night_reader/core/chinese/ui_language.dart';

/// 長目錄的快速捲軸（取法 Telegram Android 的 fast scroller）：清單捲動時
/// 右緣浮出一顆細長的拖曳鈕，停下一會兒後淡出；按住拖動時依位置跳到對應的
/// 章節，左邊浮出那一章的名稱。目錄不到幾個畫面長時不出現。
///
/// 只聽 [child] 最外層的捲動；位置一律以章節序號換算（目錄前面還有其他
/// 內容時，拖到最上面就是第一章）。
class ChapterScrollbar extends StatefulWidget {
  const ChapterScrollbar({
    super.key,
    required this.itemCount,
    required this.visibleRange,
    required this.onJumpTo,
    required this.labelFor,
    required this.child,
    this.padding = EdgeInsets.zero,
  });

  final int itemCount;

  /// 目前畫面上第一列與最後一列的序號；目錄還沒出現在畫面上時為 null。
  final (int, int)? Function() visibleRange;

  /// 把第 [index] 列捲到畫面上緣（頁首下方）。
  final ValueChanged<int> onJumpTo;
  final String Function(int index) labelFor;
  final Widget child;

  /// 拖曳軌道上下讓出的距離（玻璃頁首、底部浮動鈕、系統手勢列）。
  final EdgeInsets padding;

  @override
  State<ChapterScrollbar> createState() => _ChapterScrollbarState();
}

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

  /// 拖曳鈕在軌道上的位置（0 頂、1 底）。
  double _fraction = 0;
  int _dragIndex = 0;
  Timer? _hideTimer;

  /// 章名泡泡是玻璃，不淡：按下時從靠拖曳鈕的那一側由 0 長大，放開時縮
  /// 回去（ADR 0022），時長與曲線同跳出的玻璃選單（`showGlassMenu`）。
  late final AnimationController _bubble =
      AnimationController(
        vsync: this,
        duration: AppMotion.menu,
        reverseDuration: glassMenuExitDuration,
      )..addStatusListener((status) {
        // 縮完才拿掉泡泡。
        if (status == AnimationStatus.dismissed && mounted) setState(() {});
      });
  late final Animation<double> _bubbleScale = CurvedAnimation(
    parent: _bubble,
    curve: AppMotion.springCurve,
    reverseCurve: Curves.easeInCubic.flipped,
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

  int get _span {
    final range = widget.visibleRange();
    if (range == null) return 1;
    return math.max(1, range.$2 - range.$1 + 1);
  }

  /// 拖到底時停在最後一頁：最上面那一列是倒數第 [_span] 列。
  int get _lastTopIndex => math.max(0, widget.itemCount - _span);

  /// 這一幀畫完要不要再照畫面上的列對一次拖曳鈕的位置。
  bool _followScheduled = false;

  /// 拖曳鈕在軌道上該在的位置，照畫面上第一列算。
  double get _currentFraction {
    final first = widget.visibleRange()?.$1 ?? 0;
    final last = _lastTopIndex;
    return last <= 0 ? 0 : (first / last).clamp(0.0, 1.0);
  }

  /// 捲動通知在清單照新位置排好之前送出，讀到的還是捲動前畫面上的列：
  /// 一般捲動差一幀看不出來，一次跳很遠（定位目前閱讀章節）時拖曳鈕會
  /// 停在舊位置。這一幀排好後再對一次，有差才更新。
  void _followVisibleRange() {
    if (_followScheduled) return;
    _followScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _followScheduled = false;
      if (!mounted || !_long || _dragging) return;
      final fraction = _currentFraction;
      if (fraction != _fraction) setState(() => _fraction = fraction);
    });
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
      setState(() {
        _visible = true;
        _fraction = _currentFraction;
      });
      _followVisibleRange();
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
    final index = (clamped * _lastTopIndex).round();
    setState(() {
      _fraction = clamped;
      _dragIndex = index;
    });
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
                      // 照舊加「…」（docs/design/components.md「過長文字」）。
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
    final top = travel * _fraction;
    return Stack(
      children: [
        Positioned(
          top: top,
          right: 0,
          width: _touchWidth,
          height: _thumbHeight,
          child: Semantics(
            label: UiLanguageText.convert(context, '快速捲動目錄'),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onVerticalDragStart: (_) {
                _hideTimer?.cancel();
                setState(() {
                  _dragging = true;
                  _dragIndex = (_fraction * _lastTopIndex).round();
                });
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
      ],
    );
  }

  void _endDrag() {
    if (!_dragging) return;
    setState(() => _dragging = false);
    _showBubble(false);
    _scheduleHide();
  }
}

import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:night_reader/core/input/native_touch.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';

import '../../theme/app_chrome.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_style.dart';
import '../../theme/app_text_styles.dart';
import '../../theme/app_tokens.dart';
import '../../theme/context_ext.dart';
import '../hit_slop.dart';
import '../skeleton/grouped_list_skeleton.dart';
import '../skeleton/skeleton.dart';
import 'lens_motion.dart';

import 'package:night_reader/shared/widgets/text/drag_overflow_text.dart';

/// [GlassSegmented] 的單一分段。
@immutable
class GlassSegment<T> {
  const GlassSegment(this.value, this.label, {this.icon, this.enabled = true});

  final T value;
  final String label;
  final IconData? icon;

  /// 停用的分段灰掉、點了或拖到上面都不選（ADR 0059）。
  final bool enabled;
}

/// Telegram 式分段控制：膠囊軌道上滑動的選取塊。
///
/// 單選，取代 Material [SegmentedButton] 的單選用法。[selected] 不在
/// [segments] 中時（例如舊版寫入的非選項值）不顯示選取塊，也不選取任何分段。
/// 點擊分段切換；按住選取塊會微微浮起、可左右拖動，放開時照手指的速度停到
/// 分段上。選取塊的動作和切換島同一套（[LensMotion]）。
///
/// 為受控元件：只透過 [onChanged] 回報，選取塊最終位置以 [selected] 為準。
class GlassSegmented<T> extends StatefulWidget implements GroupedSkeletonItem {
  /// Telegram 分段控制的軌道高度，載入形狀與實際控制共用。
  static const double trackHeight = 36;

  /// 軌道實際多高：字放大到放不進 [trackHeight] 時跟著長高。放在固定高度的
  /// 地方時照這個高度留位置。
  static double trackHeightOf(BuildContext context) => math.max(
    trackHeight,
    AppTextStyles.lineHeightOf(context, AppTextStyles.uiSm) + _kThumbInset * 2,
  );

  /// 每一段的字在 [width] 寬的軌道裡都排得完（選中那段的粗體也算）。
  static bool fits<T>(
    BuildContext context,
    List<GlassSegment<T>> segments, {
    required double width,
    required bool dense,
  }) =>
      _widestSegment(context, segments, (_) => true, dense: dense) <=
      (width - _kThumbInset * 2) / segments.length;

  /// 不撐滿時整條軌道照字排出來的寬。每段都照選中的粗體量，換選項不會讓
  /// 呼叫端的排法跟著換。
  double naturalWidth(BuildContext context) =>
      segments.length *
          _widestSegment(context, segments, (_) => true, dense: dense) +
      _kThumbInset * 2;

  /// 同一條控件改成撐滿可用寬度。
  GlassSegmented<T> expanded() => GlassSegmented<T>(
    key: key,
    segments: segments,
    selected: selected,
    onChanged: onChanged,
    onReselected: onReselected,
    dense: dense,
  );

  /// [width] 寬的軌道分 [count] 段時，一段多寬。
  static double segmentWidth(double width, int count) =>
      (width - _kThumbInset * 2) / count;

  /// 另一列單獨一格時，連軌道內距一起算，讓選取塊對齊這一列的第一格。
  static double singleTrackWidth(double width, int count) =>
      segmentWidth(width, count) + _kThumbInset * 2;

  /// 骨架整條軌道畫一塊膠囊：撐滿時和 [width] 一樣寬；不撐滿時和 build
  /// 一樣，每段照最寬的標籤（含左右留白）等寬。
  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) {
    final trackWidth = expand
        ? width
        : segments.length *
                  _widestSegment(
                    context,
                    segments,
                    (index) => segments[index].value == selected,
                    dense: dense,
                  ) +
              _kThumbInset * 2;
    final trackHeight = trackHeightOf(context);
    return GroupedItemShape(
      trackHeight,
      width: expand ? null : trackWidth,
      marks: [
        SkeletonShape(
          Rect.fromLTWH(0, 0, trackWidth, trackHeight),
          radius: AppRadius.pillShape,
        ),
      ],
    );
  }

  const GlassSegmented({
    super.key,
    required this.segments,
    required this.selected,
    required this.onChanged,
    this.expand = true,
    this.dense = false,
    this.onReselected,
  }) : assert(segments.length > 0);

  final List<GlassSegment<T>> segments;
  final T selected;
  final ValueChanged<T> onChanged;

  /// 點了目前選中的那一段；呼叫端要知道「選回目前的設定」時給（例如暈開
  /// 中取消記下的那一次，[ThemeRevealScope.run]）。
  final ValueChanged<T>? onReselected;

  /// true 時撐滿可用寬度；false 時以最寬標籤決定等寬分段的寬度。
  final bool expand;

  /// 分段多、每段很窄時（例如朗讀定時的七個選項）縮小標籤左右留白，兩個字的
  /// 標籤才不會被截成「關…」。
  final bool dense;

  @override
  State<GlassSegmented<T>> createState() => _GlassSegmentedState<T>();
}

/// 選取塊內縮（Telegram 36pt 膠囊、2pt 內縮）。
const double _kThumbInset = 2.0;

class _GlassSegmentedState<T> extends State<GlassSegmented<T>>
    with SingleTickerProviderStateMixin {
  /// 選取塊的位置與形變，位置以分段索引為單位（可為小數）。
  late final LensMotion _lens = LensMotion(
    at: (_selectedIndex ?? 0).toDouble(),
    flexibility: AppMotion.lensSmallFlex,
  );
  late final Ticker _ticker;
  Duration _tickedAt = Duration.zero;

  /// 手指把選取塊拖到第幾段（可以超出兩端）；null 表示沒有在拖動。
  double? _drag;

  /// 拖動中選取塊在哪一段：這一段的字用粗體，放開前就能看出會落在哪裡。
  int? _dragCell;

  int? get _selectedIndex {
    final index = widget.segments.indexWhere((s) => s.value == widget.selected);
    return index < 0 ? null : index;
  }

  bool get _isStill => MediaQuery.disableAnimationsOf(context);

  /// 從右到左排版時第一段在右邊。
  bool get _mirrored => Directionality.of(context) == TextDirection.rtl;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_onTick);
  }

  @override
  void didUpdateWidget(GlassSegmented<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    final index = _selectedIndex;
    if (index == null) return;
    if (oldWidget.segments.every((s) => s.value != oldWidget.selected)) {
      // 從「無選取」變成有選取：選取塊直接出現在目標位置，不從舊位置滑入。
      _lens.place(index.toDouble());
    } else {
      _slideTo(index);
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    _lens.dispose();
    super.dispose();
  }

  void _wake() {
    if (_ticker.isActive) return;
    _tickedAt = Duration.zero;
    _ticker.start();
  }

  void _onTick(Duration elapsed) {
    final passed = elapsed - _tickedAt;
    _tickedAt = elapsed;
    if (passed <= Duration.zero) return;
    _lens.extent = _segmentWidth();
    final resting = _lens.tick(
      passed.inMicroseconds / Duration.microsecondsPerSecond,
    );
    if (resting) _ticker.stop();
  }

  /// 選取塊滑到第 [index] 段；拖動中不動。
  void _slideTo(int index, {double? velocity}) {
    if (_drag != null) return;
    if (_isStill) {
      if (_lens.position != index) _lens.place(index.toDouble());
    } else if (_lens.target != index || velocity != null) {
      _lens.moveTo(index.toDouble(), velocity: velocity);
      _wake();
    }
  }

  /// 放手後停到第 [index] 段，快到了才落下（[LensMotion.landAt]）。
  void _landAt(int index, {double? velocity}) {
    if (_isStill) {
      _slideTo(index);
      return;
    }
    _lens.landAt(index.toDouble(), velocity: velocity);
    _wake();
  }

  void _lift(bool lifted) {
    if (_isStill) return;
    _lens.lifted = lifted;
    _wake();
  }

  double _segmentWidth() {
    final width = (context.size?.width ?? 0) - _kThumbInset * 2;
    return width / widget.segments.length;
  }

  int _indexAt(double dx) {
    final segment = _segmentWidth();
    if (segment <= 0) return 0;
    final last = widget.segments.length - 1;
    final index = ((dx - _kThumbInset) / segment).floor().clamp(0, last);
    return _mirrored ? last - index : index;
  }

  void _select(int index) {
    final segment = widget.segments[index];
    final value = segment.value;
    if (segment.enabled && value != widget.selected) {
      AppHaptics.select();
      widget.onChanged(value);
    } else if (segment.enabled) {
      widget.onReselected?.call(value);
    }
    // 呼叫端沒有採用新值時，選取塊回到 [selected] 的位置。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final current = _selectedIndex;
      if (current != null && _drag == null) _landAt(current);
    });
  }

  /// 按在選取塊上就浮起，準備拖。
  void _onTapDown(TapDownDetails details) {
    if (_indexAt(details.localPosition.dx) == _selectedIndex) _lift(true);
  }

  void _onTapCancel() {
    if (_drag == null) _lift(false);
  }

  void _onDragStart(DragStartDetails details) {
    final index = _selectedIndex;
    // 只有從選取塊上開始的拖動才移動選取塊。
    if (index == null || _indexAt(details.localPosition.dx) != index) return;
    _lens.moveTo(_lens.position, velocity: 0);
    _lift(true);
    _drag = _lens.position;
    setState(() => _dragCell = index);
  }

  void _onDragUpdate(DragUpdateDetails details) {
    final drag = _drag;
    final segment = _segmentWidth();
    if (drag == null || segment <= 0) return;
    final moved = _mirrored ? -details.delta.dx : details.delta.dx;
    final wanted = drag + moved / segment;
    _drag = wanted;
    final at = wanted.clamp(0.0, widget.segments.length - 1.0);
    if (_isStill) {
      _lens.place(at);
    } else {
      _lens
        ..extent = segment
        ..track(at, pull: (wanted - at) * segment);
      _wake();
    }
    final cell = LensMotion.cellAt(at, from: _dragCell!);
    if (cell != _dragCell) setState(() => _dragCell = cell);
  }

  void _onDragEnd(DragEndDetails details) {
    if (_drag == null) return;
    final segment = _segmentWidth();
    final speed = TouchRelease.velocityOr(details.velocity).pixelsPerSecond.dx;
    final velocity = segment > 0 ? (_mirrored ? -speed : speed) / segment : 0.0;
    final target = LensMotion.landing(
      _lens.target,
      velocity,
      count: widget.segments.length,
    );
    _stopDragging();
    _landAt(target, velocity: velocity);
    _select(target);
  }

  void _onDragCancel() {
    if (_drag == null) return;
    _stopDragging();
    final index = _selectedIndex;
    if (index != null) _landAt(index);
  }

  void _stopDragging() {
    _drag = null;
    setState(() => _dragCell = null);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final chrome = AppChrome.of(context);
    final isLight = theme.brightness == Brightness.light;
    final track = Color.alphaBlend(
      chrome.pressedHighlight,
      chrome.groupedSurface,
    );
    final thumb = isLight
        ? StylePalette.of(context).selectedPill ?? chrome.groupedSurface
        : Color.alphaBlend(
            scheme.onSurface.withValues(alpha: 0.14),
            chrome.groupedSurface,
          );
    final selectedIndex = _selectedIndex;
    final emphasized = _dragCell ?? selectedIndex;

    Widget rowOf({required bool dense, double? shrinkFrom}) => Row(
      children: [
        for (var i = 0; i < widget.segments.length; i++)
          Expanded(
            child: _SegmentLabel(
              segment: widget.segments[i],
              selected: i == selectedIndex,
              emphasized: i == emphasized,
              dense: dense,
              shrinkFrom: shrinkFrom,
              color: widget.segments[i].enabled
                  ? scheme.onSurface
                  : context.disabledForeground,
              onTap: () => _select(i),
            ),
          ),
      ],
    );
    final Widget row;
    if (widget.expand) {
      row = LayoutBuilder(
        builder: (context, box) {
          final segments = widget.segments;
          final room = box.maxWidth / segments.length;
          double widest({required bool dense}) =>
              _widestSegment(context, segments, (_) => true, dense: dense);
          // 字放大到放不下時先收左右留白，還放不下才整排一起縮，每一段的字都
          // 看得完、一樣大。
          final dense = widget.dense || widest(dense: false) > room;
          final padding = _SegmentLabel._padding(dense: dense) * 2;
          final text = widest(dense: dense) - padding;
          return rowOf(
            dense: dense,
            shrinkFrom: text <= room - padding ? null : text,
          );
        },
      );
    } else {
      // 非撐滿模式的段寬照文字原寬計算，避免 IntrinsicWidth 向
      // DragOverflowText 的 LayoutBuilder 要求無法提供的 intrinsic 尺寸。
      final widest = _widestSegment(
        context,
        widget.segments,
        (index) => index == emphasized,
        dense: widget.dense,
      );
      final naturalWidth = widest * widget.segments.length;
      final content = rowOf(dense: widget.dense);
      row = LayoutBuilder(
        builder: (context, constraints) => SizedBox(
          width: constraints.hasBoundedWidth
              ? math.min(naturalWidth, constraints.maxWidth)
              : naturalWidth,
          child: content,
        ),
      );
    }

    // 軌道高 36，可點的範圍上下各補到 44。
    return HitSlop.toMinSize(
      const Size(0, AppGlass.buttonSize),
      child: _buildTrack(context, row, selectedIndex, track, thumb),
    );
  }

  Widget _buildTrack(
    BuildContext context,
    Widget row,
    int? selectedIndex,
    Color track,
    Color thumb,
  ) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      // 語意由各分段提供，外層不再暴露一個整體的點擊動作。
      excludeFromSemantics: true,
      // 以按下位置判斷是否從選取塊開始拖動，並讓選取塊跟上觸控斜率內的位移。
      dragStartBehavior: DragStartBehavior.down,
      onTapDown: _onTapDown,
      onTapCancel: _onTapCancel,
      onTapUp: (details) {
        // 點別段時選取塊也浮起來滑過去，和拖過去一樣。
        final index = _indexAt(details.localPosition.dx);
        if (widget.segments[index].enabled) _lift(true);
        _select(index);
      },
      onHorizontalDragStart: _onDragStart,
      onHorizontalDragUpdate: _onDragUpdate,
      onHorizontalDragEnd: _onDragEnd,
      onHorizontalDragCancel: _onDragCancel,
      child: SizedBox(
        height: GlassSegmented.trackHeightOf(context),
        child: CustomPaint(
          painter: _TrackPainter(
            lens: _lens,
            count: widget.segments.length,
            visible: selectedIndex != null,
            mirrored: _mirrored,
            trackColor: track,
            thumbColor: thumb,
          ),
          child: Padding(
            padding: const EdgeInsets.all(_kThumbInset),
            child: row,
          ),
        ),
      ),
    );
  }
}

/// 最寬的那個標籤的寬度（含左右留白），[emphasized] 是第幾段要用粗體。
double _widestSegment<T>(
  BuildContext context,
  List<GlassSegment<T>> segments,
  bool Function(int index) emphasized, {
  required bool dense,
}) => segments.indexed
    .map(
      (entry) => _SegmentLabel.widthOf(
        context,
        entry.$2,
        emphasized: emphasized(entry.$1),
        dense: dense,
      ),
    )
    .reduce(math.max);

class _SegmentLabel extends StatelessWidget {
  const _SegmentLabel({
    required this.segment,
    required this.selected,
    required this.emphasized,
    required this.dense,
    this.shrinkFrom,
    required this.color,
    required this.onTap,
  });

  final GlassSegment<Object?> segment;
  final bool selected;
  final bool emphasized;
  final bool dense;

  /// 整排最寬的標籤（不含留白）放不下時的寬度：每一段都從這個寬度縮到放得
  /// 下，縮出來的字一樣大。null 是放得下。
  final double? shrinkFrom;
  final Color color;
  final VoidCallback onTap;

  static TextStyle _style({required bool emphasized}) => AppTextStyles.uiSm
      .copyWith(fontWeight: emphasized ? FontWeight.w600 : FontWeight.w500);

  static double _padding({required bool dense}) =>
      dense ? AppSpacing.xs : AppSpacing.md;

  static const double _iconSize = 16;

  /// 一段不被壓縮時的寬：標籤（與圖示）加左右留白。
  static double widthOf(
    BuildContext context,
    GlassSegment<Object?> segment, {
    required bool emphasized,
    required bool dense,
  }) {
    final text = GroupedItemShape.textSize(
      context,
      segment.label,
      style: _style(emphasized: emphasized),
      maxWidth: double.infinity,
      maxLines: 1,
    ).width;
    final icon = segment.icon == null ? 0 : _iconSize + AppSpacing.xs;
    return text + icon + _padding(dense: dense) * 2;
  }

  @override
  Widget build(BuildContext context) {
    final style = _style(emphasized: emphasized).copyWith(color: color);
    final text = DragOverflowText(
      child: UiText(
        segment.label,
        maxLines: 1,
        textAlign: TextAlign.center,
        style: style,
      ),
    );
    final icon = segment.icon;
    final label = icon == null
        ? text
        : Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: _iconSize, color: color),
              const SizedBox(width: AppSpacing.xs),
              Flexible(child: text),
            ],
          );
    return Semantics(
      button: true,
      enabled: segment.enabled,
      selected: selected,
      inMutuallyExclusiveGroup: true,
      onTap: segment.enabled ? onTap : null,
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: _padding(dense: dense)),
        child: Center(
          child: switch (shrinkFrom) {
            null => label,
            final width => FittedBox(
              fit: BoxFit.scaleDown,
              child: SizedBox(
                width: width,
                child: Center(heightFactor: 1, child: label),
              ),
            ),
          },
        ),
      ),
    );
  }
}

/// 畫膠囊軌道與選取塊；選取塊跟著 [lens] 重繪，不重建子樹。
class _TrackPainter extends CustomPainter {
  _TrackPainter({
    required this.lens,
    required this.count,
    required this.visible,
    required this.mirrored,
    required this.trackColor,
    required this.thumbColor,
  }) : super(repaint: lens);

  final LensMotion lens;
  final int count;
  final bool visible;
  final bool mirrored;
  final Color trackColor;
  final Color thumbColor;

  @override
  void paint(Canvas canvas, Size size) {
    final trackRadius = Radius.circular(size.height / 2);
    canvas.drawRRect(
      RRect.fromRectAndRadius(Offset.zero & size, trackRadius),
      Paint()..color = trackColor,
    );
    if (!visible || count == 0) return;
    final rect = (lens..extent = (size.width - _kThumbInset * 2) / count)
        .rectIn(
          size,
          inset: _kThumbInset,
          rise: AppMotion.lensSmallLift,
          mirrored: mirrored,
        );
    canvas.drawRRect(
      AppRadius.pillShape.toRRect(rect),
      Paint()..color = thumbColor,
    );
  }

  @override
  bool shouldRepaint(_TrackPainter oldDelegate) =>
      oldDelegate.lens != lens ||
      oldDelegate.count != count ||
      oldDelegate.visible != visible ||
      oldDelegate.mirrored != mirrored ||
      oldDelegate.trackColor != trackColor ||
      oldDelegate.thumbColor != thumbColor;
}

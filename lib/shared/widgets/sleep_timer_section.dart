import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:night_reader/core/playback/sleep_timer.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/glass/glass_segmented.dart';
import 'package:night_reader/shared/widgets/hit_slop.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';
import 'package:night_reader/shared/widgets/lists/number_stepper_row.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';

/// 定時關閉的選項與倒數，朗讀面板與有聲書播放器共用。倒數不靠定時器逐秒
/// 通知，這裡自己每秒重讀剩餘時間，只重建這一小塊。
class SleepTimerSection extends StatefulWidget implements GroupedSkeletonItem {
  const SleepTimerSection({super.key, required this.timer});

  final SleepTimer timer;

  static const valueWidthSample = '${SleepTimer.maxCustomMinutes} 分鐘';
  static final _presets = [
    for (final option in SleepTimerOption.values)
      if (option != SleepTimerOption.custom) GlassSegment(option, option.label),
  ];

  void _useCustom() {
    if (timer.option != SleepTimerOption.custom) {
      unawaited(timer.choose(SleepTimerOption.custom));
    }
  }

  NumberStepperRow _minutes(double width) => NumberStepperRow(
    label: '分鐘',
    value: timer.customMinutes.toDouble(),
    min: SleepTimer.minCustomMinutes.toDouble(),
    max: SleepTimer.maxCustomMinutes.toDouble(),
    step: 1,
    unit: '分鐘',
    valueWidthSample: valueWidthSample,
    leading: _CustomTimerLabel(
      timer: timer,
      onTap: _useCustom,
      optionWidth: math.max(
        AppGlass.buttonSize,
        GlassSegmented.singleTrackWidth(width, _presets.length),
      ),
    ),
    onReselected: _useCustom,
    onChanged: (value) {
      // 設定值會同步更新兩個播放器，接著選用才會從新分鐘數倒數。
      unawaited(timer.setCustomMinutes(value.round()));
      _useCustom();
    },
  );

  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) {
    final track = GlassSegmented.trackHeightOf(context);
    final minutes = _minutes(width).skeletonShape(context, width: width);
    return GroupedItemShape(
      track + minutes.height,
      marks: [
        SkeletonShape(
          Rect.fromLTWH(0, 0, width, track),
          radius: AppRadius.pillShape,
        ),
        ...minutes.marksAt(Offset(0, track)),
      ],
    );
  }

  @override
  State<SleepTimerSection> createState() => _SleepTimerSectionState();
}

class _SleepTimerSectionState extends State<SleepTimerSection> {
  late final Timer _ticker;

  @override
  void initState() {
    super.initState();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (widget.timer.remaining != null) setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.timer,
    builder: (context, _) => HitSlop(
      // 固定選項下面緊接著自訂那一列，補到 44 的都從上面來。
      inflate: const EdgeInsets.only(
        top: AppGlass.buttonSize - GlassSegmented.trackHeight,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          GlassSegmented<SleepTimerOption>(
            dense: true,
            segments: SleepTimerSection._presets,
            selected: widget.timer.option,
            onChanged: (option) => unawaited(widget.timer.choose(option)),
          ),
          LayoutBuilder(builder: (_, box) => widget._minutes(box.maxWidth)),
        ],
      ),
    ),
  );
}

/// 自訂與第一個固定選項對齊。倒數只佔這一列的剩餘寬度。
class _CustomTimerLabel extends StatelessWidget implements GroupedSkeletonItem {
  const _CustomTimerLabel({
    required this.timer,
    required this.onTap,
    required this.optionWidth,
  });

  final SleepTimer timer;
  final VoidCallback onTap;
  final double optionWidth;

  static double _heightOf(BuildContext context) =>
      math.max(AppGlass.buttonSize, GlassSegmented.trackHeightOf(context));

  static const _style = AppTextStyles.labelSm;

  String? get _status {
    final remaining = timer.remaining;
    if (remaining == null) return null;
    final seconds = (remaining.inMilliseconds + 999) ~/ 1000;
    final mm = (seconds ~/ 60).toString().padLeft(2, '0');
    final ss = (seconds % 60).toString().padLeft(2, '0');
    return '$mm:$ss';
  }

  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) {
    final w = math.min(optionWidth, width);
    final track = GlassSegmented.trackHeightOf(context);
    final rowHeight = _heightOf(context);
    final status = _status;
    final text = status == null || width <= w
        ? null
        : GroupedItemShape.text(
            context,
            status,
            style: _style,
            width: width - w,
            maxLines: 1,
          );
    return GroupedItemShape(
      rowHeight,
      marks: [
        SkeletonShape(
          Rect.fromLTWH(0, (rowHeight - track) / 2, w, track),
          radius: AppRadius.pillShape,
        ),
        if (text != null)
          ...text.marksAt(
            Offset(
              (width + w - text.width!) / 2,
              (rowHeight - text.height) / 2,
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    height: _heightOf(context),
    child: LayoutBuilder(
      builder: (context, box) => Row(
        children: [
          // 撐滿列高，比 44 矮的那一段上下才補得到點擊範圍。
          SizedBox(
            width: math.min(optionWidth, box.maxWidth),
            height: _heightOf(context),
            child: Center(
              child: GlassSegmented<bool>(
                dense: true,
                segments: const [GlassSegment(true, '自訂')],
                selected: timer.option == SleepTimerOption.custom,
                onChanged: (_) => onTap(),
              ),
            ),
          ),
          if (_status case final status?)
            Expanded(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: UiText(
                  status,
                  semanticsLabel: '$status 後暫停',
                  style: _style.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
        ],
      ),
    ),
  );
}

/// 定時鍵（閱讀選單的定時朗讀、有聲書播放器的定時）：倒數中以 [accent] 顯示
/// 剩餘分鐘（無條件進位），沒有在倒數時是計時器圖示。倒數不逐秒通知，這裡
/// 只在顯示的分鐘數要變的那一刻重建。
class SleepTimerButton extends StatefulWidget {
  const SleepTimerButton({
    super.key,
    required this.timer,
    required this.tooltip,
    required this.tint,
    required this.color,
    required this.accent,
    required this.accentMuted,
    required this.onPressed,
    this.onLongPress,
    this.longPressLabel,
  });

  final SleepTimer timer;
  final String tooltip;
  final Color tint;
  final Color color;
  final Color accent;

  /// 倒數中疊在玻璃底色上的淡主色。
  final Color accentMuted;
  final VoidCallback onPressed;
  final VoidCallback? onLongPress;

  /// 長按做的事的名稱，見 [GlassIconButton.longPressLabel]。
  final String? longPressLabel;

  @override
  State<SleepTimerButton> createState() => _SleepTimerButtonState();
}

class _SleepTimerButtonState extends State<SleepTimerButton> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    widget.timer.addListener(_refresh);
    _scheduleTick();
  }

  @override
  void didUpdateWidget(SleepTimerButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.timer == widget.timer) return;
    oldWidget.timer.removeListener(_refresh);
    widget.timer.addListener(_refresh);
    _scheduleTick();
  }

  @override
  void dispose() {
    widget.timer.removeListener(_refresh);
    _tick?.cancel();
    super.dispose();
  }

  void _refresh() {
    if (!mounted) return;
    setState(() {});
    _scheduleTick();
  }

  /// 排到剩餘時間跨過下一個整分鐘的那一刻。
  void _scheduleTick() {
    _tick?.cancel();
    _tick = null;
    final remaining = widget.timer.remaining;
    if (remaining == null || remaining == Duration.zero) return;
    final intoMinute =
        remaining.inMicroseconds % Duration.microsecondsPerMinute;
    _tick = Timer(
      Duration(
        microseconds: intoMinute == 0
            ? Duration.microsecondsPerMinute
            : intoMinute,
      ),
      _refresh,
    );
  }

  @override
  Widget build(BuildContext context) {
    final remaining = widget.timer.remaining;
    final label = remaining != null ? '${_ceilMinutes(remaining)}分' : null;
    return GlassIconButton(
      icon: Icons.timer_outlined,
      label: label,
      tooltip: widget.tooltip,
      tint: label != null
          ? Color.alphaBlend(widget.accentMuted, widget.tint)
          : widget.tint,
      color: label != null ? widget.accent : widget.color,
      onPressed: widget.onPressed,
      onLongPress: widget.onLongPress,
      longPressLabel: widget.longPressLabel,
    );
  }

  static int _ceilMinutes(Duration remaining) {
    final minutes =
        (remaining.inMicroseconds + Duration.microsecondsPerMinute - 1) ~/
        Duration.microsecondsPerMinute;
    return minutes < 1 ? 1 : minutes;
  }
}

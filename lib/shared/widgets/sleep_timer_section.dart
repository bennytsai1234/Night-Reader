import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:night_reader/core/playback/sleep_timer.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/glass/glass_segmented.dart';
import 'package:night_reader/shared/widgets/hit_slop.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';
import 'package:night_reader/shared/widgets/lists/grouped_section.dart';
import 'package:night_reader/shared/widgets/lists/number_stepper_row.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';

/// 定時關閉的選項與倒數，朗讀面板與有聲書播放器共用。逐秒只更新剩餘時間。
class SleepTimerSection extends StatelessWidget implements GroupedSkeletonItem {
  const SleepTimerSection({super.key, required this.timer});

  final SleepTimer timer;

  /// 面板裡放定時的那張卡片。最後一列的控件四周自己留了點擊範圍，底下只
  /// 補到「自訂」離卡片下緣和第一排離上緣一樣遠。
  static GroupedSection card(SleepTimer timer) => GroupedSection(
    children: [
      GroupedContent(
        padding: EdgeInsets.fromLTRB(
          AppGrouped.rowPadding,
          AppGrouped.rowPadding,
          AppGrouped.rowPadding,
          AppGrouped.rowPadding -
              NumberStepperRow.insetOf(_CustomTimerLabel._pillHeight),
        ),
        child: SleepTimerSection(timer: timer),
      ),
    ],
  );

  static const valueWidthSample = '${SleepTimer.maxCustomMinutes} 分鐘';
  static final _presets = [
    for (final option in SleepTimerOption.values)
      if (option != SleepTimerOption.custom) GlassSegment(option, option.label),
  ];

  /// 兩排之間；每排上下各補到 44 的點擊範圍剛好相接，不互相搶。
  static double _runGapOf(BuildContext context) => math.max(
    AppSpacing.sm,
    AppGlass.buttonSize - GlassSegmented.trackHeightOf(context),
  );

  /// 第一排往上補的點擊範圍。一排放得下時，往下只到「自訂」那一列的內距
  /// （再下去被那一列的控件蓋住），不足 44 的由上面補。
  static double _topSlopOf(BuildContext context) => math.max(
    0,
    AppGlass.buttonSize -
        GlassSegmented.trackHeightOf(context) -
        NumberStepperRow.insetOf(AppGlass.buttonSize),
  );

  /// 分兩排時，第二排和「自訂」那一列之間另外留的空：那一列的加減鈕往上占到
  /// 列的內距，第二排往下補的點擊範圍才不會被它蓋掉。
  static double _minutesGapOf(BuildContext context) => math.max(
    0,
    _runGapOf(context) / 2 - NumberStepperRow.insetOf(AppGlass.buttonSize),
  );

  /// 一排放不下（字放大），或一段窄到按不準（不足 44）時分成兩排，每一段
  /// 一樣寬。
  static List<List<GlassSegment<SleepTimerOption>>> _runs(
    BuildContext context,
    double width,
  ) =>
      GlassSegmented.fits(context, _presets, width: width, dense: true) &&
          GlassSegmented.segmentWidth(width, _presets.length) >=
              AppGlass.buttonSize
      ? [_presets]
      : [
          _presets.sublist(0, _presets.length ~/ 2),
          _presets.sublist(_presets.length ~/ 2),
        ];

  void _useCustom() {
    if (timer.option != SleepTimerOption.custom) {
      unawaited(timer.choose(SleepTimerOption.custom));
    }
  }

  /// [columns] 是固定選項一排幾段：「自訂」和第一段一樣寬。[countdown] 是
  /// 倒數放不放在「自訂」右邊：選項分兩排時「自訂」跟著變寬，留給倒數的空間
  /// 不夠，倒數改在最下面自己一行。
  NumberStepperRow _minutes(
    double width,
    int columns, {
    required bool countdown,
  }) => NumberStepperRow(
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
      countdown: countdown,
      optionWidth: math.max(
        AppGlass.buttonSize,
        GlassSegmented.singleTrackWidth(width, columns),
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
    final gap = _runGapOf(context);
    final runs = _runs(context, width);
    final minutes = _minutes(
      width,
      runs.first.length,
      countdown: runs.length == 1,
    ).skeletonShape(context, width: width);
    final top = runs.length == 1
        ? track
        : track * runs.length +
              gap * (runs.length - 1) +
              _minutesGapOf(context);
    final status = runs.length == 1 ? null : _statusOf(timer.remaining);
    final below = status == null
        ? null
        : GroupedItemShape.text(
            context,
            status,
            style: _statusStyle,
            width: width,
            maxLines: 1,
          );
    return GroupedItemShape(
      top + minutes.height + (below?.height ?? 0),
      marks: [
        for (var i = 0; i < runs.length; i++)
          SkeletonShape(
            Rect.fromLTWH(0, (track + gap) * i, width, track),
            radius: AppRadius.pillShape,
          ),
        ...minutes.marksAt(Offset(0, top)),
        if (below != null)
          ...below.marksAt(
            Offset((width - below.width!) / 2, top + minutes.height),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: timer,
    builder: (context, _) => HitSlop(
      inflate: EdgeInsets.only(top: _topSlopOf(context)),
      child: LayoutBuilder(
        builder: (context, box) {
          final runs = _runs(context, box.maxWidth);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final (index, run) in runs.indexed) ...[
                if (index > 0) SizedBox(height: _runGapOf(context)),
                GlassSegmented<SleepTimerOption>(
                  dense: true,
                  segments: run,
                  selected: timer.option,
                  onChanged: (option) => unawaited(timer.choose(option)),
                ),
              ],
              if (runs.length > 1) SizedBox(height: _minutesGapOf(context)),
              _minutes(
                box.maxWidth,
                runs.first.length,
                countdown: runs.length == 1,
              ),
              if (runs.length > 1 && timer.remaining != null)
                _CountdownText(timer: timer),
            ],
          );
        },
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
    required this.countdown,
  });

  final SleepTimer timer;
  final VoidCallback onTap;
  final double optionWidth;

  /// 右邊放不放倒數。
  final bool countdown;

  /// 「自訂」膠囊和同一列的步進鈕、數值膠囊一樣高；字放大到放不下時才跟著
  /// 長高（上下是軌道的內距）。
  static const double _pillHeight = 32;
  static double _pillHeightOf(BuildContext context) => math.max(
    _pillHeight,
    AppTextStyles.lineHeightOf(context, AppTextStyles.uiSm) + AppSpacing.xs,
  );

  static double _heightOf(BuildContext context) =>
      math.max(AppGlass.buttonSize, GlassSegmented.trackHeightOf(context));

  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) {
    final w = math.min(optionWidth, width);
    final track = _pillHeightOf(context);
    final rowHeight = _heightOf(context);
    final status = countdown ? _statusOf(timer.remaining) : null;
    final text = status == null || width <= w
        ? null
        : GroupedItemShape.text(
            context,
            status,
            style: _statusStyle,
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
          // 撐滿列高，比 44 矮的那一段上下才補得到點擊範圍：用內距收到膠囊的
          // 高度，內距收得到點擊。
          SizedBox(
            width: math.min(optionWidth, box.maxWidth),
            height: _heightOf(context),
            child: Padding(
              padding: EdgeInsets.symmetric(
                vertical: (_heightOf(context) - _pillHeightOf(context)) / 2,
              ),
              child: GlassSegmented<bool>(
                dense: true,
                segments: const [GlassSegment(true, '自訂')],
                selected: timer.option == SleepTimerOption.custom,
                onChanged: (_) => onTap(),
              ),
            ),
          ),
          if (countdown && timer.remaining != null)
            Expanded(child: _CountdownText(timer: timer)),
        ],
      ),
    ),
  );
}

const _statusStyle = AppTextStyles.labelSm;

String? _statusOf(Duration? remaining) {
  if (remaining == null) return null;
  final seconds = _unitsLeft(remaining, const Duration(seconds: 1));
  final mm = (seconds ~/ 60).toString().padLeft(2, '0');
  final ss = (seconds % 60).toString().padLeft(2, '0');
  return '$mm:$ss';
}

/// 倒數的分秒，置中，放不下時縮小。
class _CountdownText extends StatelessWidget {
  const _CountdownText({required this.timer});

  final SleepTimer timer;

  @override
  Widget build(BuildContext context) => _Countdown(
    timer: timer,
    unit: const Duration(seconds: 1),
    builder: (context, remaining) {
      final status = _statusOf(remaining);
      if (status == null) return const SizedBox.shrink();
      return FittedBox(
        fit: BoxFit.scaleDown,
        child: UiText(
          status,
          semanticsLabel: '$status 後暫停',
          style: _statusStyle.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      );
    },
  );
}

/// 定時鍵（閱讀選單的定時朗讀、有聲書播放器的定時）：倒數中以 [accent] 顯示
/// 剩餘分鐘（無條件進位），沒有在倒數時是計時器圖示。倒數不逐秒通知，這裡
/// 只在顯示的分鐘數要變的那一刻重建。
class SleepTimerButton extends StatelessWidget {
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
  Widget build(BuildContext context) => _Countdown(
    timer: timer,
    unit: const Duration(minutes: 1),
    builder: _button,
  );

  Widget _button(BuildContext context, Duration? remaining) {
    final label = remaining != null ? '${_ceilMinutes(remaining)}分' : null;
    return GlassIconButton(
      icon: Icons.timer_outlined,
      label: label,
      tooltip: tooltip,
      tint: label != null ? Color.alphaBlend(accentMuted, tint) : tint,
      color: label != null ? accent : color,
      onPressed: onPressed,
      onLongPress: onLongPress,
      longPressLabel: longPressLabel,
    );
  }

  static int _ceilMinutes(Duration remaining) {
    final minutes = _unitsLeft(remaining, const Duration(minutes: 1));
    return minutes < 1 ? 1 : minutes;
  }
}

int _unitsLeft(Duration remaining, Duration unit) =>
    (remaining.inMicroseconds + unit.inMicroseconds - 1) ~/ unit.inMicroseconds;

/// 面板顯示秒、按鈕顯示分。只在看得到而且數字會變時排下一次更新；
/// 隱藏只停顯示，播放的定時仍由 [SleepTimer] 負責。
class _Countdown extends StatefulWidget {
  const _Countdown({
    required this.timer,
    required this.unit,
    required this.builder,
  });

  final SleepTimer timer;
  final Duration unit;
  final Widget Function(BuildContext, Duration?) builder;

  @override
  State<_Countdown> createState() => _CountdownState();
}

class _CountdownState extends State<_Countdown> with WidgetsBindingObserver {
  Timer? _tick;
  ValueListenable<TickerModeData>? _mode;
  int? _shown;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.timer.addListener(_refresh);
    _bindVisibility();
  }

  // 選單滑入滑出只改排程，數字沒有變就不重建按鈕。
  void _bindVisibility() {
    _mode = TickerMode.getValuesNotifier(context)..addListener(_refresh);
    _scheduleTick();
  }

  @override
  void activate() {
    super.activate();
    _bindVisibility();
  }

  @override
  void deactivate() {
    _mode?.removeListener(_refresh);
    _mode = null;
    _tick?.cancel();
    super.deactivate();
  }

  @override
  void didUpdateWidget(_Countdown oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.timer != widget.timer) {
      oldWidget.timer.removeListener(_refresh);
      widget.timer.addListener(_refresh);
      _scheduleTick();
    } else if (oldWidget.unit != widget.unit) {
      _scheduleTick();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => _refresh();

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.timer.removeListener(_refresh);
    _tick?.cancel();
    super.dispose();
  }

  bool get _visible {
    final state = WidgetsBinding.instance.lifecycleState;
    return (_mode?.value.enabled ?? false) &&
        (state == null || state == AppLifecycleState.resumed);
  }

  int? _units(Duration? remaining) =>
      remaining == null ? null : _unitsLeft(remaining, widget.unit);

  void _refresh() {
    if (!mounted) return;
    if (_visible && _units(widget.timer.remaining) != _shown) setState(() {});
    _scheduleTick();
  }

  void _scheduleTick() {
    _tick?.cancel();
    _tick = null;
    if (!_visible || !widget.timer.isCountingDown) return;
    final remaining = widget.timer.remaining;
    if (remaining == null || remaining == Duration.zero) return;
    final unit = widget.unit.inMicroseconds;
    final fraction = remaining.inMicroseconds % unit;
    final micros = fraction == 0 ? unit : fraction;
    // Timer 只精準到毫秒，向上取整才不會在數字還沒跳之前一直排零毫秒。
    _tick = Timer(Duration(milliseconds: (micros + 999) ~/ 1000), _refresh);
  }

  @override
  Widget build(BuildContext context) {
    final remaining = widget.timer.remaining;
    _shown = _units(remaining);
    return widget.builder(context, remaining);
  }
}

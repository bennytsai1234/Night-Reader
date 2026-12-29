import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// 照播放位置重建，但只在看得出差別時：進度走過一格（全長分成 [steps] 格），
/// 或 [seconds] 時秒數變了。引擎每 0.2–0.5 秒回報一次位置，一集幾十分鐘時
/// 大多移不到一個像素，每次都重畫只是多耗電（底下的玻璃要跟著重新模糊）。
///
/// [everyReport] 時每次回報都重建：有人要拿確切的位置，不只是看。
class PlaybackSteps extends StatefulWidget {
  const PlaybackSteps({
    super.key,
    required this.position,
    required this.total,
    required this.steps,
    this.seconds = false,
    this.everyReport = false,
    required this.builder,
  });

  final ValueListenable<Duration> position;
  final Duration? total;
  final int steps;
  final bool seconds;
  final bool everyReport;
  final Widget Function(BuildContext context, Duration at) builder;

  @override
  State<PlaybackSteps> createState() => _PlaybackStepsState();
}

class _PlaybackStepsState extends State<PlaybackSteps> {
  late (int, int) _shown = _step;

  (int, int) get _step {
    final at = widget.position.value;
    final total = widget.total?.inMilliseconds ?? 0;
    return (
      total <= 0 ? 0 : at.inMilliseconds * widget.steps ~/ total,
      widget.seconds ? at.inSeconds : 0,
    );
  }

  @override
  void initState() {
    super.initState();
    widget.position.addListener(_sync);
  }

  @override
  void didUpdateWidget(PlaybackSteps oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.position, widget.position)) return;
    oldWidget.position.removeListener(_sync);
    widget.position.addListener(_sync);
  }

  @override
  void dispose() {
    widget.position.removeListener(_sync);
    super.dispose();
  }

  void _sync() {
    if (widget.everyReport || _step != _shown) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    _shown = _step;
    return widget.builder(context, widget.position.value);
  }
}

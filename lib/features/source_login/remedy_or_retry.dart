import 'package:flutter/material.dart';
import 'package:night_reader/features/source_login/source_failure_remedy.dart';
import 'package:night_reader/shared/widgets/app_state_view.dart';

/// 失敗畫面的第一格：平常是「重試」，有解法（「登入」「前往驗證」，ADR 0038）
/// 時換成它，回來就重抓。去了一趟、登入資料卻沒變（按錯、早就登入了）時不
/// 自己重抓，這一格換回「重試」。
///
/// 重抓後又失敗是另一次失敗，又從解法開始。
class RemedyOrRetry extends StatefulWidget {
  const RemedyOrRetry({
    super.key,
    required this.remedy,
    required this.onRetry,
    required this.builder,
  });

  /// 能解決這次失敗的那一步；沒有時是 null。
  final SourceFailureRemedy? remedy;
  final VoidCallback? onRetry;
  final Widget Function(BuildContext context, AppStateAction first) builder;

  @override
  State<RemedyOrRetry> createState() => _RemedyOrRetryState();
}

class _RemedyOrRetryState extends State<RemedyOrRetry> {
  bool _tried = false;

  /// 按過「重試」：之後再畫就是另一次失敗。失敗得很快時中間沒有畫過別的
  /// 畫面，這一格不會拆掉重建。
  bool _retried = false;

  @override
  void didUpdateWidget(RemedyOrRetry oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_retried) _tried = _retried = false;
  }

  void _retry() {
    _retried = true;
    widget.onRetry?.call();
  }

  Future<void> _run(SourceFailureRemedy remedy) async {
    final changed = await remedy.run(context);
    if (!mounted) return;
    if (changed) {
      _retry();
    } else {
      setState(() => _tried = true);
    }
  }

  @override
  Widget build(BuildContext context) =>
      widget.builder(context, switch (widget.remedy) {
        final remedy? when !_tried => AppStateAction(
          label: remedy.label,
          icon: remedy.icon,
          onPressed: () => _run(remedy),
        ),
        _ => AppStateAction(
          label: '重試',
          icon: Icons.refresh_rounded,
          onPressed: widget.onRetry == null ? null : _retry,
        ),
      });
}

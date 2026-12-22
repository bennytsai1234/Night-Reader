import 'package:flutter/material.dart';
import 'package:night_reader/shared/widgets/app_state_view.dart';

/// 開書取不到正文時紙中間的原因與動作。
final class ReaderUnavailableMessage extends StatelessWidget {
  const ReaderUnavailableMessage({
    super.key,
    this.message = '閱讀內容暫時無法顯示，請稍後再試',
    this.description,
    this.actions = const [],
  });

  final String message;
  final String? description;
  final List<AppStateAction> actions;

  @override
  Widget build(BuildContext context) => AppStateView(
    icon: Icons.error_outline_rounded,
    title: message,
    description: description,
    tone: AppStateTone.error,
    actions: actions,
  );
}

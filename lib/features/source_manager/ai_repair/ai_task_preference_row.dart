import 'dart:async';

import 'package:flutter/material.dart';
import 'package:night_reader/core/ai_repair/ai_task_preference.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 一種 AI 任務的偏好那一列：右邊是寫好的偏好，點了改，清空就是沒設定。
class AiTaskPreferenceRow extends StatefulWidget
    implements GroupedRowLike, GroupedSkeletonItem {
  const AiTaskPreferenceRow(this.task, {super.key, required this.prefs});

  final AiTaskPreference task;

  /// 頁面讀好的偏好設定；還在讀是 null，先當作沒設定。
  final SharedPreferences? prefs;

  String get _text => switch (prefs) {
    final prefs? => task.read(prefs),
    null => '',
  };

  GroupedRow _row({VoidCallback? onTap}) {
    final text = _text;
    return GroupedRow(
      title: task.title,
      value: text.isEmpty ? '未設定' : text,
      translateValue: text.isEmpty,
      showChevron: true,
      onTap: onTap,
    );
  }

  @override
  bool get hasLeading => false;

  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) => _row().skeletonShape(context, width: width);

  @override
  State<AiTaskPreferenceRow> createState() => _AiTaskPreferenceRowState();
}

class _AiTaskPreferenceRowState extends State<AiTaskPreferenceRow> {
  Future<void> _edit(SharedPreferences prefs) async {
    final text = await showAppPrompt(
      context: context,
      title: widget.task.title,
      hintText: widget.task.hint,
      initialText: widget._text,
      maxLines: 4,
      allowEmpty: true,
    );
    if (text == null) return;
    await widget.task.write(prefs, text);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) => widget._row(
    onTap: switch (widget.prefs) {
      final prefs? => () => unawaited(_edit(prefs)),
      null => null,
    },
  );
}

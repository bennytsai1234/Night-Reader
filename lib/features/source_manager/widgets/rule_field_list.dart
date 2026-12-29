import 'package:flutter/material.dart';
import 'package:night_reader/shared/layout/readable_width.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/lists/paced_rows.dart';

/// 書源編輯一個分頁的規則清單。切過來的第一格頁面只露出一條邊（卡片外距），
/// 十幾個輸入框分幾格建，按下去就動。
class RuleFieldList extends StatelessWidget {
  const RuleFieldList({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => PacedRows(
    // 編輯頁本身還在推入時由清單自己的進場處理。
    unseen: (context) => ModalRoute.of(context)?.animation?.isCompleted ?? true,
    first: 5,
    perFrame: 4,
    builder: (context, pace) => LayoutBuilder(
      builder: (context, constraints) => GroupedListView(
        children: pace.items(
          context,
          children,
          constraints.maxWidth - ReadableWidth.insetOf(context).horizontal,
        ),
      ),
    ),
  );
}

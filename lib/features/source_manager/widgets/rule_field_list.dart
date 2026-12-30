import 'package:flutter/material.dart';
import 'package:night_reader/shared/layout/readable_width.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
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
    // 第一格要搭整個分頁，頁面也還沒露出來，一列都不建。
    first: 0,
    perFrame: 3,
    // 過了卡片外距與內距就看得到輸入框。
    tabEdge: AppGrouped.margin + AppGrouped.rowPadding,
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

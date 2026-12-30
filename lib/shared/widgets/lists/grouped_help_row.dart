import 'package:flutter/widgets.dart';

import '../../navigation/still_work.dart';
import '../popups/app_bottom_sheet.dart';
import '../skeleton/grouped_list_skeleton.dart';
import 'grouped_row.dart';
import 'grouped_section.dart';

/// 說明面板裡的一段：小標（可省）加一列一件事。
typedef HelpSection = ({String? heading, List<String> items});

/// 收起來的說明（ADR 0076）：卡片裡的一列，標題寫這段說明回答的問題
/// （「會送出什麼」「什麼時候同步」），點了開底部面板，面板裡小標分段、
/// 一列一件事。一頁最多一列。同一張卡片的其他列有列首圖示時它也帶一個
/// （[leading]）。
class GroupedHelpRow extends StatefulWidget
    implements GroupedRowLike, GroupedSkeletonItem {
  const GroupedHelpRow({
    super.key,
    required this.title,
    required this.sections,
    this.leading,
  });

  final String title;
  final List<HelpSection> sections;
  final Widget? leading;

  @override
  bool get hasLeading => leading != null;

  GroupedRow get _row =>
      GroupedRow(leading: leading, title: title, onTap: () {});

  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) => _row.skeletonShape(context, width: width);

  /// 打開說明面板；測試與其他入口也用它。
  static Future<void> show(
    BuildContext context, {
    required String title,
    required List<HelpSection> sections,
  }) => AppBottomSheet.show<void>(
    context: context,
    title: title,
    children: [
      for (final section in sections)
        GroupedSection(
          header: section.heading,
          children: [for (final item in section.items) _line(item)],
        ),
    ],
  );

  /// 面板裡的一件事。
  static GroupedRow _line(String text) =>
      GroupedRow(title: text, showChevron: false);

  @override
  State<GroupedHelpRow> createState() => _GroupedHelpRowState();
}

class _GroupedHelpRowState extends State<GroupedHelpRow> {
  /// 趁頁面靜止先把說明的每一列量好（ADR 0037 策略一）：面板打開那一幀要先
  /// 知道每一列多高，說明常有好幾行，當場排十幾段就超時。一次排幾段，量過的
  /// 記著等面板用。
  void _measureAhead() {
    final width = AppBottomSheet.contentWidthOf(context);
    final done = GroupedItemShape.measureSome(_paragraphsPerFrame, () {
      for (final section in widget.sections) {
        for (final item in section.items) {
          if (GroupedItemShape.isFull) return;
          GroupedItemShape.sizesOnly(
            () =>
                GroupedHelpRow._line(item).skeletonShape(context, width: width),
          );
        }
      }
    }).complete;
    if (!done && _frames++ < _maxFrames) StillWork.instance.add(_measureAhead);
  }

  static const int _paragraphsPerFrame = 4;

  /// 排過幾次。說明比記得住的多時，前面量過的會被擠掉，怎麼量都量不完：
  /// 照列數該量完了就停，不讓靜止的頁面一直排下一幀。
  int _frames = 0;

  int get _maxFrames {
    final items = widget.sections.fold(0, (sum, it) => sum + it.items.length);
    return items ~/ _paragraphsPerFrame + 4;
  }

  void _start() {
    _frames = 0;
    StillWork.instance.add(_measureAhead);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _start();
  }

  @override
  void didUpdateWidget(GroupedHelpRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    _start();
  }

  @override
  void dispose() {
    StillWork.instance.remove(_measureAhead);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => GroupedRow(
    leading: widget.leading,
    title: widget.title,
    onTap: () => GroupedHelpRow.show(
      context,
      title: widget.title,
      sections: widget.sections,
    ),
  );
}

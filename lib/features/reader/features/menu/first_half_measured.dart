/// @docImport 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
library;

import 'package:flutter/material.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';

/// 面板還整個在畫面外的那一格，內容的位置空著，只先量前一半的項目：骨架要
/// 量過每一段字才知道面板多高，全部留到露出來的那一格，那一格又太重。量過的字
/// [GroupedItemShape] 記著，下一格沿用。寬度照 [AppBottomSheet] 的內容寬度，
/// 不一樣就沿用不到。
class FirstHalfMeasured extends StatelessWidget {
  const FirstHalfMeasured({super.key, required this.children});

  /// 這個面板交給 [AppBottomSheet] 的內容。
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => GroupedMarginScope(
    child: LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth - AppGrouped.margin * 2;
        final items = GroupedListView.itemsOf(children);
        for (final item in items.take(items.length ~/ 2)) {
          GroupedItemShape.of(item, context: context, width: width);
        }
        return const SizedBox.shrink();
      },
    ),
  );
}

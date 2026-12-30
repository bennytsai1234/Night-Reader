/// @docImport 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
library;

import 'package:flutter/material.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';

/// 面板還整個在畫面外的那一格，內容的位置空著，只先量前面幾列的字：骨架要
/// 量過每一段字才知道面板多高，全部擠在哪一格，那一格都太重。量過的字
/// [GroupedItemShape] 記著，露出來的那一格沿用，只量剩下的。
///
/// 一列一列量到 [_budget] 為止：各面板每一列輕重差很多，照列數或項目數切，
/// 有的面板仍然偏在一格。寬度照 [AppBottomSheet] 的內容寬度，不一樣就沿用
/// 不到。
class MeasuredAhead extends StatelessWidget {
  const MeasuredAhead({super.key, required this.children});

  /// 這個面板交給 [AppBottomSheet] 的內容。
  final List<Widget> children;

  /// 這一格還要建面板的外框與頁首，留給量字的只有一小段。
  static const Duration _budget = Duration(milliseconds: 2);

  @override
  Widget build(BuildContext context) => GroupedMarginScope(
    child: LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth - AppGrouped.margin * 2;
        final spent = Stopwatch()..start();
        for (final (row, width) in _rows(context, width)) {
          if (spent.elapsed >= _budget) break;
          GroupedItemShape.of(row, context: context, width: width);
        }
        return const SizedBox.shrink();
      },
    ),
  );

  /// 一組裡的每一列各算一列，和它在卡片裡的寬度。
  Iterable<(Widget, double)> _rows(BuildContext context, double width) sync* {
    for (final item in children) {
      if (item is GroupedSection) {
        final inner = width - item.marginOf(context).horizontal;
        for (final row in item.children) {
          yield (row, inner);
        }
      } else {
        yield (item, width);
      }
    }
  }
}

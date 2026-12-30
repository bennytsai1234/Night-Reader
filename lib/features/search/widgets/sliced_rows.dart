import 'package:flutter/widgets.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';

/// 可能上百列的組（[GroupedSection.sliced]）攤成一列一項，清單只建畫面附近的列。
List<Widget> slicedRowsOf(List<Widget> items) => [
  for (final item in items)
    if (item is GroupedSection && item.sliced)
      ...switch (item.slices()) {
        (:final lead, :final rows) => [?lead, ...rows],
      }
    else
      item,
];

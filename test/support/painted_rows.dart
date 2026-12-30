import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/widgets/skeleton/painted_when.dart';

/// [rows] 裡此刻真的畫在畫面上的：在畫面範圍內，也不在還沒換上的那一份清單裡。
/// 清單捲動中不接點擊，`hitTestable` 會說一列都沒有，這時用它。
List<Element> paintedRows(WidgetTester tester, Finder rows) {
  final screen =
      Offset.zero & tester.view.physicalSize / tester.view.devicePixelRatio;
  return [
    for (final row in rows.evaluate())
      if (row.renderObject case final RenderBox box
          when box.attached &&
              box.hasSize &&
              (box.localToGlobal(Offset.zero) & box.size).overlaps(screen) &&
              !_hidden(row))
        row,
  ];
}

bool _hidden(Element row) {
  var hidden = false;
  row.visitAncestorElements((ancestor) {
    if (ancestor.widget case PaintedWhen(shown: false)) hidden = true;
    return !hidden;
  });
  return hidden;
}

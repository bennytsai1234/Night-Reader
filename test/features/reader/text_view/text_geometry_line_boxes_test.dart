// 朗讀高亮與選字反白的框照視覺行併成一行一個：對齊補白（零高度的佔位格）
// 不能把下一行的框撐寬。

import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/text_view/core/text_view_types.dart';
import 'package:night_reader/features/reader/text_view/geometry/text_geometry.dart';

void main() {
  /// 測試字型每個字一格（20px）；寬 200 一行十個字，二十個字排成兩行。
  ui.Paragraph twoLines() {
    final builder =
        ui.ParagraphBuilder(ui.ParagraphStyle(fontSize: 20, height: 1.5))
          ..pushStyle(ui.TextStyle(fontSize: 20, height: 1.5))
          ..addText('字' * 20);
    return builder.build()..layout(const ui.ParagraphConstraints(width: 200));
  }

  test('對齊補白落在下一行頂端時，下一行的框不被它撐寬', () {
    final paragraph = twoLines();
    addTearDown(paragraph.dispose);
    expect(paragraph.numberOfLines, 2);
    final second = paragraph.getLineMetricsAt(1)!;
    final secondTop = second.baseline - second.ascent;
    // 第二行只到第十二個字：左右是 0 到 40。
    final glyphs = paragraph.getBoxesForRange(0, 12);
    // 第一行的補白（零高度）在行底；手機的字型量起來會比下一行的頂端
    // 低一點點。
    final spacer = ui.TextBox.fromLTRBD(
      60,
      secondTop + 1,
      150,
      secondTop + 1,
      ui.TextDirection.ltr,
    );

    final lines = TextGeometry.boxesPerLine(paragraph, [...glyphs, spacer]);

    expect(lines, hasLength(2));
    expect(lines.first.left, 0);
    expect(lines.first.right, 200);
    expect(lines.last.left, 0);
    expect(lines.last.right, 40, reason: '第二行只框到第十二個字，不包含上一行的補白');
  });

  LineBox box(double left, double top, double right, double bottom) =>
      LineBox(left: left, top: top, right: right, bottom: bottom);

  test('下一塊的第一行只碰到前一行的下緣時是另一行，不併成整行寬', () {
    // 18 級字、行高 1.2，最後一行只有一個英文字，排在另一塊。
    final lines = [box(12, 92.2, 378.4, 115.3)];
    TextGeometry.addLine(lines, box(12, 113.9, 62, 136.2));

    expect(lines, hasLength(2));
    expect(lines.first.right, 378.4);
    expect(lines.last.right, 62, reason: '收在最後一個字，不是上一行的寬');
    expect(lines.last.top, lines.first.bottom, reason: '上下行不重疊');
  });

  test('同一行切成兩塊時併成一個框', () {
    final lines = [box(12, 92.2, 200, 114.2)];
    TextGeometry.addLine(lines, box(200, 93.7, 260, 113.9));

    expect(lines, hasLength(1));
    expect((lines.single.left, lines.single.right), (12, 260));
  });
}

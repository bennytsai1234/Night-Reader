import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
import 'package:night_reader/shared/widgets/text/drag_overflow_text.dart';

/// 頁首和第一張卡片之間還有搜尋框、分組列或色票的面板；內容撐滿固定的高度，
/// 最後一張卡片停在哪裡看有幾列。
const _ownTop = {'搜尋範圍', '外觀與排版', '更換來源', '單章借源', '更換封面', '選擇分組'};

void expectSheetAligned(WidgetTester tester) {
  expect(find.byType(BottomSheet), findsWidgets);
  expect(sheetFaults(tester), isEmpty);
}

/// 最上面那個底部面板沒對齊的地方；沒有面板開著時是空的：
/// - 每張卡片離面板左右緣都是 [AppGrouped.margin]。
/// - 頁首看得到的鈕和卡片同一條邊，標題在正中（兩側的鈕太寬、放不下正中時
///   才讓開）、不和鈕疊到。
/// - 第一張卡片接在頁首下面；不用捲就看得完時，最後一張離面板底部和卡與卡
///   之間一樣（[AppGrouped.sectionGap]）。
///
/// 設 `SHEET_EDGES=<檔案>` 時把量到的數字接在檔案後面。
List<String> sheetFaults(WidgetTester tester) {
  if (find.byType(BottomSheet).evaluate().isEmpty) return const [];
  final sheet = find.byType(BottomSheet).last;
  final headers = find.descendant(
    of: sheet,
    matching: find.byType(SheetHeader),
  );
  if (headers.evaluate().length != 1) return ['面板沒有用共用的頁首'];
  final header = tester.getRect(headers);
  final title = tester.widget<SheetHeader>(headers).title;

  final faults = <String>[];
  void check(String what, double value, double wanted, [double slack = 0.01]) {
    if ((value - wanted).abs() > slack) {
      faults.add('「$title」$what是 ${value.toStringAsFixed(1)}，應該是 $wanted');
    }
  }

  final buttons = [
    for (final element
        in find
            .descendant(of: headers, matching: find.byType(GlassSurface))
            .evaluate())
      _rectOf(element),
  ];
  if (buttons.isEmpty) faults.add('「$title」頁首沒有鈕');
  final titleBox = find.descendant(
    of: headers,
    matching: find.byType(DragOverflowText),
  );
  final fullTitle = _rectOf(
    find
        .descendant(of: titleBox, matching: find.byType(RichText))
        .evaluate()
        .first,
  );
  // 放不下的標題可以左右拖，看得到的只有框裡那一段。
  final titleText = fullTitle.intersect(tester.getRect(titleBox));
  final centred = Rect.fromCenter(
    center: header.center,
    width: fullTitle.width,
    height: header.height,
  );
  const apart = AppSpacing.md + (AppGlass.buttonSize - PanelButtons.size) / 2;
  if (!buttons.any((b) => b.overlaps(centred.inflate(apart)))) {
    check('標題中線離正中', titleText.center.dx - header.center.dx, 0, 1);
  }
  for (final button in buttons) {
    if (button.overlaps(titleText)) faults.add('「$title」的鈕疊到標題');
    button.center.dx < header.center.dx
        ? check('左邊的鈕左緣', button.left - header.left, AppGrouped.margin)
        : check('右邊的鈕右緣', header.right - button.right, AppGrouped.margin);
  }

  final cards = [
    for (final type in [GroupedSection, GroupedSliceItem])
      for (final element
          in find.descendant(of: sheet, matching: find.byType(type)).evaluate())
        _rectOf(
          find
              .descendant(
                of: find.byElementPredicate((e) => e == element),
                matching: find.byType(ClipRRect),
              )
              .evaluate()
              .first,
        ),
  ];
  double? top;
  if (cards.isNotEmpty) {
    for (final card in cards) {
      check('卡片左緣', card.left - header.left, AppGrouped.margin);
      check('卡片右緣', header.right - card.right, AppGrouped.margin);
    }
    final still = find
        .descendant(of: sheet, matching: find.byType(Scrollable))
        .evaluate()
        .map((e) => ((e as StatefulElement).state as ScrollableState).position)
        .where((position) => position.axis == Axis.vertical)
        .every((position) => position.maxScrollExtent == 0);
    top = cards.map((r) => r.top).reduce(math.min) - header.bottom;
    // 說明面板的小標排在卡片上面，頁首下面先是它。
    final headed =
        find
            .descendant(of: sheet, matching: find.byType(GroupedSection))
            .evaluate()
            .map((e) => (e.widget as GroupedSection).header)
            .firstOrNull !=
        null;
    if (still && !_ownTop.contains(title)) {
      if (!headed) check('頁首到第一張卡片', top, 0);
      final padding = MediaQuery.paddingOf(tester.element(sheet)).bottom;
      check(
        '最後一張卡片到面板底部',
        tester.getRect(sheet).bottom -
            padding -
            cards.map((r) => r.bottom).reduce(math.max),
        AppGrouped.sectionGap,
      );
    }
  }
  if (Platform.environment['SHEET_EDGES'] case final path?) {
    String px(Iterable<double> values) =>
        values.map((v) => v.toStringAsFixed(1)).toSet().join('/');
    final line = [
      title,
      '寬 ${header.width.toStringAsFixed(0)}',
      '卡片左 ${px(cards.map((r) => r.left - header.left))}',
      '卡片右 ${px(cards.map((r) => header.right - r.right))}',
      '鈕 ${px([for (final b in buttons) math.min(b.left - header.left, header.right - b.right)])}',
      '頁首到卡片 ${top?.toStringAsFixed(1)}',
    ].join('\t');
    File(path).writeAsStringSync('$line\n', mode: FileMode.append);
  }
  return faults.toSet().toList();
}

/// 畫在畫面上的範圍，含縮小（字放大後頁首的鈕會縮到放得下）。
Rect _rectOf(Element element) {
  final box = element.renderObject! as RenderBox;
  return MatrixUtils.transformRect(
    box.getTransformTo(null),
    Offset.zero & box.size,
  );
}

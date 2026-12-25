import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/features/menu/reader_menu_layout.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';

import 'app_harness.dart';

/// 只看閱讀選單實際滑到的位置。面板開啟首格，顯示指令可能已先改變。
bool readerMenuAt(double shown) {
  final layouts = find.byType(ReaderMenuLayout).evaluate();
  if (layouts.length != 1) return false;
  final layout = layouts.single;
  final edges = <AxisDirection>{AxisDirection.up, AxisDirection.down};
  if ((layout.widget as ReaderMenuLayout).brightness != null) {
    edges.add(AxisDirection.left);
  }
  for (final element in find.byType(GlassSlide).evaluate()) {
    if (element.findAncestorWidgetOfExactType<ReaderMenuLayout>() !=
        layout.widget) {
      continue;
    }
    final slide = element.widget as GlassSlide;
    if (slide.shown != shown || !edges.remove(slide.edge)) return false;
  }
  return edges.isEmpty;
}

/// 選單本身由動畫時鐘推進，正文自動捲動時也能等到選單到位。
Future<void> waitForReaderMenu(
  WidgetTester tester, {
  required bool shown,
}) async {
  for (var frame = 0; frame < 100; frame++) {
    await tester.pump(const Duration(milliseconds: 16));
    if (readerMenuAt(shown ? 1 : 0)) return;
  }
  throw StateError('閱讀選單在 100 格內未能${shown ? '展開' : '收起'}');
}

/// 按閱讀選單的「更多」。
Future<void> openReaderMore(WidgetTester tester) async {
  final more = find.byTooltip('更多');
  await tester.tap(
    more.evaluate().isNotEmpty ? more.last : find.bySemanticsLabel('更多').last,
  );
  await settle(tester, const Duration(milliseconds: 600));
}

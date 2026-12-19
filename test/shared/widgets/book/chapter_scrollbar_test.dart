import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/book/chapter_scrollbar.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';

import '../../../support/glass_motion.dart';

void main() {
  const extent = 50.0;

  Future<ScrollController> pumpList(WidgetTester tester, int count) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final labels = [for (var i = 0; i < count; i++) '第 $i 章'];
    ChapterScrollPosition? position() {
      if (!controller.hasClients) return null;
      final p = controller.position;
      return (row: p.pixels / extent, end: p.maxScrollExtent / extent);
    }

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ChapterScrollbar(
            itemCount: count,
            position: position,
            onJumpTo: (index) => controller.jumpTo(
              (index * extent).clamp(0.0, controller.position.maxScrollExtent),
            ),
            // 和書籍詳情一樣直接取清單：序號超出就丟例外。
            labelFor: (index) => labels[index],
            child: ListView.builder(
              controller: controller,
              // 底部讓出系統手勢列，同閱讀器目錄。
              padding: const EdgeInsets.only(bottom: 64),
              itemExtent: extent,
              itemCount: count,
              itemBuilder: (_, index) => Text('row $index'),
            ),
          ),
        ),
      ),
    );
    return controller;
  }

  Finder thumb() => find.bySemanticsLabel('快速捲動目錄');

  testWidgets('a long list shows a thumb that jumps to the end', (
    tester,
  ) async {
    final controller = await pumpList(tester, 1000);
    expect(thumb(), findsNothing);

    await tester.drag(find.byType(ListView), const Offset(0, -300));
    await tester.pump();
    expect(thumb(), findsOneWidget);

    final gesture = await tester.startGesture(tester.getCenter(thumb()));
    await gesture.moveBy(const Offset(0, 20));
    await gesture.moveBy(const Offset(0, 2000));
    await tester.pump();
    expect(find.textContaining('章'), findsOneWidget);
    expect(controller.offset, controller.position.maxScrollExtent);

    await gesture.up();
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.textContaining('章'), findsNothing);
  });

  testWidgets('dragging while the thumb fades in keeps the bubble out of it', (
    tester,
  ) async {
    await pumpList(tester, 1000);
    await tester.drag(find.byType(ListView), const Offset(0, -300));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));

    final gesture = await tester.startGesture(tester.getCenter(thumb()));
    await gesture.moveBy(const Offset(0, 20));
    await tester.pump();
    expect(find.textContaining('章'), findsOneWidget);
    // 章名泡泡是玻璃，拖曳鈕還在淡入也不能包在淡入裡（ADR 0022）。
    expectNoGlassUnderFade(tester);
    await gesture.up();
  });

  testWidgets('the name bubble grows from the thumb side and shrinks back', (
    tester,
  ) async {
    await pumpList(tester, 1000);
    await tester.drag(find.byType(ListView), const Offset(0, -300));
    await tester.pumpAndSettle(const Duration(milliseconds: 100));

    final gesture = await tester.startGesture(tester.getCenter(thumb()));
    await gesture.moveBy(const Offset(0, 20));
    await tester.pump();
    Rect bubble() => tester.getRect(find.byType(GlassSurface));
    // 第一幀從 0 開始，不整塊冒出來。
    expect(bubble().width, lessThan(1));

    await tester.pump(const Duration(milliseconds: 60));
    final growing = bubble();
    expectNoGlassUnderFade(tester);
    await tester.pump(const Duration(milliseconds: 300));
    final rest = bubble();
    expect(growing.width, inExclusiveRange(0, rest.width));
    // 靠拖曳鈕的右緣不動。
    expect(growing.right, closeTo(rest.right, 0.5));

    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(bubble().width, inExclusiveRange(0, rest.width));
    expect(bubble().right, closeTo(rest.right, 0.5));
    await tester.pump(AppMotion.glassMenuExit);
    expect(find.byType(GlassSurface), findsNothing);
  });

  testWidgets('按住拖曳時目錄變短：泡泡不取超出的序號、跳的也在新目錄裡', (tester) async {
    await pumpList(tester, 500);
    await tester.drag(find.byType(ListView), const Offset(0, -300));
    await tester.pump();
    final gesture = await tester.startGesture(tester.getCenter(thumb()));
    await gesture.moveBy(const Offset(0, 20));
    await gesture.moveBy(const Offset(0, 2000));
    await tester.pump();
    expect(find.textContaining('第 4'), findsOneWidget);

    // 檢查更新拿掉了後面的章，手指還按著、沒有再移動。
    final controller = await pumpList(tester, 200);
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('第 199 章'), findsWidgets);

    await gesture.moveBy(const Offset(0, 5));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(controller.offset, controller.position.maxScrollExtent);
    await gesture.up();
    await tester.pumpAndSettle(const Duration(seconds: 2));
  });

  testWidgets('清單沒發捲動通知就挪了位置：按下拖曳從清單現在的位置接手，'
      '不退回拖曳鈕記的舊位置', (tester) async {
    final controller = await pumpList(tester, 1000);
    await tester.drag(find.byType(ListView), const Offset(0, -2000));
    await tester.pump();
    // 例如清單排版時修正捲動位置：不發 ScrollUpdateNotification。
    controller.position.correctPixels(4000);
    await tester.pump();
    expect(controller.offset, 4000);

    final gesture = await tester.startGesture(tester.getCenter(thumb()));
    await tester.pump();
    await gesture.moveBy(const Offset(0, 0.1));
    await tester.pump();
    expect(controller.offset, 4000);
    await gesture.moveBy(const Offset(0, 1));
    await tester.pump();
    expect(controller.offset, inInclusiveRange(4000, 4000 + 2 * extent));
    await gesture.up();
    await tester.pumpAndSettle(const Duration(seconds: 2));
  });

  testWidgets('拖到頂回到第一列', (tester) async {
    final controller = await pumpList(tester, 1000);
    await tester.drag(find.byType(ListView), const Offset(0, -3000));
    await tester.pump();
    final gesture = await tester.startGesture(tester.getCenter(thumb()));
    await gesture.moveBy(const Offset(0, -2000));
    await tester.pump();
    expect(controller.offset, 0);
    expect(find.text('第 0 章'), findsOneWidget);
    await gesture.up();
    await tester.pumpAndSettle(const Duration(seconds: 2));
  });

  testWidgets('a short list never shows the thumb', (tester) async {
    await pumpList(tester, 30);
    await tester.drag(find.byType(ListView), const Offset(0, -300));
    await tester.pump();
    expect(thumb(), findsNothing);
  });
}

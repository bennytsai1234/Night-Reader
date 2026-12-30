import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/widgets/text/drag_overflow_text.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';

/// 數這段字排了幾次（每量一次排一次）。
// ignore: must_be_immutable
class _CountingSpan extends TextSpan {
  _CountingSpan({super.text});

  int shaped = 0;

  @override
  void build(
    ui.ParagraphBuilder builder, {
    TextScaler textScaler = TextScaler.noScaling,
    List<PlaceholderDimensions>? dimensions,
  }) {
    shaped++;
    super.build(builder, textScaler: textScaler, dimensions: dimensions);
  }
}

void main() {
  /// 放不下、可以左右拖的那一層。
  final dragView = find.descendant(
    of: find.byType(DragOverflowText),
    matching: find.byType(SingleChildScrollView),
  );

  const longLabel = '這是一個非常非常長的書籍名稱，需要讓讀者手動拖動查看';

  Widget testPage(String label, {int maxLines = 1, double width = 112}) {
    return MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: width,
            child: DragOverflowText(
              child: Text(
                label,
                style: const TextStyle(fontSize: 18),
                maxLines: maxLines,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('欄寬一格一格在變：排得下一行就不重新量，放不下才改成可拖', (tester) async {
    final width = ValueNotifier<double>(300);
    final scale = ValueNotifier<double>(1);
    addTearDown(width.dispose);
    addTearDown(scale.dispose);
    final span = _CountingSpan(text: '甲 → 乙');
    final text = DragOverflowText(
      child: Text.rich(span, maxLines: 2, style: const TextStyle(fontSize: 20)),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: ListenableBuilder(
              listenable: Listenable.merge([width, scale]),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(scale.value)),
                child: SizedBox(width: width.value, child: child),
              ),
              child: text,
            ),
          ),
        ),
      ),
    );
    span.shaped = 0;
    for (var w = 299.0; w > 150; w -= 7) {
      width.value = w;
      await tester.pump();
    }
    expect(span.shaped, 0);
    final height = tester.getSize(find.byType(RichText)).height;
    width.value = 20;
    await tester.pump();
    expect(dragView, findsOneWidget);
    width.value = 200;
    await tester.pump();
    expect(dragView, findsNothing);
    expect(tester.getSize(find.byType(RichText)).height, height);
    // 字變大就重新量，原本放得下的欄寬不一定還放得下。
    scale.value = 10;
    await tester.pump();
    expect(dragView, findsOneWidget);
  });

  /// 在 `PageView` 的一頁放一條放不下的長文字；回傳分頁、那一行與捲動位置。
  Future<(PageController, Finder, ScrollPosition)> pumpPagedLine(
    WidgetTester tester, {
    ScrollPhysics? physics,
    double viewportFraction = 1,
    int pages = 2,
    int textPage = 0,
  }) async {
    final controller = PageController(viewportFraction: viewportFraction);
    final linePage = ListView(
      children: const [
        SizedBox(
          width: 112,
          child: DragOverflowText(child: Text(longLabel, maxLines: 1)),
        ),
        SizedBox(height: 600),
      ],
    );
    await tester.pumpWidget(
      MaterialApp(
        home: PageView(
          controller: controller,
          physics: physics,
          children: [
            for (var i = 0; i < pages; i++)
              if (i == textPage)
                linePage
              else
                Center(child: Text('第${i + 1}頁')),
          ],
        ),
      ),
    );
    if (textPage != 0) {
      controller.jumpToPage(textPage);
      await tester.pump();
    }
    final line = find.byType(SingleChildScrollView);
    final position = tester
        .state<ScrollableState>(
          find.descendant(of: line, matching: find.byType(Scrollable)),
        )
        .position;
    return (controller, line, position);
  }

  group('還有字的那一側淡出', () {
    const width = 112.0;

    /// 一行全是實心方塊的字（測試字型）各點有多濃：最左、中間、最右。
    Future<(double, double, double)> inkOf(
      WidgetTester tester,
      GlobalKey boundary,
    ) async {
      final box =
          boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = (await tester.runAsync(box.toImage))!;
      final data = (await tester.runAsync(image.toByteData))!;
      final y = image.height ~/ 2;
      double at(int x) => data.getUint8((y * image.width + x) * 4 + 3) / 255;
      final ink = (at(1), at(image.width ~/ 2), at(image.width - 2));
      image.dispose();
      return ink;
    }

    Future<GlobalKey> pumpLine(
      WidgetTester tester,
      String text, {
      TextDirection direction = TextDirection.ltr,
      TextAlign? align,
      int maxLines = 1,
    }) async {
      final boundary = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          home: Directionality(
            textDirection: direction,
            child: Align(
              alignment: Alignment.topLeft,
              child: RepaintBoundary(
                key: boundary,
                child: SizedBox(
                  width: width,
                  child: DragOverflowText(
                    child: Text(
                      text,
                      maxLines: maxLines,
                      textAlign: align,
                      style: const TextStyle(
                        fontFamily: 'FlutterTest',
                        fontSize: 16,
                        color: Color(0xFF000000),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      return boundary;
    }

    ScrollPosition positionOf(WidgetTester tester) =>
        tester.widget<SingleChildScrollView>(dragView).controller!.position;

    for (final direction in TextDirection.values) {
      testWidgets('停在開頭淡尾端、中間兩側都淡、拖到底不淡（${direction.name}）', (tester) async {
        for (final align in [null, TextAlign.end]) {
          final boundary = await pumpLine(
            tester,
            'X' * 20,
            direction: direction,
            align: align,
          );
          final ltr = direction == TextDirection.ltr;
          Future<(double, double, double)> ink() async {
            final (left, middle, right) = await inkOf(tester, boundary);
            return ltr ? (left, middle, right) : (right, middle, left);
          }

          final position = positionOf(tester);
          expect(position.pixels, 0);
          var (start, middle, end) = await ink();
          expect((start, middle), (1, 1));
          expect(end, inInclusiveRange(0.01, 0.3));

          position.jumpTo(position.maxScrollExtent / 2);
          await tester.pump();
          (start, middle, end) = await ink();
          expect(middle, 1);
          expect(start, inInclusiveRange(0.01, 0.3));
          expect(end, inInclusiveRange(0.01, 0.3));

          // 快到底時跟著剩下的字變淡，不是到底那一格才跳掉。
          position.jumpTo(position.maxScrollExtent - 5);
          await tester.pump();
          expect((await ink()).$3, inInclusiveRange(0.4, 0.95));

          position.jumpTo(position.maxScrollExtent);
          await tester.pump();
          (start, middle, end) = await ink();
          expect((middle, end), (1, 1));
          expect(start, inInclusiveRange(0.01, 0.3));
        }
      });
    }

    testWidgets('放得下的字不開遮罩圖層；換行擠出去、接起來卻放得下的也不開', (tester) async {
      for (final (text, maxLines) in [('X' * 7, 1), ('X\nX\nX', 2)]) {
        final boundary = await pumpLine(tester, text, maxLines: maxLines);
        expect(
          tester.layers.whereType<ShaderMaskLayer>(),
          isEmpty,
          reason: '$text，$maxLines 行',
        );
        expect((await inkOf(tester, boundary)).$1, 1);
      }
      await pumpLine(tester, 'X' * 20);
      expect(tester.layers.whereType<ShaderMaskLayer>(), hasLength(1));
    });
  });

  testWidgets('unlimited long text still wraps and never becomes a marquee', (
    tester,
  ) async {
    const label = '可換行的長篇說明應保留原本的自然段落，不應因為寬度不足被誤判成單行拖動';
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 100,
            child: DragOverflowText(child: Text(label)),
          ),
        ),
      ),
    );
    expect(dragView, findsNothing);
    expect(find.text(label), findsOneWidget);
  });

  testWidgets('long labels have no ellipsis and scroll only when dragged', (
    tester,
  ) async {
    const label = '這是一個非常非常長的書籍名稱，需要讓讀者手動拖動查看';
    await tester.pumpWidget(testPage(label));

    expect(dragView, findsOneWidget);
    final scrollable = find.descendant(
      of: dragView,
      matching: find.byType(Scrollable),
    );
    final position = tester.state<ScrollableState>(scrollable).position;
    expect(position.maxScrollExtent, greaterThan(0));
    expect(position.pixels, 0);

    final paragraph = tester.renderObject<RenderParagraph>(find.text(label));
    expect(paragraph.didExceedMaxLines, isFalse);
    await tester.pump(const Duration(seconds: 1));
    expect(position.pixels, 0, reason: '文字不會自動滾動');

    await tester.drag(dragView, const Offset(-80, 0));
    await tester.pumpAndSettle();
    expect(position.pixels, greaterThan(0));
  });

  testWidgets('two-line labels stay two lines until they genuinely overflow', (
    tester,
  ) async {
    await tester.pumpWidget(testPage('兩行以內的文字內容', maxLines: 2));
    expect(dragView, findsNothing);

    await tester.pumpWidget(testPage('兩行也放不下的特別特別長的書名與作者資訊', maxLines: 2));
    expect(dragView, findsOneWidget);
  });

  testWidgets('an overflowing two-line label keeps its first line wrapped and '
      'drags only the last line', (tester) async {
    const label = '兩行也放不下的特別特別長的書名與作者資訊';
    await tester.pumpWidget(testPage(label, maxLines: 2));
    final texts = tester
        .widgetList<RichText>(
          find.descendant(
            of: find.byType(DragOverflowText),
            matching: find.byType(RichText),
          ),
        )
        .map((text) => text.text.toPlainText())
        .toList();
    expect(texts, hasLength(2));
    expect(texts.join(), label, reason: '兩段字接起來就是整段');
    final head = tester.renderObject<RenderParagraph>(find.text(texts.first));
    expect(
      head
          .getBoxesForSelection(
            TextSelection(baseOffset: 0, extentOffset: texts.first.length),
          )
          .map((box) => box.top)
          .toSet(),
      hasLength(1),
      reason: '第一行照常換行',
    );
    expect(
      tester.getTopLeft(dragView).dy,
      greaterThan(tester.getTopLeft(find.text(texts.first)).dy),
      reason: '可拖的是第二行',
    );
    // 高度和原本兩行的字一樣，書卡上下不移位。
    final height = tester.getSize(find.byType(DragOverflowText)).height;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 112,
              child: Text(
                label,
                style: const TextStyle(fontSize: 18),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
        ),
      ),
    );
    expect(height, tester.getSize(find.text(label)).height);
  });

  testWidgets('line breaks in the dragged line become spaces', (tester) async {
    await tester.pumpWidget(testPage('第一行\n第二行\n第三行', maxLines: 2));
    final texts = tester
        .widgetList<RichText>(
          find.descendant(
            of: find.byType(DragOverflowText),
            matching: find.byType(RichText),
          ),
        )
        .map((text) => text.text.toPlainText())
        .toList();
    expect(texts, ['第一行', '第二行 第三行']);
  });

  testWidgets('dragging a label does not accidentally tap its card', (
    tester,
  ) async {
    var taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: GestureDetector(
              onTap: () => taps++,
              child: const SizedBox(
                width: 100,
                child: DragOverflowText(
                  child: Text(
                    '很長很長很長很長的選單項目文字',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.drag(find.byType(DragOverflowText), const Offset(-60, 0));
    await tester.pumpAndSettle();
    expect(taps, 0);
    await tester.tap(find.byType(DragOverflowText));
    await tester.pumpAndSettle();
    expect(taps, 1);
  });

  testWidgets('at its edge a dragged line hands the drag to the row', (
    tester,
  ) async {
    var outer = 0.0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: GestureDetector(
              onHorizontalDragUpdate: (details) => outer += details.delta.dx,
              child: const SizedBox(
                width: 112,
                child: DragOverflowText(
                  child: Text('這是一個非常非常長的書籍名稱，需要讓讀者手動拖動查看', maxLines: 1),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final position = tester
        .state<ScrollableState>(find.byType(Scrollable))
        .position;
    // 在左邊往右拖：文字拖不動，交給外層。
    await tester.drag(find.byType(DragOverflowText), const Offset(80, 0));
    await tester.pumpAndSettle();
    expect(outer, greaterThan(0));
    expect(position.pixels, 0);
    // 往左拖：拖的是文字。
    outer = 0;
    await tester.drag(find.byType(DragOverflowText), const Offset(-80, 0));
    await tester.pumpAndSettle();
    expect(outer, 0);
    expect(position.pixels, greaterThan(0));
  });

  testWidgets('dragging past the end of a line keeps dragging the pager', (
    tester,
  ) async {
    final (controller, line, position) = await pumpPagedLine(tester);

    final gesture = await tester.startGesture(tester.getCenter(line));
    var stamp = const Duration(milliseconds: 16);
    for (var i = 0; i < 40 && position.pixels < position.maxScrollExtent; i++) {
      stamp += const Duration(milliseconds: 16);
      await gesture.moveBy(const Offset(-40, 0), timeStamp: stamp);
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(position.pixels, position.maxScrollExtent);
    expect(controller.page, lessThan(0.1), reason: '字拖到邊界前分頁幾乎不動');

    // 同一手勢再拖過半頁：字停在字尾，位移改拖分頁。
    for (var i = 0; i < 7; i++) {
      stamp += const Duration(milliseconds: 16);
      await gesture.moveBy(const Offset(-40, 0), timeStamp: stamp);
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(position.pixels, position.maxScrollExtent, reason: '字留在字尾');
    expect(controller.page, greaterThan(0), reason: '分頁跟著手指');

    await gesture.up(timeStamp: stamp + const Duration(milliseconds: 16));
    await tester.pump();
    await tester.pumpAndSettle();
    expect(controller.page, 1, reason: '放開後停到下一頁');
  });

  testWidgets('holding still after the handoff does not snap the page', (
    tester,
  ) async {
    final (controller, line, position) = await pumpPagedLine(tester);

    final gesture = await tester.startGesture(tester.getCenter(line));
    var stamp = const Duration(milliseconds: 16);
    for (var i = 0; i < 40 && position.pixels < position.maxScrollExtent; i++) {
      stamp += const Duration(milliseconds: 16);
      await gesture.moveBy(const Offset(-40, 0), timeStamp: stamp);
      await tester.pump(const Duration(milliseconds: 16));
    }
    for (var i = 0; i < 4; i++) {
      stamp += const Duration(milliseconds: 16);
      await gesture.moveBy(const Offset(-40, 0), timeStamp: stamp);
      await tester.pump(const Duration(milliseconds: 16));
    }
    final held = controller.page!;
    expect(held, greaterThan(0));

    await tester.pump(const Duration(milliseconds: 300));
    expect(controller.page, closeTo(held, 0.001), reason: '手指還按著，分頁不會自己吸附');

    await gesture.up(timeStamp: stamp + const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(controller.page, 0, reason: '拖不到半頁，放開回原頁');
  });

  testWidgets('a slow start with the device touch slop drags the line first', (
    tester,
  ) async {
    tester.view.gestureSettings = const ui.GestureSettings(
      physicalTouchSlop: 8,
    );
    final (controller, line, position) = await pumpPagedLine(tester);

    final gesture = await tester.startGesture(tester.getCenter(line));
    for (var i = 0; i < 5; i++) {
      await gesture.moveBy(const Offset(-4, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(position.pixels, greaterThan(0), reason: '書名先動');
    expect(controller.page, 0, reason: '分頁還沒被拖走');
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 300));
  });

  testWidgets('at the last page the line still drags back', (tester) async {
    final (controller, line, position) = await pumpPagedLine(
      tester,
      textPage: 1,
    );

    await tester.drag(line, const Offset(-600, 0));
    await tester.pumpAndSettle();
    expect(position.pixels, position.maxScrollExtent);

    final gesture = await tester.startGesture(tester.getCenter(line));
    await gesture.moveBy(const Offset(-40, 0));
    await tester.pump(const Duration(milliseconds: 16));
    await gesture.moveBy(const Offset(80, 0));
    await tester.pump(const Duration(milliseconds: 16));
    expect(controller.page, 1, reason: '分頁留在末頁');
    expect(
      position.pixels,
      lessThan(position.maxScrollExtent),
      reason: '反向拉回字',
    );
    await gesture.up();
  });

  testWidgets('a single-page pager does not steal the reverse drag', (
    tester,
  ) async {
    final (controller, line, position) = await pumpPagedLine(tester, pages: 1);

    await tester.drag(line, const Offset(-600, 0));
    await tester.pumpAndSettle();
    expect(position.pixels, position.maxScrollExtent);

    final gesture = await tester.startGesture(tester.getCenter(line));
    await gesture.moveBy(const Offset(-40, 0));
    await tester.pump(const Duration(milliseconds: 16));
    await gesture.moveBy(const Offset(80, 0));
    await tester.pump(const Duration(milliseconds: 16));
    expect(controller.page, 0);
    expect(
      position.pixels,
      lessThan(position.maxScrollExtent),
      reason: '分頁只有一頁，反向仍然拉回字',
    );
    await gesture.up();
  });

  testWidgets('a cancelled drag does not fling to the next page', (
    tester,
  ) async {
    final (controller, line, position) = await pumpPagedLine(tester);

    final gesture = await tester.startGesture(tester.getCenter(line));
    var stamp = const Duration(milliseconds: 16);
    for (var i = 0; i < 40 && position.pixels < position.maxScrollExtent; i++) {
      stamp += const Duration(milliseconds: 16);
      await gesture.moveBy(const Offset(-40, 0), timeStamp: stamp);
      await tester.pump(const Duration(milliseconds: 16));
    }
    for (var i = 0; i < 4; i++) {
      stamp += const Duration(milliseconds: 16);
      await gesture.moveBy(const Offset(-40, 0), timeStamp: stamp);
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(controller.page, greaterThan(0));

    await gesture.cancel();
    await tester.pumpAndSettle();
    expect(controller.page, 0, reason: '取消後回原頁，不甩到下一頁');
  });

  testWidgets('starting at the line edge hands the drag to the pager', (
    tester,
  ) async {
    final (controller, line, position) = await pumpPagedLine(tester);

    await tester.drag(line, const Offset(-600, 0));
    await tester.pumpAndSettle();
    expect(position.pixels, position.maxScrollExtent);
    expect(controller.page, 0);

    final gesture = await tester.startGesture(tester.getCenter(line));
    await gesture.moveBy(const Offset(-40, 0));
    await tester.pump(const Duration(milliseconds: 16));
    await gesture.moveBy(const Offset(-40, 0));
    await tester.pump(const Duration(milliseconds: 16));
    expect(controller.page, greaterThan(0), reason: '字已在邊界，外層接手');
    await gesture.up();
    await tester.pumpAndSettle();
  });

  testWidgets('a narrow page still settles to the right page', (tester) async {
    final (controller, line, position) = await pumpPagedLine(
      tester,
      viewportFraction: 0.8,
    );

    final gesture = await tester.startGesture(tester.getCenter(line));
    var stamp = const Duration(milliseconds: 16);
    for (var i = 0; i < 40 && position.pixels < position.maxScrollExtent; i++) {
      stamp += const Duration(milliseconds: 16);
      await gesture.moveBy(const Offset(-40, 0), timeStamp: stamp);
      await tester.pump(const Duration(milliseconds: 16));
    }
    for (var i = 0; i < 10; i++) {
      stamp += const Duration(milliseconds: 16);
      await gesture.moveBy(const Offset(-40, 0), timeStamp: stamp);
      await tester.pump(const Duration(milliseconds: 16));
    }
    await gesture.up(timeStamp: stamp + const Duration(milliseconds: 16));
    await tester.pump();
    await tester.pumpAndSettle();
    expect(controller.page, 1, reason: '非滿寬頁也停在整個分頁');
  });

  testWidgets('locking the pager mid-gesture does not use the old position', (
    tester,
  ) async {
    final (controller, line, position) = await pumpPagedLine(tester);

    final gesture = await tester.startGesture(tester.getCenter(line));
    var stamp = const Duration(milliseconds: 16);
    for (var i = 0; i < 40 && position.pixels < position.maxScrollExtent; i++) {
      stamp += const Duration(milliseconds: 16);
      await gesture.moveBy(const Offset(-40, 0), timeStamp: stamp);
      await tester.pump(const Duration(milliseconds: 16));
    }
    for (var i = 0; i < 2; i++) {
      stamp += const Duration(milliseconds: 16);
      await gesture.moveBy(const Offset(-40, 0), timeStamp: stamp);
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(controller.page, greaterThan(0));

    // 手勢途中把分頁鎖住：Flutter 會換掉 ScrollPosition。
    await tester.pumpWidget(
      MaterialApp(
        home: PageView(
          controller: controller,
          physics: const NeverScrollableScrollPhysics(),
          children: [
            ListView(
              children: const [
                SizedBox(
                  width: 112,
                  child: DragOverflowText(child: Text(longLabel, maxLines: 1)),
                ),
                SizedBox(height: 600),
              ],
            ),
            const Center(child: Text('第二頁')),
          ],
        ),
      ),
    );
    stamp += const Duration(milliseconds: 16);
    await gesture.moveBy(const Offset(-40, 0), timeStamp: stamp);
    await tester.pump(const Duration(milliseconds: 16));
    expect(tester.takeException(), isNull);

    await gesture.up(timeStamp: stamp + const Duration(milliseconds: 16));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('a locked pager does not take the drag past the line edge', (
    tester,
  ) async {
    final (controller, line, position) = await pumpPagedLine(
      tester,
      physics: const NeverScrollableScrollPhysics(),
    );

    final gesture = await tester.startGesture(tester.getCenter(line));
    for (var i = 0; i < 40 && position.pixels < position.maxScrollExtent; i++) {
      await gesture.moveBy(const Offset(-40, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    for (var i = 0; i < 10; i++) {
      await gesture.moveBy(const Offset(-40, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(position.pixels, position.maxScrollExtent);
    expect(controller.page, 0, reason: '分頁鎖住時留在原頁');
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 400));
    expect(controller.page, 0);
  });

  testWidgets('the system letter spacing counts when measuring', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(letterSpacingOverride: 4),
          child: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 100,
                child: DragOverflowText(
                  child: Text(
                    '12345678',
                    maxLines: 1,
                    style: TextStyle(fontSize: 10),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    expect(find.byType(SingleChildScrollView), findsOneWidget);
  });

  testWidgets('line breaks in mixed-style text become spaces too', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 112,
              child: DragOverflowText(
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(text: '第一段很長很長很長\n'),
                      TextSpan(text: '第二段', style: TextStyle(fontSize: 20)),
                    ],
                  ),
                  maxLines: 1,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final shown = tester
        .widget<RichText>(
          find.descendant(
            of: find.byType(SingleChildScrollView),
            matching: find.byType(RichText),
          ),
        )
        .text
        .toPlainText();
    expect(shown, '第一段很長很長很長 第二段');
  });

  for (final (name, media) in [
    ('default', const MediaQueryData()),
    ('system letter spacing', const MediaQueryData(letterSpacingOverride: 3)),
  ]) {
    testWidgets('a whole-glyph edge stops the line after the last full glyph '
        '($name)', (tester) async {
      await tester.pumpWidget(
        wholeGlyphPage('Night Reader 12345 夜讀很長的名稱', media: media),
      );
      expectWholeGlyphLine(tester, maxWidth: 112);
      final line = find.byType(SingleChildScrollView);
      await tester.drag(line, const Offset(-60, 0));
      await tester.pumpAndSettle();
      final position = tester
          .state<ScrollableState>(
            find.descendant(of: line, matching: find.byType(Scrollable)),
          )
          .position;
      expect(position.pixels, greaterThan(0));
    });
  }

  for (final (name, label, direction) in [
    (
      'right-to-left words in a left-to-right line',
      'אבגדהוזחטיכלמנסעפצקרשת',
      TextDirection.ltr,
    ),
    ('a right-to-left line', 'אבגדהוזחטיכלמנסעפצקרשת', TextDirection.rtl),
    ('emoji in a right-to-left line', '😀' * 12, TextDirection.rtl),
    ('joined emoji', '👨‍👩‍👧' * 6, TextDirection.ltr),
    ('joined emoji in a right-to-left line', '👨‍👩‍👧' * 6, TextDirection.rtl),
  ]) {
    testWidgets('a whole-glyph edge never cuts a character ($name)', (
      tester,
    ) async {
      // 每個寬度都量：裁切邊落在字素中間、或落在由右往左那一段裡時，
      // 停著的那一行都要收在完整的字上。
      for (var width = 40.0; width <= 200; width += 7) {
        await tester.pumpWidget(
          wholeGlyphPage(label, width: width, direction: direction),
        );
        expectWholeGlyphLine(tester, maxWidth: width, reason: 'width $width');
      }
    });
  }

  for (final direction in TextDirection.values) {
    testWidgets('a centered whole-glyph line with trailing spaces never cuts a '
        'character ($direction)', (tester) async {
      // 膠囊的名稱置中：尾端空白讓每個字的位置和靠起點排時不同。
      for (final label in ['ABCDEFG ', 'ABCDEFG\u3000', 'ABCDEFG\n']) {
        for (var width = 40.0; width <= 120; width += 7) {
          await tester.pumpWidget(
            wholeGlyphPage(
              label,
              width: width,
              direction: direction,
              textAlign: TextAlign.center,
            ),
          );
          expectWholeGlyphLine(
            tester,
            maxWidth: width,
            reason: '${jsonEncode(label)} at $width',
          );
        }
      }
    });
  }

  group('with a font that joins Arabic letters', () {
    setUpAll(loadArabicFont);

    for (final direction in TextDirection.values) {
      testWidgets(
        'a whole-glyph edge never cuts a joined letter ($direction)',
        (tester) async {
          const style = TextStyle(
            fontFamily: arabicFont,
            fontSize: 18,
            letterSpacing: 0,
          );
          for (final label in [
            'السلام عليكم ورحمة الله',
            'ABCالسلام عليكمABC وبركاته',
          ]) {
            for (var width = 30.0; width <= 160; width += 1) {
              await tester.pumpWidget(
                wholeGlyphPage(
                  label,
                  width: width,
                  style: style,
                  direction: direction,
                ),
              );
              expectWholeGlyphLine(
                tester,
                maxWidth: width,
                reason: '$label at $width',
              );
            }
          }
        },
      );
    }
  }, skip: arabicFontPath == null ? '找不到支援阿拉伯文的字型' : false);

  group('with a font whose bold glyphs are wider', () {
    setUpAll(loadWeightFont);

    testWidgets('a whole-glyph edge measures the system bold text', (
      tester,
    ) async {
      // 69 寬：一般字重放得下「Night Re」，粗體的「e」放不下，只到「Night R」。
      const label = 'Night Reader keeps the whole name';
      const width = 69.0;
      const style = TextStyle(
        fontFamily: weightFont,
        fontSize: 18,
        letterSpacing: 0,
      );
      final regular = wholeGlyphsFrom(label, style, width);
      final bold = wholeGlyphsFrom(
        label,
        style.copyWith(fontWeight: FontWeight.bold),
        width,
      );
      expect(regular.count, isNot(bold.count), reason: '粗體要換掉最後一個完整的字');

      await tester.pumpWidget(
        wholeGlyphPage(
          label,
          width: width,
          style: style,
          media: const MediaQueryData(boldText: true),
        ),
      );
      expect(
        tester.getSize(find.byType(SingleChildScrollView)).width,
        moreOrLessEquals(bold.edge),
      );
      expectWholeGlyphLine(tester, maxWidth: width);
    });
  });

  for (final emoji in ['😀', '👨‍👩‍👧', '👍🏽']) {
    testWidgets('an overflowing line that starts with $emoji keeps its ink '
        'where a fitting one has it', (tester) async {
      const style = TextStyle(fontSize: 18, height: 1.4);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(
                  key: ValueKey('fits'),
                  width: 112,
                  child: DragOverflowText(
                    child: UiText('日', style: style, maxLines: 1),
                  ),
                ),
                SizedBox(
                  key: const ValueKey('one'),
                  width: 112,
                  child: DragOverflowText(
                    child: UiText(
                      '$emoji$longLabel',
                      style: style,
                      maxLines: 1,
                    ),
                  ),
                ),
                SizedBox(
                  key: const ValueKey('two'),
                  width: 112,
                  child: DragOverflowText(
                    child: UiText(
                      '一二三四五六$emoji$longLabel',
                      style: style,
                      maxLines: 2,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      double inkShift(Finder finder) {
        final centered = tester.renderObject<RenderInkCentered>(
          find.descendant(of: finder, matching: find.byType(InkCentered)).last,
        );
        return (centered.child!.parentData! as BoxParentData).offset.dy;
      }

      final fits = inkShift(find.byKey(const ValueKey('fits')));
      expect(fits, isNot(0));
      for (final key in ['one', 'two']) {
        final line = find.descendant(
          of: find.byKey(ValueKey(key)),
          matching: find.byType(SingleChildScrollView),
        );
        final tail = tester
            .widget<RichText>(
              find.descendant(of: line, matching: find.byType(RichText)),
            )
            .text
            .toPlainText();
        expect(tail, startsWith(emoji), reason: key);
        expect(inkShift(line), moreOrLessEquals(fits), reason: key);
      }
    });
  }

  testWidgets('an overflowing interface line keeps its ink where a fitting '
      'one has it', (tester) async {
    const style = TextStyle(fontSize: 18, height: 1.4);
    Widget label(String text) => SizedBox(
      width: 112,
      child: DragOverflowText(child: UiText(text, style: style, maxLines: 1)),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [label('日'), label(longLabel)],
          ),
        ),
      ),
    );

    final labels = find.byType(DragOverflowText);
    double inkTop(int index) {
      final box = find.byType(DragOverflowText).at(index);
      final paragraph = find
          .descendant(of: box, matching: find.byType(RichText))
          .first;
      return tester.getTopLeft(paragraph).dy - tester.getTopLeft(box).dy;
    }

    expect(labels, findsNWidgets(2));
    expect(
      find.descendant(
        of: labels.at(1),
        matching: find.byType(SingleChildScrollView),
      ),
      findsOneWidget,
    );
    expect(inkTop(1), moreOrLessEquals(inkTop(0)));
  });

  group('算得出放得下的短標題不先排字', () {
    const labels = [
      '外觀與主題',
      '管理分組',
      'Night Reader 2.0',
      'WWWWWWWWWW@@@@',
      '匯入 12 個，跳過 3 個',
      '「夜讀」——設定…',
      'カタカナとひらがな',
      'ㄅㄆㄇ注音',
      '第 1 章：一個有點長的章節名稱（上）',
    ];

    testWidgets('說放得下的，照實際排出來都沒超出', (tester) async {
      await tester.runAsync(loadWeightFont);
      var claimed = 0;
      for (final label in labels) {
        for (final font in [null, weightFont]) {
          for (final spacing in [-1.0, 0.0, 2.0, 12.0]) {
            for (final scale in [0.8, 1.0, 1.3, 2.0]) {
              for (final weight in [FontWeight.w400, FontWeight.w700]) {
                final span = TextSpan(
                  text: label,
                  style: TextStyle(
                    fontSize: 17,
                    fontFamily: font,
                    fontWeight: weight,
                    letterSpacing: spacing,
                  ),
                );
                final scaler = TextScaler.linear(scale);
                final painter = TextPainter(
                  text: span,
                  textScaler: scaler,
                  textDirection: TextDirection.ltr,
                  maxLines: 1,
                )..layout();
                // 剛好放得下與差一點放不下的寬度都試，找出它開始說放得下的地方。
                for (var width = 20.0; width < 1400; width += 7) {
                  if (!surelyFitsOneLine(span, scaler, width)) continue;
                  claimed++;
                  expect(painter.width, lessThanOrEqualTo(width));
                  break;
                }
                painter.dispose();
              }
            }
          }
        }
      }
      expect(claimed, greaterThan(400));
    });

    test('字數乘字級剛好到邊界才算放得下，字距照加、負的當 0', () {
      bool fits(double width, {double? spacing, double? words}) =>
          surelyFitsOneLine(
            TextSpan(
              text: '管理分組',
              style: TextStyle(
                fontSize: 10,
                letterSpacing: spacing,
                wordSpacing: words,
              ),
            ),
            const TextScaler.linear(2),
            width,
          );
      expect(fits(120), isTrue);
      expect(fits(119.9), isFalse);
      expect(fits(160, spacing: 10), isTrue);
      expect(fits(159.9, spacing: 10), isFalse);
      expect(fits(119.9, spacing: -5), isFalse);
      expect(fits(1000, words: 1), isFalse);
    });

    test('不是單純常用字的一律先排', () {
      bool fits(InlineSpan span) => surelyFitsOneLine(
        span as TextSpan,
        TextScaler.noScaling,
        double.maxFinite,
      );
      const style = TextStyle(fontSize: 10);
      for (final text in [
        '換\n行',
        '定\t位',
        '表情😀',
        'e\u0301',
        'か\u3099',
        '零\u200B寬',
        '\u202E反向',
        'مرحبا',
        'שלום',
        'ไทย',
        '\uFDFD',
      ]) {
        expect(
          fits(TextSpan(text: text, style: style)),
          isFalse,
          reason: text,
        );
      }
      expect(
        fits(
          const TextSpan(
            style: style,
            children: [TextSpan(text: '混合')],
          ),
        ),
        isFalse,
      );
      expect(fits(const TextSpan(text: '好', style: style)), isTrue);
    });

    testWidgets('短標題只排一次字，其他的照舊先量', (tester) async {
      Future<int> scales(String label) async {
        final scaler = _CountingScaler();
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Center(
              child: SizedBox(
                key: UniqueKey(),
                width: 300,
                child: DragOverflowText(
                  child: Text(label, maxLines: 1, textScaler: scaler),
                ),
              ),
            ),
          ),
        );
        expect(dragView, findsNothing);
        return scaler.count;
      }

      final short = await scales('管理分組');
      final emoji = await scales('管理分😀');
      expect(short, lessThan(emoji));
    });
  });
}

/// 數字級換算幾次：每排一次字就要換算。
class _CountingScaler extends TextScaler {
  final calls = <double>[];

  int get count => calls.length;

  @override
  double scale(double fontSize) {
    calls.add(fontSize);
    return fontSize;
  }

  @override
  double get textScaleFactor => 1;
}

/// 測試用的字族：一般與粗體的字寬不同（Flutter SDK 內附的 Roboto）。
const weightFont = 'TestWeightRoboto';

Future<void> loadWeightFont() async {
  final root = Platform.environment['FLUTTER_ROOT'];
  if (root == null) throw StateError('沒有 FLUTTER_ROOT，找不到 SDK 內附的字型');
  final loader = FontLoader(weightFont);
  for (final name in ['Roboto-Regular.ttf', 'Roboto-Bold.ttf']) {
    // Windows 的 SDK 是小寫檔名，Linux 的是大寫；Linux 分大小寫。
    final file = [name, name.toLowerCase()]
        .map((n) => File('$root/bin/cache/artifacts/material_fonts/$n'))
        .firstWhere(
          (file) => file.existsSync(),
          orElse: () => throw StateError('找不到 SDK 內附的 $name'),
        );
    loader.addFont(Future.value(ByteData.sublistView(file.readAsBytesSync())));
  }
  await loader.load();
}

/// 測試用的字族：阿拉伯字母會連寫（系統內附、支援阿拉伯文的字型）。
const arabicFont = 'TestArabicJoined';

/// 這台電腦上第一個支援阿拉伯文的系統字型；CI 不裝字型，找不到時略過。
final arabicFontPath = [
  '/usr/share/fonts/truetype/noto/NotoSansArabic-Regular.ttf',
  '/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf',
  'C:/Windows/Fonts/arial.ttf',
  '/System/Library/Fonts/Supplemental/Arial.ttf',
].where((path) => File(path).existsSync()).firstOrNull;

Future<void> loadArabicFont() async {
  final path = arabicFontPath;
  if (path == null) return;
  final loader = FontLoader(arabicFont)
    ..addFont(Future.value(ByteData.sublistView(File(path).readAsBytesSync())));
  await loader.load();
}

/// 一行放不下、膠囊收到完整的字的頁面。
Widget wholeGlyphPage(
  String label, {
  double width = 112,
  TextStyle style = const TextStyle(fontSize: 18),
  MediaQueryData media = const MediaQueryData(),
  TextDirection direction = TextDirection.ltr,
  TextAlign? textAlign,
}) {
  return MaterialApp(
    home: MediaQuery(
      data: media,
      child: Directionality(
        textDirection: direction,
        child: Scaffold(
          body: Align(
            alignment: AlignmentDirectional.topStart,
            child: SizedBox(
              width: width,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: DragOverflowText(
                      wholeGlyphEdge: true,
                      child: Text(
                        label,
                        style: style,
                        textAlign: textAlign,
                        maxLines: 1,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// 每個字素（畫面上的一個完整字）各自的字框。
List<Rect> graphemeBoxes(
  String text,
  List<TextBox> Function(TextSelection) boxesFor,
) {
  final boxes = <Rect>[];
  var start = 0;
  for (final grapheme in text.characters) {
    final end = start + grapheme.length;
    final parts = boxesFor(TextSelection(baseOffset: start, extentOffset: end));
    start = end;
    if (parts.isEmpty) continue;
    boxes.add(
      parts.map((box) => box.toRect()).reduce((a, b) => a.expandToInclude(b)),
    );
  }
  return boxes;
}

/// 照一般排版量 [label] 由左起放得進 [maxWidth] 的完整字：幾個字、最後
/// 一個的右緣。
({int count, double edge}) wholeGlyphsFrom(
  String label,
  TextStyle style,
  double maxWidth,
) {
  final painter = TextPainter(
    text: TextSpan(text: label, style: style),
    textDirection: TextDirection.ltr,
  )..layout();
  final boxes = graphemeBoxes(label, painter.getBoxesForSelection);
  painter.dispose();
  final rights = boxes.map((box) => box.right).where((r) => r <= maxWidth);
  return (count: rights.length, edge: rights.reduce(math.max));
}

/// 停著的那一行只露出完整的字：沒有字被裁切邊切到一半，而且從起始邊算起，
/// 下一個字就放不進 [maxWidth]（一個完整的字都放不下時照 [maxWidth]）。
void expectWholeGlyphLine(
  WidgetTester tester, {
  required double maxWidth,
  String? reason,
}) {
  final line = find.byType(SingleChildScrollView);
  final paragraph = tester.renderObject<RenderParagraph>(
    find.descendant(of: line, matching: find.byType(RichText)),
  );
  final visible = tester.getRect(line);
  final transform = paragraph.getTransformTo(null);
  final boxes = graphemeBoxes(
    paragraph.text.toPlainText(),
    paragraph.getBoxesForSelection,
  ).map((box) => MatrixUtils.transformRect(transform, box)).toList();
  const epsilon = 0.01;

  // 由左往右排時從左邊算起，由右往左時從右邊算起。
  final ltr = Directionality.of(tester.element(line)) == TextDirection.ltr;
  double far(Rect box) =>
      ltr ? box.right - visible.left : visible.right - box.left;
  double near(Rect box) =>
      ltr ? box.left - visible.left : visible.right - box.right;
  final hidden = boxes.where((box) => far(box) > maxWidth + epsilon);
  final fits = boxes.any((box) => far(box) <= maxWidth + epsilon);
  // 裁切邊落在兩個字之間的空隙時，整個欄寬都只露出完整的字。
  final expected = fits
      ? math.min(hidden.map(near).reduce(math.min), maxWidth)
      : maxWidth;
  expect(visible.width, moreOrLessEquals(expected), reason: reason);
  if (!fits) return;
  // 起點那一側照字型原本的位置，只看裁切邊。
  final clip = ltr ? visible.right : visible.left;
  for (final box in boxes) {
    final cut = box.left < clip - epsilon && box.right > clip + epsilon;
    expect(cut, isFalse, reason: '$reason: $box 被裁切邊切到一半');
  }
}

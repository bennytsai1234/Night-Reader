import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';
import 'package:night_reader/features/reader/text_view/core/text_view_types.dart';
import 'package:night_reader/features/reader/text_view/view/cached_block_widget.dart';
import 'package:night_reader/features/reader/text_view/view/reader_scroll_view.dart';

import '../../../support/reader_interaction.dart';

const _step = Duration(microseconds: 8333);

String _paragraph(int index, int length) =>
    '第${index.toString().padLeft(3, '0')}段${'文' * (length - 6)}。';

void main() {
  testWidgets('同一章在長捲後送達與直接開書，文字分塊及高度相同', (tester) async {
    final body = [for (var i = 0; i < 8; i++) _paragraph(i, 440)].join('\n');
    List<BlockMetrics?> firstBlocks() {
      final view = tester.widget<ReaderScrollView>(
        find.byType(ReaderScrollView),
      );
      return [
        for (var i = 1; i <= 6; i++)
          view.documentIndex.metricsFor(
            BlockKey(chapterIndex: 1, blockIndex: i),
          ),
      ];
    }

    final (reader, _, next) = await _atFrontier(tester);
    next.complete(body);
    await tester.pumpAndSettle(_step);
    final late = firstBlocks();
    expect(late, everyElement(isNotNull));
    await tester.pumpWidget(const SizedBox.shrink());
    await reader.pumpReader(
      tester,
      customRuntime: makeReaderRuntime(
        chapterCount: 2,
        initialLocation: const ReaderLocation(chapterIndex: 1, charOffset: 0),
        contentLoader: (i, chapter) =>
            Future.value(i == 1 ? body : chapter.content),
      ),
    );
    await tester.pumpAndSettle(_step);
    expect(firstBlocks(), late);
  });

  testWidgets('靜止後快速拖動，這一幀就把剛排好的下一段接進可捲範圍', (tester) async {
    final reader = ReaderInteractionHarness();
    await reader.pumpReader(tester);
    await tester.pumpAndSettle(_step);
    final position = reader.scrollPosition(tester);
    final edge = position.maxScrollExtent;
    final gesture = await tester.startGesture(const Offset(160, 510));
    await gesture.moveBy(const Offset(0, -32), timeStamp: _step);
    await gesture.moveBy(const Offset(0, -1800), timeStamp: _step * 2);
    await tester.pump(_step);
    expect(position.maxScrollExtent, greaterThan(edge));
    await gesture.cancel();
    await tester.pumpAndSettle(_step);
  });

  testWidgets('反捲接近章界時先接上上章末段，補排後畫面與進度都不移動', (tester) async {
    final reader = ReaderInteractionHarness();
    final previous = Completer<String?>();
    await reader.pumpReader(
      tester,
      customRuntime: makeReaderRuntime(
        chapterCount: 2,
        paragraphs: 140,
        initialLocation: const ReaderLocation(chapterIndex: 1, charOffset: 800),
        contentLoader: (i, chapter) =>
            i == 0 ? previous.future : Future.value(chapter.content),
      ),
    );
    await tester.pumpAndSettle(_step);
    final position = reader.scrollPosition(tester);
    final view = tester.widget<ReaderScrollView>(find.byType(ReaderScrollView));
    final index = view.documentIndex;
    const first = BlockKey(chapterIndex: 1, blockIndex: 0);
    const tail = BlockKey(chapterIndex: 0, blockIndex: 3);
    final seam = index.topOf(first)!;
    position.jumpTo(seam + 3650);
    await tester.pumpAndSettle(_step);
    final gesture = await tester.startGesture(const Offset(160, 60));
    await gesture.moveBy(const Offset(0, 32), timeStamp: _step);
    await gesture.moveBy(const Offset(0, 400), timeStamp: _step * 2);
    await tester.pump(_step);
    // 上一章仍在三千點的視窗外，照這個速度下一幀就要排到章尾。
    expect(position.pixels - seam, inExclusiveRange(3000, 3400));
    final before = _visible();
    final progress = reader.runtime.captureVisibleLocation()!;
    final offset = position.pixels;
    previous.complete('第一段。\n第二段。\n最後一段。');
    await tester.pump(_step);
    await tester.pumpAndSettle(_step);
    expect(index.bottomOf(tail), closeTo(seam, 0.001));
    expect(index.topOf(first), seam);
    expect(position.minScrollExtent, closeTo(index.topOf(tail)!, 0.001));
    expect(index.topOf(const BlockKey(chapterIndex: 0, blockIndex: 2)), isNull);
    expect(position.pixels, offset);
    expect(_visible(), before);
    expect(reader.runtime.captureVisibleLocation(), progress);
    // 真的捲進預排範圍後才補完上章，原路回來仍是同一頁。
    await gesture.moveBy(const Offset(0, 500), timeStamp: _step * 3);
    await tester.pumpAndSettle(_step);
    expect(
      index.topOf(const BlockKey(chapterIndex: 0, blockIndex: 0)),
      isNotNull,
    );
    await gesture.moveBy(const Offset(0, -500), timeStamp: _step * 4);
    await tester.pumpAndSettle(_step);
    expect(index.topOf(first), seam);
    expect(position.pixels, offset);
    expect(_visible(), before);
    expect(reader.runtime.captureVisibleLocation(), progress);
    await gesture.cancel();
    await tester.pumpAndSettle(_step);
  });

  testWidgets('連續捲過章界再捲回，上一章原本看得到的段落都還在畫面上', (tester) async {
    final (reader, position, next) = await _atFrontier(tester);
    final (move, release) = await _dragToEdge(tester, position);
    final previous = _visible().keys.toSet();
    expect(previous, isNotEmpty);
    expect(previous.every((key) => key.chapterIndex == 0), isTrue);
    next.complete([for (var i = 0; i < 100; i++) _paragraph(i, 80)].join('\n'));
    for (var i = 0; i < 70; i++) {
      await move(-16);
      _visible();
    }
    expect(reader.runtime.state.visibleLocation.chapterIndex, 1);
    for (var i = 0; i < 70; i++) {
      await move(16);
      _visible();
    }
    expect(reader.runtime.state.visibleLocation.chapterIndex, 0);
    expect(_visible().keys, containsAll(previous));
    await release(cancel: true);
    await tester.pumpAndSettle(_step);
  });

  for (final count in [20, 80, 200]) {
    testWidgets('章末持續拖動，1600 字分 $count 段時先接上章首', (tester) async {
      final result = await _crossChapter(tester, [
        for (var i = 0; i < count; i++) _paragraph(i, 1600 ~/ count),
      ]);
      expect(result.motion, lessThanOrEqualTo(10));
      expect(result.body, lessThanOrEqualTo(14));
    });
  }

  testWidgets('相同章首只加長章尾，第一段出現的時間不跟著延長', (tester) async {
    final prefix = [for (var i = 0; i < 20; i++) _paragraph(i, 80)];
    final short = await _crossChapter(tester, prefix);
    await tester.pumpWidget(const SizedBox.shrink());
    final long = await _crossChapter(tester, [
      ...prefix,
      for (var i = 20; i < 200; i++) _paragraph(i, 80),
    ]);
    expect(long.motion, lessThanOrEqualTo(short.motion + 2));
    expect(long.body, lessThanOrEqualTo(short.body + 2));
  });

  testWidgets('長章從中段開，不等章尾排完就能讀，排完後畫面不動、往回捲接得上', (tester) async {
    // 慢到章尾在捲動期間都排不完。
    useFixedLayoutCost(20);
    // 一行的行首，捲動後重新量到的位置才會是同一個字。
    const stop = 7999;
    Future<(ReaderInteractionHarness, int)> open(int count) async {
      final body = [for (var i = 0; i < count; i++) _paragraph(i, 80)];
      final reader = ReaderInteractionHarness();
      await reader.pumpReader(
        tester,
        waitForOpen: false,
        customRuntime: makeReaderRuntime(
          initialLocation: const ReaderLocation(
            chapterIndex: 1,
            charOffset: stop,
          ),
          contentLoader: (i, chapter) =>
              Future.value(i == 1 ? body.join('\n') : chapter.content),
        ),
      );
      var frames = 0;
      while (!reader.runtime.state.hasStableWorld && frames < 2000) {
        await tester.pump(_step);
        frames += 1;
      }
      return (reader, frames);
    }

    // 停點之後只多一點，剛好夠預備範圍。
    final (_, short) = await open(180);
    await tester.pumpWidget(const SizedBox.shrink());
    final (reader, long) = await open(6000);
    debugPrint('停點相同，短章 $short 幀、長章 $long 幀');
    expect(long, lessThan(short * 2 + 20));
    expect(reader.runtime.state.visibleLocation.charOffset, stop);

    await reader.settle(tester);
    final position = reader.scrollPosition(tester);
    final start = position.pixels;
    final before = _visible();
    final progress = reader.runtime.captureVisibleLocation();
    // 章尾還在排時往回捲、再捲回來。
    final gesture = await tester.startGesture(const Offset(160, 60));
    await gesture.moveBy(const Offset(0, 32), timeStamp: _step);
    for (var i = 0; i < 40; i++) {
      await gesture.moveBy(const Offset(0, 60), timeStamp: _step * (i + 2));
      await tester.pump(_step);
      _visible();
    }
    for (var i = 0; i < 40; i++) {
      await gesture.moveBy(const Offset(0, -60), timeStamp: _step * (i + 42));
      await tester.pump(_step);
      _visible();
    }
    await gesture.moveBy(const Offset(0, -32), timeStamp: _step * 82);
    // 手指還按著，等章尾排完。還要很多幀，表示剛才整段捲動時章尾都沒排完。
    final rest = await tester.pumpAndSettle(_step);
    debugPrint('捲回來後章尾又排了 $rest 幀');
    expect(rest, greaterThan(20));
    expect(position.pixels, closeTo(start, 0.01));
    expect(_visible(), before);
    expect(reader.runtime.captureVisibleLocation(), progress);
    await gesture.cancel();
    await tester.pumpAndSettle(_step);
  });

  testWidgets('停在長章最後一字，等整章排好才定位到章尾', (tester) async {
    final body = [for (var i = 0; i < 400; i++) _paragraph(i, 80)].join('\n');
    final reader = ReaderInteractionHarness();
    await reader.pumpReader(
      tester,
      customRuntime: makeReaderRuntime(
        chapterCount: 2,
        // 超過章長的位置會收到章尾。
        initialLocation: ReaderLocation(
          chapterIndex: 1,
          charOffset: body.length * 2,
        ),
        contentLoader: (i, chapter) =>
            Future.value(i == 1 ? body : chapter.content),
      ),
    );
    await reader.settle(tester);
    // 章末留白在最後一字下面，最後一段仍要看得到。
    final last = find.byWidgetPredicate(
      (widget) =>
          widget is CachedBlockWidget &&
          widget.blockKey == const BlockKey(chapterIndex: 1, blockIndex: 800),
    );
    expect(tester.getTopLeft(last).dy, inExclusiveRange(0, 600));
  });

  testWidgets('翻頁已經在等下一章，收到正文後只要一屏排好就開始翻', (tester) async {
    final (reader, position, next) = await _atFrontier(tester);
    final start = position.pixels;
    final turn = reader.viewport.moveToNextPage!();
    await tester.pump(_step);
    next.complete([for (var i = 0; i < 900; i++) _paragraph(i, 80)].join('\n'));
    for (var frame = 0; frame < 30 && position.pixels == start; frame++) {
      await tester.pump(_step);
    }
    final began = position.pixels > start;
    await tester.pumpAndSettle(_step);
    expect(await turn, isTrue);
    expect(began, isTrue);
  });

  testWidgets('章尾仍在排時反向拖回，同一位置的文字不跳動、視窗沒有缺口', (tester) async {
    final (_, position, next) = await _atFrontier(tester);
    final edge = position.maxScrollExtent;
    final (move, release) = await _dragToEdge(tester, position);
    next.complete([for (var i = 0; i < 500; i++) _paragraph(i, 80)].join('\n'));
    for (var i = 0; i < 12 && position.pixels <= edge; i++) {
      await move(-1);
    }
    final start = position.pixels;
    expect(start, greaterThan(edge));
    final frames = [_visible()];
    for (var i = 1; i <= 90; i++) {
      await move(-8);
      expect(position.pixels, closeTo(start + i * 8, 0.01));
      frames.add(_visible());
    }
    expect(frames.last.keys.every((key) => key.chapterIndex == 1), isTrue);
    for (var i = 89; i >= 0; i--) {
      await move(8);
      expect(position.pixels, closeTo(start + i * 8, 0.01));
      expect(_visible(), frames[i]);
    }
    await move(32);
    expect(_visible().keys.every((key) => key.chapterIndex == 0), isTrue);
    await release();
    await tester.pumpAndSettle(_step);
  });

  testWidgets('讀到還在排版的章首就跳到遠章，再定位回原字，段落仍在原位', (tester) async {
    double paintOffset() {
      final alignment = tester.renderObject<RenderReaderPixelAlignment>(
        find.byType(ReaderPixelAlignment),
      );
      return alignment.child!
          .localToGlobal(Offset.zero, ancestor: alignment)
          .dy;
    }

    final (reader, position, next) = await _atFrontier(tester, chapterCount: 8);
    final (move, release) = await _dragToEdge(tester, position);
    next.complete([for (var i = 0; i < 500; i++) _paragraph(i, 80)].join('\n'));
    for (var tick = 0; tick < 70; tick++) {
      await move(-16);
    }
    await release(cancel: true);
    await tester.pump(_step);
    final location = reader.runtime.state.visibleLocation;
    expect(location.chapterIndex, 1);
    expect(location.charOffset, greaterThan(0));
    final before = _visible();
    final beforePaint = paintOffset();
    final jump = reader.runtime.jumpToChapter(7);
    await tester.pumpAndSettle(_step);
    await jump;
    expect(reader.runtime.state.visibleLocation.chapterIndex, 7);
    expect(_visible().keys.every((key) => key.chapterIndex == 7), isTrue);
    final back = reader.runtime.jumpToLocation(location);
    await tester.pumpAndSettle(_step);
    expect(await back, isTrue);
    final restored = reader.runtime.state.visibleLocation;
    expect(restored.chapterIndex, location.chapterIndex);
    expect(restored.charOffset, location.charOffset);
    expect(restored.visualOffsetPx, closeTo(location.visualOffsetPx, 0.5));
    // 跳章從另一段重新起算文件位置，段落仍落在原來的實體像素上。
    final after = _visible();
    expect(after.keys, unorderedEquals(before.keys));
    final shift = after[before.keys.first]! - before.values.first;
    final afterPaint = paintOffset();
    expect(shift, closeTo(afterPaint - beforePaint, 0.001));
    expect(shift, closeTo(0, 0.001));
    for (final entry in before.entries) {
      expect(after[entry.key]! - entry.value, closeTo(shift, 0.001));
    }
    // 每次沿用上次讀到的位置，不能用第一筆位置覆寫可能累積的偏差。
    var last = restored;
    final shifts = <double>[shift];
    for (var round = 0; round < 10; round++) {
      await tester.pumpWidget(const SizedBox.shrink());
      await reader.pumpReader(
        tester,
        customRuntime: makeReaderRuntime(
          chapterCount: 8,
          paragraphs: 76,
          initialLocation: last,
          contentLoader: (i, chapter) =>
              i == 1 ? next.future : Future.value(chapter.content),
        ),
      );
      await tester.pumpAndSettle(_step);
      last = reader.runtime.state.visibleLocation;
      expect(last.chapterIndex, location.chapterIndex);
      expect(last.charOffset, location.charOffset);
      expect(last.visualOffsetPx, closeTo(restored.visualOffsetPx, 0.001));
      final current = _visible();
      expect(current.keys, unorderedEquals(after.keys));
      for (final entry in after.entries) {
        expect(current[entry.key], closeTo(entry.value, 0.001));
      }
      shifts.add(current[before.keys.first]! - before.values.first);
    }
    debugPrint('整頁繪製位移 $beforePaint → $afterPaint，定位後重建 10 次的差距 $shifts');
  });
}

Map<BlockKey, double> _visible() {
  final visible = <BlockKey, double>{};
  final boxes = <Rect>[];
  for (final element in find.byType(CachedBlockWidget).evaluate()) {
    final widget = element.widget as CachedBlockWidget;
    final box = element.renderObject! as RenderBox;
    final rect = box.localToGlobal(Offset.zero) & box.size;
    if (rect.top >= readerTestSize.height || rect.bottom <= 0) continue;
    expect(
      widget.paragraphCache.contains(widget.blockKey, widget.epoch),
      isTrue,
    );
    visible[widget.blockKey] = rect.top;
    boxes.add(rect);
  }
  boxes.sort((a, b) => a.top.compareTo(b.top));
  expect(boxes.first.top, lessThanOrEqualTo(0.01));
  for (var i = 1; i < boxes.length; i++) {
    expect(boxes[i].top, closeTo(boxes[i - 1].bottom, 0.01));
  }
  expect(boxes.last.bottom, greaterThanOrEqualTo(readerTestSize.height - 0.01));
  return visible;
}

Future<(ReaderInteractionHarness, ScrollPosition, Completer<String?>)>
_atFrontier(WidgetTester tester, {int chapterCount = 2}) async {
  final reader = ReaderInteractionHarness();
  final next = Completer<String?>();
  await reader.pumpReader(
    tester,
    customRuntime: makeReaderRuntime(
      chapterCount: chapterCount,
      paragraphs: 76,
      contentLoader: (i, chapter) =>
          i == 1 ? next.future : Future.value(chapter.content),
    ),
  );
  final position = reader.scrollPosition(tester);
  for (var i = 0; i < 24; i++) {
    final end = position.maxScrollExtent;
    position.jumpTo(end);
    await tester.pumpAndSettle(_step);
    if (position.maxScrollExtent == end) break;
  }
  return (reader, position, next);
}

Future<(Future<void> Function(double), Future<void> Function({bool cancel}))>
_dragToEdge(WidgetTester tester, ScrollPosition position) async {
  final start = position.maxScrollExtent;
  position.jumpTo(start - 55);
  await tester.pump(_step);
  final gesture = await tester.startGesture(const Offset(165, 520));
  var tick = 0;
  Future<void> move(double dy) async {
    await gesture.moveBy(Offset(0, dy), timeStamp: _step * ++tick);
    await tester.pump(_step);
  }

  await move(-32);
  await move(-68);
  expect(position.pixels, closeTo(start, 0.01));
  expect(position.isScrollingNotifier.value, isTrue);
  Future<void> release({bool cancel = false}) =>
      cancel ? gesture.cancel() : gesture.up(timeStamp: _step * ++tick);
  return (move, release);
}

Future<({int motion, int body})> _crossChapter(
  WidgetTester tester,
  List<String> paragraphs,
) async {
  final (reader, position, next) = await _atFrontier(tester);
  final start = position.maxScrollExtent;
  final (move, release) = await _dragToEdge(tester, position);
  next.complete(paragraphs.join('\n'));
  int? motion;
  int? body;
  for (var i = 1; i <= 340; i++) {
    await move(motion == null ? -1 : -32);
    if (i == 1) {
      expect(
        reader.runtime.repository.cachedContent(1)?.paragraphs,
        paragraphs,
      );
    }
    if (position.pixels > start + 0.01) motion ??= i;
    if (motion == null) continue;
    if (_visible().containsKey(
      const BlockKey(chapterIndex: 1, blockIndex: 1),
    )) {
      body = i;
      break;
    }
  }
  await release();
  await tester.pumpAndSettle(_step);
  debugPrint(
    '跨章 ${paragraphs.length} 段 ${paragraphs.join().length} 字，'
    '收到正文 1，恢復移動 $motion，首段可見 $body',
  );
  return (motion: motion!, body: body!);
}

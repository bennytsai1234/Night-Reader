import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show PictureRecorder;

import 'package:night_reader/features/reader/book_map/book_map_ink.dart';
import 'package:night_reader/features/reader/book_map/book_map_scene.dart';
import 'package:night_reader/shared/theme/app_style.dart';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/models/reading/chapter_trace.dart';
import 'package:night_reader/core/models/reading/text_ranges.dart';
import 'package:night_reader/features/reader/book_map/book_map_camera.dart';
import 'package:night_reader/features/reader/book_map/book_map_layout.dart';
import 'package:night_reader/features/reader/book_map/book_map_outline.dart';
import 'package:night_reader/features/reader/book_map/book_map_trace.dart';

const _area = Size(353, 740);
const BookMapMetrics _metrics = (
  lineChars: 10,
  lineExtent: 30,
  paragraphGap: 15,
  indent: 2,
);

void main() {
  test('同一章裡看過、聽過、以前看過的範圍各自分段，相同的接成一段', () {
    ChapterTrace row(TextRanges seen, TextRanges heard, TextRanges before) =>
        ChapterTrace(
          bookName: '夜航',
          bookAuthor: '某人',
          chapterUrl: 'https://a.test/3',
          textId: 't',
          chapterTitle: '第三章',
          chapterIndex: 3,
          textLength: 100,
          seen: seen,
          heard: heard,
          before: before,
        );
    final rows = {
      2: row(TextRanges([(0, 100)]), TextRanges.empty, TextRanges.empty),
      3: row(
        TextRanges([(0, 40)]),
        TextRanges([(40, 70)]),
        TextRanges([(20, 60)]),
      ),
    };
    final trace = BookMapTrace((chapter) => rows[chapter]);
    expect(trace.partsOf(0), [(from: 0.0, to: 1.0, marks: 0)]);
    expect(trace.partsOf(2), [(from: 0.0, to: 1.0, marks: BookMapMark.seen)]);
    expect(trace.partsOf(3), [
      (from: 0.0, to: .2, marks: BookMapMark.seen),
      (from: .2, to: .4, marks: BookMapMark.seen | BookMapMark.before),
      (from: .4, to: .6, marks: BookMapMark.heard | BookMapMark.before),
      (from: .6, to: .7, marks: BookMapMark.heard),
      (from: .7, to: 1.0, marks: 0),
    ]);
  });

  test('鏡頭從正文走到整本書，兩端都看得到的點在畫面上走直線', () {
    const screen = Size(400, 800);
    const near = BookMapCamera(Offset(3000, 9000), 1);
    const far = BookMapCamera(Offset(10000, 20000), .02);
    final path = [
      for (var i = 0; i <= 50; i++)
        BookMapCamera.lerp(
          near,
          far,
          i / 50,
        ).toScreen(const Offset(3000, 9000), screen),
    ];
    final end = path.last;
    for (final point in path) {
      final along = end - path.first;
      final off = point - path.first;
      expect((along.dx * off.dy - along.dy * off.dx).abs(), lessThan(.01));
      expect(off.distance, lessThanOrEqualTo(along.distance + .01));
    }
    final back = far.toWorld(far.toScreen(const Offset(5, 7), screen), screen);
    expect((back - const Offset(5, 7)).distance, lessThan(1e-6));
  });

  for (final count in [1, 2, 37, 800, 3200]) {
    test('$count 章不重疊、塞得進畫面，範圍查詢與逐章比對相同', () {
      final random = math.Random(count);
      final heights = Float64List.fromList([
        for (var i = 0; i < count; i++) 200 + random.nextDouble() * 5000,
      ]);
      final layout = BookMapLayout.arrange(
        heights: heights,
        chapterWidth: 393,
        area: _area,
      );
      expect(layout.length, count);
      final book = Offset.zero & layout.size;
      for (var i = 0; i < count; i++) {
        final rect = layout.rectOf(i);
        expect(rect.width, moreOrLessEquals(393, epsilon: 1e-6));
        expect(rect.left, greaterThanOrEqualTo(-1e-6));
        expect(rect.top, greaterThanOrEqualTo(-1e-6));
        expect(rect.right, lessThanOrEqualTo(book.right + 1e-6));
        expect(rect.bottom, lessThanOrEqualTo(book.bottom + 1e-6));
        if (i > 0) {
          expect(rect.overlaps(layout.rectOf(i - 1)), isFalse);
        }
      }
      if (count >= 800) {
        final fill =
            math.min(_area.width / book.width, _area.height / book.height) /
            math.max(_area.width / book.width, _area.height / book.height);
        expect(fill, greaterThan(.75), reason: '整本攤開時兩邊留白太多');
      }
      for (var round = 0; round < 40; round++) {
        final view = Rect.fromCenter(
          center: Offset(
            random.nextDouble() * book.width,
            random.nextDouble() * book.height,
          ),
          width: 400 + random.nextDouble() * 4000,
          height: 800 + random.nextDouble() * 8000,
        );
        final expected = [
          for (var i = 0; i < count; i++)
            if (view.overlaps(layout.rectOf(i))) i,
        ];
        expect(layout.chaptersIn(view, limit: count), containsAll(expected));
        if (expected.length > 1) {
          expect(layout.chaptersIn(view, limit: expected.length - 1), isNull);
        }
      }
      final spot = layout.nearest(layout.pointOf(count - 1, .3));
      expect(spot.chapter, count - 1);
      expect(spot.fraction, closeTo(.3, 1e-6));
    });
  }

  test('只有章名或插圖的章節沒有文字線條，放大時也能畫完', () {
    final outlines = BookMapOutlines(
      metrics: _metrics,
      readStored: (_) async => null,
      onTextArrived: () {},
    )..add(0, const []);
    final layout = BookMapLayout.arrange(
      heights: Float64List.fromList([200]),
      chapterWidth: 350,
      area: _area,
    );
    final scene = BookMapScene(
      layout: layout,
      outlines: outlines,
      ink: BookMapInk.of(AppStyle.paper.light),
      trace: BookMapTrace((_) => null),
      titleOf: (_) => '卷一',
      missingLabel: '未下載',
      textStyle: const TextStyle(),
      textDirection: TextDirection.ltr,
      textScaler: TextScaler.noScaling,
      topReserved: 50,
      inset: 12,
      lineExtent: 30,
    );
    addTearDown(scene.dispose);
    final recorder = PictureRecorder();
    scene.paint(
      Canvas(recorder),
      _area,
      BookMapCamera(layout.size.center(Offset.zero), 1),
    );
    recorder.endRecording().dispose();
  });

  test('段落輪廓照字數切行，縮排與最後一行的長短都留著', () {
    final outline = BookMapOutline.fromParagraphs([
      '一' * 18,
      '',
      '二' * 3,
    ], _metrics);
    expect(outline.lineCount, 3);
    expect(outline.textLength, 21);
    expect(outline.leftOf(0), closeTo(.2, 1e-6));
    expect(outline.rightOf(0), 1);
    expect(outline.leftOf(1), 0);
    expect(outline.rightOf(1), 1);
    expect(outline.rightOf(2), closeTo(.5, 1e-6));
    expect(
      (outline.topOf(2) - outline.topOf(1)) * outline.height,
      closeTo(45, 1e-3),
    );
  });

  test('輪廓由近到遠讀，沒有正文的不重讀，留著的章數有上限', () async {
    final reads = <int>[];
    var arrivals = 0;
    final outlines = BookMapOutlines(
      metrics: _metrics,
      readStored: (chapter) async {
        reads.add(chapter);
        return chapter == 1 ? null : '第 $chapter 章\n一段字';
      },
      onTextArrived: () => arrivals++,
    );
    addTearDown(outlines.dispose);
    outlines.want([0, 1, 2]);
    await pumpEventQueue();
    outlines.want([0, 1, 2]);
    await pumpEventQueue();
    expect(reads, [0, 1, 2]);
    expect(arrivals, 2);
    while (outlines.prepare() != null) {}
    expect(outlines[0], isNotNull);
    expect(outlines[1], isNull);

    // 鏡頭動起來：讀到一半的讀完，後面的等停住才開始。
    reads.clear();
    outlines
      ..want([5, 6, 7, 8, 9])
      ..hold();
    await pumpEventQueue();
    expect(reads.length, lessThan(5));
    outlines.want([5, 6, 7, 8, 9]);
    await pumpEventQueue();
    expect(reads, [5, 6, 7, 8, 9]);

    for (var start = 10; start < 200; start += 10) {
      outlines.want([for (var i = 0; i < 10; i++) start + i]);
      await pumpEventQueue();
      while (outlines.prepare() != null) {}
    }
    final kept = [
      for (var i = 0; i < 200; i++)
        if (outlines[i] != null) i,
    ];
    expect(kept, hasLength(48));
    expect(kept, containsAll([for (var i = 190; i < 200; i++) i]));
  });
}

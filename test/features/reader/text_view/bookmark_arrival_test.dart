// 加書籤：短線長出來、那一句亮一下再退掉。只重畫書籤那一層，最後停在和
// 一打開書就有書籤時一樣的畫面。

import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/models/reading/highlight.dart';
import 'package:night_reader/features/reader/features/tts/reader_tts_highlight.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';
import 'package:night_reader/features/reader/text_view/overlay/bookmark_marks.dart';
import 'package:night_reader/features/reader/text_view/overlay/highlight_marks.dart';
import 'package:night_reader/features/reader/text_view/reader_text_view.dart';
import 'package:night_reader/features/reader/text_view/text/text_preprocessor.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';

import '../../../support/reader_interaction.dart';

const _first = '東風把書頁吹到桌角，小河的對岸有人趁著夜色前來敲門，敲了三下。';
const _second = '門裡的人沒有答應。';
const _paragraph = '$_first$_second';

ReaderMark _mark(int id, int offset) =>
    (id: id, location: ReaderLocation(chapterIndex: 0, charOffset: offset));

void main() {
  const frame = Duration(milliseconds: 16);

  late ValueNotifier<List<ReaderMark>?> marks;
  late ValueNotifier<List<ReaderHighlightMark>> highlights;

  /// 第一段、第二段正文從第幾個字開始。
  late int body;
  late int second;

  setUp(() {
    marks = ValueNotifier(const []);
    highlights = ValueNotifier(const []);
  });
  tearDown(() {
    marks.dispose();
    highlights.dispose();
  });

  Future<void> show(
    WidgetTester tester, {
    bool still = false,
    bool reading = false,
  }) async {
    useFixedLayoutCost(2);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = readerTestSize;
    addTearDown(tester.view.reset);
    final runtime = makeReaderRuntime(
      chapterCount: 2,
      contentLoader: (_, _) async =>
          [for (var i = 0; i < 60; i++) _paragraph].join('\n'),
    );
    addTearDown(() => disposeReaderRuntime(runtime));
    final content = await runtime.repository.loadContent(0);
    body = content.displayText.indexOf(_first);
    second = content.displayText.indexOf(_first, body + 1);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: still),
          child: child!,
        ),
        home: ReaderRuntimeOwner(
          runtime: runtime,
          child: ReaderTextView(
            runtime: runtime,
            backgroundColor: Colors.white,
            textColor: Colors.black,
            style: readerTestStyle,
            marks: marks,
            highlights: highlights,
            ttsHighlight: reading
                ? ReaderTtsHighlight(
                    chapterIndex: 0,
                    sentenceStart: body,
                    sentenceEnd: body + _first.length,
                  )
                : null,
            enableDiskCache: false,
            preprocessor: const TextPreprocessor(useIsolate: false),
          ),
        ),
      ),
    );
    unawaited(runtime.openBook());
    await ReaderInteractionHarness().settle(tester);
  }

  List<Animation<double>> glows(WidgetTester tester) => [
    for (final overlay in tester.widgetList<BookmarkFlashOverlay>(
      find.byType(BookmarkFlashOverlay),
    ))
      for (final sentence in overlay.sentences) sentence.glow,
  ];
  double grown(WidgetTester tester, [int line = 0]) =>
      tester
          .widget<BookmarkMarksOverlay>(find.byType(BookmarkMarksOverlay))
          .growth[line]
          ?.value ??
      1;

  Future<List<int>> pixels(WidgetTester tester) async {
    final view = tester.renderObject(find.byType(View).first);
    final layer = view.debugLayer! as OffsetLayer;
    final data = await tester.runAsync(() async {
      final image = await layer.toImage(view.paintBounds);
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      image.dispose();
      return data;
    });
    return data!.buffer.asUint8List();
  }

  /// 正文第一段那幾行的左右留白內、字行之間的底色：取第一行字上緣一點。
  Future<Color> washAt(WidgetTester tester, Rect row) async {
    final bytes = await pixels(tester);
    final width = readerTestSize.width.round();
    final at = (row.top.round() + 1) * width + row.left.round() + 1;
    return Color.fromARGB(
      bytes[at * 4 + 3],
      bytes[at * 4],
      bytes[at * 4 + 1],
      bytes[at * 4 + 2],
    );
  }

  testWidgets('等選單讓開才開始，短線長好、那一句亮過又退掉，停在一打開就有書籤時的樣子', (tester) async {
    await show(tester);
    marks.value = [_mark(1, body)];
    await tester.pump();
    await tester.pump(AppMotion.readerMenuOut);
    expect(grown(tester), 0);
    expect(glows(tester).single.value, 0);

    var peak = 0.0;
    var last = 0.0;
    for (var i = 0; i < 70 && glows(tester).isNotEmpty; i++) {
      await tester.pump(frame);
      expect(grown(tester), greaterThanOrEqualTo(last));
      last = grown(tester);
      for (final glow in glows(tester)) {
        if (glow.value > peak) peak = glow.value;
      }
    }
    expect(last, 1);
    expect(peak, greaterThan(0.95));
    expect(glows(tester), isEmpty);
    expect(SchedulerBinding.instance.transientCallbackCount, 0);

    final settled = await pixels(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    await show(tester);
    expect(find.byType(BookmarkFlashOverlay), findsNothing);
    expect(await pixels(tester), settled, reason: '最後一幀就是靜止的樣子');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('亮的是整句，跨兩行也連成一塊；只重畫，不重建也不排版', (tester) async {
    await show(tester);
    // 書籤在句子中間，亮的還是整句。
    marks.value = [_mark(1, body + 5)];
    await tester.pump();
    final rows = tester
        .widget<BookmarkFlashOverlay>(find.byType(BookmarkFlashOverlay))
        .sentences
        .single
        .rows;
    expect(rows.length, greaterThan(1));
    for (final (i, row) in rows.skip(1).indexed) {
      expect(row.top - rows[i].bottom, lessThan(row.height));
    }
    await tester.pump(AppMotion.readerMenuOut);

    final built = <Element>[];
    final laidOut = <String>[];
    final print = debugPrint;
    debugOnRebuildDirtyWidget = (element, _) => built.add(element);
    debugPrintLayouts = true;
    debugPrint = (line, {wrapWidth}) {
      if (line?.startsWith('Laying out') ?? false) laidOut.add(line!);
    };
    try {
      for (var i = 0; i < 40; i++) {
        await tester.pump(frame);
      }
    } finally {
      debugOnRebuildDirtyWidget = null;
      debugPrintLayouts = false;
      debugPrint = print;
    }
    expect(built, isEmpty);
    expect(laidOut, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('書籤在章首：亮的是章名那一行', (tester) async {
    await show(tester);
    marks.value = [_mark(1, 0)];
    await tester.pump();
    final flash = tester.widget<BookmarkFlashOverlay>(
      find.byType(BookmarkFlashOverlay),
    );
    expect(flash.sentences.single.rows, hasLength(1));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final reading in [false, true]) {
    testWidgets('那一句${reading ? '正在朗讀' : '已經標註'}：不疊成更深的一塊', (tester) async {
      await show(tester, reading: reading);
      if (!reading) {
        highlights.value = [
          (
            id: 1,
            location: ReaderLocation(chapterIndex: 0, charOffset: body),
            length: _first.length,
            unanchoredQuote: null,
            color: HighlightColor.amber,
            style: HighlightStyle.fill,
          ),
        ];
      }
      await tester.pump();
      marks.value = [_mark(1, body)];
      await tester.pump();
      final row = tester
          .widget<BookmarkFlashOverlay>(find.byType(BookmarkFlashOverlay))
          .sentences
          .single
          .rows
          .first;
      final before = await washAt(tester, row);
      expect(before, isNot(const Color(0xFFFFFFFF)));
      await tester.pump(AppMotion.bookmarkArrive * 0.44);
      expect(glows(tester).single.value, closeTo(1, 0.05));
      expect(await washAt(tester, row), before);
      // 沒有蓋到的那一句照樣亮得出來。
      marks.value = [...marks.value!, _mark(2, body + _first.length)];
      await tester.pump();
      final next = tester
          .widget<BookmarkFlashOverlay>(find.byType(BookmarkFlashOverlay))
          .sentences
          .last
          .rows
          .last;
      final dark = await washAt(tester, next);
      await tester.pump(AppMotion.bookmarkArrive * 0.44);
      expect(await washAt(tester, next), isNot(dark));
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('選單還沒收完就再加一個，兩條短線各自等選單讓開', (tester) async {
    await show(tester);
    marks.value = [_mark(1, body)];
    await tester.pump();
    await tester.pump(AppMotion.readerMenuOut ~/ 2);
    marks.value = [_mark(1, body), _mark(2, second)];
    await tester.pump();
    expect((grown(tester), grown(tester, 1)), (0, 0));
    await tester.pump(AppMotion.readerMenuOut ~/ 2 + frame);
    expect(grown(tester), greaterThan(0));
    expect(grown(tester, 1), 0);
    await tester.pump(AppMotion.bookmarkArrive);
    await tester.pump();
    expect((grown(tester), grown(tester, 1)), (1, 1));
    expect(glows(tester), isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('前一個還在亮就再加一個：兩個都播完', (tester) async {
    await show(tester);
    marks.value = [_mark(1, body)];
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final first = grown(tester);
    marks.value = [_mark(1, body), _mark(2, second)];
    await tester.pump();
    expect(grown(tester), closeTo(first, 0.2), reason: '前一條接著長');
    expect(grown(tester, 1), 0);
    expect(glows(tester), hasLength(2));
    await tester.pump(AppMotion.bookmarkArrive + frame);
    await tester.pump();
    expect((grown(tester), grown(tester, 1)), (1, 1));
    expect(glows(tester), isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('按復原：短線從現在的長度縮回去，縮完拿掉', (tester) async {
    await show(tester);
    marks.value = [_mark(1, body)];
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 420));
    final reached = grown(tester);
    final lit = glows(tester).single.value;
    expect(reached, inExclusiveRange(0, 1));
    marks.value = const [];
    await tester.pump();
    expect(grown(tester), closeTo(reached, 0.01));
    expect(glows(tester).single.value, closeTo(lit, 0.01));
    await tester.pump(AppMotion.menu + frame);
    await tester.pump();
    expect(find.byType(BookmarkMarksOverlay), findsNothing);
    expect(SchedulerBinding.instance.transientCallbackCount, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('打開書時本來就有的、一次變了好幾個的，都不播', (tester) async {
    marks.value = null;
    await show(tester);
    marks.value = [_mark(1, body)];
    await tester.pump();
    expect(find.byType(BookmarkFlashOverlay), findsNothing);
    expect(grown(tester), 1);
    marks.value = [
      _mark(1, body),
      _mark(2, body + _first.length),
      _mark(3, second),
    ];
    await tester.pump();
    expect(find.byType(BookmarkFlashOverlay), findsNothing);
    expect(SchedulerBinding.instance.transientCallbackCount, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('系統關閉動畫：短線直接到位，不亮', (tester) async {
    await show(tester, still: true);
    marks.value = [_mark(1, body)];
    await tester.pump();
    expect(grown(tester), 1);
    expect(find.byType(BookmarkFlashOverlay), findsNothing);
    marks.value = const [];
    await tester.pump();
    expect(find.byType(BookmarkMarksOverlay), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

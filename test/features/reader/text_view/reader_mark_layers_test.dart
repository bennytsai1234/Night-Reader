// 標註、書籤與朗讀高亮照正文的位置畫：正文欄左右移了，底色跟著移；同一份
// 正文裡的位置只找一次，章節退場時一起放掉。

import 'dart:async';
import 'dart:developer' show reachabilityBarrier;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/models/reading/highlight.dart';
import 'package:night_reader/features/reader/features/tts/reader_tts_highlight.dart';
import 'package:night_reader/features/reader/layout/reader_layout_spec.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';
import 'package:night_reader/features/reader/session/reader_runtime.dart';
import 'package:night_reader/features/reader/text_view/core/text_view_types.dart';
import 'package:night_reader/features/reader/text_view/overlay/bookmark_marks.dart';
import 'package:night_reader/features/reader/text_view/overlay/highlight_marks.dart';
import 'package:night_reader/features/reader/text_view/overlay/reader_mark_layers.dart';
import 'package:night_reader/features/reader/text_view/overlay/reader_text_selection_layer.dart';
import 'package:night_reader/features/reader/text_view/overlay/tts_highlight_overlay.dart';
import 'package:night_reader/features/reader/text_view/reader_text_view.dart';
import 'package:night_reader/features/reader/text_view/text/text_preprocessor.dart';
import 'package:night_reader/features/reader/text_view/view/cached_block_widget.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';

import '../../../support/reader_interaction.dart';

ReaderHighlightMark _highlight(
  int id,
  int start,
  int length, {
  HighlightStyle style = HighlightStyle.fill,
}) => (
  id: id,
  location: ReaderLocation(chapterIndex: 0, charOffset: start),
  length: length,
  unanchoredQuote: null,
  color: HighlightColor.amber,
  style: style,
);

/// 記下照正文找了幾次：每找一次都要先比對內容識別。
class _CountedLocation extends ReaderLocation {
  _CountedLocation(this.searches, ReaderLocation at)
    : _contentHash = at.contentHash,
      super(
        chapterIndex: at.chapterIndex,
        charOffset: at.charOffset,
        contentLength: at.contentLength,
        anchorBefore: at.anchorBefore,
        anchorAfter: at.anchorAfter,
      );

  final List<int> searches;
  final String? _contentHash;

  @override
  String? get contentHash {
    searches.add(chapterIndex);
    return _contentHash;
  }
}

/// 等 VM 收過已經離開的正文，保留的物件設上限，避免測試耗盡記憶體。
void _collectGarbage() {
  final target = reachabilityBarrier + 2;
  final ring = List<Object?>.filled(64, null);
  for (var i = 0; reachabilityBarrier < target && i < 8192; i++) {
    ring[i % ring.length] = List<int>.filled(1 << 15, i);
  }
  expect(reachabilityBarrier, greaterThanOrEqualTo(target), reason: '還沒有回收舊物件');
}

void main() {
  const portrait = Size(400, 600);
  const landscape = Size(600, 400);
  testWidgets('正文欄收窄置中時，點標註、點書籤短線與長按選字都對到那一個字', (tester) async {
    useFixedLayoutCost(2);
    const segmenter = MethodChannel('com.inkpage.reader/word_segmenter');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(segmenter, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(segmenter, null));
    const size = Size(1280, 880);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    // 一行 30 字，兩側各留三百多。
    final side = ReaderTextLayoutFrame.sidePadding(
      viewportWidth: size.width,
      minPadding: 12,
      cellWidth: 18,
      lineChars: 30,
    );
    expect(side, greaterThan(300));
    final reader = ReaderInteractionHarness();
    final runtime = makeReaderRuntime(chapterCount: 2, paragraphs: 200);
    addTearDown(() => disposeReaderRuntime(runtime));
    final highlights = ValueNotifier([_highlight(7, 45, 5)]);
    addTearDown(highlights.dispose);
    final bookmarks = ValueNotifier<List<ReaderMark>?>([
      (id: 1, location: const ReaderLocation(chapterIndex: 0, charOffset: 45)),
    ]);
    addTearDown(bookmarks.dispose);
    final opened = <int>[];
    var contentTaps = 0;
    unawaited(
      runtime.applyPresentation(
        spec: ReaderLayoutSpec.fromViewport(
          viewportSize: size,
          cellWidth: 18,
          style: ReaderLayoutStyle(
            fontSize: 18,
            lineHeight: 1.5,
            letterSpacing: 0,
            paragraphSpacing: 0.8,
            paddingTop: 12,
            paddingBottom: 12,
            paddingLeft: side,
            paddingRight: side,
            textIndent: 2,
          ),
        ),
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderRuntimeOwner(
          runtime: runtime,
          child: ReaderTextView(
            runtime: runtime,
            backgroundColor: Colors.white,
            textColor: Colors.black,
            style: readerTestStyle.copyWith(
              paddingLeft: side,
              paddingRight: side,
            ),
            highlights: highlights,
            marks: bookmarks,
            onHighlightTap: opened.add,
            onContentTapUp: (_) => contentTaps++,
            textSelectionEnabled: true,
            enableDiskCache: false,
            preprocessor: const TextPreprocessor(useIsolate: false),
          ),
        ),
      ),
    );
    unawaited(runtime.openBook());
    await reader.settle(tester);

    final marked = tester
        .widget<HighlightMarksOverlay>(find.byType(HighlightMarksOverlay))
        .items
        .single
        .boxes
        .single;
    final glyph = (marked.right - marked.left) / 5;
    final y = (marked.top + marked.bottom) / 2;
    expect(marked.left, greaterThan(side));

    // 標註的頭尾兩個字點得到；前後各一個字點不到，照平常點正文。
    for (final (x, hit) in [
      (marked.left + glyph / 2, true),
      (marked.right - glyph / 2, true),
      (marked.left - glyph / 2, false),
      (marked.right + glyph / 2, false),
    ]) {
      opened.clear();
      contentTaps = 0;
      await tester.tapAt(Offset(x, y));
      await tester.pump(const Duration(milliseconds: 400));
      expect(opened, hit ? [7] : isEmpty, reason: 'x $x');
      expect(contentTaps, hit ? 0 : 1, reason: 'x $x');
    }

    // 短線在左邊的留白中間，對著那一行；它不接點擊，點了照平常點正文。
    final line = tester.widget<BookmarkMarksOverlay>(
      find.byType(BookmarkMarksOverlay),
    );
    expect(line.textLeft, side);
    expect(line.lines.single.top, lessThan(y));
    expect(line.lines.single.bottom, greaterThan(y));
    opened.clear();
    contentTaps = 0;
    await tester.tapAt(Offset(side / 2, y));
    await tester.pump(const Duration(milliseconds: 400));
    expect(opened, isEmpty);
    expect(contentTaps, 1);

    // 長按標註的第三個字，選到的就是那個字。
    const held = Duration(milliseconds: 600);
    final press = await tester.startGesture(
      Offset(marked.left + glyph * 2.5, y),
    );
    await tester.pump(held);
    await press.up(timeStamp: held);
    await tester.pump(const Duration(milliseconds: 16));
    final selected = tester
        .widget<ReaderTextSelectionLayer>(find.byType(ReaderTextSelectionLayer))
        .selection
        .selection!;
    expect((selected.start.offset, selected.end.offset), (47, 48));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  // 一行固定 18 字，兩個方向都放得下：換行一樣，只有正文欄置中的留白變。
  for (final (:from, :to) in [
    (from: portrait, to: landscape),
    (from: landscape, to: portrait),
  ]) {
    final name = from == portrait ? '直轉橫' : '橫轉直';
    testWidgets('固定每行字數$name，標註與朗讀高亮跟著正文左右移', (tester) async {
      useFixedLayoutCost(2);
      final reader = ReaderInteractionHarness();
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final runtime = makeReaderRuntime(chapterCount: 2, paragraphs: 200);
      addTearDown(() => disposeReaderRuntime(runtime));
      final highlights = ValueNotifier([
        _highlight(1, 80, 12),
        _highlight(2, 95, 20, style: HighlightStyle.underline),
        // 跨好幾屏，畫面外的段落排版會丟掉。
        _highlight(3, 130, 1500),
      ]);
      addTearDown(highlights.dispose);

      Future<void> show(Size size) async {
        final side = ReaderTextLayoutFrame.sidePadding(
          viewportWidth: size.width,
          minPadding: 12,
          cellWidth: 18,
          lineChars: 18,
        );
        tester.view.physicalSize = size;
        unawaited(
          runtime.applyPresentation(
            spec: ReaderLayoutSpec.fromViewport(
              viewportSize: size,
              cellWidth: 18,
              style: ReaderLayoutStyle(
                fontSize: 18,
                lineHeight: 1.5,
                letterSpacing: 0,
                paragraphSpacing: 0.8,
                paddingTop: 12,
                paddingBottom: 12,
                paddingLeft: side,
                paddingRight: side,
                textIndent: 2,
              ),
            ),
          ),
        );
        await tester.pumpWidget(
          MaterialApp(
            home: ReaderRuntimeOwner(
              runtime: runtime,
              child: ReaderTextView(
                runtime: runtime,
                backgroundColor: Colors.white,
                textColor: Colors.black,
                style: readerTestStyle.copyWith(
                  paddingLeft: side,
                  paddingRight: side,
                ),
                highlights: highlights,
                ttsHighlight: const ReaderTtsHighlight(
                  chapterIndex: 0,
                  sentenceStart: 80,
                  sentenceEnd: 92,
                ),
                enableDiskCache: false,
                preprocessor: const TextPreprocessor(useIsolate: false),
              ),
            ),
          ),
        );
      }

      double bodyLeft() =>
          tester.getTopLeft(find.byType(CachedBlockWidget).first).dx;

      /// 每個標註與朗讀那一句的左緣，離正文欄左緣多遠。
      List<double> insets() {
        final body = bodyLeft();
        final items = tester
            .widget<HighlightMarksOverlay>(find.byType(HighlightMarksOverlay))
            .items;
        final speech = tester.widget<TtsHighlightOverlay>(
          find.byType(TtsHighlightOverlay),
        );
        return [
          for (final item in items) ...[
            item.boxes.map((box) => box.left).reduce((a, b) => a < b ? a : b) -
                body,
            item.rows.map((row) => row.left).reduce((a, b) => a < b ? a : b) -
                body,
          ],
          speech.sentence
                  .map((box) => box.left)
                  .reduce((a, b) => a < b ? a : b) -
              body,
        ];
      }

      void expectSame(List<double> wanted, String reason) {
        final found = insets();
        expect(found, hasLength(wanted.length), reason: reason);
        for (final (index, inset) in found.indexed) {
          expect(inset, closeTo(wanted[index], 0.01), reason: reason);
        }
      }

      await show(from);
      unawaited(runtime.openBook());
      await reader.settle(tester);
      final body = bodyLeft();
      final wanted = insets();
      expect(wanted, hasLength(7));
      final generation = runtime.state.layoutGeneration;

      await show(to);
      expect((bodyLeft() - body).abs(), closeTo(100, 0.01));
      expect(runtime.state.layoutGeneration, generation, reason: '沒有重排');
      expectSame(wanted, '轉向後第一幀');
      await reader.settle(tester);
      expectSame(wanted, '轉向後停著');

      final position = reader.scrollPosition(tester);
      final start = position.pixels;
      for (final delta in [
        for (var i = 1; i <= 28; i++) i * 20.0,
        for (var i = 27; i >= 0; i--) i * 20.0,
      ]) {
        position.jumpTo(start + delta);
        await tester.pump(const Duration(milliseconds: 16));
      }
      expectSame(wanted, '捲走再捲回來');

      await show(from);
      expectSame(wanted, '轉回來');
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  String chapterText(int chapter) => [
    for (var p = 0; p < 130; p++)
      '第$chapter章第$p段，一扇窗開著，東風把書頁吹到桌角。小河的對岸，有人趁著夜色前來敲門。',
  ].join('\n');

  Future<void> scrollBy(
    WidgetTester tester,
    ReaderInteractionHarness reader,
    double delta, {
    int frames = 1,
  }) async {
    final position = reader.scrollPosition(tester);
    for (var i = 0; i < frames; i++) {
      position.jumpTo(
        (position.pixels + delta).clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        ),
      );
      await tester.pump(const Duration(milliseconds: 16));
    }
  }

  List<Rect> rowsOf(WidgetTester tester) => [
    for (final item
        in tester
            .widget<HighlightMarksOverlay>(find.byType(HighlightMarksOverlay))
            .items)
      ...item.rows,
  ];

  for (final (name, stale, unanchored) in [
    ('同一份正文', false, false),
    ('正文換過，照前後原文找', true, false),
    ('沒有錨點，照記下的原文找', false, true),
  ]) {
    testWidgets('$name：一路捲動都不再重找，全部刪掉再加回來才重找一次', (tester) async {
      useFixedLayoutCost(2);
      final reader = ReaderInteractionHarness();
      final runtime = makeReaderRuntime(
        contentLoader: (_, chapter) async => chapterText(chapter.index),
      );
      final searches = <int>[];
      final highlights = ValueNotifier<List<ReaderHighlightMark>>(const []);
      addTearDown(highlights.dispose);
      await reader.pumpReader(
        tester,
        customRuntime: runtime,
        highlights: highlights,
      );
      await reader.settle(tester);
      final marks = <ReaderHighlightMark>[];
      for (var chapter = 0; chapter < 3; chapter++) {
        final content = await runtime.repository.loadContent(chapter);
        final text = content.displayText;
        for (var i = 0; i < 30; i++) {
          final at = 60 + (text.length - 200) * i ~/ 30;
          var location = ReaderLocation(chapterIndex: chapter, charOffset: at);
          if (!unanchored) {
            location = location.withContentIdentity(
              contentHash: stale ? 'old' : content.contentHash,
              displayText: text,
              contextRadius: 48,
            );
          }
          marks.add((
            id: chapter * 100 + i + 1,
            location: _CountedLocation(searches, location),
            length: 30,
            unanchoredQuote: unanchored
                ? text.substring(at, at + 30).replaceAll('\n', '')
                : null,
            color: HighlightColor.amber,
            style: HighlightStyle.fill,
          ));
        }
      }
      highlights.value = marks;
      await tester.pump(const Duration(milliseconds: 16));
      final first = searches.length;
      expect(first, inInclusiveRange(30, marks.length));
      final drawn = rowsOf(tester);
      expect(drawn, isNotEmpty);

      // 往下 300 幀，途中接上新的段落；換到下一章時那一章的記號各找一次。
      await scrollBy(tester, reader, 40, frames: 300);
      expect(rowsOf(tester), isNotEmpty);
      expect(searches.length, lessThanOrEqualTo(marks.length));
      expect(
        {
          for (final chapter in searches) chapter,
        }.every((chapter) => searches.where((c) => c == chapter).length == 30),
        isTrue,
        reason: '每個記號只找一次',
      );
      await scrollBy(tester, reader, -40, frames: 300);
      expect(rowsOf(tester), drawn, reason: '捲回來畫在同一處');
      expect(searches.length, lessThanOrEqualTo(marks.length));

      searches.clear();
      highlights.value = const [];
      await tester.pump(const Duration(milliseconds: 16));
      expect(find.byType(HighlightMarksOverlay), findsNothing);
      highlights.value = [...marks];
      await tester.pump(const Duration(milliseconds: 16));
      expect(rowsOf(tester), drawn);
      expect(searches, isNotEmpty, reason: '刪光時連位置一起放掉了');
    });
  }

  /// 開一本固定版面的書；回傳換朗讀那一句的動作，停止朗讀是 null。
  Future<Future<void> Function(ReaderTtsHighlight?)> openMarkedBook(
    WidgetTester tester,
    ReaderInteractionHarness reader,
    ReaderRuntime runtime, {
    required ValueNotifier<List<ReaderMark>> marks,
    required ValueNotifier<List<ReaderHighlightMark>> highlights,
    ReaderTtsHighlight? sentence,
  }) async {
    useFixedLayoutCost(2);
    const segmenter = MethodChannel('com.inkpage.reader/word_segmenter');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(segmenter, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(segmenter, null));
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = readerTestSize;
    addTearDown(tester.view.reset);
    addTearDown(() => disposeReaderRuntime(runtime));
    addTearDown(marks.dispose);
    addTearDown(highlights.dispose);
    Future<void> read(ReaderTtsHighlight? sentence) => tester.pumpWidget(
      MaterialApp(
        home: ReaderRuntimeOwner(
          runtime: runtime,
          child: ReaderTextView(
            runtime: runtime,
            backgroundColor: Colors.white,
            textColor: Colors.black,
            style: readerTestStyle,
            marks: marks,
            highlights: highlights,
            ttsHighlight: sentence,
            textSelectionEnabled: true,
            enableDiskCache: false,
            preprocessor: const TextPreprocessor(useIsolate: false),
          ),
        ),
      ),
    );
    await read(sentence);
    unawaited(runtime.openBook());
    await reader.settle(tester);
    return read;
  }

  ReaderRuntime makeLongBook(int chapters) => makeReaderRuntime(
    chapterCount: chapters,
    paragraphs: 1,
    contentLoader: (_, chapter) async => chapterText(chapter.index),
  );

  ReaderMark markAt(int chapter, int offset) => (
    id: chapter,
    location: ReaderLocation(chapterIndex: chapter, charOffset: offset),
  );

  ReaderHighlightMark highlightAt(int chapter, int offset) => (
    id: chapter,
    location: ReaderLocation(chapterIndex: chapter, charOffset: offset),
    length: 23,
    unanchoredQuote: null,
    color: HighlightColor.amber,
    style: HighlightStyle.fill,
  );

  /// 目前這一章的正文：長按選一個字，選取的兩端就帶著它。
  Future<WeakReference<ChapterBlocks>> currentChapter(
    WidgetTester tester,
  ) async {
    const held = Duration(milliseconds: 600);
    final service = tester
        .widget<ReaderTextSelectionLayer>(find.byType(ReaderTextSelectionLayer))
        .selection;
    // 段落之間的空白長按選不到字，往下一點再按。
    for (var y = 200.0; service.selection == null && y < 400; y += 12) {
      final press = await tester.startGesture(Offset(100, y));
      await tester.pump(held);
      await press.up(timeStamp: held);
      await tester.pump();
    }
    final chapter = WeakReference(service.selection!.start.blocks);
    service.clear();
    await tester.pump();
    return chapter;
  }

  for (final (name, offset) in [('排到了', 80), ('還沒排到', 3770)]) {
    testWidgets('跳到別章後不再抱著原本那章的正文（記號$name）', (tester) async {
      const chapters = 60;
      final reader = ReaderInteractionHarness();
      final runtime = makeLongBook(chapters);
      await openMarkedBook(
        tester,
        reader,
        runtime,
        marks: ValueNotifier([
          for (var c = 0; c < chapters; c++) markAt(c, offset),
        ]),
        highlights: ValueNotifier([
          for (var c = 0; c < chapters; c++) highlightAt(c, offset),
        ]),
      );

      final left = <int, WeakReference<ChapterBlocks>>{};
      for (var target = 0; target < chapters; target += 6) {
        if (target > 0) {
          unawaited(runtime.jumpToChapter(target));
          await reader.settle(tester);
        }
        expect(runtime.state.visibleLocation.chapterIndex, target);
        await scrollBy(tester, reader, 4);
        left[target] = await currentChapter(tester);
      }
      _collectGarbage();
      expect(left.remove(chapters - 6)!.target, isNotNull);
      expect(
        [
          for (final MapEntry(key: chapter, value: blocks) in left.entries)
            if (blocks.target != null) chapter,
        ],
        isEmpty,
        reason: '還抱著這幾章',
      );

      // 跳回第一章：重新找到、照樣畫。
      unawaited(runtime.jumpToChapter(0));
      await reader.settle(tester);
      await scrollBy(tester, reader, offset == 80 ? 4 : 40);
      if (offset == 80) {
        expect(find.byType(HighlightMarksOverlay), findsOneWidget);
        expect(find.byType(BookmarkMarksOverlay), findsOneWidget);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  /// 第一章正文第一段在記號層裡的位置。兩者一起對齊實體像素，
  /// 不能把畫面座標和對齊前的行框座標直接相減。
  Offset? firstParagraph(WidgetTester tester) {
    final block = find.byWidgetPredicate(
      (widget) =>
          widget is CachedBlockWidget &&
          widget.blockKey.chapterIndex == 0 &&
          widget.blockKey.blockIndex == 1,
    );
    if (block.evaluate().isEmpty) return null;
    return tester.getTopLeft(block) -
        tester.getTopLeft(find.byType(ReaderMarkLayers));
  }

  /// 畫面上書籤、標註與朗讀底色的位置，從第一章正文第一段的左上角算起：
  /// 開書與跳章停的捲動位置不同，要比的是有沒有對到字。
  ({List<Rect> marks, List<Rect> highlights, List<Rect> sentence}) drawn(
    WidgetTester tester,
  ) {
    final origin = firstParagraph(tester) ?? Offset.zero;
    Rect place(Rect rect) => rect.shift(-origin);
    Rect rect(LineBox box) =>
        place(Rect.fromLTRB(box.left, box.top, box.right, box.bottom));
    return (
      marks: [
        for (final layer in tester.widgetList<BookmarkMarksOverlay>(
          find.byType(BookmarkMarksOverlay),
        ))
          ...layer.lines.map(rect),
      ],
      highlights: [
        for (final layer in tester.widgetList<HighlightMarksOverlay>(
          find.byType(HighlightMarksOverlay),
        ))
          for (final item in layer.items) ...item.rows.map(place),
      ],
      sentence: [
        for (final layer in tester.widgetList<TtsHighlightOverlay>(
          find.byType(TtsHighlightOverlay),
        ))
          ...layer.sentence.map(rect),
      ],
    );
  }

  // 最後看的、最後念的那一章也要放掉，不等新的章有記號來頂替。
  for (final (name, :marked, :deletes, :reads, :stops, :newMark) in [
    (
      '只有那一章有記號',
      marked: true,
      deletes: false,
      reads: false,
      stops: false,
      newMark: false,
    ),
    (
      '記號先刪光',
      marked: true,
      deletes: true,
      reads: false,
      stops: false,
      newMark: false,
    ),
    (
      '念過一句後停止朗讀',
      marked: false,
      deletes: false,
      reads: true,
      stops: true,
      newMark: false,
    ),
    (
      '念過一句後停止朗讀，新的章有記號',
      marked: false,
      deletes: false,
      reads: true,
      stops: true,
      newMark: true,
    ),
    (
      '朗讀暫停在那一句',
      marked: false,
      deletes: false,
      reads: true,
      stops: false,
      newMark: false,
    ),
    (
      '沒有記號也沒有朗讀',
      marked: false,
      deletes: false,
      reads: false,
      stops: false,
      newMark: false,
    ),
  ]) {
    testWidgets('$name，跳到別章後放掉原本那章的正文，回來照樣畫在原處', (tester) async {
      const target = 6;
      const sentence = ReaderTtsHighlight(
        chapterIndex: 0,
        sentenceStart: 80,
        sentenceEnd: 92,
      );
      final reader = ReaderInteractionHarness();
      final runtime = makeLongBook(13);
      final places = [if (marked) 0, if (newMark) target];
      final marks = ValueNotifier([for (final c in places) markAt(c, 80)]);
      final highlights = ValueNotifier([
        for (final c in places) highlightAt(c, 80),
      ]);
      final read = await openMarkedBook(
        tester,
        reader,
        runtime,
        marks: marks,
        highlights: highlights,
        sentence: reads ? sentence : null,
      );
      await scrollBy(tester, reader, 4);
      expect(firstParagraph(tester), isNotNull);
      final before = drawn(tester);
      expect(before.marks, marked ? isNotEmpty : isEmpty);
      expect(before.highlights, marked ? isNotEmpty : isEmpty);
      expect(before.sentence, reads ? isNotEmpty : isEmpty);
      final chapter = await currentChapter(tester);

      if (deletes) {
        marks.value = const [];
        highlights.value = const [];
        await tester.pump();
        expect(drawn(tester).highlights, isEmpty);
        // 標註立即清掉，正文旁的短線從原來的長度縮回，播完就要拿掉。
        final line = tester
            .widget<BookmarkMarksOverlay>(find.byType(BookmarkMarksOverlay))
            .growth[0]!;
        expect(line.value, 1);
        final half = AppMotion.menu ~/ 2;
        await tester.pump(half);
        expect(line.value, inExclusiveRange(0, 1));
        await tester.pump(AppMotion.menu - half);
        expect(line.value, 0);
        await tester.pump(const Duration(milliseconds: 16));
        expect(drawn(tester).marks, isEmpty);
      }
      if (stops) {
        await read(null);
        expect(find.byType(TtsHighlightOverlay), findsNothing);
      } else if (reads) {
        await read(sentence);
        expect(drawn(tester).sentence, before.sentence);
      }

      unawaited(runtime.jumpToChapter(target));
      await reader.settle(tester);
      await scrollBy(tester, reader, 4);
      expect(runtime.state.visibleLocation.chapterIndex, target);
      expect(drawn(tester).highlights, newMark ? isNotEmpty : isEmpty);
      _collectGarbage();
      expect(chapter.target, isNull, reason: '還抱著第一章');

      if (deletes) {
        marks.value = [markAt(0, 80)];
        highlights.value = [highlightAt(0, 80)];
      }
      if (stops) await read(sentence);
      unawaited(runtime.jumpToChapter(0));
      await reader.settle(tester);
      await scrollBy(tester, reader, 4);
      expect(firstParagraph(tester), isNotNull);
      final after = drawn(tester);
      void expectSame(List<Rect> found, List<Rect> wanted) {
        expect(found, hasLength(wanted.length));
        for (final (index, rect) in found.indexed) {
          expect(rect, rectMoreOrLessEquals(wanted[index], epsilon: 0.01));
        }
      }

      expectSame(after.marks, before.marks);
      expectSame(after.highlights, before.highlights);
      expectSame(after.sentence, before.sentence);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}

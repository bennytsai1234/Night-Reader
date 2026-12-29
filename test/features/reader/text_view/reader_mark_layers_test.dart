// 標註、書籤與朗讀高亮照正文的位置畫：正文欄左右移了，底色跟著移。

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/models/reading/highlight.dart';
import 'package:night_reader/features/reader/features/tts/reader_tts_highlight.dart';
import 'package:night_reader/features/reader/layout/reader_layout_spec.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';
import 'package:night_reader/features/reader/text_view/overlay/highlight_marks.dart';
import 'package:night_reader/features/reader/text_view/overlay/tts_highlight_overlay.dart';
import 'package:night_reader/features/reader/text_view/reader_text_view.dart';
import 'package:night_reader/features/reader/text_view/text/text_preprocessor.dart';
import 'package:night_reader/features/reader/text_view/view/cached_block_widget.dart';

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

void main() {
  const portrait = Size(400, 600);
  const landscape = Size(600, 400);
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
}

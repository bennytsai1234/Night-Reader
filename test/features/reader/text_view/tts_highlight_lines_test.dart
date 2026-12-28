// 朗讀高亮的行框收在句子的頭尾字，標點照字墨收、不留字格裡的空白。

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/features/tts/reader_tts_highlight.dart';
import 'package:night_reader/features/reader/features/tts/reader_tts_segmenter.dart';
import 'package:night_reader/features/reader/text_view/core/text_view_types.dart';
import 'package:night_reader/features/reader/text_view/overlay/mark_edges.dart';
import 'package:night_reader/features/reader/text_view/overlay/tts_highlight_layer.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';

import '../../../support/reader_interaction.dart';

void main() {
  // 標點字型的字框比 1.2 倍行高還高，和手機的中文字型一樣；測試預設字型的字
  // 框只有一個字高，碰不到相鄰的行。
  setUpAll(() async {
    final font = File('assets/fonts/NightReaderPunct-Regular.ttf');
    await (FontLoader(AppTextStyles.punctuationFontFamily)
          ..addFont(Future.value(ByteData.sublistView(font.readAsBytesSync()))))
        .load();
  });

  /// 每一句的正文與行框；照 [paragraphs] 分段。
  Future<List<({String text, List<LineBox> lines, LineBox last})>> linesOf(
    WidgetTester tester,
    List<String> paragraphs,
  ) async {
    final reader = ReaderInteractionHarness();
    await reader.pumpReader(
      tester,
      customRuntime: makeReaderRuntime(
        chapterCount: 1,
        lineHeight: 1.2,
        contentLoader: (_, _) async => paragraphs.join('\n'),
      ),
    );
    await reader.settle(tester);
    final layer = tester.widget<TtsHighlightLayer>(
      find.byType(TtsHighlightLayer),
    );
    final content = await reader.runtime.repository.loadContent(0);
    final display = content.displayText;
    ReaderTtsHighlight range(int start, int end) => ReaderTtsHighlight(
      chapterIndex: 0,
      sentenceStart: start,
      sentenceEnd: end,
    );
    return [
      for (final segment in const ReaderTtsSegmenter().segment(
        text: display,
        chapterIndex: 0,
        startOffset: 0,
      ))
        (
          text: segment.text,
          lines: layer.linesOf([
            range(segment.startCharOffset, segment.endCharOffset),
          ]).single,
          last: layer
              .linesOf([
                range(segment.endCharOffset - 1, segment.endCharOffset),
              ])
              .single
              .single,
        ),
    ];
  }

  testWidgets('每一句的最後一行收在最後一個字，上下行不重疊', (tester) async {
    final sentences = [
      for (var i = 0; i < 40; i++) '${'，' * (7 + i * 5 % 61)}。',
    ];
    final found = await linesOf(tester, [sentences.join()]);
    final body = found.where((s) => s.text.endsWith('。')).toList();
    expect(body, hasLength(sentences.length));
    expect(body.where((s) => s.lines.length > 1), isNotEmpty);
    for (final (index, sentence) in body.indexed) {
      final lines = sentence.lines;
      expect(
        lines.last.right,
        closeTo(sentence.last.right, 0.01),
        reason: '第 $index 句的結尾',
      );
      for (var i = 0; i < lines.length; i++) {
        expect(
          lines[i].bottom - lines[i].top,
          lessThan(18 * 1.2 + 0.5),
          reason: '第 $index 句第 $i 行只有一行高',
        );
        if (i > 0) {
          expect(lines[i].top, greaterThanOrEqualTo(lines[i - 1].bottom));
        }
      }
    }
  });

  testWidgets('英文在空格換行時，不把行尾看不見的空格算進去', (tester) async {
    final found = await linesOf(tester, ['${'ab cde ' * 40}end.']);
    final right =
        tester.getRect(find.byType(TtsHighlightLayer)).width -
        readerTestStyle.paddingRight;
    final lines = found.expand((s) => s.lines).toList();
    expect(lines.length, greaterThan(3));
    for (final (index, line) in lines.indexed) {
      expect(
        line.right,
        lessThanOrEqualTo(right + MarkEdges.pad + 0.5),
        reason: '第 $index 行',
      );
    }
  });

  for (final ending in ['。', '！', '？', '。」', '！』', '……」。']) {
    testWidgets('$ending 結尾照字墨收，不留字格裡的空白', (tester) async {
      // 只有一段一行，字格不會被對齊拉開。
      final sentence = (await linesOf(tester, [
        '，，，$ending',
      ])).firstWhere((s) => s.text == '，，，$ending');
      final line = sentence.lines.single;
      // 開頭是逗號，也照字墨收；兩邊外面都沒有字，離字墨 [MarkEdges.pad]。
      final cells = sentence.text.length * 18.0;
      final gaps =
          (kPunctuationGaps[ending.codeUnitAt(ending.length - 1)]!.right +
              kPunctuationGaps[0xFF0C]!.left) *
          18;
      expect(
        line.right - line.left,
        closeTo(cells - gaps + 2 * MarkEdges.pad, 0.5),
      );
    });
  }
}

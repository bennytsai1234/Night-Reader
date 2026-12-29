// 底色離字多遠；標點字墨的留白表要和內建的標點字型一致，重新產生字型後要一起
// 更新。

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/text_view/overlay/mark_edges.dart';

void main() {
  const em = 20.0;
  const pad = MarkEdges.pad;

  test('上下以字墨為中心，行高小時不超過一行', () {
    const baseline = 30.0;
    for (final (lineHeight, height) in [
      (20.0, 20.0),
      (33.0, 33.0),
      (40.0, 34.0),
    ]) {
      final (:top, :bottom) = MarkEdges.around(
        baseline: baseline,
        em: em,
        lineHeight: lineHeight,
      );
      expect((top + bottom) / 2, closeTo(baseline - 0.38 * em, 0.001));
      expect(bottom - top, closeTo(height, 0.001));
    }
  });

  test('隔壁緊接著字時停在字格的交界，不蓋到隔壁的字', () {
    double before(String text, int start) =>
        MarkEdges.before(text, start, em: em, atLineStart: false);
    double after(String text, int end) =>
        MarkEdges.after(text, end, em: em, atLineEnd: false);

    expect(before('陳年的墨香', 2), 0);
    expect(after('陳年的墨香', 4), 0);
    expect(after('墨香——', 2), lessThan(pad));
    // 外面沒有字：段首、段尾、換行、行首、行尾。
    expect(before('墨香', 0), pad);
    expect(after('墨香', 2), pad);
    expect(before('墨\n香', 2), pad);
    expect(after('墨\n香', 1), pad);
    expect(MarkEdges.before('陳年的墨香', 2, em: em, atLineStart: true), pad);
    expect(MarkEdges.after('陳年的墨香', 4, em: em, atLineEnd: true), pad);
    // 隔壁是空格。
    expect(after('night. For', 6), pad);
    expect(before('night. For', 7), pad);
    // 正文字型畫的全形括號也收在筆畫旁：行尾、後面接著字都一樣。
    for (final close in '）》〉】］｝〕〗'.split('')) {
      expect(after('第一章$close', 4), closeTo(pad - em / 2, 0.001));
      expect(after('第一章$close他', 4), closeTo(pad - em / 2, 0.001));
    }
    for (final open in '（《〈【［｛〔〖'.split('')) {
      expect(before('在$open第一章', 1), closeTo(pad - em / 2, 0.001));
    }
    // 句號收在字墨外 [pad]，不留整個字格。
    final gap = kPunctuationGaps['。'.codeUnitAt(0)]!.right * em;
    expect(after('雨停。他', 3), closeTo(pad - gap, 0.001));
  });

  testWidgets('留白和字型畫出來的字墨一致，不切到字', (tester) async {
    const size = 100;
    for (final weight in ['Regular', 'Bold']) {
      final family = 'punct-$weight';
      final bytes = File('assets/fonts/NightReaderPunct-$weight.ttf')
          .readAsBytesSync();
      await tester.runAsync(() async {
        await (FontLoader(
          family,
        )..addFont(Future.value(ByteData.sublistView(bytes)))).load();
        for (final MapEntry(key: rune, value: gaps)
            in kPunctuationGaps.entries) {
          final builder =
              ui.ParagraphBuilder(ui.ParagraphStyle(fontFamily: family))
                ..pushStyle(
                  ui.TextStyle(
                    fontFamily: family,
                    fontSize: size.toDouble(),
                    color: const ui.Color(0xFF000000),
                  ),
                )
                ..addText(String.fromCharCode(rune));
          final paragraph = builder.build()
            ..layout(const ui.ParagraphConstraints(width: 400));
          final height = paragraph.height.ceil();
          final recorder = ui.PictureRecorder();
          ui.Canvas(recorder).drawParagraph(paragraph, ui.Offset.zero);
          final picture = recorder.endRecording();
          final image = await picture.toImage(size, height);
          final pixels = (await image.toByteData())!;
          var left = size;
          var right = -1;
          for (var y = 0; y < height; y++) {
            for (var x = 0; x < size; x++) {
              if (pixels.getUint8((y * size + x) * 4 + 3) < 128) continue;
              if (x < left) left = x;
              if (x > right) right = x;
            }
          }
          final name = '$weight ${String.fromCharCode(rune)}';
          expect(left / size, closeTo(gaps.left, 0.05), reason: name);
          expect(
            1 - (right + 1) / size,
            closeTo(gaps.right, 0.05),
            reason: name,
          );
          paragraph.dispose();
          picture.dispose();
          image.dispose();
        }
      });
    }
  });
}

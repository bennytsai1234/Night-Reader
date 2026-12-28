// 標點字墨的留白表要和內建的標點字型一致：重新產生字型後要一起更新。

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/text_view/overlay/punctuation_gaps.dart';

void main() {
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

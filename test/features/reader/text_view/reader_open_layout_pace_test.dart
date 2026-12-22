// 開書定位時，排好一塊正文就用同一幀剩下的時間接著排下一塊（ADR 0018）：
// 短段落很多的章節，不會每一段各等一幀才打得開。
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';

import '../../../support/reader_interaction.dart';

void main() {
  for (final (name, offset) in [('章首', 0), ('章中', 2400)]) {
    testWidgets('$name 開書不會每段各等一幀', (tester) async {
      useFixedLayoutCost(2);
      const paragraphs = 300;
      final reader = ReaderInteractionHarness();
      await reader.pumpReader(
        tester,
        customRuntime: makeReaderRuntime(
          chapterCount: 1,
          initialLocation: ReaderLocation(chapterIndex: 0, charOffset: offset),
          contentLoader: (_, _) async =>
              List.filled(paragraphs, '夜深人靜時翻開書頁，字句慢慢展。').join('\n'),
        ),
        waitForOpen: false,
      );
      var frames = 0;
      while (!reader.runtime.state.hasStableWorld && frames < 2000) {
        await tester.pump(const Duration(microseconds: 8333));
        frames += 1;
      }
      expect(reader.runtime.state.hasStableWorld, isTrue);
      expect(reader.runtime.state.visibleLocation.charOffset, offset);
      // 前後各預排 3000，一段連段距約 41，至少要排七十多段。
      expect(frames, lessThan(40), reason: '開書用了 $frames 幀');
      await reader.settle(tester);
    });
  }
}

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/book_map/reader_book_map.dart';
import 'package:night_reader/features/reader/text_view/reader_text_view.dart';

import '../../../support/app_harness.dart';
import '../../../support/navigation_budget.dart' show tearDownApp;
import 'book_map_book.dart';

void main() {
  tearDown(() async => closeAppDatabase());

  for (final (name, chapters, at, missing, volumes) in [
    ('只有一章', 1, 0, const <int>{}, const <int>{}),
    ('大半還沒下載', 40, 3, {for (var i = 6; i < 40; i++) i}, const <int>{}),
    ('有分卷', 40, 12, const <int>{}, {0, 15, 30}),
  ]) {
    for (final look in ['scroll', 'tiles', 'volumes']) {
      testWidgets('$name、章名很長時開得起來也回得去（$look）', (tester) async {
        await openMapBook(
          tester,
          chapters: chapters,
          at: at,
          missing: missing,
          volumes: volumes,
          prefs: {ReaderBookMap.lookPreference: look},
          title: (i) => '第 ${i + 1} 章 ${'很長的章名' * 12}',
        );
        await pinch(tester);
        await settle(tester, const Duration(milliseconds: 900));
        expect(bookMap, findsOneWidget);
        // 放大一半停住，附近的章換成段落輪廓與章名。
        await pinch(tester, from: 100, to: 210);
        await settle(tester, const Duration(milliseconds: 400));
        expect(tester.takeException(), isNull);
        if (bookMap.evaluate().isNotEmpty) {
          await tester.binding.handlePopRoute();
          await settle(tester, const Duration(milliseconds: 900));
        }
        expect(bookMap, findsNothing);
        expect(find.byType(ReaderTextView), findsOneWidget);
        await tearDownApp(tester);
      });
    }
  }
}

// 書籍詳情的「定位目前閱讀章節」：目錄捲到目前這一章，量這一段動畫每一幀
// 的成本（ADR 0018、0037）。目前這章離目錄開頭有一段距離才量得到捲動。
// 用法見 `test/support/frame_budget.dart`；帶 `frame_budget` 標籤，平常的
// 全套測試跳過。
@Tags(['frame_budget'])
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/features/book_detail/book_detail_page.dart';
import 'package:night_reader/features/bookshelf/bookshelf_page.dart';

import '../support/app_harness.dart';
import '../support/navigation_budget.dart';
import '../support/screenshot.dart';

void main() {
  setUpAll(loadScreenshotFonts);

  testWidgets('book detail locate current chapter', (tester) async {
    setUpPhone(tester);
    await tester.runAsync(() async {
      await setUpApp(databaseInIsolate: true);
      await seedLibrary();
      await installFakeSite();
      // 目前讀到目錄中段：定位時目錄要捲過四十列。
      final book = (await getIt<BookDao>().getByUrl(kBookUrl))!;
      await getIt<BookDao>().upsert(
        book.copyWith(chapterIndex: 40, durChapterTitle: kChapterTitles[40]),
      );
    });
    await pumpApp(tester);
    await rest(tester);

    for (final round in ['第一輪', '第二輪']) {
      await tester.longPress(find.text('夜雨聽書').first);
      await rest(tester);
      await tester.tap(find.text('書籍詳情'));
      await rest(tester);
      expect(find.byType(BookDetailPage), findsOneWidget);

      // 捲到目錄，目前這章在畫面上方看不到的位置。
      await tester.tap(find.text('目錄'));
      await rest(tester);

      await measureActivity(
        tester,
        '$round 點「定位目前閱讀章節」',
        action: () => tester.tap(find.byTooltip('定位目前閱讀章節')),
        tailFrames: 30,
      );
      await rest(tester);

      bool backOnShelf() =>
          find.byType(BookshelfPage).evaluate().isNotEmpty &&
          find.byType(BookDetailPage).evaluate().isEmpty;
      await goBack(tester);
      for (var i = 0; i < 100 && !backOnShelf(); i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      await rest(tester);
    }

    await tearDownApp(tester);
  });
}

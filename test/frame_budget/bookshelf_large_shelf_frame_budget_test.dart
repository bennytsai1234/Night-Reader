// 大書架（一百多本）的多選全選、開啟批次面板與儲存：量每一幀主執行緒成本
// 與同步讀寫檔（ADR 0018、0037 策略二）。用法見
// `test/support/frame_budget.dart`；帶 `frame_budget` 標籤，平常的全套測試
// 會跳過，CI 的 Frame work gate 會跑。
@Tags(['frame_budget'])
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/constant/book_type.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_classification.dart';
import 'package:night_reader/features/bookshelf/bookshelf_page.dart';

import '../support/app_harness.dart';
import '../support/navigation_budget.dart';
import '../support/screenshot.dart';

void main() {
  setUpAll(loadScreenshotFonts);

  testWidgets('bookshelf large shelf', (tester) async {
    setUpPhone(tester);
    await tester.runAsync(() async {
      await setUpApp(
        databaseInIsolate: true,
        prefs: {PreferKey.autoRefresh: false},
      );
      final now = DateTime(2026, 12, 28).millisecondsSinceEpoch;
      await getIt<BookDao>().upsertAll([
        for (var i = 0; i < 121; i++)
          Book(
            bookUrl: 'local:///books/bulk-$i.txt',
            origin: BookType.localOrigin,
            originName: '大書架書$i.txt',
            name: i == 0 ? '夜雨聽書' : '大書架書$i',
            author: '作者$i',
            type: BookType.local | BookType.text,
            isInBookshelf: true,
            intro: '這是一部很長的小說，內容豐富。',
            wordCount: '12.3萬字',
            wordCountInt: 123000,
            shelfStatus: ShelfStatus.ongoing.wireValue,
            latestChapterTitle: '第100章 結局',
            metadataEnrichedAt: now,
          ),
      ]);
    });
    await rest(tester);
    await pumpApp(tester);
    expect(find.byType(BookshelfPage), findsOneWidget);
    await rest(tester);

    await tester.longPress(find.textContaining('大書架書').first);
    await rest(tester);
    await tester.tap(find.text('選取'));
    await rest(tester);
    await measureActivity(
      tester,
      '大書架 多選：全選',
      action: () => tester.tap(find.text('全選')),
    );
    await rest(tester);

    await measureActivity(
      tester,
      '大書架 批次面板：開啟',
      action: () => tester.tap(find.text('分類與狀態')),
    );
    await rest(tester);
    await tester.tap(find.text('已完結').last);
    await rest(tester);
    await measureActivity(
      tester,
      '大書架 批次：儲存',
      action: () => tester.tap(find.text('儲存')),
      tailFrames: 90,
    );
    await rest(tester);
    await tearDownApp(tester);
  });
}

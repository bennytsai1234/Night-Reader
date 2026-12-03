// 書架多選的全選、全不選：選取時每一張書卡一起換成選取的樣子，量這一段
// 動畫每一幀的成本（ADR 0018、0037 策略二）。用法見
// `test/support/frame_budget.dart`；帶 `frame_budget` 標籤，平常的全套測試
// 跳過。
@Tags(['frame_budget'])
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/bookshelf/bookshelf_page.dart';

import '../support/app_harness.dart';
import '../support/navigation_budget.dart';
import '../support/screenshot.dart';

void main() {
  setUpAll(loadScreenshotFonts);

  testWidgets('bookshelf multi-select all', (tester) async {
    setUpPhone(tester);
    await tester.runAsync(() async {
      await setUpApp(databaseInIsolate: true);
      await seedLibrary();
      await installFakeSite();
    });
    await pumpApp(tester);
    await rest(tester);

    for (final round in ['第一輪', '第二輪']) {
      // 長按一本書進多選（夜雨聽書已選），再全選、全不選。
      await tester.longPress(find.text('夜雨聽書').first);
      await rest(tester);
      await tester.tap(find.text('選取'));
      await rest(tester);
      expect(find.byType(BookshelfPage), findsOneWidget);

      await measureActivity(
        tester,
        '$round 多選：全選',
        action: () => tester.tap(find.text('全選')),
        tailFrames: 30,
      );
      await rest(tester);
      await measureActivity(
        tester,
        '$round 多選：全不選',
        action: () => tester.tap(find.text('全不選')),
        tailFrames: 30,
      );
      await rest(tester);

      // 完成退出多選，下一輪重新進來。
      await tester.tap(find.text('完成'));
      await rest(tester);
    }

    await tearDownApp(tester);
  });
}

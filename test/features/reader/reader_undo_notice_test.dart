import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/dao/bookmark_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';
import 'package:night_reader/features/reader/text_view/reader_text_view.dart';

import '../../support/app_harness.dart';
import '../../support/navigation_budget.dart';
import '../../support/settle_io.dart';

void main() {
  testWidgets('連加兩個書籤，按「復原」一次拿掉兩個', (tester) async {
    setUpPhone(tester);
    await tester.runAsync(() async {
      await setUpApp();
      await seedLibrary();
    });
    await pumpApp(tester);
    await openReader(tester);

    final reader = tester.widget<ReaderTextView>(find.byType(ReaderTextView));
    Future<void> addBookmark(int charOffset, String excerpt) async {
      reader.onBookmarkText!((
        location: ReaderLocation(chapterIndex: 2, charOffset: charOffset),
        chapterTitle: '第三章',
        excerpt: excerpt,
      ));
      await settleIo(tester);
    }

    await addBookmark(5, '第一個');
    await addBookmark(40, '第二個');
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('已加入 2 個書籤'), findsOneWidget);
    final added = (await tester.runAsync(getIt<BookmarkDao>().getAll))!;
    expect(added.map((item) => item.excerpt), unorderedEquals(['第一個', '第二個']));
    await tester.tap(find.text('復原'));
    await settleIo(tester);

    final kept = (await tester.runAsync(getIt<BookmarkDao>().getAll))!;
    expect(kept, isEmpty);
    await tearDownApp(tester);
  });
}

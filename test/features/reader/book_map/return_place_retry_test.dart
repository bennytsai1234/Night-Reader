import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/features/reader/book_map/reader_book_map.dart';

import '../../../support/app_harness.dart';
import '../../../support/navigation_budget.dart' show tearDownApp;
import 'book_map_book.dart';

void main() {
  tearDown(() async => closeAppDatabase());
  testWidgets('回到原處時清除暫時失敗，退到背景就補清', (tester) async {
    await openMapBook(tester);
    await settle(tester, const Duration(seconds: 3));
    final db = getIt<AppDatabase>();
    final host = tester.widget<ReaderBookMap>(find.byType(ReaderBookMap)).host;
    Future<void> jump(String title) async {
      await showReaderMenu(tester);
      await tester.tap(find.text('目錄'));
      await settle(tester, const Duration(milliseconds: 800));
      await tester.tap(find.text(title).hitTestable().last);
      await waitForText(tester);
    }

    await jump('第 15 章');
    final first = await returnPlace(tester);
    expect(first?.chapterIndex, 12);
    await tester.runAsync(
      () => db.customStatement(
        "CREATE TRIGGER block_clear BEFORE DELETE ON return_places "
        "BEGIN SELECT RAISE(ABORT, 'clear rejected'); END",
      ),
    );
    await jump('第 13 章');
    await settle(tester, const Duration(seconds: 4));
    expect(host.returnPlace.location, isNull);
    expect((await returnPlace(tester))?.chapterIndex, 12);
    await tester.runAsync(() => db.customStatement('DROP TRIGGER block_clear'));

    tester.binding
      ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
      ..handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await settle(tester, const Duration(seconds: 4));
    final after = await returnPlace(tester);
    tester.binding
      ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
      ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tearDownApp(tester);
    final closed = await returnPlace(tester);
    expect(closed, isNull);
    expect(after, isNull, reason: '背景儲存時，暫時失敗的清除也應有機會補存');
  });
}

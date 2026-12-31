import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/config/app_config.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/features/bookshelf/bookshelf_page.dart';
import 'package:night_reader/features/bookshelf/bookshelf_provider.dart';
import 'package:provider/provider.dart';

import 'app_harness.dart';
import 'navigation_budget.dart';

void main() {
  // 整套測試一起跑時機器忙，資料庫那邊可能好幾秒才回第一筆；這裡用一個要算
  // 幾秒的查詢排在最前面。進場照真實時間等，不能只數格。
  testWidgets('資料庫很慢才回覆時，仍等到進場播完', (tester) async {
    setUpPhone(tester);
    await tester.runAsync(() => setUpApp(databaseInIsolate: true));
    final slow = getIt<AppDatabase>()
        .customSelect(
          'WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n '
          'WHERE i < 3000000) SELECT count(*) AS c FROM n',
        )
        .get();
    await pumpApp(tester);
    expect(find.byType(BookshelfPage, skipOffstage: false), findsOneWidget);
    await tester.runAsync(() => slow);
    await tearDownApp(tester);
  });

  testWidgets('關閉啟動檢查仍等書架完成補下載排程', (tester) async {
    setUpPhone(tester);
    await tester.runAsync(
      () => setUpApp(
        prefs: {PreferKey.autoRefresh: false},
        databaseInIsolate: true,
      ),
    );
    await pumpApp(tester);
    // 進場後會借一格畫面先畫好別的分頁，書架剛好在那一格就不在畫面上。
    final shelf = tester
        .element(find.byType(BookshelfPage, skipOffstage: false))
        .read<BookshelfProvider>();
    final completed = shelf.launchWorkFinished;
    await tearDownApp(tester);
    expect(AppConfig.autoRefresh, isFalse);
    expect(completed, isTrue);
  });
}

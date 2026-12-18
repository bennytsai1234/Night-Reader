import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/config/app_config.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/features/bookshelf/bookshelf_page.dart';
import 'package:night_reader/features/bookshelf/bookshelf_provider.dart';
import 'package:provider/provider.dart';

import 'app_harness.dart';
import 'navigation_budget.dart';

void main() {
  testWidgets('關閉啟動檢查仍等書架完成補下載排程', (tester) async {
    setUpPhone(tester);
    await tester.runAsync(
      () => setUpApp(
        prefs: {PreferKey.autoRefresh: false},
        databaseInIsolate: true,
      ),
    );
    await pumpApp(tester);
    final shelf = tester
        .element(find.byType(BookshelfPage))
        .read<BookshelfProvider>();
    final completed = shelf.launchWorkFinished;
    await tearDownApp(tester);
    expect(AppConfig.autoRefresh, isFalse);
    expect(completed, isTrue);
  });
}

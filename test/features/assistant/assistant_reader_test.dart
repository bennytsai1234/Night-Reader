import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/bookmark_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/features/reader/session/reader_open_target.dart';
import 'package:night_reader/shared/navigation/book_open_route.dart';

import '../../support/app_harness.dart';
import '../../support/navigation_budget.dart';

void main() {
  for (final action in ReaderStartAction.values) {
    testWidgets('等小說排好再交給閱讀器 ${action.name}', (tester) async {
      setUpPhone(tester);
      await tester.runAsync(() async {
        await setUpApp();
        await seedLibrary();
      });
      await pumpApp(tester);
      final book = (await tester.runAsync(
        () => getIt<BookDao>().getByUrl(kBookUrl),
      ))!;
      final nav = tester.state<NavigatorState>(find.byType(Navigator).first);
      unawaited(
        nav.push(
          BookOpenRoute(
            book: book,
            openTarget: ReaderOpenTarget.resume(book),
            readerAction: action,
          ),
        ),
      );
      for (var i = 0; i < 300; i++) {
        await settleRound(tester, i, const Duration(milliseconds: 50));
        if (find
            .text(action == ReaderStartAction.bookmark ? '已加入書籤' : '反轉目錄')
            .evaluate()
            .isNotEmpty) {
          break;
        }
      }
      if (action == ReaderStartAction.bookmark) {
        final bookmarks = (await tester.runAsync(getIt<BookmarkDao>().getAll))!;
        expect(bookmarks, hasLength(1));
        expect(find.text('復原'), findsOneWidget);
      } else {
        expect(find.text('反轉目錄'), findsOneWidget);
        // 面板的列一格一格建，等全部建好換上再找。
        await settle(tester, const Duration(milliseconds: 1500));
        // 助手只開進階，地圖和重刷都由讀者自己按。
        final map = find.text('讀過的地圖');
        expect(map, findsOneWidget);
        expect(find.text('重刷'), findsNothing);
        await tester.ensureVisible(map);
        await tester.tap(map);
        await settle(tester, const Duration(milliseconds: 1500));
        expect(find.bySemanticsLabel('讀過的地圖'), findsOneWidget);
        expect(find.text('反轉目錄'), findsNothing);
      }
      await tearDownApp(tester);
    });
  }
}

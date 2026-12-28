import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/storage/reader_chapter_content_store.dart';
import 'package:night_reader/features/book_detail/book_detail_page.dart';
import 'package:night_reader/features/book_detail/widgets/mine_scan_row.dart';
import 'package:night_reader/features/settings/settings_provider.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:provider/provider.dart';

import '../../support/app_harness.dart';
import '../../support/navigation_budget.dart';
import '../../support/settle_io.dart';

void main() {
  testWidgets('詳情預設沒有掃雷，有詞只報章號；能取消、重掃，補抓與換詞後更新', (tester) async {
    setUpPhone(tester);
    await tester.runAsync(() async {
      await setUpApp();
      await seedLibrary(withContent: false);
    });
    final db = getIt<AppDatabase>();
    final book = (await tester.runAsync(() => db.bookDao.getByUrl(kBookUrl)))!;
    final chapters = (await tester.runAsync(
      () => db.chapterDao.getByBook(kBookUrl),
    ))!;
    final store = ReaderChapterContentStore(
      chapterDao: db.chapterDao,
      contentDao: db.readerChapterContentDao,
    );
    Future<void> save(int i, String text) async {
      await tester.runAsync(
        () => store.saveRawContent(
          book: book,
          chapter: chapters[i],
          content: text,
          replaceStored: true,
          saveChapterMetadata: false,
        ),
      );
    }

    await save(0, '背叛的秘密');
    final settings = SettingsProvider();
    addTearDown(settings.dispose);
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: settings,
        child: MaterialApp(
          theme: buildAppTheme(AppStyle.plain, Brightness.dark),
          home: BookDetailPage(book: book),
        ),
      ),
    );
    await settle(tester);
    expect(find.byType(MineScanRow), findsNothing);

    Future<void> waitFor(String value) async {
      final label = find.text(value);
      for (var i = 0; i < 250 && label.evaluate().isEmpty; i++) {
        await settleIo(tester, rounds: 1);
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(label, findsOneWidget);
    }

    await settings.changeMineWord('背叛');
    await tester.pump();
    await tester.tap(find.text('取消'));
    await tester.pump();
    expect(find.text('已取消掃雷'), findsOneWidget);
    await tester.tap(find.text('重新掃描'));
    await tester.pump();
    await waitFor('第 1 章');
    expect(find.text('可能踩雷'), findsOneWidget);
    expect(find.text('已掃描 1 / ${chapters.length} 章'), findsOneWidget);
    expect(find.textContaining('背叛'), findsNothing);
    await tester.tap(find.text('第 1 章'));
    await tester.pump();
    expect(find.byType(BookDetailPage), findsOneWidget);
    await save(1, '又一次背叛');
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await waitFor('第 1–2 章');
    await settings.changeMineWord('迷路', original: '背叛');
    await tester.pump();
    await waitFor('未發現雷點');
    expect(find.text('第 1–2 章'), findsNothing);
    await settings.changeMineWord('', original: '迷路');
    await tester.pump();
    expect(find.byType(MineScanRow), findsNothing);
    await tearDownApp(tester);
  });
}

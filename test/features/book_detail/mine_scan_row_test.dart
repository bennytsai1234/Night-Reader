import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/source/book_source_logic.dart';
import 'package:night_reader/core/storage/reader_chapter_content_store.dart';
import 'package:night_reader/core/sync/settings_sync.dart';
import 'package:night_reader/features/book_detail/book_detail_page.dart';
import 'package:night_reader/features/book_detail/widgets/book_detail_skeleton.dart';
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
      // 上一個狀態淡掉。
      await tester.pump(const Duration(milliseconds: 300));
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
    final title = tester.getRect(find.text('可能踩雷'));
    final count = tester.getRect(find.text('已掃描 1 / ${chapters.length} 章'));
    final numbers = tester.getRect(find.text('第 1 章'));
    expect(title.top, count.top);
    expect(title.right, lessThan(count.left));
    expect(numbers.top, greaterThan(count.bottom));
    expect(numbers.left, title.left);
    expect(numbers.right, count.right);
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

  testWidgets('一直有新章寫進來時，結果照樣更新，不閃回掃描中；別本書寫入不動它', (tester) async {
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
    // 掃描的交易要靠推進畫面才走得完，寫入不能在同一段真實時間裡等它。
    Future<void> write(Future<void> Function() work) async {
      var done = false;
      await tester.runAsync(() async {
        unawaited(work().whenComplete(() => done = true));
      });
      for (var i = 0; i < 100 && !done; i++) {
        await settleIo(tester, rounds: 1);
        await tester.pump(const Duration(milliseconds: 1));
      }
      expect(done, isTrue);
    }

    Future<void> save(Book book, BookChapter chapter, String text) => write(
      () => db.readerChapterContentDao.saveContent(
        contentKey: ReaderChapterContentStore.contentKeyFor(
          book: book,
          chapter: chapter,
        ),
        origin: book.origin,
        bookUrl: book.bookUrl,
        chapterUrl: chapter.url,
        chapterIndex: chapter.index,
        content: text,
        updatedAt: 0,
      ),
    );

    final settings = SettingsProvider();
    addTearDown(settings.dispose);
    await settings.changeMineWord('背叛');
    await save(book, chapters[0], '背叛');
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: settings,
        child: MaterialApp(
          theme: buildAppTheme(AppStyle.plain, Brightness.light),
          home: BookDetailPage(book: book),
        ),
      ),
    );
    final scanning = find.text('正在掃雷');
    for (var i = 0; i < 250 && find.text('第 1 章').evaluate().isEmpty; i++) {
      await settleIo(tester, rounds: 1);
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(find.text('第 1 章'), findsOneWidget);
    // 「正在掃雷」淡掉。
    await tester.pump(const Duration(milliseconds: 300));

    // 下載中每隔不到一秒寫一章：舊結果不能等到整本寫完才換。
    final other = book.copyWith(bookUrl: 'https://other.test/book');
    for (var i = 1; i < 12; i++) {
      await save(book, chapters[i], '背叛');
      await save(other, chapters[i].copyWith(bookUrl: other.bookUrl), '背叛');
      for (var j = 0; j < 8; j++) {
        await tester.pump(const Duration(milliseconds: 100));
        expect(scanning, findsNothing);
      }
      await settleIo(tester);
    }
    expect(find.text('第 1 章'), findsNothing);
    for (var i = 0; i < 100 && find.text('第 1–12 章').evaluate().isEmpty; i++) {
      await settleIo(tester, rounds: 1);
      await tester.pump(const Duration(milliseconds: 100));
      expect(scanning, findsNothing);
    }
    expect(find.text('第 1–12 章'), findsOneWidget);

    // 清掉已下載的，命中跟著消失。
    await write(
      () => db.readerChapterContentDao.deleteByBook(book.origin, book.bookUrl),
    );
    for (var i = 0; i < 100 && find.text('尚無正文可掃描').evaluate().isEmpty; i++) {
      await settleIo(tester, rounds: 1);
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('尚無正文可掃描'), findsOneWidget);
    // 同步或還原後設定重讀，清單一樣就不重掃。
    SettingsSync.applied.value++;
    await tester.pump();
    expect(scanning, findsNothing);
    await tearDownApp(tester);
  });

  testWidgets('骨架有雷點時多留掃雷那一列，換成內容時下面不往下推', (tester) async {
    setUpPhone(tester);
    await tester.runAsync(() async {
      await setUpApp();
      await seedLibrary(withContent: false);
    });
    final book = (await tester.runAsync(
      () => getIt<AppDatabase>().bookDao.getByUrl(kBookUrl),
    ))!;
    final settings = SettingsProvider();
    addTearDown(settings.dispose);
    Future<double> height(Book book) async {
      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: settings,
          child: MaterialApp(
            theme: buildAppTheme(AppStyle.plain, Brightness.light),
            home: Material(
              child: SingleChildScrollView(
                child: BookDetailSkeleton(book: book),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      return tester.getSize(find.byType(BookDetailSkeleton)).height;
    }

    final plain = await height(book);
    await settings.changeMineWord('背叛');
    expect(await height(book), greaterThan(plain + 40));
    final comic = book.copyWith(type: BookSourceKind.comic.bookType);
    final comicHeight = await height(comic);
    await settings.changeMineWord('', original: '背叛');
    expect(await height(comic), comicHeight);
    await tearDownApp(tester);
  });
}

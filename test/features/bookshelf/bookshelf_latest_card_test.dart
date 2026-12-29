// 書卡畫的、點進去拿到的都是書架上最新的那本書，背景更新過才第一次捲到的
// 也一樣。整個 App（記憶體資料庫）跑一次。

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/download/download_service.dart';
import 'package:night_reader/core/storage/reader_chapter_content_store.dart';
import 'package:night_reader/core/utils/app_event_bus.dart';
import 'package:night_reader/features/bookshelf/bookshelf_page.dart';
import 'package:night_reader/features/bookshelf/bookshelf_provider.dart';
import 'package:night_reader/features/bookshelf/widgets/bookshelf_book_tiles.dart';
import 'package:night_reader/features/reader/screen/reader_page.dart';
import 'package:provider/provider.dart';

import '../../support/app_harness.dart';
import '../../support/book_detail_fakes.dart';
import '../../support/shelf_fakes.dart';

void main() {
  for (final grid in [true, false]) {
    testWidgets('背景更新過、還沒捲到的書，第一次捲到就是新的（${grid ? '網格' : '列表'}）', (
      tester,
    ) async {
      setUpPhone(tester);
      await tester.runAsync(() async {
        await setUpApp(prefs: {'bookshelf_is_grid': grid});
        await seedLibrary(withContent: false);
        await seedMoreBooks(60);
      });
      await pumpApp(tester);
      await settle(tester, const Duration(seconds: 3));
      final provider = tester
          .element(find.byType(BookshelfPage))
          .read<BookshelfProvider>();
      final last = provider.books.last;
      expect(find.text(last.name), findsNothing, reason: '最後一本還沒捲到');

      await tester.runAsync(() async {
        final updated = last.copyWith(
          name: '背景改過的書名',
          totalChapterNum: 4,
          chapterIndex: 1,
        );
        // 目錄與正文都在手機裡，點開不必上網。
        final chapters = numberedChapters(last.bookUrl, 4);
        await getIt<ChapterDao>().replaceByBook(last.bookUrl, chapters);
        final store = ReaderChapterContentStore(
          chapterDao: getIt<ChapterDao>(),
          contentDao: getIt<ReaderChapterContentDao>(),
        );
        for (final chapter in chapters) {
          await store.saveRawContent(
            book: updated,
            chapter: chapter,
            content: chapterText(chapter.index),
          );
        }
        await getIt<BookDao>().upsert(updated);
        AppEventBus().fire(AppEventBus.upBookshelf, data: last.bookUrl);
      });
      await settle(tester);
      expect(provider.isLoading, isFalse);

      final position = tester
          .stateList<ScrollableState>(
            find.descendant(
              of: find.byType(BookshelfPage),
              matching: find.byType(Scrollable),
            ),
          )
          .firstWhere((state) => state.position.maxScrollExtent > 1000)
          .position;
      position.jumpTo(position.maxScrollExtent);
      await settle(tester, const Duration(milliseconds: 500));

      final card = find.ancestor(
        of: find.text('背景改過的書名'),
        matching: grid
            ? find.byType(BookshelfGridTile)
            : find.byType(BookshelfListCard),
      );
      expect(card, findsOneWidget);
      final line = tester.widget<FractionallySizedBox>(
        find.descendant(of: card, matching: find.byType(FractionallySizedBox)),
      );
      expect(line.widthFactor, closeTo(2 / 4, 1e-9), reason: '進度線是新的');

      await tester.tap(card);
      for (
        var i = 0;
        i < 30 && find.byType(ReaderPage).evaluate().isEmpty;
        i++
      ) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      final opened = tester.widget<ReaderPage>(find.byType(ReaderPage)).book;
      expect((opened.name, opened.chapterIndex), ('背景改過的書名', 1));
      await settle(tester, const Duration(seconds: 1));
      // 開 App 排的自動下載沒有網路，很快都失敗；等它全部停下才結束。
      for (var i = 0; i < 300 && DownloadService().isScheduling; i++) {
        await settle(tester, const Duration(milliseconds: 500));
      }
      await closeBookshelf(tester);
    });
  }
}

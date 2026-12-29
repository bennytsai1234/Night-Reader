// 書卡畫的、點進去拿到的都是書架上最新的那本書：背景更新過才第一次捲到的
// 書，以及換了書源、封面網址相同的書。整個 App（記憶體資料庫）跑一次。

import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:file/file.dart' as pkgfile;
import 'package:file/local.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/download/download_service.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/storage/reader_chapter_content_store.dart';
import 'package:night_reader/core/storage/source_cover_loader.dart';
import 'package:night_reader/core/utils/app_event_bus.dart';
import 'package:night_reader/features/bookshelf/bookshelf_page.dart';
import 'package:night_reader/features/bookshelf/bookshelf_provider.dart';
import 'package:night_reader/features/bookshelf/widgets/bookshelf_book_tiles.dart';
import 'package:night_reader/features/reader/screen/reader_page.dart';
import 'package:night_reader/shared/widgets/book/book_cover_widget.dart';
import 'package:provider/provider.dart';

import '../../support/app_harness.dart';
import '../../support/book_detail_fakes.dart';
import '../../support/shelf_fakes.dart';
import '../comic_reader/comic_test_pages.dart';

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

  testWidgets('換了書源、書與封面網址都相同時，書卡換成新書源的封面', (tester) async {
    const from = 'https://a.example', to = 'https://b.example';
    const url = 'https://covers.example/same.png';
    final covers = coverDirectory();
    final cache = _DiskCache();
    final previousCache = CachedNetworkImageProvider.defaultCacheManager;
    CachedNetworkImageProvider.defaultCacheManager = cache;
    addTearDown(
      () => CachedNetworkImageProvider.defaultCacheManager = previousCache,
    );
    SourceCoverLoader.clearSourcesForTest();
    addTearDown(SourceCoverLoader.clearSourcesForTest);
    // 兩個書源各有一張：照書封縮小後高度都相同，看寬度分得出是哪一張。
    for (final (origin, width) in [(from, 60), (to, 40)]) {
      final file = File('${covers.path}/$width.png')
        ..writeAsBytesSync(stripedPng(width, 84, 0x112233, 0x445566));
      cache.files[SourceCoverLoader.sourceKey(origin, url)] = file.path;
    }
    Book book(String origin) => Book(
      bookUrl: 'https://books.example/1',
      origin: origin,
      name: '同一個網址的書',
      author: '甲',
      coverUrl: url,
      isInBookshelf: true,
      totalChapterNum: 10,
      durChapterTime: DateTime(2026, 11).millisecondsSinceEpoch,
    );

    setUpPhone(tester);
    await tester.runAsync(() async {
      await setUpApp(
        prefs: const {
          'bookshelf_is_grid': true,
          'bookshelf_unified_covers': false,
        },
      );
      await getIt<BookSourceDao>().upsertAll([
        for (final origin in [from, to])
          BookSource(
            bookSourceUrl: origin,
            bookSourceName: origin,
            header: '{"Referer":"$origin/"}',
          ),
      ]);
      await getIt<BookDao>().upsert(book(from));
    });
    await pumpApp(tester);
    await settle(tester, const Duration(seconds: 3));

    /// 書卡上畫著的每一張圖有多寬；還沒解碼好的是 null。
    List<int?> shownWidths() => [
      for (final image in tester.widgetList<RawImage>(
        find.descendant(
          of: find.descendant(
            of: shelfTile('同一個網址的書'),
            matching: find.byType(BookCoverWidget),
          ),
          matching: find.byType(RawImage),
        ),
      ))
        image.image?.width,
    ];

    /// 圖在真實時間裡讀檔、解碼，換圖時舊的那張留到新的淡入完：等到只剩
    /// 寬 [width] 的那一張。
    Future<void> untilOnlyShows(int width, String what) async {
      for (var i = 0; !listEquals(shownWidths(), [width]); i++) {
        if (i == 160) fail('等不到$what，畫著的是 ${shownWidths()}');
        await settleRound(tester, i);
      }
    }

    await untilOnlyShows(60, '原本書源的那一張');

    final provider = tester
        .element(find.byType(BookshelfPage))
        .read<BookshelfProvider>();
    await tester.runAsync(() async {
      await getIt<BookDao>().upsert(book(to));
      AppEventBus().fire(
        AppEventBus.bookSwitched,
        data: const BookSwitchedEvent(
          fromBookUrl: 'https://books.example/1',
          toBookUrl: 'https://books.example/1',
        ),
      );
      AppEventBus().fire(AppEventBus.upBookshelf);
    });
    await settle(tester);
    expect(provider.isLoading, isFalse);
    await untilOnlyShows(40, '新書源抓的那一張');
    await closeBookshelf(tester);
  });
}

/// 網路封面的磁碟快取：鍵 → 檔案路徑。
class _DiskCache implements BaseCacheManager {
  final Map<String, String> files = {};

  @override
  Future<FileInfo?> getFileFromCache(
    String key, {
    bool ignoreMemCache = false,
  }) async {
    final path = files[key];
    return path == null
        ? null
        : FileInfo(
            const LocalFileSystem().file(path),
            FileSource.Cache,
            DateTime(2100),
            key,
          );
  }

  @override
  Future<pkgfile.File> getSingleFile(
    String url, {
    String? key,
    Map<String, String>? headers,
  }) async => throw const SocketException('沒有快取');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

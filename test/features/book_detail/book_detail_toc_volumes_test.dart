import 'dart:async';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/source/book_source_service.dart';
import 'package:night_reader/features/book_detail/book_detail_provider.dart';

/// 書架上、手機裡有目錄的書不向書源要；這裡只讓它永遠不回。
class _SilentSourceService extends BookSourceService {
  @override
  Future<Book> getBookInfo(
    BookSource source,
    Book book, {
    CancelToken? cancelToken,
  }) => Completer<Book>().future;
}

const origin = 'https://source.example';
const bookUrl = 'https://source.example/book/1';

void main() {
  late AppDatabase db;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    await db.bookSourceDao.upsert(
      BookSource(bookSourceUrl: origin, bookSourceName: '書源'),
    );
  });
  tearDown(() => db.close());

  // 0 第一卷（1–2）、3 第二卷（4–5）；讀到第 4 個（第二卷第一章）。
  final titles = ['第一卷', '第1章', '第2章', '第二卷', '第3章', '第4章'];
  final chapters = [
    for (var i = 0; i < titles.length; i++)
      BookChapter(
        url: '$bookUrl/c$i',
        title: titles[i],
        bookUrl: bookUrl,
        index: i,
        isVolume: titles[i].endsWith('卷'),
      ),
  ];

  Future<BookDetailProvider> open() async {
    final book = Book(
      bookUrl: bookUrl,
      origin: origin,
      originName: '書源',
      name: '測試書',
      author: '作者',
      chapterIndex: 4,
    )..isInBookshelf = true;
    await db.bookDao.upsert(book);
    await db.chapterDao.insertChapters(chapters);
    final provider = BookDetailProvider(
      AggregatedSearchBook(book: book, sources: []),
      entrance: Future<void>.value(),
      bookDao: db.bookDao,
      chapterDao: db.chapterDao,
      sourceDao: db.bookSourceDao,
      chapterContentDao: db.readerChapterContentDao,
      service: _SilentSourceService(),
    );
    addTearDown(provider.dispose);
    final deadline = DateTime.now().add(const Duration(seconds: 2));
    while (!provider.hasReadyWorld) {
      if (DateTime.now().isAfter(deadline)) fail('等不到詳情載入完');
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    return provider;
  }

  List<String> shown(BookDetailProvider provider) => [
    for (final chapter in provider.filteredChapters) chapter.title,
  ];

  test('沒有進度連第一章都遮，讀過才逐章顯示，搜尋、倒序和收卷沿用原章號', () async {
    final provider = await open();
    final stored = (await db.bookDao.getByUrl(bookUrl))!;
    await db.bookDao.upsert(
      stored.copyWith(chapterIndex: 0, durChapterTime: 0),
    );
    await provider.reloadAfterReading();
    expect(provider.tocTitleAt(1), '第1章');
    provider.setHideUnreadChapterTitles(true);
    expect(provider.tocTitleAt(0), '第 1 卷');
    expect(provider.tocTitleAt(1), '第 1 章');
    expect(provider.tocTitleAt(4), '第 3 章');
    await db.bookDao.upsert(
      stored.copyWith(chapterIndex: 2, durChapterTime: 1),
    );
    await provider.reloadAfterReading();
    expect(provider.tocTitleAt(2), '第2章');
    expect(provider.tocTitleAt(3), '第 2 卷');
    provider.toggleVolume(0);
    expect(provider.tocTitleAt(3), '第 4 章');
    provider.toggleSort();
    expect(provider.tocTitleAt(0), '第 4 章');
    expect(provider.filteredChapters.first.title, '第4章');
    provider.setSearchQuery('第4章');
    await Future<void>.delayed(const Duration(milliseconds: 350));
    expect(provider.filteredChapters, isEmpty);
    provider.setSearchQuery('第 4 章');
    await Future<void>.delayed(const Duration(milliseconds: 350));
    expect(provider.filteredChapters.single.index, 5);
    provider.setHideUnreadChapterTitles(false);
    expect(provider.filteredChapters, isEmpty);
    provider.clearTocSearch();
    expect(provider.tocTitleAt(0), '第4章');
  });

  test('volumes read before the current chapter open collapsed and can be '
      'expanded; locating the current chapter expands its volume', () async {
    final provider = await open();
    expect(provider.groupsVolumes, isTrue);
    expect(provider.tocVolumes.chapterCount, 4);
    expect(shown(provider), ['第一卷', '第二卷', '第3章', '第4章']);
    expect(provider.displayPositionAt(1), 3);

    provider.toggleVolume(0);
    expect(shown(provider), titles);

    provider.toggleVolume(3);
    expect(shown(provider), ['第一卷', '第1章', '第2章', '第二卷']);
    provider.resetTocViewForCurrentChapter();
    expect(shown(provider), titles);
  });

  test('coming back from the reader in a collapsed volume expands it; new '
      'chapters at the end keep what the user collapsed', () async {
    final provider = await open();
    expect(provider.isVolumeCollapsed(0), isTrue);

    // 在閱讀器裡改讀第一卷，回到詳情：目前這章看得到。
    final stored = await db.bookDao.getByUrl(bookUrl);
    await db.bookDao.upsert(stored!.copyWith(chapterIndex: 1));
    await provider.reloadAfterReading();
    expect(provider.displayIndexForChapter(1), greaterThanOrEqualTo(0));

    // 使用者收起第二卷，之後目錄最後多了一章：第二卷照樣收著。
    provider.toggleVolume(3);
    await db.chapterDao.insertChapters([
      BookChapter(url: '$bookUrl/c6', title: '第5章', bookUrl: bookUrl, index: 6),
    ]);
    await provider.reloadAfterReading();
    expect(provider.isVolumeCollapsed(3), isTrue);
    expect(provider.tocVolumes.countOf(3), 3);
  });

  test('locating the current position when it is a volume row expands that '
      'volume', () async {
    final provider = await open();
    final stored = await db.bookDao.getByUrl(bookUrl);
    await db.bookDao.upsert(stored!.copyWith(chapterIndex: 3));
    await provider.reloadAfterReading();
    provider.toggleVolume(3);
    expect(provider.isVolumeCollapsed(3), isTrue);

    provider.resetTocViewForCurrentChapter();
    expect(provider.isVolumeCollapsed(3), isFalse);
  });

  test('searching or reversing lists every match without grouping, and the '
      'rows still know where they are in the full list', () async {
    final provider = await open();

    provider.toggleSort();
    expect(provider.groupsVolumes, isFalse);
    expect(shown(provider), titles.reversed.toList());
    expect(provider.displayPositionAt(0), 5);

    provider.toggleSort();
    provider.setSearchQuery('第1');
    await Future<void>.delayed(const Duration(milliseconds: 350));
    expect(provider.groupsVolumes, isFalse);
    expect(shown(provider), ['第1章']);
    expect(provider.displayPositionAt(0), 1);

    provider.clearTocSearch();
    expect(shown(provider), ['第一卷', '第二卷', '第3章', '第4章']);
  });
}

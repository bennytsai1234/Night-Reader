import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/constant/book_type.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/storage/book_illustration_storage.dart';
import 'package:night_reader/core/source/book_source_service.dart';
import 'package:night_reader/core/download/download_service.dart';
import 'package:night_reader/core/storage/reader_chapter_content_store.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:night_reader/features/book_detail/book_detail_provider.dart';

class _Source extends BookSourceService {
  _Source(this.toc);

  final List<BookChapter> toc;

  @override
  Future<Book> getBookInfo(
    BookSource source,
    Book book, {
    CancelToken? cancelToken,
  }) async => book;

  @override
  Future<List<BookChapter>> getChapterList(
    BookSource source,
    Book book, {
    int? chapterLimit,
    int? pageConcurrency,
    CancelToken? cancelToken,
    bool requireComplete = false,
  }) async => toc;
}

/// 只記下排了哪本書的下載；使用者要的範圍照 [outcome] 回答。
class _Downloads implements DownloadService {
  final List<String> queued = [];

  final List<String> kept = [];

  /// 依序記下呼叫：`add` 是使用者要的範圍，`keep` 是書架自動下載。
  final List<String> calls = [];

  DownloadRequestOutcome outcome = DownloadRequestOutcome.queued;

  @override
  Future<void> keepShelfBookDownloaded(
    String bookUrl, {
    bool hasNewChapters = false,
  }) async {
    kept.add(bookUrl);
    calls.add('keep');
  }

  @override
  Future<DownloadRequestOutcome> addDownloadTask(
    Book book,
    List<BookChapter> chapters, {
    BookChapter? from,
    BookChapter? to,
  }) async {
    queued.add(book.bookUrl);
    calls.add('add');
    return outcome;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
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

  final chapters = [
    for (var i = 0; i < 3; i++)
      BookChapter(
        url: '$bookUrl/c$i',
        title: '第${i + 1}章',
        bookUrl: bookUrl,
        index: i,
      ),
  ];

  group('清除已下載的正文', () => clearContentTests(() => db));

  // 只有有聲書手動下載（ADR 0055），文字書與漫畫在書架上整本自動下載。
  test('downloading an audiobook off the shelf adds it to the shelf, so the '
      'download is kept', () async {
    final downloads = _Downloads();
    final provider = BookDetailProvider(
      AggregatedSearchBook(
        book: Book(
          bookUrl: bookUrl,
          origin: origin,
          originName: '書源',
          name: '測試書',
          author: '作者',
          type: BookType.audio,
        ),
        sources: [],
      ),
      entrance: Future<void>.value(),
      bookDao: db.bookDao,
      chapterDao: db.chapterDao,
      sourceDao: db.bookSourceDao,
      chapterContentDao: db.readerChapterContentDao,
      service: _Source(chapters),
      downloadService: downloads,
    );
    addTearDown(provider.dispose);
    final deadline = DateTime.now().add(const Duration(seconds: 2));
    while (!provider.hasReadyWorld) {
      if (DateTime.now().isAfter(deadline)) fail('詳情頁沒載入完');
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(provider.isInBookshelf, isFalse);

    final result = await provider.queueDownloadRange(0, 1);

    expect(result.message, '已加入書架與背景下載佇列，共 2 集');
    expect(downloads.queued, [bookUrl]);
    expect(provider.isInBookshelf, isTrue);
    expect((await db.bookDao.getByUrl(bookUrl))!.isInBookshelf, isTrue);
    expect(await db.chapterDao.getByBook(bookUrl), hasLength(3));
  });

  Future<BookDetailProvider> openDetail(
    _Downloads downloads, {
    int type = BookType.text,
    bool inShelf = false,
  }) async {
    final book = Book(
      bookUrl: bookUrl,
      origin: origin,
      originName: '書源',
      name: '測試書',
      author: '作者',
      type: type,
      isInBookshelf: inShelf,
    );
    if (inShelf) await db.bookDao.upsert(book);
    final provider = BookDetailProvider(
      AggregatedSearchBook(book: book, sources: []),
      entrance: Future<void>.value(),
      bookDao: db.bookDao,
      chapterDao: db.chapterDao,
      sourceDao: db.bookSourceDao,
      chapterContentDao: db.readerChapterContentDao,
      service: _Source(chapters),
      downloadService: downloads,
    );
    addTearDown(provider.dispose);
    final deadline = DateTime.now().add(const Duration(seconds: 2));
    while (!provider.hasReadyWorld) {
      if (DateTime.now().isAfter(deadline)) fail('詳情頁沒載入完');
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    return provider;
  }

  // 下載時一起加入書架的書，和按「加入書架」一樣整本自動下載（ADR 0008）；
  // 排在使用者選的範圍之後，這個範圍先下載。
  test('downloading a range of a novel off the shelf also keeps the whole '
      'book downloaded, after the range is queued', () async {
    final downloads = _Downloads();
    final provider = await openDetail(downloads);

    final result = await provider.queueDownloadRange(0, 1);

    expect(result.message, '已加入書架與背景下載佇列，共 2 章');
    expect(provider.isInBookshelf, isTrue);
    expect(downloads.kept, [bookUrl]);
    expect(downloads.calls, ['add', 'keep']);
  });

  test('a book already on the shelf is not queued for the shelf download '
      'again', () async {
    final downloads = _Downloads();
    final provider = await openDetail(downloads);
    await provider.queueDownloadRange(0, 0);
    downloads.calls.clear();

    await provider.queueDownloadRange(1, 2);

    expect(downloads.calls, ['add']);
  });

  // 有聲書正在下載時再選一段：不能說「已加入佇列」，那段要等這一輪結束。
  test('says the range waits for the current run when the book is '
      'downloading', () async {
    final downloads = _Downloads()
      ..outcome = DownloadRequestOutcome.afterCurrentRun;
    final provider = await openDetail(
      downloads,
      type: BookType.audio,
      inShelf: true,
    );

    final result = await provider.queueDownloadRange(1, 2);

    expect(result.message, '這本書已經在下載，這一輪結束後接著下載這 2 集');
  });

  test('says nothing was queued when the request was dropped', () async {
    final downloads = _Downloads()..outcome = DownloadRequestOutcome.dropped;
    final provider = await openDetail(downloads, type: BookType.audio);

    final result = await provider.queueDownloadRange(1, 2);

    expect(result.queuedChapterCount, 0);
    expect(result.message, '已加入書架，但沒有排進下載，稍後再試一次');
  });
}

void clearContentTests(AppDatabase Function() database) {
  late AppDatabase db;
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('book_detail_clear');
    AppStoragePaths.useRoots((
      documents: root.path,
      support: root.path,
      temporary: root.path,
    ));
    db = database();
  });
  tearDown(() async {
    await root.delete(recursive: true);
  });

  test('清除已下載的正文：正文與插圖都刪掉，書架自動下載重抓', () async {
    final book = Book(
      bookUrl: bookUrl,
      origin: origin,
      originName: '書源',
      name: '測試書',
      author: '作者',
      isInBookshelf: true,
    );
    final chapter = BookChapter(
      url: '$bookUrl/c0',
      title: '第1章',
      bookUrl: bookUrl,
      index: 0,
    );
    await db.bookDao.upsert(book);
    await db.chapterDao.insertChapters([chapter]);
    await ReaderChapterContentStore(
      chapterDao: db.chapterDao,
      contentDao: db.readerChapterContentDao,
    ).saveRawContent(
      book: book,
      chapter: chapter,
      content: '前文\n<img src="https://source.example/1.png">\n後文',
    );
    final image = File(
      BookIllustrationStorage.pathFor(
        await BookIllustrationStorage.dirFor(book),
        'https://source.example/1.png',
      ),
    );
    await image.create(recursive: true);

    final downloads = _Downloads();
    final provider = BookDetailProvider(
      AggregatedSearchBook(book: book, sources: []),
      entrance: Future<void>.value(),
      bookDao: db.bookDao,
      chapterDao: db.chapterDao,
      sourceDao: db.bookSourceDao,
      chapterContentDao: db.readerChapterContentDao,
      service: _Source([chapter]),
      downloadService: downloads,
    );
    addTearDown(provider.dispose);
    final deadline = DateTime.now().add(const Duration(seconds: 2));
    while (!provider.hasReadyWorld) {
      if (DateTime.now().isAfter(deadline)) fail('詳情頁沒載入完');
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }

    final result = await provider.clearStoredContent();

    expect(result.success, isTrue);
    expect(
      await db.readerChapterContentDao.getStoredChapterUrls(
        origin: origin,
        bookUrl: bookUrl,
      ),
      isEmpty,
    );
    expect(image.existsSync(), isFalse);
    expect(provider.cacheStatus.hasContentCache, isFalse);
    expect(downloads.kept, [bookUrl]);
  });
  // 付費還沒買的章匯出本來就跳過：不算成要補抓的缺章，書源刪了也匯得出來。
  test(
    'unbought paid chapters are not counted as missing for export',
    () async {
      final book = Book(
        bookUrl: bookUrl,
        origin: origin,
        originName: '書源',
        name: '測試書',
        author: '作者',
        isInBookshelf: true,
      );
      final free = BookChapter(
        url: '$bookUrl/c0',
        title: '第1章',
        bookUrl: bookUrl,
        index: 0,
      );
      final paid = BookChapter(
        url: '$bookUrl/c1',
        title: '第2章',
        bookUrl: bookUrl,
        index: 1,
        isVip: true,
      );
      final uncached = BookChapter(
        url: '$bookUrl/c2',
        title: '第3章',
        bookUrl: bookUrl,
        index: 2,
      );
      await db.bookDao.upsert(book);
      await db.chapterDao.insertChapters([free, paid, uncached]);
      await ReaderChapterContentStore(
        chapterDao: db.chapterDao,
        contentDao: db.readerChapterContentDao,
      ).saveRawContent(book: book, chapter: free, content: '正文');

      final provider = BookDetailProvider(
        AggregatedSearchBook(book: book, sources: []),
        entrance: Future<void>.value(),
        bookDao: db.bookDao,
        chapterDao: db.chapterDao,
        sourceDao: db.bookSourceDao,
        chapterContentDao: db.readerChapterContentDao,
        service: _Source([free, paid, uncached]),
        downloadService: _Downloads(),
      );
      addTearDown(provider.dispose);
      final deadline = DateTime.now().add(const Duration(seconds: 2));
      while (!provider.hasReadyWorld) {
        if (DateTime.now().isAfter(deadline)) fail('詳情頁沒載入完');
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      await provider.refreshCacheStatus();

      expect(provider.cacheStatus.storedChapterCount, 1);
      // 匯出框的「已快取 X/Y 章，仍缺 Z 章」同一個口徑：X + Z = Y。
      expect(provider.cacheStatus.exportableChapterCount, 2);
      expect(provider.cacheStatus.exportMissingCount, 1);
    },
  );
}

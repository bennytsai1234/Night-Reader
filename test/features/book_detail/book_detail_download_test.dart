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
import 'package:night_reader/core/storage/book_chapter_files.dart';
import 'package:night_reader/core/source/book_source_service.dart';
import 'package:night_reader/core/download/download_service.dart';
import 'package:night_reader/core/storage/reader_chapter_content_store.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:night_reader/features/book_detail/book_detail_provider.dart';

import '../../support/picture_bytes.dart';
import '../comic_reader/comic_test_pages.dart' show tinyGif;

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
  final held = <String>{};

  @override
  Future<void Function()> holdBooks(Iterable<String> bookUrls) async {
    held.addAll(bookUrls);
    return () => held.removeAll(bookUrls);
  }

  final List<String> kept = [];

  /// 依序記下呼叫：`add` 是使用者要的範圍，`keep` 是書架自動下載。
  final List<String> calls = [];

  DownloadRequestOutcome outcome = DownloadRequestOutcome.queued;
  bool failWrite = false;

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
    if (failWrite) throw const FileSystemException('No space left on device');
    queued.add(book.bookUrl);
    calls.add('add');
    return outcome;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const origin = 'https://source.example';
const bookUrl = 'https://source.example/book/1';

/// [book] 的詳情，目錄是 [chapters]；載入完才回來。
Future<BookDetailProvider> _openProvider(
  AppDatabase db,
  Book book,
  List<BookChapter> chapters,
  _Downloads downloads,
) async {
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
    return _openProvider(db, book, chapters, downloads);
  }

  for (final (width, height, frames) in [
    (900, 1200, 2),
    (4096, 2304, 2),
    (8000, 5000, 1),
  ]) {
    test('詳情無法顯示的封面不取代舊圖，也不刪舊檔（$width × $height，$frames 幀）', () async {
      final provider = await openDetail(_Downloads(), inShelf: true);
      final dir = await AppStoragePaths.temporaryDir();
      final old = await File('${dir.path}/old.png')
          .writeAsBytes(await solidPng(5, 5));
      expect((await provider.updateCover(old.uri.toString())).success, isTrue);
      final path = provider.book.customCoverLocalPath!;
      final photo = await File('${dir.path}/next.gif')
          .writeAsBytes(tinyGif(width, height, frames: frames));
      final result = await provider.updateCover(photo.uri.toString());
      expect(result.success, isFalse);
      expect(result.message, BookDetailProvider.coverUnavailable);
      expect((await db.bookDao.getByUrl(bookUrl))!.customCoverLocalPath, path);
      expect(provider.book.getDisplayCover(), 'local://$path');
      expect(await File(path).readAsBytes(), await old.readAsBytes());
      expect(await photo.exists(), isTrue);
    });
  }

  test('換封面與恢復預設都只清掉已經沒有書在用的自訂副本', () async {
    final provider = await openDetail(_Downloads(), inShelf: true);
    final dir = await AppStoragePaths.temporaryDir();
    final firstPng = await solidPng(1, 1);
    final secondPng = await solidPng(2, 2);
    final thirdPng = await solidPng(3, 3);
    final first = await File('${dir.path}/one.jpg').writeAsBytes(firstPng);
    final second = await File('${dir.path}/two.png').writeAsBytes(secondPng);
    final third = await File('${dir.path}/three.png').writeAsBytes(thirdPng);
    Future<File> pick(File source) async {
      final result = await provider.updateCover(source.uri.toString());
      expect(result.success, isTrue, reason: result.message);
      return File((await db.bookDao.getByUrl(bookUrl))!.customCoverLocalPath!);
    }

    final shared = await pick(first);
    await db.bookDao.upsert(
      Book(
        bookUrl: 'another',
        coverLocalPath: shared.path,
        isInBookshelf: true,
      ),
    );
    final replaced = await pick(second);
    final last = await pick(third);
    expect(await shared.readAsBytes(), firstPng);
    expect(await replaced.exists(), isFalse);
    expect(await last.readAsBytes(), thirdPng);
    expect((await provider.updateCover('')).success, isTrue);
    expect(await last.exists(), isFalse);
    final edited = await pick(second);
    expect(
      (await provider.updateBookInfo('測試書', '作者', '', '')).success,
      isTrue,
    );
    expect(await edited.exists(), isFalse);
    expect(await first.readAsBytes(), firstPng);
    expect(await second.readAsBytes(), secondPng);
    expect(await third.readAsBytes(), thirdPng);
  });

  group('清除已下載的正文', () => clearContentTests(() => db));

  // 只有有聲書手動下載（ADR 0055），文字書與漫畫在書架上整本自動下載。
  test('downloading an audiobook off the shelf adds it to the shelf, so the '
      'download is kept', () async {
    final downloads = _Downloads();
    final provider = await openDetail(downloads, type: BookType.audio);
    expect(provider.isInBookshelf, isFalse);

    final result = await provider.queueDownloadRange(0, 1);

    expect(result.message, '已加入書架與背景下載佇列，共 2 集');
    expect(downloads.queued, [bookUrl]);
    expect(provider.isInBookshelf, isTrue);
    expect((await db.bookDao.getByUrl(bookUrl))!.isInBookshelf, isTrue);
    expect(await db.chapterDao.getByBook(bookUrl), hasLength(3));
  });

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

    expect(result.message, '這輪下載完再下載這 2 集');
  });

  for (final (state, action) in [
    (DownloadRequestOutcome.afterResume, '繼續下載'),
    (DownloadRequestOutcome.afterRetry, '重試失敗的部分'),
  ]) {
    test('分開選取需要手動$action時，提示前往背景下載佇列', () async {
      final downloads = _Downloads()..outcome = state;
      final provider = await openDetail(
        downloads,
        type: BookType.audio,
        inShelf: true,
      );
      final result = await provider.queueDownloadRange(1, 2);
      expect(result.queuedChapterCount, 2);
      expect(result.message, contains('背景下載佇列'));
      expect(result.message, contains(action));
    });
  }

  test('下載時連加入書架都寫不進去，仍可再試，不顯示已加入', () async {
    final downloads = _Downloads();
    final provider = await openDetail(downloads, type: BookType.audio);
    await db.customStatement('''
      CREATE TRIGGER no_join BEFORE UPDATE OF isInBookshelf ON books
      WHEN NEW.isInBookshelf = 1 BEGIN SELECT RAISE(ABORT, 'no space'); END
    ''');
    final result = await provider.queueDownloadRange(1, 2);
    expect(result.queuedChapterCount, 0);
    expect(result.message, isNot(contains('已加入書架')));
    expect(provider.isInBookshelf, isFalse);
    expect(downloads.queued, isEmpty);
    await db.customStatement('DROP TRIGGER no_join');
    expect((await provider.queueDownloadRange(1, 2)).queuedChapterCount, 2);
    expect(provider.isInBookshelf, isTrue);
  });

  test('加入書架成功但儲存範圍失敗可重試，不會誤報已排入', () async {
    final downloads = _Downloads()..failWrite = true;
    final provider = await openDetail(downloads, type: BookType.audio);
    final result = await provider.queueDownloadRange(1, 2);
    expect(result.queuedChapterCount, 0);
    expect(result.message, contains('已加入書架'));
    expect(result.message, contains('下載'));
    expect(provider.isInBookshelf, isTrue);
    downloads.failWrite = false;
    expect((await provider.queueDownloadRange(1, 2)).queuedChapterCount, 2);
    expect(downloads.queued, hasLength(1));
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

  for (final (type, ext) in [
    (BookType.audio, '.mp3'),
    (BookType.image, '.cbz'),
  ]) {
    test('$ext 只有未完成檔案時可以清除，有完整章節時容量各自計算', () async {
      final book = Book(
        bookUrl: bookUrl,
        origin: origin,
        name: '下載進度',
        isInBookshelf: true,
        type: type,
      );
      final chapters = [
        for (var i = 0; i < 2; i++)
          BookChapter(
            url: '$bookUrl/$i',
            title: '第$i章',
            bookUrl: bookUrl,
            index: i,
          ),
      ];
      await db.bookDao.upsert(book);
      await db.chapterDao.insertChapters(chapters);
      final dir = await BookChapterFiles.dirFor(book);
      final path = BookChapterFiles.pathFor(
        dir,
        chapters.last,
        ext == '.mp3' ? '.mp3.part' : '.part/0001.png',
      );
      final part = await File(path).create(recursive: true);
      final provider = await _openProvider(db, book, chapters, _Downloads());
      await provider.refreshCacheStatus();
      expect(provider.cacheStatus.hasContentCache, isTrue);
      expect(provider.cacheStatus.onlyPartial, isTrue);
      expect(provider.cacheStatus.partialBytes, 0);
      await part.writeAsBytes(List.filled(500, 42));
      await provider.refreshCacheStatus();
      expect(provider.cacheStatus.onlyPartial, isTrue);
      expect(provider.cacheStatus.storedChapterCount, 0);
      await BookChapterFiles.save(
        book,
        chapters.first,
        ext,
        (f) => f.writeAsBytes(List.filled(1800, 42)),
      );
      await provider.refreshCacheStatus();
      expect(provider.cacheStatus.onlyPartial, isFalse);
      expect(provider.cacheStatus.partialBytes, 500);
      expect(provider.cacheStatus.storedChapterCount, 1);
      expect(provider.cacheStatus.contentBytes, 2300);
      await BookChapterFiles.deleteFor(book);
      await provider.refreshCacheStatus();
      expect(provider.cacheStatus.hasContentCache, isFalse);
    });
  }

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
    final provider = await _openProvider(db, book, [chapter], downloads);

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

      final provider = await _openProvider(db, book, [
        free,
        paid,
        uncached,
      ], _Downloads());
      await provider.refreshCacheStatus();

      expect(provider.cacheStatus.storedChapterCount, 1);
      // 匯出框的「共 Y 章，還缺 Z 章」同一個口徑：X + Z = Y。
      expect(provider.cacheStatus.exportableChapterCount, 2);
      expect(provider.cacheStatus.exportMissingCount, 1);
    },
  );
}

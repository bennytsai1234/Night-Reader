import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart'
    show ApplyInterceptor, QueryExecutor, QueryInterceptor;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/constant/book_type.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/download/download_service.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/book/reader_chapter_content.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:night_reader/core/storage/book_chapter_files.dart';
import 'package:night_reader/core/storage/book_illustration_storage.dart';
import 'package:night_reader/features/book_detail/book_detail_provider.dart';

const _origin = 'https://source.example';
const _bookUrl = '$_origin/book/1';
const _marker = '雨是從傍晚開始下的';

/// 詳情頁的「已下載 N 章、大小、還缺幾章」只向資料庫要每章的大小，算出來和
/// 把整本正文讀出來逐章算的一樣。
void main() {
  late AppDatabase db;
  late Directory root;
  final reads = _Reads();

  setUp(() async {
    root = await Directory.systemTemp.createTemp('book_detail_size');
    AppStoragePaths.useRoots((
      documents: root.path,
      support: root.path,
      temporary: root.path,
    ));
    reads.rows.clear();
    db = AppDatabase.forTesting(NativeDatabase.memory().interceptWith(reads));
  });
  tearDown(() async {
    await db.close();
    await root.delete(recursive: true);
  });

  Future<void> save(
    String url,
    String content, {
    String origin = _origin,
    String bookUrl = _bookUrl,
    ReaderChapterContentStatus status = ReaderChapterContentStatus.ready,
  }) => db.readerChapterContentDao.saveContent(
    contentKey: '$origin|$bookUrl|$url',
    origin: origin,
    bookUrl: bookUrl,
    chapterUrl: url,
    chapterIndex: 0,
    content: content,
    updatedAt: 1,
    status: status,
  );

  final chapters = [
    for (var i = 0; i < 12; i++)
      BookChapter(
        url: '$_bookUrl/c$i',
        title: '第${i + 1}章',
        bookUrl: _bookUrl,
        index: i,
        isVolume: i == 10,
        isVip: i == 11,
      ),
  ];

  Future<BookDetailProvider> openDetail(Book book) async {
    await db.bookDao.upsert(book);
    await db.chapterDao.insertChapters([
      for (final chapter in chapters) chapter.copyWith(bookUrl: book.bookUrl),
    ]);
    final provider = BookDetailProvider(
      AggregatedSearchBook(book: book, sources: []),
      entrance: Future<void>.value(),
      bookDao: db.bookDao,
      chapterDao: db.chapterDao,
      sourceDao: db.bookSourceDao,
      chapterContentDao: db.readerChapterContentDao,
      downloadService: _Downloads(),
    );
    addTearDown(provider.dispose);
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (!provider.hasReadyWorld) {
      if (DateTime.now().isAfter(deadline)) fail('詳情頁沒載入完');
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    return provider;
  }

  for (final (name, bookUrl, origin, type) in [
    ('文字書', _bookUrl, _origin, BookType.text),
    ('漫畫', _bookUrl, _origin, BookType.image),
    ('有聲書', _bookUrl, _origin, BookType.audio),
    ('本地書', 'local://book-1.txt', BookType.localTag, BookType.text),
  ]) {
    test('$name的已下載章數與大小和逐章讀出正文算的一樣', () async {
      final book = Book(
        bookUrl: bookUrl,
        origin: origin,
        originName: '書源',
        name: '測試書',
        author: '作者',
        type: type,
        isInBookshelf: true,
      );
      Future<void> put(
        int index,
        String content, [
        ReaderChapterContentStatus status = ReaderChapterContentStatus.ready,
      ]) => save(
        chapters[index].url,
        content,
        origin: origin,
        bookUrl: bookUrl,
        status: status,
      );
      await put(0, '$_marker。\n第二段 abc 𠮶😀');
      await put(1, '');
      await put(2, ' \t\r\n\u00A0\u3000\u2003\uFEFF');
      await put(3, '\u0000');
      await put(4, '　前\u0000後　');
      await put(5, '\u200B');
      await put(6, '取不到', ReaderChapterContentStatus.failed);
      await put(7, '還沒好', ReaderChapterContentStatus.notReady);
      await put(10, '卷名底下的字');
      await put(11, '付費章免費時存的字');
      await save('$_bookUrl/old', '舊目錄的字', origin: origin, bookUrl: bookUrl);
      await save(chapters[8].url, '別的書源的字', bookUrl: bookUrl, origin: 'x');
      await save(chapters[9].url, '別本書的字', origin: origin, bookUrl: 'x');
      Future<void> file(String path, int bytes) async {
        final file = File(path);
        await file.create(recursive: true);
        await file.writeAsBytes(List.filled(bytes, 1));
      }

      await file('${await BookIllustrationStorage.dirFor(book)}/1.png', 7);

      // 漫畫與有聲書的章節存成檔案。
      final hasFiles = type != BookType.text;
      if (hasFiles) {
        await BookChapterFiles.save(
          book,
          chapters[9],
          type == BookType.audio ? '.mp3' : '.cbz',
          (partial) => partial.writeAsBytes(List.filled(11, 1)),
        );
      }

      final provider = await openDetail(book);
      reads.rows.clear();
      await provider.refreshCacheStatus();
      final status = provider.cacheStatus;

      expect(reads.rows, isNotEmpty);
      expect(
        reads.rows.where((row) => '${row.values}'.contains(_marker)),
        isEmpty,
        reason: '正文不傳回主 isolate',
      );

      // 原本的算法：整本讀出來，有字可顯示的才算，逐章編碼。
      final displayable = [
        for (final entry
            in await db.readerChapterContentDao.getEntriesByBookUrls([bookUrl]))
          if (entry.origin == origin &&
              entry.isReady &&
              entry.hasDisplayContent)
            entry,
      ];
      expect(displayable, hasLength(7));
      var bytes = displayable.fold(
        0,
        (sum, entry) => sum + utf8.encode(entry.content!).length,
      );
      if (!book.isLocal) bytes += await BookIllustrationStorage.sizeOf(book);
      if (hasFiles) bytes += await BookChapterFiles.sizeOf(book);
      // 第 1、4、5、6、12 章；卷名與舊目錄的只算大小。
      expect(status.storedChapterCount, hasFiles ? 6 : 5);
      expect(status.completeCount, hasFiles ? 1 : 5);
      expect(status.contentBytes, bytes);
      // 卷名與付費還沒買的不匯出。
      expect(status.exportableChapterCount, 10);
      expect(status.exportMissingCount, hasFiles ? 5 : 6);
    });
  }

  test('缺幾章和已下載清單同一個條件：舊版留下的長空白兩邊都算已下載', () async {
    await save(chapters[0].url, ' ' * 3000);
    await save(chapters[1].url, ' ' * 3001);
    await save(chapters[2].url, '${' ' * 4000}字');
    final provider = await openDetail(
      Book(
        bookUrl: _bookUrl,
        origin: _origin,
        originName: '書源',
        name: '測試書',
        author: '作者',
        isInBookshelf: true,
      ),
    );
    await provider.refreshCacheStatus();

    final stored = await db.readerChapterContentDao.getStoredChapterUrls(
      origin: _origin,
      bookUrl: _bookUrl,
    );
    expect(stored, {chapters[1].url, chapters[2].url});
    expect(provider.cacheStatus.storedChapterCount, 2);
    expect(provider.cacheStatus.exportMissingCount, 8);
  });

  test('只有空白的判斷和 String.trim 一字不差', () async {
    final whitespace = [
      for (var unit = 1; unit <= 0xFFFF; unit++)
        if ((unit < 0xD800 || unit > 0xDFFF) &&
            String.fromCharCode(unit).trim().isEmpty)
          unit,
    ];
    expect(whitespace.length, greaterThan(20));
    // 是空白的都不算；空白附近、不是空白的都算。
    final units = {
      for (final unit in whitespace) ...[unit - 1, unit, unit + 1],
    }.where((unit) => unit <= 0xFFFF);
    for (final unit in units) {
      await save('$unit', String.fromCharCode(unit));
    }
    await save('all', String.fromCharCodes(whitespace));
    final stored = await db.readerChapterContentDao.getStoredContentBytes(
      origin: _origin,
      bookUrl: _bookUrl,
    );
    expect(stored.keys.toSet(), {
      for (final unit in units)
        if (!whitespace.contains(unit)) '$unit',
    });
  });

  test('查的途中書源換了網址，照新網址重算', () async {
    final book = Book(
      bookUrl: _bookUrl,
      origin: _origin,
      originName: '書源',
      name: '測試書',
      author: '作者',
      isInBookshelf: true,
    );
    await save(chapters[0].url, '正文');
    final provider = await openDetail(book);

    const moved = 'https://moved.example';
    await db.readerChapterContentDao.moveOrigin(_origin, moved);
    final refresh = provider.refreshCacheStatus();
    provider.book.origin = moved;
    await refresh;
    expect(provider.cacheStatus.storedChapterCount, 1);
    expect(provider.cacheStatus.contentBytes, 6);
  });
}

/// 記下每次查詢傳回來的資料列。
class _Reads extends QueryInterceptor {
  final List<Map<String, Object?>> rows = [];

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    final result = await super.runSelect(executor, statement, args);
    rows.addAll(result);
    return result;
  }
}

class _Downloads implements DownloadService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

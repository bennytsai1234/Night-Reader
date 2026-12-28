import 'dart:io';

import 'package:archive/archive.dart';
import 'package:drift/native.dart';
import 'package:night_reader/core/comic/comic_chapter_download.dart';
import 'package:night_reader/core/comic/comic_chapter_files.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:night_reader/core/storage/book_chapter_files.dart';
import 'package:night_reader/core/storage/book_storage_service.dart';
import 'package:night_reader/core/storage/book_toc_replacer.dart';
import 'package:night_reader/core/storage/books_in_use.dart';
import 'package:night_reader/core/storage/reader_chapter_content_store.dart';

import '../../features/comic_reader/comic_test_pages.dart' show stripedPng;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});
  late Directory root;
  late AppDatabase db;
  late Book book;
  const url = 'https://s.example/book';
  const origin = 'https://s.example';

  Future<void> open() async {
    db = AppDatabase.forTesting(NativeDatabase(File('${root.path}/app.db')));
    registerDatabase(db);
  }

  Future<void> close() async {
    await getIt.reset();
    await db.close();
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('chapter_address');
    AppStoragePaths.useRoots((
      documents: root.path,
      support: root.path,
      temporary: root.path,
    ));
    await getIt.reset();
    await open();
    book = Book(bookUrl: url, origin: origin, isInBookshelf: true);
    await db.bookDao.upsert(book);
  });
  tearDown(() async {
    await close();
    await root.delete(recursive: true);
  });

  List<BookChapter> chapters(
    int edition, [
    List<String> names = const ['第一章 夜', '第二章 風', '第三章 晨'],
  ]) => [
    for (final (i, name) in names.indexed)
      BookChapter(
        url: '$url/v$edition/$i',
        title: name,
        bookUrl: url,
        index: i,
      ),
  ];
  Future<List<BookChapter>> replace(List<BookChapter> fetched) async {
    final result = await db.transaction(
      () => BookTocReplacer(
        chapterDao: db.chapterDao,
        contentDao: db.readerChapterContentDao,
      ).replace(book, fetched),
    );
    return result.chapters;
  }

  Future<bool> store(BookChapter c, String text) => ReaderChapterContentStore(
    chapterDao: db.chapterDao,
    contentDao: db.readerChapterContentDao,
  ).saveRawContent(book: book, chapter: c, content: text);
  Future<String?> textOf(BookChapter c) =>
      db.readerChapterContentDao.getContent(
        contentKey: ReaderChapterContentDao.contentKey(
          origin: origin,
          bookUrl: url,
          chapterUrl: c.url,
        ),
      );

  test('完整目錄連續改址，離線正文直接讀得到，備份不再帶舊章，晚到的舊章不能再寫回', () async {
    final initial = await replace(chapters(0));
    for (final c in initial) {
      await store(c, '內文${c.index}');
    }
    for (var version = 1; version <= 5; version++) {
      final live = await replace(chapters(version));
      for (final c in live) {
        expect(await textOf(c), '內文${c.index}');
      }
      await store(initial.first, '來晚了');
      final entries = await db.readerChapterContentDao.getEntriesByBookUrls([
        url,
      ]);
      expect(entries, hasLength(3));
      expect(await textOf(initial.first), isNull);
    }
  });

  test('新網址原本已有離線內容就保留新內容，目錄寫入失敗時搬移一起退回', () async {
    final old = await replace(chapters(0));
    final next = chapters(1);
    await store(old.first, '原有');
    final dao = db.readerChapterContentDao;
    await dao.saveContent(
      contentKey: ReaderChapterContentDao.contentKey(
        origin: origin,
        bookUrl: url,
        chapterUrl: next.first.url,
      ),
      origin: origin,
      bookUrl: url,
      chapterUrl: next.first.url,
      chapterIndex: 0,
      content: '新內容',
      updatedAt: 3,
    );
    await expectLater(
      db.transaction(() async {
        await replace(next);
        throw StateError('rollback');
      }),
      throwsStateError,
    );
    expect(await textOf(old.first), '原有');
    await replace(next);
    expect(await textOf(next.first), '新內容');
    expect(await textOf(old.first), isNull);
  });

  test('重名與殘缺目錄不拿掉已離線的舊章', () async {
    const names = ['正文', '正文', '大戰（下）'];
    final initial = await replace(chapters(0, names));
    for (final c in initial) {
      await store(c, '內容${c.index}');
    }
    final live = await replace(chapters(1, ['正文', '大戰（上）']));
    expect(live.map((c) => c.url), containsAll(initial.map((c) => c.url)));
    for (final c in initial) {
      expect(await textOf(c), '內容${c.index}');
    }
    expect(await textOf(chapters(1).first), isNull);
  });

  for (final damage in ['後半缺頁', '後半壞圖', '重新壓縮']) {
    test('改址後第一張能開但$damage，讀者仍能取得完整兩頁', () async {
      book.type = 2;
      await db.bookDao.upsert(book);
      final old = await replace(chapters(0));
      final pages = [stripedPng(10, 10, 100, 200), stripedPng(10, 12, 20, 40)];
      List<int> pack({required bool newer}) {
        final zip = Archive();
        for (final (index, bytes) in pages.indexed) {
          if (newer && damage == '後半缺頁' && index == 1) break;
          final image = newer && damage == '後半壞圖' && index == 1
              ? [1, 2, 3]
              : bytes;
          final entry = ArchiveFile.bytes('$index.png', image);
          if (newer) entry.compression = CompressionType.none;
          zip.add(entry);
        }
        return ZipEncoder().encode(zip);
      }

      final original = await BookChapterFiles.save(
        book,
        old.first,
        '.cbz',
        (f) => f.writeAsBytes(pack(newer: false)),
      );
      final next = await replace(chapters(1));
      final target = await BookChapterFiles.save(
        book,
        next.first,
        '.cbz',
        (f) => f.writeAsBytes(pack(newer: true)),
      );
      await BookStorageService().discardUnshelvedBooks();
      final chosen = damage == '重新壓縮' ? target : original;
      expect(await original.exists(), damage != '重新壓縮');
      expect(
        (await BookChapterFiles.fileFor(book, next.first))?.path,
        chosen.path,
      );
      final readable = await ComicChapterDownload.cbzFor(book, next.first);
      expect(readable?.path, chosen.path);
      final chapter = await ComicChapterFiles.open(readable!.path);
      expect(chapter.pages.length, 2);
      expect(await chapter.read('1.png'), pages.last);
    });
  }

  for (final bytes in [13, 4096, 8192]) {
    test('改址後新音訊有檔頭但內容不同（$bytes 位元組），沿用原檔', () async {
      book.type = 1;
      await db.bookDao.upsert(book);
      final old = await replace(chapters(0));
      final original = await BookChapterFiles.save(
        book,
        old.first,
        '.mp3',
        (f) => f.writeAsString('ID3${"a" * 4096}'),
      );
      final next = await replace(chapters(1));
      await BookChapterFiles.save(
        book,
        next.first,
        '.mp3',
        (f) => f.writeAsString('ID3${"b" * bytes}'),
      );
      await BookStorageService().discardUnshelvedBooks();
      expect(await original.exists(), isTrue);
      expect(
        (await BookChapterFiles.fileFor(book, next.first))?.path,
        original.path,
      );
      final target = File(
        BookChapterFiles.pathFor(
          await BookChapterFiles.dirFor(book),
          next.first,
          '.mp3',
        ),
      );
      await original.copy(target.path);
      await BookStorageService().discardUnshelvedBooks();
      expect(await original.exists(), isFalse);
      expect(
        (await BookChapterFiles.fileFor(book, next.first))?.path,
        target.path,
      );
    });
  }

  test('新的漫畫檔受損時仍保留原檔，兩份相同才整理', () async {
    book.type = 2;
    await db.bookDao.upsert(book);
    final old = await replace(chapters(0));
    final original = await BookChapterFiles.save(
      book,
      old.first,
      '.cbz',
      (f) => f.writeAsString('很長的原檔'),
    );
    final next = await replace(chapters(1));
    final damaged = await BookChapterFiles.save(
      book,
      next.first,
      '.cbz',
      (f) => f.writeAsString('壞檔'),
    );
    await BookStorageService().discardUnshelvedBooks();
    expect(await original.readAsString(), '很長的原檔');
    await original.copy(damaged.path);
    await BookStorageService().discardUnshelvedBooks();
    expect(await original.exists(), isFalse);
    expect(await damaged.readAsString(), '很長的原檔');
  });

  for (final (type, ext) in [(1, '.mp3'), (2, '.cbz')]) {
    test('$ext 改址期間開著的檔案留在原處，重開後沿用完整下載且不會多一份', () async {
      book.type = type;
      await db.bookDao.upsert(book);
      final old = await replace(chapters(0));
      final file = await BookChapterFiles.save(
        book,
        old.first,
        ext,
        (f) => f.writeAsString('離線檔'),
      );
      final openBook = BooksInUse.hold(url);
      try {
        await replace(chapters(1));
        await replace(chapters(2));
        expect(await file.readAsString(), '離線檔');
        expect(
          await (await BookChapterFiles.fileFor(
            book,
            chapters(2).first,
          ))?.readAsString(),
          '離線檔',
        );
      } finally {
        openBook.release();
      }
      await close();
      await open();
      await BookStorageService().discardUnshelvedBooks();
      final current = await BookChapterFiles.fileFor(book, chapters(2).first);
      expect(await current?.readAsString(), '離線檔');
      expect(await file.exists(), isFalse);
      expect(await BookChapterFiles.downloaded(book), hasLength(1));
      final live = await replace([chapters(2).last]);
      expect(live.map((c) => c.url), contains(chapters(2).first.url));
    });
  }
}

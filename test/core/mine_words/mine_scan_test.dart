import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/local_book/local_book_service.dart';
import 'package:night_reader/core/mine_words/mine_scan.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/source/book_source_logic.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:night_reader/core/storage/reader_chapter_content_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late ReaderChapterContentStore store;
  final book = Book(bookUrl: 'https://a.test/novel', origin: 'https://a.test');
  BookChapter chapter(int i) =>
      BookChapter(bookUrl: book.bookUrl, index: i, url: '/$i', title: '失憶');
  Future<void> save(Book book, BookChapter chapter, String text) async {
    expect(
      await store.saveRawContent(
        book: book,
        chapter: chapter,
        content: text,
        replaceStored: true,
        saveChapterMetadata: false,
      ),
      isTrue,
    );
  }

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    store = ReaderChapterContentStore(
      chapterDao: db.chapterDao,
      contentDao: db.readerChapterContentDao,
      now: () => DateTime(2026),
    );
  });
  tearDown(() => db.close());

  test('只比對本書本源已有的正文，繁簡與全半形相通，分卷、插圖和錯誤不算命中', () async {
    final toc = List.generate(6, (i) => chapter(i));
    toc.first.isVolume = true;
    toc.last.isVip = true;
    await db.chapterDao.insertChapters(toc);
    await save(book, toc[1], '他失忆了Ａ1。');
    await save(book, toc[2], '風聲<img src="失憶">');
    await store.saveFailure(
      book: book,
      chapter: toc[3],
      message: '失憶',
      saveChapterMetadata: false,
    );
    await save(book.copyWith(origin: 'https://b.test'), toc[4], '失憶');
    expect(await MineScan(db).run(book, ['失憶了A１', '失憶了A１。']), (
      scanned: 2,
      total: 5,
      chapters: '1',
    ));
    expect(await MineScan(db).run(book, ['失憶']), (
      scanned: 2,
      total: 5,
      chapters: '1',
    ));
    expect(await MineScan(db).run(book, ['风声']), (
      scanned: 2,
      total: 5,
      chapters: '2',
    ));
  });

  test('重新排序、同時同長度重抓、換源與失效的暫存，都照實際正文重算', () async {
    final a = chapter(0);
    final b = chapter(1);
    await db.chapterDao.insertChapters([a, b]);
    await save(book, a, '失憶');
    await save(book, b, '尋人');
    Future<MineResult?> scan(Book b) => MineScan(db).run(b, ['失憶']);
    expect((await scan(book))!.chapters, '1');
    final temp = await AppStoragePaths.temporaryDir();
    final file = Directory('${temp.path}/mine_words')
        .listSync()
        .whereType<File>()
        .single;
    expect(await file.readAsString(), isNot(contains('失憶')));
    await db.chapterDao.insertChapters([
      a.copyWith(index: 1),
      b.copyWith(index: 0),
    ]);
    expect((await scan(book))!.chapters, '2');
    await save(book, a, '尋人');
    expect((await scan(book))!.chapters, isEmpty);
    await file.writeAsString('{');
    await save(book, b, '失憶');
    expect((await scan(book))!.chapters, '1');
    expect((await scan(book.copyWith(origin: 'https://b.test')))!.scanned, 0);
    await store.deleteStoredContentForBook(book: book);
    expect((await scan(book))!.scanned, 0);
  });

  for (final ext in ['txt', 'epub']) {
    test('本地 $ext 還沒開過的章直接讀匯入的文字', () async {
      final dir = await AppStoragePaths.localBooksDir(ensureExists: true);
      final file = File('${dir.path}/novel.$ext');
      final local = Book(bookUrl: 'local://${file.path}', charset: 'utf-8');
      await file.create();
      final body = ext == 'txt'
          ? file
          : File(await LocalBookService.epubTextPath(local));
      await body.create(recursive: true);
      final bytes = utf8.encode('走出迷霧');
      await body.writeAsBytes(bytes);
      await db.chapterDao.insertChapters([
        BookChapter(
          bookUrl: local.bookUrl,
          url: 'chapter',
          start: 0,
          end: bytes.length,
        ),
      ]);
      expect(await MineScan(db).run(local, ['迷雾']), (
        scanned: 1,
        total: 1,
        chapters: '1',
      ));
    });
  }

  test('沒有雷點、漫畫、有聲書不掃描，取消不回傳結果', () async {
    expect(await MineScan(db).run(book, []), isNull);
    for (final kind in [BookSourceKind.comic, BookSourceKind.audio]) {
      expect(
        await MineScan(db).run(book.copyWith(type: kind.bookType), ['背叛']),
        isNull,
      );
    }
    final scan = MineScan(db);
    final pending = scan.run(book, ['背叛']);
    scan.cancel();
    expect(await pending, isNull);
  });
}

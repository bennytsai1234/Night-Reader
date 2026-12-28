import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/local_book/local_book_service.dart';
import 'package:night_reader/core/mine_words/mine_scan.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/book/toc_volumes.dart';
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

  test('英文不分大小寫，全形也一樣', () async {
    final toc = List.generate(3, (i) => chapter(i));
    await db.chapterDao.insertChapters(toc);
    await save(book, toc[0], '這段有 abc 情節');
    await save(book, toc[1], '這段有 ＡＢＣ 情節');
    await save(book, toc[2], '沒有');
    expect((await MineScan(db).run(book, ['ABC']))!.chapters, '1–2');
    expect((await MineScan(db).run(book, ['ａbc']))!.chapters, '1–2');
  });

  test('章號和隱藏未讀章名時目錄寫的同一章，分卷不算', () async {
    final toc = List.generate(6, (i) => chapter(i));
    toc[0].isVolume = true;
    toc[3].isVolume = true;
    await db.chapterDao.insertChapters(toc);
    await save(book, toc[4], '失憶');
    final number = (await MineScan(db).run(book, ['失憶']))!.chapters;
    expect(TocVolumes(toc).hiddenTitle(4, -1), '第 $number 章');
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

  test('接著上一輪只補讀換過的章，刪掉、改順序、新增與改範圍都照現在的', () async {
    final toc = List.generate(3, (i) => chapter(i));
    await db.chapterDao.insertChapters(toc);
    await save(book, toc[0], '失憶');
    var seen = const <String, ({int? start, int size, bool? hit})>{};
    Future<MineResult?> next() async {
      final scan = MineScan(db, seen: seen);
      final result = await scan.run(book, ['失憶']);
      seen = scan.seen;
      return result;
    }

    expect(await next(), (scanned: 1, total: 3, chapters: '1'));
    // 沒換過的不重讀：同一輪記著的結果照用。
    seen = {'/0': (start: null, size: seen['/0']!.size, hit: false)};
    expect(await next(), (scanned: 1, total: 3, chapters: ''));
    await save(book, toc[0], '他失憶了');
    await save(book, toc[2], '也失憶');
    expect(await next(), (scanned: 2, total: 3, chapters: '1、3'));
    await db.chapterDao.replaceByBook(book.bookUrl, [
      for (final (i, c) in toc.reversed.indexed) c.copyWith(index: i),
    ]);
    await save(book, toc[1], '<img src="a">');
    expect(await next(), (scanned: 2, total: 3, chapters: '1、3'));
    await db.readerChapterContentDao.moveChapters(
      origin: book.origin,
      bookUrl: book.bookUrl,
      moved: {'/0': (url: '/new', index: 2)},
    );
    await db.chapterDao.replaceByBook(book.bookUrl, [
      toc[2].copyWith(index: 0),
      toc[0].copyWith(index: 1, url: '/new'),
    ]);
    expect(await next(), (scanned: 2, total: 2, chapters: '1–2'));
    await store.deleteStoredContentForBook(book: book);
    expect(await next(), (scanned: 0, total: 2, chapters: ''));
  });

  test('本地書重新分章後，接著掃也照新的範圍讀', () async {
    final dir = await AppStoragePaths.localBooksDir(ensureExists: true);
    final file = File('${dir.path}/split.txt');
    await file.writeAsString('失憶尋人');
    final local = Book(bookUrl: 'local://${file.path}', charset: 'utf-8');
    BookChapter part(int start, int end) => BookChapter(
      bookUrl: local.bookUrl,
      url: 'chapter',
      start: start,
      end: end,
    );
    await db.chapterDao.insertChapters([part(0, 6)]);
    final first = MineScan(db);
    expect((await first.run(local, ['失憶']))!.chapters, '1');
    await db.chapterDao.insertChapters([part(6, 12)]);
    final second = MineScan(db, seen: first.seen);
    expect((await second.run(local, ['失憶']))!.chapters, isEmpty);
  });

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

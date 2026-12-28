import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/reading/chapter_trace.dart';
import 'package:night_reader/core/models/reading/return_place.dart';
import 'package:night_reader/core/models/reading/text_ranges.dart';

/// 讀過的地方與原處的資料表（schema 28，ADR 0105）。
void main() {
  // 升級的測試同一個檔案先後開兩次，是刻意的。
  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);

  ChapterTrace trace({
    String book = '夜航',
    String author = '某人',
    String url = 'https://a.test/1',
    String text = 't1',
    List<(int, int)> seen = const [],
    List<(int, int)> heard = const [],
    List<(int, int)> before = const [],
    int updatedAt = 1,
  }) => ChapterTrace(
    bookName: book,
    bookAuthor: author,
    chapterUrl: url,
    textId: text,
    chapterTitle: '第一章',
    chapterIndex: 0,
    textLength: 100,
    seen: TextRanges(seen),
    heard: TextRanges(heard),
    before: TextRanges(before),
    paragraphs: 'AAAA',
    updatedAt: updatedAt,
  );

  ReturnPlace place(String book, String author, {int offset = 5}) =>
      ReturnPlace(
        bookName: book,
        bookAuthor: author,
        chapterUrl: 'https://a.test/1',
        chapterTitle: '第一章',
        chapterIndex: 0,
        charOffset: offset,
      );

  late AppDatabase db;

  void open() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
  }

  test('upgrading adds the two tables and keeps the books', () async {
    final dir = await Directory.systemTemp.createTemp('nr-trace');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/app.db');
    final current = AppDatabase.forTesting(NativeDatabase(file));
    await current.bookDao.upsert(
      Book(
        bookUrl: 'https://a.test/b',
        name: '夜航',
        chapterIndex: 40,
        isInBookshelf: true,
      ),
    );
    await current.close();

    db = AppDatabase.forTesting(
      NativeDatabase(
        file,
        setup: (raw) => raw
          ..execute('DROP TABLE chapter_traces')
          ..execute('DROP TABLE return_places')
          ..execute('PRAGMA user_version = 26'),
      ),
    );
    addTearDown(db.close);

    expect((await db.bookDao.getByUrl('https://a.test/b'))!.chapterIndex, 40);
    expect(
      await db.chapterTraceDao.getAll(),
      isEmpty,
      reason: '讀到一半的舊書不從進度反推看過哪些',
    );
    await db.chapterTraceDao.save([
      trace(seen: [(0, 10)]),
    ]);
    await db.chapterTraceDao.setReturnPlace(place('夜航', '某人'));
    expect((await db.chapterTraceDao.getAll()).single.seen.list, [(0, 10)]);
  });

  test('a book reads back its own marks, without the fingerprints', () async {
    open();
    final dao = db.chapterTraceDao;
    await dao.save([
      trace(seen: [(0, 10), (40, 50)], heard: [(60, 70)]),
      trace(book: '別本'),
    ]);
    final own = await dao.getByBook('夜航', '某人');
    expect(own.single.seen.list, [(0, 10), (40, 50)]);
    expect(own.single.heard.list, [(60, 70)]);
    expect(own.single.paragraphs, isEmpty);
    expect(await dao.paragraphsOf(own.single), 'AAAA');
  });

  test('another text of the same chapter is another row', () async {
    open();
    final dao = db.chapterTraceDao;
    final old = trace(seen: [(0, 10)]);
    await dao.save([
      old,
      trace(text: 't2', seen: [(0, 5)]),
    ]);
    expect(await dao.getAll(), hasLength(2));
    await dao.save(
      [
        trace(text: 't2', seen: [(0, 15)]),
      ],
      gone: [old],
    );
    expect((await dao.getAll()).single.seen.list, [(0, 15)]);
  });

  test('starting over folds this pass into the earlier ones', () async {
    open();
    final dao = db.chapterTraceDao;
    await dao.save([
      trace(seen: [(0, 30)], heard: [(40, 50)], before: [(20, 60)]),
      trace(book: '別本', seen: [(0, 30)]),
    ]);
    await dao.startOver('夜航', '某人');
    final again = (await dao.getByBook('夜航', '某人')).single;
    expect(again.seen.isEmpty, isTrue);
    expect(again.before.list, [(0, 60)]);
    expect(again.heard.list, [(40, 50)]);
    expect((await dao.getByBook('別本', '某人')).single.seen.list, [
      (0, 30),
    ], reason: '別本書不動');
  });

  test('restoring a backup keeps what either side has read', () async {
    open();
    final dao = db.chapterTraceDao;
    await dao.save([
      trace(seen: [(0, 30)], heard: [(50, 60)]),
    ]);
    final backup = ChapterTrace.fromJson(
      trace(seen: [(20, 55)], before: [(0, 5)], updatedAt: 9).toJson(),
    )!;
    await dao.mergeAll([backup]);
    final merged = (await dao.getAll()).single;
    expect(merged.seen.list, [(0, 55)]);
    expect(merged.heard.list, [(55, 60)], reason: '自己看過的不再算聽過');
    expect(merged.before.list, [(0, 5)]);
    expect(merged.updatedAt, 9);
    expect(ChapterTrace.fromJson(const {'bookName': '夜航'}), isNull);
  });

  test('renaming a book moves its marks and place, and joins what is '
      'already there', () async {
    open();
    final dao = db.chapterTraceDao;
    await dao.save([
      trace(seen: [(0, 10)]),
      trace(book: '新名', seen: [(20, 30)]),
    ]);
    await dao.setReturnPlace(place('夜航', '某人'));
    await dao.renameBook(
      fromName: '夜航',
      fromAuthor: '某人',
      toName: '新名',
      toAuthor: '某人',
    );
    final moved = (await dao.getAll()).single;
    expect(moved.bookName, '新名');
    expect(moved.seen.list, [(0, 10), (20, 30)]);
    expect(await dao.returnPlaceOf('夜航', '某人'), isNull);
    expect((await dao.returnPlaceOf('新名', '某人'))!.charOffset, 5);
  });

  test('cleaning「作者：」 off the authors takes the marks along', () async {
    open();
    await db.chapterTraceDao.save([
      trace(author: '作者：某人', seen: [(0, 10)]),
      trace(seen: [(20, 30)]),
    ]);
    await db.cleanBookAuthors();
    final cleaned = (await db.chapterTraceDao.getAll()).single;
    expect(cleaned.bookAuthor, '某人');
    expect(cleaned.seen.list, [(0, 10), (20, 30)]);
  });

  test('taking the book off the shelf keeps the marks', () async {
    open();
    final book = Book(
      bookUrl: 'https://a.test/b',
      name: '夜航',
      author: '某人',
      isInBookshelf: true,
    );
    await db.bookDao.upsert(book);
    await db.chapterTraceDao.save([
      trace(seen: [(0, 10)]),
    ]);
    await db.bookDao.deleteByUrl(book.bookUrl);
    expect((await db.chapterTraceDao.getAll()).single.seen.list, [(0, 10)]);
  });
}

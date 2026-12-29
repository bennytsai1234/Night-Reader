import 'dart:io';

import 'package:drift/drift.dart'
    show ApplyInterceptor, QueryExecutor, QueryInterceptor, driftRuntimeOptions;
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

  // 26 之前的一路升上來會先經過 27（開頭指紋，ADR 0103）；27 的那張表已經
  // 在了，不能再建也不能清掉。
  for (final version in [23, 26, 27]) {
    test('upgrading from schema $version adds the two tables and keeps '
        'the books', () async {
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
      await current.readBookPrintDao.acknowledge('夜航', '某人');
      await current.close();

      db = AppDatabase.forTesting(
        NativeDatabase(
          file,
          setup: (raw) {
            raw
              ..execute('DROP TABLE chapter_traces')
              ..execute('DROP TABLE return_places');
            if (version < 27) raw.execute('DROP TABLE read_book_prints');
            raw.execute('PRAGMA user_version = $version');
          },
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
      expect(
        await db.readBookPrintDao.getAll(),
        hasLength(version < 27 ? 0 : 1),
      );
    });
  }

  test('只建好一張表時中斷，寫入失敗也能重開原書庫，再次升級不會蓋掉資料', () async {
    final dir = await Directory.systemTemp.createTemp('nr-map-retry');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/app.db');
    AppDatabase openFile({bool fail = false}) => AppDatabase.forTesting(
      NativeDatabase(
        file,
        setup: (raw) {
          raw.execute('PRAGMA journal_mode = WAL');
          if (fail) raw.execute('PRAGMA query_only = ON');
        },
      ),
    );
    final first = openFile();
    await first.bookDao.upsert(
      Book(
        bookUrl: 'https://a.test/b',
        name: '夜航',
        chapterIndex: 40,
        isInBookshelf: true,
      ),
    );
    await first.readBookPrintDao.acknowledge('夜航', '某人');
    await first.customStatement('DROP TABLE return_places');
    await first.customStatement('PRAGMA user_version = 27');
    await first.close();
    final blocked = openFile(fail: true);
    await expectLater(
      blocked.chapterTraceDao.getAll(),
      throwsA(predicate((e) => e.toString().contains('readonly'))),
    );
    await blocked.close();
    final retry = AppDatabase.forTesting(
      NativeDatabase(
        file,
        setup: (raw) {
          expect(raw.userVersion, 27);
          expect(
            raw.select('SELECT COUNT(*) FROM books').single.values.single,
            1,
          );
          expect(raw.select('PRAGMA quick_check').single.values.single, 'ok');
        },
      ),
    );
    expect((await retry.bookDao.getInBookshelf()).single.chapterIndex, 40);
    await retry.chapterTraceDao.save([
      trace(seen: [(0, 10)]),
    ]);
    await retry.chapterTraceDao.setReturnPlace(place('夜航', '某人'));
    await retry.customStatement('PRAGMA user_version = 27');
    await retry.close();
    final again = openFile();
    addTearDown(again.close);
    expect((await again.chapterTraceDao.getAll()).single.seen.list, [(0, 10)]);
    expect(
      (await again.chapterTraceDao.returnPlaceOf('夜航', '某人'))?.charOffset,
      5,
    );
    expect(await again.readBookPrintDao.getAll(), hasLength(1));
    expect((await again.bookDao.getInBookshelf()).single.chapterIndex, 40);
  });

  test('clearing the reading records clears the marks and the place', () async {
    open();
    await db.chapterTraceDao.save([
      trace(seen: [(0, 10)]),
    ]);
    await db.chapterTraceDao.setReturnPlace(place('夜航', '某人'));
    await db.readRecordDao.clearAll();
    expect(await db.chapterTraceDao.getAll(), isEmpty);
    expect(await db.chapterTraceDao.returnPlaceOf('夜航', '某人'), isNull);
  });

  test('a rename synced from another device takes the marks along', () async {
    open();
    await db.bookDao.upsert(
      Book(bookUrl: 'https://a.test/b', name: '夜航', author: '某人'),
    );
    await db.chapterTraceDao.save([
      trace(seen: [(0, 10)]),
    ]);
    await db.chapterTraceDao.setReturnPlace(place('夜航', '某人'));
    await db.bookDao.renameBook('https://a.test/b', name: '新名', author: '某人');
    expect((await db.chapterTraceDao.getAll()).single.bookName, '新名');
    expect((await db.chapterTraceDao.returnPlaceOf('新名', '某人')), isNotNull);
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

  test('還沒讀滿就跳走，只有原處也跟著作者名稱整理', () async {
    open();
    final dao = db.chapterTraceDao;
    await dao.setReturnPlace(place('夜航', '作者：某人'));
    await db.cleanBookAuthors();
    expect((await dao.returnPlaceOf('夜航', '某人'))?.charOffset, 5);
    expect(await dao.returnPlaceOf('夜航', '作者：某人'), isNull);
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

  group('一次合併很多章', () {
    late _Reads reads;
    setUp(() {
      reads = _Reads();
      db = AppDatabase.forTesting(NativeDatabase.memory().interceptWith(reads));
      addTearDown(db.close);
    });

    ChapterTrace at(int book, int chapter, (int, int) seen) => trace(
      book: '書$book',
      url: 'https://a.test/$book/$chapter',
      text: 't$chapter',
      seen: [seen],
    );

    test('20 本各 400 章，查詢跟著書數走；兩邊讀過的都在', () async {
      final dao = db.chapterTraceDao;
      List<ChapterTrace> all((int, int) seen) => [
        for (var chapter = 0; chapter < 400; chapter++)
          for (var book = 0; book < 20; book++) at(book, chapter, seen),
      ];
      await dao.mergeAll(all((0, 10)));
      reads.reset();
      await dao.mergeAll(all((20, 30)));
      expect(reads.queries, 20);
      final rows = await dao.getAll();
      expect(rows, hasLength(8000));
      expect(
        rows.every((row) => row.seen == TextRanges([(0, 10), (20, 30)])),
        isTrue,
      );
    });

    test('手機上整本都讀過時，還原一章只取回那一章', () async {
      final dao = db.chapterTraceDao;
      await dao.save([
        for (var chapter = 0; chapter < 3200; chapter++)
          at(0, chapter, (0, 10)),
        // 同一章換過正文的另一筆。
        trace(book: '書0', url: 'https://a.test/0/7', text: '別份'),
      ]);
      reads.reset();
      await dao.mergeAll([at(0, 7, (20, 30)), at(0, 7, (40, 50))]);
      expect(reads.queries, 1);
      expect(reads.rows, 1);
      final merged = (await dao.getAll()).singleWhere(
        (row) => row.textId == 't7',
      );
      expect(merged.seen.list, [(0, 10), (20, 30), (40, 50)]);
    });

    test('新書名底下沒有紀錄時直接改名，不把整本讀出來', () async {
      final dao = db.chapterTraceDao;
      await dao.save([
        for (var chapter = 0; chapter < 500; chapter++) at(0, chapter, (0, 10)),
      ]);
      await dao.setReturnPlace(place('書0', '某人'));
      reads.reset();
      await dao.renameBook(
        fromName: '書0',
        fromAuthor: '某人',
        toName: '新名',
        toAuthor: '某人',
      );
      expect(reads.rows, lessThan(5));
      expect(await dao.getByBook('新名', '某人'), hasLength(500));
      expect(await dao.getByBook('書0', '某人'), isEmpty);
      expect(await dao.returnPlaceOf('書0', '某人'), isNull);
      expect(await dao.returnPlaceOf('新名', '某人'), isNotNull);
    });
  });

  test('改到已經有紀錄的書名，途中失敗就兩邊都照舊；成了合成一筆、留那邊的原處', () async {
    open();
    final dao = db.chapterTraceDao;
    await dao.save([
      trace(book: '舊名', seen: [(0, 5)]),
      trace(book: '新名', seen: [(10, 15)]),
    ]);
    await dao.setReturnPlace(place('舊名', '某人', offset: 2));
    await dao.setReturnPlace(place('新名', '某人', offset: 12));
    Future<void> rename() => dao.renameBook(
      fromName: '舊名',
      fromAuthor: '某人',
      toName: '新名',
      toAuthor: '某人',
    );
    await db.customStatement(
      'CREATE TRIGGER blocked BEFORE DELETE ON chapter_traces '
      "BEGIN SELECT RAISE(ABORT, 'blocked'); END",
    );
    await expectLater(rename(), throwsA(anything));
    expect((await dao.getByBook('舊名', '某人')).single.seen.list, [(0, 5)]);
    expect((await dao.getByBook('新名', '某人')).single.seen.list, [(10, 15)]);
    expect((await dao.returnPlaceOf('舊名', '某人'))?.charOffset, 2);
    await db.customStatement('DROP TRIGGER blocked');
    await rename();
    expect((await dao.getAll()).single.seen.list, [(0, 5), (10, 15)]);
    expect(await dao.returnPlaceOf('舊名', '某人'), isNull);
    expect((await dao.returnPlaceOf('新名', '某人'))?.charOffset, 12);
  });
}

/// 數查了幾次、取回幾列。
class _Reads extends QueryInterceptor {
  int queries = 0;
  int rows = 0;

  void reset() => queries = rows = 0;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    final found = await executor.runSelect(statement, args);
    queries++;
    rows += found.length;
    return found;
  }
}

import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/chinese/chinese_utils.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/chapter_trace_dao.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/reading/chapter_trace.dart';
import 'package:night_reader/core/models/reading/return_place.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source_switch/source_switch_service.dart';
import 'package:night_reader/features/reader/book_map/read_trace.dart';
import 'package:night_reader/features/reader/book_map/reader_return_place.dart';
import 'package:night_reader/features/reader/chapter/reader_content.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';

/// 閱讀中換源，書名或作者的寫法變了：舊的閱讀頁手上還沒寫的，要跟著歸到新
/// 身分；沒換成就照舊（ADR 0105）。
void main() {
  setUpAll(
    () => ChineseUtils.initializeFromDictionaryData([
      for (final path in ChineseUtils.dictionaryAssetPaths)
        File(path).readAsStringSync(),
    ]),
  );

  late AppDatabase db;
  late ChapterTraceDao dao;
  late Book old;
  late Book next;
  late List<BookChapter> chapters;
  late ReadTrace trace;
  late ReaderReturnPlace place;

  List<BookChapter> toc(String host) => [
    for (var i = 0; i < 6; i++)
      BookChapter(
        url: 'https://$host/$i',
        title: '第 $i 章',
        bookUrl: 'https://$host/',
        index: i,
      ),
  ];
  Book bookOf(String host, String author) => Book(
    bookUrl: 'https://$host/',
    origin: 'https://$host',
    originName: '範例',
    name: '夜航',
    author: author,
    totalChapterNum: 6,
    isInBookshelf: true,
  );
  ReaderContent content(int chapter) => ReaderContent.fromRaw(
    chapterIndex: chapter,
    title: '',
    rawText: '夜裡行船燈在桅上\n水聲一陣又是一陣\n書頁翻得很慢很慢',
  );
  ReadTrace open(Book book, List<BookChapter> chapters) => ReadTrace(
    book: book,
    dao: dao,
    chapters: () => chapters,
    chaptersRevision: () => 1,
  );

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    dao = db.chapterTraceDao;
    old = bookOf('a.test', '某人');
    next = bookOf('b.test', '某人 著');
    chapters = toc('a.test');
    await db.bookDao.upsert(old);
    await db.chapterDao.insertChapters(chapters);
    trace = open(old, chapters);
    place = ReaderReturnPlace(
      book: old,
      dao: dao,
      chapterAt: (index) => chapters[index],
      find: trace.find,
    );
  });
  tearDown(() => db.close());

  /// 真的把書換到 [next]。
  Future<void> commit() =>
      SourceSwitchService(sourceDao: db.bookSourceDao).commitSwitch(
        old,
        PreparedSourceSwitch(
          searchBook: SearchBook(
            bookUrl: next.bookUrl,
            name: next.name,
            origin: next.origin,
          ),
          source: BookSource(bookSourceUrl: next.origin, bookSourceName: '範例二'),
          migratedBook: next,
          chapters: toc('b.test'),
          targetChapterIndex: 1,
          validatedContent: '這是一段足夠長的章節正文內容，用來通過可讀性檢查。',
        ),
        bookDao: db.bookDao,
        chapterDao: db.chapterDao,
      );

  Future<void> change(Future<void> Function() move) =>
      trace.moveTo(next, () => place.handOver(move));

  Future<void> leave() async {
    place.readFor(const Duration(seconds: 5));
    trace.dispose();
    await trace.flush();
    await place.flush();
  }

  test('換源前、換的途中與換好之後聽完的句子都在新作者名下，原處也只剩一份', () async {
    trace.mark(content(1), 0, 6);
    place.left(const ReaderLocation(chapterIndex: 2, charOffset: 7));
    await trace.flush();
    trace.mark(content(1), 10, 16, heard: true);
    await change(() async {
      trace.mark(content(1), 20, 26, heard: true);
      await commit();
      trace.mark(content(1), 20, 26, heard: true);
    });
    trace.mark(content(3), 0, 6, heard: true);
    await leave();

    final rows = await dao.getAll();
    expect(rows.map((row) => row.bookAuthor).toSet(), {'某人 著'});
    final first = rows.singleWhere((row) => row.chapterIndex == 1);
    expect(first.seen.list, [(0, 6)]);
    expect(first.heard.list, [(10, 16), (20, 26)]);
    expect(rows.singleWhere((row) => row.chapterIndex == 3).heard.list, [
      (0, 6),
    ]);
    expect(await dao.returnPlaceOf('夜航', '某人'), isNull);
    expect((await dao.returnPlaceOf('夜航', '某人 著'))?.charOffset, 7);

    // 換好的閱讀頁接得到。
    final reopened = open(next, toc('b.test'));
    reopened.mark(content(1), 0, 2);
    await reopened.flush();
    expect(reopened.of(1)!.heard.list, [(10, 16), (20, 26)]);
    reopened.dispose();
    await reopened.flush();
  });

  test('新身分本來就有這一章的紀錄時，兩邊的都留著', () async {
    final other = open(bookOf('a.test', '某人 著'), chapters)
      ..mark(content(1), 20, 26);
    other.dispose();
    await other.flush();
    trace.mark(content(1), 0, 6);
    await change(commit);
    trace.mark(content(1), 10, 16);
    await leave();
    final row = (await dao.getAll()).single;
    expect(row.bookAuthor, '某人 著');
    expect(row.seen.list, [(0, 6), (10, 16), (20, 26)]);
  });

  test('沒換成：途中與之後記的照舊寫在原本的身分底下', () async {
    trace.mark(content(1), 0, 6);
    await expectLater(
      change(() async {
        trace.mark(content(1), 10, 16, heard: true);
        throw StateError('書籍已變更');
      }),
      throwsStateError,
    );
    trace.mark(content(1), 20, 26);
    place.left(const ReaderLocation(chapterIndex: 4, charOffset: 3));
    await leave();
    final row = (await dao.getAll()).single;
    expect(row.bookAuthor, '某人');
    expect(row.seen.list, [(0, 6), (20, 26)]);
    expect(row.heard.list, [(10, 16)]);
    expect((await dao.returnPlaceOf('夜航', '某人'))?.readMillis, 5000);
  });

  test('讀取失敗後換源，重新比對原來那一章，移到新書後兩句都在', () async {
    final failing = _FailingDao(db)..readFailures = 1;
    trace = ReadTrace(
      book: old,
      dao: failing,
      chapters: () => chapters,
      chaptersRevision: () => 1,
    )..mark(content(1), 10, 16, heard: true);
    await change(commit);
    trace.mark(content(1), 20, 26, heard: true);
    await leave();
    final row = (await dao.getAll()).single;
    expect(row.bookAuthor, next.author);
    expect(row.heard.list, [(10, 16), (20, 26)]);
  });

  test('一直讀不到地圖就留在原書，恢復後合併先前的紀錄與等待中的句子', () async {
    trace.mark(content(1), 0, 6);
    await trace.flush();
    final failing = _FailingDao(db)..readFailures = 20;
    trace = ReadTrace(
      book: old,
      dao: failing,
      chapters: () => chapters,
      chaptersRevision: () => 1,
    )..mark(content(1), 10, 16, heard: true);
    var moved = false;
    await expectLater(
      change(() async => moved = true),
      throwsA(predicate<Object>(isSourceSwitchUnavailable)),
    );
    expect(moved, isFalse);
    expect((await dao.getAll()).single.seen.list, [(0, 6)]);
    trace.mark(content(1), 20, 26, heard: true);
    failing.readFailures = 0;
    await change(commit);
    await leave();
    final row = (await dao.getAll()).single;
    expect(row.bookAuthor, next.author);
    expect(row.heard.list, [(10, 16), (20, 26)]);
    expect(row.seen.list, [(0, 6)]);
  });

  test('舊章段落對照失敗後，不能當作換源前都已經存好', () async {
    final former = open(old, toc('c.test'))..mark(content(1), 0, 6);
    await former.flush();
    former.dispose();
    await former.flush();
    final failing = _FailingDao(db)..paragraphFailure = true;
    trace = ReadTrace(
      book: old,
      dao: failing,
      chapters: () => chapters,
      chaptersRevision: () => 1,
    )..mark(content(1), 10, 16, heard: true);
    await expectLater(
      change(commit),
      throwsA(predicate<Object>(isSourceSwitchUnavailable)),
    );
    expect((await dao.getAll()).single.bookAuthor, old.author);
    failing.paragraphFailure = false;
    await change(commit);
    await leave();
    final row = (await dao.getAll()).single;
    expect(row.bookAuthor, next.author);
    expect(row.seen.list, [(0, 6)]);
    expect(row.heard.list, [(10, 16)]);
  });

  for (final exists in [true, false]) {
    test('讀原處失敗就保留跳章與閱讀時間，恢復後才依兩分鐘規則存入（已有原處 $exists）', () async {
      if (exists) {
        place.left(const ReaderLocation(chapterIndex: 2, charOffset: 7));
        place.readFor(const Duration(seconds: 30));
        await place.flush();
      }
      final failing = _FailingDao(db)..blockReturn = true;
      place = ReaderReturnPlace(
        book: old,
        dao: failing,
        chapterAt: (i) => chapters[i],
        find: trace.find,
      );
      await place.load();
      place.left(const ReaderLocation(chapterIndex: 4, charOffset: 19));
      place.readFor(const Duration(seconds: 8));
      place.left(const ReaderLocation(chapterIndex: 3, charOffset: 10));
      place.readFor(const Duration(seconds: 12));
      await expectLater(
        change(commit),
        throwsA(predicate<Object>(isSourceSwitchUnavailable)),
      );
      final before = await dao.returnPlaceOf(old.name, old.author);
      expect(before?.charOffset, exists ? 7 : null);
      expect(before?.readMillis, exists ? 30000 : null);
      failing.blockReturn = false;
      await change(commit);
      final after = await dao.returnPlaceOf(next.name, next.author);
      expect(after?.charOffset, exists ? 7 : 19);
      expect(after?.readMillis, 12000);
    });
  }

  for (final clear in [false, true]) {
    test(clear ? '回到原處後清除失敗，換源前補清，不把已經清掉的位置搬過去' : '原處第一次沒存好，換源前補存最後一次改動', () async {
      place.left(const ReaderLocation(chapterIndex: 2, charOffset: 7));
      await place.flush();
      expect((await dao.returnPlaceOf(old.name, old.author))?.charOffset, 7);
      await db.customStatement(
        'CREATE TRIGGER blocked BEFORE ${clear ? 'DELETE' : 'INSERT'} ON return_places '
        "BEGIN SELECT RAISE(ABORT, 'blocked'); END",
      );
      if (clear) {
        place.clear();
      } else {
        place.readFor(const Duration(seconds: 10));
        place.readFor(const Duration(seconds: 3));
      }
      var moved = false;
      await expectLater(
        change(() async => moved = true),
        throwsA(predicate<Object>(isSourceSwitchUnavailable)),
      );
      expect(moved, isFalse);
      await db.customStatement('DROP TRIGGER blocked');
      await change(commit);
      await leave();
      expect(await dao.returnPlaceOf(old.name, old.author), isNull);
      final saved = await dao.returnPlaceOf(next.name, next.author);
      expect(saved?.charOffset, clear ? null : 7);
      expect(saved?.readMillis, clear ? null : 13000);
    });
  }

  test('手上的寫不進資料庫時不換源，之後寫得進去就補上', () async {
    final failing = _FailingDao(db);
    trace = ReadTrace(
      book: old,
      dao: failing,
      chapters: () => chapters,
      chaptersRevision: () => 1,
    )..mark(content(1), 0, 6);
    var moved = false;
    failing.fails = true;
    await expectLater(
      change(() async => moved = true),
      throwsA(predicate<Object>(isSourceSwitchUnavailable)),
    );
    expect(moved, isFalse);
    failing.fails = false;
    await leave();
    expect((await dao.getAll()).single.seen.list, [(0, 6)]);
  });

  test('換的途中離開閱讀頁，還沒寫的跟著搬過去', () async {
    trace.mark(content(1), 0, 6);
    final moving = change(() async {
      trace.mark(content(1), 10, 16, heard: true);
      trace.dispose();
      await commit();
    });
    await moving;
    await trace.flush();
    final row = (await dao.getAll()).single;
    expect(row.bookAuthor, '某人 著');
    expect(row.seen.list, [(0, 6)]);
    expect(row.heard.list, [(10, 16)]);
  });
}

class _FailingDao extends ChapterTraceDao {
  _FailingDao(super.db);

  bool fails = false;
  int readFailures = 0;
  bool paragraphFailure = false;
  bool blockReturn = false;

  @override
  Future<ReturnPlace?> returnPlaceOf(String name, String author) async {
    if (blockReturn) throw const FileSystemException('讀不到原處');
    return super.returnPlaceOf(name, author);
  }

  @override
  Future<List<ChapterTrace>> getByBook(String name, String author) async {
    if (readFailures > 0) {
      readFailures--;
      throw const FileSystemException('讀不到地圖');
    }
    return super.getByBook(name, author);
  }

  @override
  Future<String> paragraphsOf(ChapterTrace row) async {
    if (paragraphFailure) throw const FileSystemException('讀不到段落');
    return super.paragraphsOf(row);
  }

  @override
  Future<void> save(
    Iterable<ChapterTrace> changed, {
    Iterable<ChapterTrace> gone = const [],
  }) => fails
      ? Future.error(StateError('寫不進去'))
      : super.save(changed, gone: gone);
}

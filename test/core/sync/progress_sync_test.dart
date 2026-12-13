import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/local_book/local_book_service.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/sync/progress_sync.dart';
import 'package:night_reader/core/sync/sync_records.dart';

/// 讀目錄時先呼叫 [onTitles]：用來在背景同步比對到一半時打開這本書。
class _OpeningChapterDao extends ChapterDao {
  _OpeningChapterDao(super.db, this.onTitles);

  final void Function() onTitles;

  @override
  Future<List<String>> titlesByBook(String bookUrl) {
    onTitles();
    return super.titlesByBook(bookUrl);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late BookDao bookDao;
  late ChapterDao chapterDao;
  late Directory dir;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    bookDao = BookDao(db);
    chapterDao = ChapterDao(db);
    dir = await Directory.systemTemp.createTemp('progress_sync_txt');
  });

  tearDown(() async {
    await db.close();
    await dir.delete(recursive: true);
  });

  test('本地漫畫只取這本的章節識別，章序相同時依網址排列', () async {
    final comic = Book(bookUrl: 'a', origin: 'loc_comic', type: 2);
    await chapterDao.insertChapters([
      BookChapter(bookUrl: 'b', url: 'other'),
      BookChapter(bookUrl: 'a', url: 'z', index: 1, title: '同名'),
      BookChapter(bookUrl: 'a', url: 'a', index: 1, title: '同名'),
      BookChapter(bookUrl: 'a', url: 'b', index: 0, title: '開始'),
    ]);
    expect(await chapterDao.titlesByBook('a'), ['開始', '同名', '同名']);
    expect(await ProgressSync.chapterIdsOf(comic, chapterDao), ['b', 'a', 'z']);
    expect(
      await ProgressSync.chapterIdsOf(Book(bookUrl: 'a'), chapterDao),
      isNull,
    );
  });

  test('the chapter number counts only for a title that appears more than '
      'once in the TOC', () async {
    const toc = ['第一卷', '第一章', '第二卷', '第一章', '尾聲'];
    await chapterDao.insertChapters([
      for (final (i, title) in toc.indexed)
        BookChapter(url: 'c$i', title: title, bookUrl: 'u', index: i),
    ]);
    Book at(int i) {
      return Book(bookUrl: 'u', chapterIndex: i, durChapterTitle: toc[i]);
    }

    Future<String> on(int i) async {
      final record = await ProgressSync.recordOn(at(i), chapterDao);
      return ProgressSync.fingerprintOf(record);
    }

    expect(await on(1), isNot(await on(3)));
    // 章名不重複的照舊：和沒讀目錄時（舊版）的指紋一樣。
    expect(
      await on(4),
      ProgressSync.fingerprintOf(ProgressSync.recordOf(at(4))),
    );
  });

  test('a book opened while the cloud progress is being compared is left '
      'to the reader', () async {
    final book = Book(
      bookUrl: 'http://book.test',
      origin: 'http://source.test',
      name: '夜航',
      author: '某人',
      isInBookshelf: true,
      chapterIndex: 1,
      charOffset: 10,
    );
    await bookDao.upsert(book);
    await chapterDao.insertChapters([
      for (var i = 0; i < 4; i++)
        BookChapter(url: 'c$i', title: '第$i章', bookUrl: book.bookUrl, index: i),
    ]);
    final key = ProgressSync.keyOf(book);
    // 開始套用時還沒開，讀目錄比位置的途中讀者打開了這本書。
    var open = false;
    final progress = ProgressSync(
      bookDao: bookDao,
      chapterDao: _OpeningChapterDao(db, () => open = true),
      isOpen: (opened) => open && opened == key,
    );
    final theirs = SyncRecord(
      time: 9,
      data: const {'chapterIndex': 3, 'charOffset': 50, 'chapterTitle': '第3章'},
    );

    expect(await progress.apply({key: theirs}), isEmpty);
    final kept = (await bookDao.getByUrl(book.bookUrl))!;
    expect((kept.chapterIndex, kept.charOffset), (1, 10), reason: '不在閱讀器底下改');
  });

  String body(String marker) => '　　$marker${'正文內容。' * 60}\n';
  final text = '第１章 開始\n${body('甲')}第２章 中間\n${body('乙')}第３章 結尾\n${body('丙')}';

  // 舊版分章規則切的 TXT（整本一章）：另一台的進度照新目錄記「第３章」，
  // 照這台的舊目錄套用會落到別章。
  test('cloud progress is not applied in the background to a TXT that still '
      'has the old contents, and is not recorded as synced', () async {
    final file = File('${dir.path}/全形.txt');
    await file.writeAsString(text);
    final book = Book(
      bookUrl: 'local://${file.path}',
      origin: 'local',
      name: '全形',
      author: '本地',
      isInBookshelf: true,
      charset: 'UTF-8',
      fileFingerprint: 'print',
      charOffset: 10,
    );
    await bookDao.upsert(book);
    await chapterDao.insertChapters([
      BookChapter(
        url: '${book.bookUrl}#0',
        title: '正文',
        bookUrl: book.bookUrl,
        index: 0,
        start: 0,
        end: await file.length(),
      ),
    ]);
    final theirs = SyncRecord(
      time: 9,
      data: const {
        'chapterIndex': 2,
        'charOffset': 50,
        'chapterTitle': '第３章 結尾',
      },
    );
    final progress = ProgressSync(bookDao: bookDao, chapterDao: chapterDao);
    final key = ProgressSync.keyOf(book);

    expect(await progress.apply({key: theirs}), isEmpty);
    final kept = (await bookDao.getByUrl(book.bookUrl))!;
    expect(kept.chapterIndex, 0);
    expect(kept.charOffset, 10);

    // 開書重新分章之後，下一輪同步照新目錄套上。
    await LocalBookService().ensureTxtChapters(
      kept,
      bookDao: bookDao,
      chapterDao: chapterDao,
    );
    final applied = await progress.apply({key: theirs});
    expect(applied.keys, [key]);
    final moved = (await bookDao.getByUrl(book.bookUrl))!;
    expect(moved.chapterIndex, 2);
    expect(moved.charOffset, 50);
  });
}

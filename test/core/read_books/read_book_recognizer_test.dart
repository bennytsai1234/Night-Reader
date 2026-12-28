import 'package:drift/native.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/read_record_dao.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/reading/read_record.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/read_books/opening_print.dart';
import 'package:night_reader/core/read_books/read_book_recognizer.dart';
import 'package:night_reader/core/storage/book_storage_service.dart';

import '../../support/chinese_dictionary.dart';
import '../../support/novel_text.dart';
import '../../support/temp_roots.dart';

/// 改了書名的書：讀過才留指紋、書刪掉後還在、書名不同才認、按過「知道了」
/// 不再提（ADR 0103）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});
  late AppDatabase db;

  setUpAll(loadChineseDictionary);
  setUp(() async {
    await getIt.reset();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    registerDatabase(db);
  });
  tearDown(() async {
    await db.close();
    await getIt.reset();
  });

  /// 書架上的一本書，正文照 [story] 編，已經存在手機裡。
  Future<(Book, List<BookChapter>)> addBook(
    String name, {
    required int story,
    String author = '佚名',
    BookSourceKind kind = BookSourceKind.novel,
    int chapterIndex = 0,
    int lastRead = 0,
    int stored = 5,
    String edition = '',
  }) async {
    final url = 'https://$name.test/$author/$edition';
    final book = Book(
      bookUrl: url,
      origin: 'https://$name.test',
      name: name,
      author: author,
      type: kind.bookType,
      chapterIndex: chapterIndex,
      durChapterTime: lastRead,
      isInBookshelf: true,
    );
    final chapters = [
      for (var i = 0; i < 6; i++)
        BookChapter(url: '$url$i', title: '第$i章', bookUrl: url, index: i),
    ];
    await db.bookDao.upsert(book);
    await db.chapterDao.insertChapters(chapters);
    for (final chapter in chapters.take(stored)) {
      await db.readerChapterContentDao.saveContent(
        contentKey: ReaderChapterContentDao.contentKey(
          origin: book.origin,
          bookUrl: url,
          chapterUrl: chapter.url,
        ),
        origin: book.origin,
        bookUrl: url,
        chapterUrl: chapter.url,
        chapterIndex: chapter.index,
        content: novelText(story * 100 + chapter.index),
        updatedAt: 1,
      );
    }
    return (book, chapters);
  }

  /// 打開 [opened]，停在第 [at] 章、開了 [minutes] 分鐘時比對。
  Future<OpeningCheck> open(
    (Book, List<BookChapter>) opened, {
    int at = 0,
    int minutes = 0,
    int lastRead = 0,
  }) => checkOpening(
    novelOpeningOf(opened.$1, opened.$2, chapterIndex: at, lastRead: lastRead)!,
    Duration(minutes: minutes),
  );

  test('換了書名的同一本認得出，寫出當時的書名', () async {
    await open(await addBook('舊名', story: 1), at: 2, minutes: 5);
    final renamed = await addBook('新名', story: 1, author: '別的筆名');
    expect((await open(renamed)).readAs, '舊名');
    // 沒按「知道了」，下次開書照樣提醒。
    expect((await open(renamed)).readAs, '舊名');

    await db.readBookPrintDao.acknowledge('新名', '別的筆名');
    expect((await open(renamed)).readAs, isNull);
    // 只按過「知道了」、還沒讀的書不留指紋。
    final own = await db.readBookPrintDao.get('新名', '別的筆名');
    expect(own!.print, isEmpty);
  });

  test('不同的書、書名一樣的書不提醒', () async {
    await open(await addBook('舊名', story: 1), at: 2, minutes: 5);
    expect((await open(await addBook('另一本', story: 2))).readAs, isNull);
    for (final name in ['舊名（精校版）', '旧名', '《舊名》']) {
      final same = await addBook(name, story: 1, author: '佚名 著');
      expect((await open(same)).readAs, isNull, reason: name);
    }
  });

  test('兩個書名都讀過時，只在後讀的那本提醒', () async {
    final first = await addBook('先讀的', story: 1);
    final second = await addBook('後讀的', story: 1);
    await open(first, at: 3, lastRead: 1000, minutes: 5);
    await open(second, at: 3, lastRead: 2000, minutes: 5);
    expect((await open(first)).readAs, isNull);
    expect((await open(second)).readAs, '先讀的');
  });

  test('只看第一章、或只跳進去看一眼的不留指紋', () async {
    final book = await addBook('沒讀', story: 1);
    await open(book, minutes: 30);
    await open(book, at: 4);
    expect(await db.readBookPrintDao.getAll(), isEmpty);

    // 以前累計讀過的時間也算。
    await getIt<ReadRecordDao>().upsert(
      ReadRecord(bookName: '沒讀', readTime: 90),
    );
    final check = await open(book, at: 4);
    expect(await db.readBookPrintDao.getAll(), hasLength(1));
    expect(check.settled, isFalse, reason: '第六章還沒存，之後再補');
  });

  test('漫畫與有聲書不比', () async {
    for (final kind in [BookSourceKind.comic, BookSourceKind.audio]) {
      final (book, chapters) = await addBook(kind.name, story: 1, kind: kind);
      expect(
        novelOpeningOf(book, chapters, chapterIndex: 3, lastRead: 1),
        isNull,
      );
    }
  });

  test('才存一章時先不比，等下一章', () async {
    await open(await addBook('舊名', story: 1), at: 2, minutes: 5);
    final renamed = await addBook('新名', story: 1, stored: 1);
    final check = await open(renamed);
    expect(check.readAs, isNull);
    expect(check.compared, isFalse);
  });

  test('清除下載、移出書架之後指紋還在，照樣認得出', () async {
    await useTempRoots();
    final old = await addBook('舊名', story: 1);
    await open(old, at: 2, minutes: 5);
    final storage = BookStorageService();
    await storage.clearDownloads(old.$1);
    // 正文沒了再打開也不會蓋掉。
    await open(old, at: 2, minutes: 5);
    expect(await storage.discardBook(old.$1), isTrue);
    expect(await db.bookDao.getAll(), isEmpty);
    final kept = await db.readBookPrintDao.get('舊名', '佚名');
    expect(OpeningPrint.fromBytes(kept!.print).isComparable, isTrue);
    expect((await open(await addBook('新名', story: 1))).readAs, '舊名');
  });

  test('讀者自己改書名、另一台改名同步過來，都不當成另一本', () async {
    final (book, chapters) = await addBook('原名', story: 1);
    await open((book, chapters), at: 2, minutes: 5);

    final edited = book.copyWith(name: '改過', author: '新作者');
    expect(await db.bookDao.upsertEditedBookInfo(book, edited), isTrue);
    expect((await open((edited, chapters))).readAs, isNull);

    await db.bookDao.renameBook(book.bookUrl, name: '再改', author: '新作者');
    final synced = (await db.bookDao.getByUrl(book.bookUrl))!;
    expect((await open((synced, chapters))).readAs, isNull);
    expect((await db.readBookPrintDao.getAll()).single.bookName, '再改');
  });

  test('升級前讀過、還在書架上的書補記，沒讀過的不記', () async {
    await addBook('讀過', story: 1, chapterIndex: 3, lastRead: 500);
    await addBook('沒翻開', story: 2);
    await addBook('只看第一章', story: 3, lastRead: 500);
    await addBook('看一眼', story: 4, chapterIndex: 3, lastRead: 500);
    for (final name in ['讀過', '只看第一章']) {
      await getIt<ReadRecordDao>().upsert(
        ReadRecord(bookName: name, readTime: 600),
      );
    }
    await recordShelfOpenings();
    final entry = (await db.readBookPrintDao.getAll()).single;
    expect(entry.bookName, '讀過');
    expect(entry.readAt, 500);
    expect(entry.print.length, lessThanOrEqualTo(2048));
    // 再補一次不重複。
    await recordShelfOpenings();
    expect(await db.readBookPrintDao.getAll(), hasLength(1));
  });

  test('清除閱讀紀錄也清除指紋和已按過的提醒', () async {
    await open(await addBook('讀過', story: 1), at: 2, minutes: 5);
    await db.readBookPrintDao.acknowledge('剛打開', '');
    await db.readRecordDao.clearAll();
    expect(await db.readBookPrintDao.getAll(), isEmpty);
  });

  test('同名不同作者或沒寫作者，不能借另一本的閱讀時間留下指紋', () async {
    await addBook('同名', story: 1, author: '甲', chapterIndex: 2, lastRead: 100);
    await db.readRecordDao.upsert(ReadRecord(bookName: '同名', readTime: 180));
    for (final author in ['乙', '']) {
      final other = await addBook(
        '同名',
        story: 2,
        author: author,
        chapterIndex: 2,
        lastRead: 200,
      );
      await open(other, at: 2);
      await recordShelfOpenings();
      expect(await db.readBookPrintDao.get('同名', author), isNull);
      expect((await open(other, at: 2, minutes: 2)).readAs, isNull);
      expect((await db.readBookPrintDao.get('同名', author))!.print, isNotEmpty);
    }
  });

  test('同名、作者都空白，但新書正文不一樣，不能拿舊指紋冒充', () async {
    await open(
      await addBook('第一本', story: 1),
      at: 2,
      lastRead: 100,
      minutes: 2,
    );
    final old = await addBook('無作者', story: 1, author: '');
    await open(old, at: 2, lastRead: 200, minutes: 2);
    final another = await addBook(
      '無作者',
      story: 2,
      author: '',
      stored: 2,
      edition: '2/',
    );
    expect((await open(another)).readAs, isNull);
  });

  test('改名後才收到舊畫面的比對工作，不把紀錄搬回舊書名或提醒自己', () async {
    final old = await addBook('舊書名', story: 1);
    await open(old, at: 2, lastRead: 100, minutes: 3);
    await db.bookDao.renameBook(old.$1.bookUrl, name: '新書名', author: '佚名');
    expect((await open(old, at: 2, minutes: 3)).readAs, isNull);
    expect((await db.readBookPrintDao.getAll()).single.bookName, '新書名');
  });

  test('兩筆改成同一書名時，保留先讀時間與按過知道了的紀錄', () async {
    final first = await addBook('甲', story: 1);
    final second = await addBook('乙', story: 1);
    await open(first, at: 3, lastRead: 100, minutes: 5);
    await open(second, at: 3, lastRead: 200, minutes: 5);
    await db.readBookPrintDao.acknowledge('乙', '佚名');
    await db.bookDao.renameBook(first.$1.bookUrl, name: '乙', author: '佚名');
    final merged = (await db.readBookPrintDao.getAll()).single;
    expect(merged.readAt, 100);
    expect(merged.acknowledged, isTrue);
    expect((await open(second)).readAs, isNull);
  });

  test('補記中斷再開，只處理尚未記下的書', () async {
    for (final i in [1, 2]) {
      await addBook('書$i', story: i, chapterIndex: 2, lastRead: i);
      await db.readRecordDao.upsert(ReadRecord(bookName: '書$i', readTime: 120));
    }
    var count = 0;
    await recordShelfOpenings(canContinue: () async => ++count == 1);
    expect((await db.readBookPrintDao.getAll()).single.bookName, '書2');
    count = 0;
    await recordShelfOpenings(canContinue: () async => ++count == 1);
    expect(count, 1);
    expect(await db.readBookPrintDao.getAll(), hasLength(2));
  });
}

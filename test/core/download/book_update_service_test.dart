import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/download/book_update_service.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/waiting_book_source_dao.dart';
import '../../test_helper.dart';

/// 檢查途中書被移出書架或換了書源：查到的沒有寫入，結果要說是略過，不能
/// 和「查完沒有新章節」一樣。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const sourceUrl = 'https://source.example';
  // 詳情與目錄在同一頁，放在 infoHtml 裡就不必連網。
  const detailHtml = '''
<html><body>
  <h1>書名</h1>
  <div class="list"><a href="/c/1.html">第一章</a></div>
</body></html>
''';

  late AppDatabase db;
  late BookDao bookDao;
  late BookUpdateService service;
  late WaitingBookSourceDao sources;

  setUp(() async {
    await GetIt.instance.reset();
    setupTestDI();
    SharedPreferences.setMockInitialValues(<String, Object>{});
    db = AppDatabase.forTesting(NativeDatabase.memory());
    bookDao = BookDao(db);
    GetIt.instance
      ..registerSingleton<SharedPreferences>(
        await SharedPreferences.getInstance(),
      )
      ..registerSingleton<BookDao>(bookDao)
      ..registerSingleton<BookSourceDao>(BookSourceDao(db))
      ..registerSingleton<ChapterDao>(ChapterDao(db));
    await BookSourceDao(db).upsert(
      BookSource.fromJson({
        'bookSourceName': '測試',
        'bookSourceUrl': sourceUrl,
        'ruleBookInfo': {'name': 'tag.h1@text'},
        'ruleToc': {
          'chapterList': 'class.list@a',
          'chapterName': 'a@text',
          'chapterUrl': 'a@href',
        },
      }),
    );
    service = BookUpdateService(
      keepDownloaded: (_, {hasNewChapters = false}) async {},
      bookDao: bookDao,
    );
    sources = WaitingBookSourceDao.install(db);
  });

  tearDown(() async {
    await db.close();
  });

  Book shelfBook() => Book(
    bookUrl: '$sourceUrl/book/1',
    origin: sourceUrl,
    name: '書名',
    author: '作者',
    isInBookshelf: true,
  )..infoHtml = detailHtml;

  /// 檢查抓到一半時跑 [meanwhile]，傳回檢查結果。
  Future<BookUpdateCheckResult> checkWhile(
    Book book,
    Future<void> Function() meanwhile,
  ) async {
    await bookDao.upsert(book);
    final run = service.check(book);
    await sources.began.future;
    await meanwhile();
    sources.finish.complete();
    return run;
  }

  void expectSkipped(BookUpdateCheckResult result) {
    expect(result.skipped, isTrue);
    expect(result.failed, isFalse);
    expect(result.hasUpdate, isFalse);
  }

  test('途中移出書架是略過', () async {
    final book = shelfBook();
    expectSkipped(
      await checkWhile(book, () => bookDao.deleteByUrl(book.bookUrl)),
    );
    expect(await bookDao.getByUrl(book.bookUrl), isNull);
  });

  test('途中換了書源是略過', () async {
    final book = shelfBook();
    expectSkipped(
      await checkWhile(
        book,
        () => bookDao.upsert(book.copyWith(origin: 'https://other.example')),
      ),
    );
    final saved = (await bookDao.getByUrl(book.bookUrl))!;
    expect(saved.origin, 'https://other.example');
    expect(saved.lastCheckTime, 0);
  });

  test('照常查完沒有新章節不是略過', () async {
    final result = await checkWhile(shelfBook(), () async {});
    expect(result.skipped, isFalse);
    expect(result.failed, isFalse);
    expect(result.newChapterCount, 0);
  });
}

import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/engine/web_book/web_book_service.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/source/book_source.dart';

import '../../../test_helper.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setupTestDI();

  test('背景更新目錄沿用字數時，閱讀進度可以同時寫入', () async {
    final directory = await Directory.systemTemp.createTemp('nr-toc-progress-');
    addTearDown(() => directory.delete(recursive: true));
    final previousWarningSetting =
        driftRuntimeOptions.dontWarnAboutMultipleDatabases;
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    addTearDown(() {
      driftRuntimeOptions.dontWarnAboutMultipleDatabases =
          previousWarningSetting;
    });
    final file = File('${directory.path}/books.db');
    NativeDatabase open() => NativeDatabase(
      file,
      setup: (db) {
        db.execute('PRAGMA journal_mode = WAL');
        db.execute('PRAGMA busy_timeout = 0');
      },
    );

    final writer = AppDatabase.forTesting(open());
    addTearDown(writer.close);
    final gate = _PauseChapterRead();
    final reader = AppDatabase.forTesting(open().interceptWith(gate));
    addTearDown(reader.close);
    getIt.registerSingleton<ChapterDao>(ChapterDao(reader));
    addTearDown(() => getIt.unregister<ChapterDao>());

    const site = 'https://novels.test';
    const bookUrl = '$site/book/1';
    final book = Book(bookUrl: bookUrl, tocUrl: bookUrl, origin: site)
      ..tocHtml = '''
        <ul>
          <li><a href="/new/1">開端</a></li>
          <li><a href="/new/2">相遇</a></li>
        </ul>
        ''';
    final source = BookSource.fromJson({
      'bookSourceName': '測試',
      'bookSourceUrl': site,
      'ruleToc': {
        'chapterList': 'tag.li',
        'chapterName': 'tag.a@text',
        'chapterUrl': 'tag.a@href',
      },
    });
    final bookDao = BookDao(writer);
    await bookDao.upsert(book);
    await ChapterDao(writer).insertChapters([
      BookChapter(url: 'a', bookUrl: bookUrl, title: '開端', wordCount: '10'),
      BookChapter(url: 'z', bookUrl: bookUrl, title: '開端', wordCount: '120'),
      BookChapter(
        url: 'b',
        bookUrl: bookUrl,
        title: '相遇',
        index: 1,
        wordCount: '',
      ),
      BookChapter(
        url: 'a',
        bookUrl: '$site/other',
        title: '開端',
        wordCount: '999',
      ),
    ]);
    await reader.customSelect('SELECT 1').get();

    final refreshing = WebBook.getChapterListAwait(source, book);
    late List<BookChapter> chapters;
    try {
      await gate.received.future.timeout(const Duration(seconds: 5));
      await bookDao.updateProgress(bookUrl, 1, '相遇', 36);
    } finally {
      gate.resume.complete();
      chapters = await refreshing;
    }

    expect((await bookDao.getByUrl(bookUrl))?.charOffset, 36);
    expect(chapters.map((chapter) => chapter.wordCount), ['120', null]);
  });
}

class _PauseChapterRead extends QueryInterceptor {
  final received = Completer<void>();
  final resume = Completer<void>();

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    final rows = await executor.runSelect(statement, args);
    if (!received.isCompleted && statement.contains('FROM "chapters"')) {
      received.complete();
      await resume.future;
    }
    return rows;
  }
}

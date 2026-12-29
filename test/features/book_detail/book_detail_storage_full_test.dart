import 'dart:async';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source/book_source_service.dart';
import 'package:night_reader/features/book_detail/book_detail_provider.dart';

import '../../support/book_detail_fakes.dart';

const _origin = 'https://s.test';
final _intro = '很長的簡介' * 4000;

class _Site extends BookSourceService {
  @override
  Future<Book> getBookInfo(
    BookSource source,
    Book book, {
    CancelToken? cancelToken,
  }) async => book
    ..intro = '詳情頁的$_intro'
    ..latestChapterTitle = '第3章';

  @override
  Future<List<BookChapter>> getChapterList(
    BookSource source,
    Book book, {
    int? chapterLimit,
    int? pageConcurrency,
    CancelToken? cancelToken,
    bool requireComplete = false,
  }) async => numberedChapters(book.bookUrl, 3);
}

/// 資料庫壞在別的地方：不是空間不足。
class _BrokenBooks extends BookDao {
  _BrokenBooks(super.db, this.error);

  final Object error;

  @override
  Future<void> upsert(Book book) async => throw error;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late List<String> logged;

  setUp(() async {
    logged = [];
    AppLog.delegate = (message, error, stackTrace, isError) =>
        logged.add('$message $error');
    db = AppDatabase.forTesting(NativeDatabase.memory());
    await db.bookSourceDao.upsert(
      BookSource(bookSourceUrl: _origin, bookSourceName: '書源'),
    );
  });

  tearDown(() async {
    await pumpEventQueue();
    AppLog.delegate = null;
    await db.close();
  });

  Future<BookDetailProvider> open({BookDao? books}) async {
    final provider = BookDetailProvider(
      AggregatedSearchBook(
        book: SearchBook(
          bookUrl: '$_origin/book',
          name: '夜雨',
          author: '作者',
          intro: _intro,
          origin: _origin,
        ),
        sources: const [],
      ),
      entrance: Future<void>.value(),
      bookDao: books ?? db.bookDao,
      chapterDao: db.chapterDao,
      sourceDao: db.bookSourceDao,
      chapterContentDao: db.readerChapterContentDao,
      service: _Site(),
      downloadService: IdleDownloads(),
    );
    addTearDown(provider.dispose);
    final loaded = Completer<void>();
    void listen() {
      if (!provider.isLoading && !loaded.isCompleted) loaded.complete();
    }

    provider.addListener(listen);
    await loaded.future.timeout(const Duration(seconds: 5));
    await pumpEventQueue();
    return provider;
  }

  Future<void> limitPages(Object pages) =>
      db.customSelect('PRAGMA max_page_count = $pages').get();

  test('空間滿時從搜尋結果點新書，看得到詳情與目錄；加入書架明說失敗，'
      '清出空間後加得進去', () async {
    final pages = (await db.customSelect('PRAGMA page_count').getSingle())
        .data
        .values
        .single!;
    await limitPages(pages);

    final detail = await open();
    expect(detail.worldState, BookDetailWorldState.ready);
    expect(detail.totalChapterCount, 3);
    expect(detail.book.intro, startsWith('詳情頁的'));
    expect(await db.bookDao.getByUrl('$_origin/book'), isNull);

    final refused = await detail.setInBookshelf(true);
    expect(refused.success, isFalse);
    expect(refused.message, contains('空間不足'));
    expect(detail.isInBookshelf, isFalse);
    expect(await db.bookDao.getInBookshelf(), isEmpty);
    expect(await db.chapterDao.getByBook('$_origin/book'), isEmpty);

    await limitPages(100000);
    final joined = await detail.setInBookshelf(true);
    expect(joined.success, isTrue);
    final stored = (await db.bookDao.getInBookshelf()).single;
    expect(stored.intro, startsWith('詳情頁的'));
    expect(await db.chapterDao.getByBook(stored.bookUrl), hasLength(3));
    expect(logged.join('\n'), isNot(contains('很長的簡介')));
  });

  test('新書暫存遇到一般磁碟寫入錯誤時回報載入失敗，日誌不含書籍資料', () async {
    final error = SqliteException(
      extendedResultCode: 778,
      message: 'disk I/O error',
      causingStatement: 'INSERT INTO books VALUES (?)',
      parametersToStatement: [_intro],
    );
    final detail = await open(books: _BrokenBooks(db, error));
    expect(detail.worldState, BookDetailWorldState.unavailable);
    expect(detail.loadErrorMessage, '書籍詳情載入失敗，請重試');
    expect(await db.bookDao.getByUrl('$_origin/book'), isNull);
    final log = logged.join('\n');
    expect(log, contains('SqliteException(778)'));
    expect(log, isNot(contains('INSERT')));
    expect(log, isNot(contains('很長的簡介')));
  });

  test('不是空間的問題照樣是載入失敗', () async {
    final detail = await open(books: _BrokenBooks(db, StateError('資料不對')));
    expect(detail.worldState, BookDetailWorldState.unavailable);
  });
}

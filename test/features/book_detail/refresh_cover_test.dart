import 'dart:async';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source/book_source_service.dart';
import 'package:night_reader/core/taxonomy/book_metadata_service.dart';
import 'package:night_reader/core/taxonomy/book_taxonomy.dart';
import 'package:night_reader/features/book_detail/book_detail_provider.dart';

const origin = 'https://source.example';
const bookUrl = 'https://source.example/book/1';

class _Source extends BookSourceService {
  @override
  Future<Book> getBookInfo(
    BookSource source,
    Book book, {
    CancelToken? cancelToken,
  }) async => book;

  @override
  Future<List<BookChapter>> getChapterList(
    BookSource source,
    Book book, {
    int? chapterLimit,
    int? pageConcurrency,
    CancelToken? cancelToken,
    bool requireComplete = false,
  }) async => const [];
}

class _FakeMetadataService extends BookMetadataService {
  _FakeMetadataService(this.result, this.gate)
    : super(taxonomyLoader: () async => BookTaxonomy.empty());

  final CoverRefreshResult result;
  final Completer<void> gate;
  int calls = 0;

  @override
  Future<CoverRefreshResult> refreshCover(Book book) async {
    calls++;
    await gate.future;
    return result;
  }
}

void main() {
  late AppDatabase db;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    await db.bookSourceDao.upsert(
      BookSource(bookSourceUrl: origin, bookSourceName: '書源'),
    );
  });
  tearDown(() => db.close());

  test(
    'manual refresh cover updates the book and reports busy state',
    () async {
      final gate = Completer<void>();
      final metadata = _FakeMetadataService(
        const CoverRefreshResult(
          success: true,
          message: '封面已更新',
          coverUrl: 'https://cdn.example/new.jpg',
          coverLocalPath: '/tmp/new-cover.jpg',
        ),
        gate,
      );
      final provider = BookDetailProvider(
        AggregatedSearchBook(
          book: Book(
            bookUrl: bookUrl,
            origin: origin,
            originName: '書源',
            name: '測試書',
            author: '作者',
          ),
          sources: [],
        ),
        entrance: Future<void>.value(),
        bookDao: db.bookDao,
        chapterDao: db.chapterDao,
        sourceDao: db.bookSourceDao,
        chapterContentDao: db.readerChapterContentDao,
        service: _Source(),
        metadataService: metadata,
      );
      addTearDown(provider.dispose);
      final deadline = DateTime.now().add(const Duration(seconds: 2));
      while (!provider.hasReadyWorld) {
        if (DateTime.now().isAfter(deadline)) fail('詳情頁沒載入完');
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }

      final first = provider.refreshCover();
      expect(provider.isRunning(BookDetailAction.refreshCover), isTrue);
      final busy = await provider.refreshCover();
      expect(busy.success, isFalse);
      expect(busy.message, '正在刷新封面');

      gate.complete();
      final result = await first;
      expect(result.success, isTrue);
      expect(result.message, '封面已更新');
      expect(metadata.calls, 1);
      expect(provider.book.coverUrl, 'https://cdn.example/new.jpg');
      expect(provider.book.coverLocalPath, '/tmp/new-cover.jpg');
      expect(provider.isRunning(BookDetailAction.refreshCover), isFalse);
    },
  );
}

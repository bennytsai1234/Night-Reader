import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/download/download_service.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source/book_source_service.dart';
import 'package:night_reader/features/book_detail/book_detail_provider.dart';

/// 搜尋結果直接是詳情頁時（書源把這一頁交給詳情用，同 Legado 的
/// `SearchBook.infoHtml`），點進詳情不重抓：這頁帶著搜尋時那一頁去解析，
/// 資料庫已經有同一本書的舊列時也一樣。
void main() {
  late AppDatabase db;
  late _RecordingSource service;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    service = _RecordingSource();
  });
  tearDown(() => db.close());

  const origin = 'https://source.example';
  const bookUrl = 'https://source.example/book/1';
  const infoHtml = '<html><body><h1>搜尋結果就是詳情頁</h1></body></html>';
  const tocHtml = '<html><body><a href="/c/1">第一章</a></body></html>';
  const variable = '{"fromSearch":"1"}';

  SearchBook searchResult() => SearchBook(
    bookUrl: bookUrl,
    name: '測試書',
    author: '作者',
    origin: origin,
    originName: '書源',
    infoHtml: infoHtml,
    tocHtml: tocHtml,
    variable: variable,
  );

  Future<BookDetailProvider> open() async {
    await db.bookSourceDao.upsert(
      BookSource(bookSourceUrl: origin, bookSourceName: '書源'),
    );
    final provider = BookDetailProvider(
      AggregatedSearchBook(book: searchResult(), sources: []),
      entrance: Future<void>.value(),
      bookDao: db.bookDao,
      chapterDao: db.chapterDao,
      sourceDao: db.bookSourceDao,
      chapterContentDao: db.readerChapterContentDao,
      service: service,
      downloadService: _Downloads(),
    );
    addTearDown(provider.dispose);
    final deadline = DateTime.now().add(const Duration(seconds: 2));
    while (!provider.hasReadyWorld) {
      if (DateTime.now().isAfter(deadline)) fail('等不到詳情載入完成');
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    return provider;
  }

  test('第一次打開詳情，帶進搜尋時那一頁', () async {
    final provider = await open();

    final fetched = service.infoBooks.single;
    expect(fetched.infoHtml, infoHtml);
    expect(fetched.tocHtml, tocHtml);
    expect(fetched.variable, variable);
    expect(provider.book.name, '測試書');
  });

  test('資料庫已經有同一本書時，再打開照樣帶著搜尋時那一頁', () async {
    await db.bookDao.upsert(
      Book(
        bookUrl: bookUrl,
        origin: origin,
        originName: '書源',
        name: '測試書',
        author: '作者',
      ),
    );

    await open();

    final fetched = service.infoBooks.single;
    expect(fetched.infoHtml, infoHtml);
    expect(fetched.tocHtml, tocHtml);
    expect(fetched.variable, variable);
  });

  test('資料庫裡同一個網址是別的書源的書時，不帶這次搜尋的那一頁', () async {
    const other = 'https://other.example';
    await db.bookSourceDao.upsert(
      BookSource(bookSourceUrl: other, bookSourceName: '別的書源'),
    );
    await db.bookDao.upsert(
      Book(
        bookUrl: bookUrl,
        origin: other,
        originName: '別的書源',
        name: '測試書',
        author: '作者',
      ),
    );

    await open();

    final fetched = service.infoBooks.single;
    expect(fetched.origin, other);
    expect(fetched.infoHtml, isNull);
    expect(fetched.tocHtml, isNull);
    expect(fetched.variable, isNull);
  });
}

/// 記下詳情向書源要的是哪一本（帶著哪一頁），目錄照給三章。
class _RecordingSource extends BookSourceService {
  final List<Book> infoBooks = [];

  @override
  Future<Book> getBookInfo(
    BookSource source,
    Book book, {
    CancelToken? cancelToken,
  }) async {
    infoBooks.add(book);
    return book;
  }

  @override
  Future<List<BookChapter>> getChapterList(
    BookSource source,
    Book book, {
    int? chapterLimit,
    int? pageConcurrency,
    CancelToken? cancelToken,
    bool requireComplete = false,
  }) async => [
    for (var i = 0; i < 3; i++)
      BookChapter(
        url: '${book.bookUrl}/c$i',
        title: '第${i + 1}章',
        bookUrl: book.bookUrl,
        index: i,
      ),
  ];
}

/// 加入書架時排的整本下載：這裡不下載。
class _Downloads implements DownloadService {
  @override
  Future<void> keepShelfBookDownloaded(
    String bookUrl, {
    bool hasNewChapters = false,
  }) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

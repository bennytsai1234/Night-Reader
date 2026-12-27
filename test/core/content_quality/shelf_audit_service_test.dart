import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/content_quality/book_preflight_service.dart';
import 'package:night_reader/core/content_quality/shelf_audit_report.dart';
import 'package:night_reader/core/content_quality/shelf_audit_service.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source/book_source_service.dart';

class _FakeBookDao extends Fake implements BookDao {
  _FakeBookDao(this.shelfBooks);
  final List<Book> shelfBooks;
  final List<Book> written = [];

  @override
  Future<List<Book>> getInBookshelf() async => shelfBooks;

  @override
  Future<void> writeFields(Book book, BooksCompanion fields) async {
    written.add(
      book.copyWith(
        name: fields.name.present ? fields.name.value : null,
        coverUrl: fields.coverUrl.present ? fields.coverUrl.value : null,
        intro: fields.intro.present ? fields.intro.value : null,
        wordCountInt: fields.wordCountInt.present
            ? fields.wordCountInt.value
            : null,
      ),
    );
  }
}

class _FakeSourceService extends BookSourceService {
  _FakeSourceService(this.details, this.contents);
  final Map<String, Book> details;
  final Map<String, String> contents;

  @override
  Future<Book> getBookInfo(
    BookSource source,
    Book book, {
    CancelToken? cancelToken,
  }) async => details[source.bookSourceUrl] ?? book.copyWith();

  @override
  Future<List<BookChapter>> getChapterList(
    BookSource source,
    Book book, {
    int? chapterLimit,
    int? pageConcurrency,
    CancelToken? cancelToken,
    bool requireComplete = false,
  }) async => [
    BookChapter(url: '/c1', title: '第一章', bookUrl: book.bookUrl, index: 0),
  ];

  @override
  Future<String> getContent(
    BookSource source,
    Book book,
    BookChapter chapter, {
    String? nextChapterUrl,
    int? pageConcurrency,
    CancelToken? cancelToken,
  }) async =>
      contents[source.bookSourceUrl] ??
      '這是一段可以正常閱讀的小說正文內容，長度足夠通過第一章檢查，'
          '主角今天出發去冒險，遇見了許多有趣的事情，故事就這樣開始了。';
}

Book _book(
  String url, {
  String name = '正常書名',
  String origin = 's1',
  String? coverUrl,
  String? intro,
}) => Book(
  bookUrl: url,
  tocUrl: url,
  origin: origin,
  originName: origin,
  name: name,
  author: '作者',
  coverUrl: coverUrl,
  intro: intro,
  shelfStatus: intro == null ? null : '連載',
);

void main() {
  late BookSource source;
  late _FakeSourceService sourceService;
  late _FakeBookDao bookDao;
  late MemoryShelfAuditStore store;
  late ShelfAuditService service;

  setUp(() {
    source = BookSource(bookSourceUrl: 's1', bookSourceName: '來源一');
    sourceService = _FakeSourceService(
      {'s1': _book('https://s1.test/book/1')},
      {'s1': ''},
    );
    bookDao = _FakeBookDao([]);
    store = MemoryShelfAuditStore();
    service = ShelfAuditService(
      bookDao: bookDao,
      sourceByUrl: (origin) async => origin == 's1' ? source : null,
      enabledSources: () async => [source],
      preflight: BookPreflightService(
        service: sourceService,
        sourceByUrl: (origin) async => origin == 's1' ? source : null,
        enabledSources: () async => [source],
      ),
      store: store,
      now: () => DateTime(2026, 12, 28),
    );
  });

  test('reports title, metadata, cover and source problems', () async {
    bookDao.shelfBooks.addAll([
      _book('https://s1.test/book/bad', name: '全文检索 关键字：原来我是仙道天骄'),
      _book('https://gone.test/book/1', origin: 'gone'),
    ]);
    // 讓 s1 的第一章正文可用。
    sourceService.contents['s1'] =
        '這是一段可以正常閱讀的小說正文內容，長度足夠通過第一章檢查，'
        '主角今天出發去冒險，遇見了許多有趣的事情，故事就這樣開始了。';

    final progress = <int>[];
    final report = await service.auditAll(
      onProgress: (done, total) => progress.add(done),
    );

    expect(report.total, 2);
    expect(progress, [1, 2]);
    expect(report.problemCount, 2);
    expect(store.report?.total, 2);

    final first = report.entries.first;
    expect(first.ignored, isFalse);
    expect(
      first.problems.map((p) => p.kind),
      containsAll([
        ShelfAuditIssue.repairableTitle,
        ShelfAuditIssue.coverMissing,
        ShelfAuditIssue.metadataMissing,
      ]),
    );
    expect(
      report.entries.last.problems.map((p) => p.kind),
      contains(ShelfAuditIssue.sourceMissing),
    );
  });

  test('reports unreadable first chapter content', () async {
    bookDao.shelfBooks.add(
      _book(
        'https://s1.test/book/1',
        coverUrl: 'https://cover.test/1.jpg',
        intro: '簡介',
      ),
    );
    sourceService.contents['s1'] = '請先登入後閱讀完整內容';
    final report = await service.auditAll();

    final entry = report.entries.single;
    expect(entry.ok, isFalse);
    expect(
      entry.problems.map((p) => p.kind),
      contains(ShelfAuditIssue.loginRequired),
    );
  });

  test('ignore hides a problem entry from problem list', () async {
    bookDao.shelfBooks.add(_book('https://gone.test/book/1', origin: 'gone'));
    await service.auditAll();
    await service.setIgnored('https://gone.test/book/1', true);
    final report = await service.auditAll();

    expect(report.entries.single.ignored, isTrue);
    expect(report.problemCount, 0);
    expect(await store.loadIgnored(), contains('https://gone.test/book/1'));
  });

  test('autoFix repairs title and fills metadata from detail', () async {
    sourceService.details['s1'] = _book('https://s1.test/book/1').copyWith(
      name: '原来我是仙道天骄',
      coverUrl: 'https://cover.test/1.jpg',
      intro: '新簡介',
      wordCountInt: 12345,
    );
    final book = _book('https://s1.test/book/1', name: '全文检索 关键字：原来我是仙道天骄');
    final outcome = await service.autoFix(book);

    expect(outcome.fixed, isTrue);
    expect(bookDao.written.single.name, '原来我是仙道天骄');
    expect(bookDao.written.single.coverUrl, 'https://cover.test/1.jpg');
  });
}

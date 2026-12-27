import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/content_quality/book_preflight_service.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source/book_source_service.dart';
import 'package:night_reader/core/source_switch/source_quality.dart';

class _FakeSourceService extends BookSourceService {
  _FakeSourceService({
    required this.details,
    required this.tocs,
    required this.contents,
  });

  final Map<String, Book> details;
  final Map<String, List<BookChapter>> tocs;
  final Map<String, String> contents;
  final Map<String, Object> errors = {};

  @override
  Future<Book> getBookInfo(
    BookSource source,
    Book book, {
    CancelToken? cancelToken,
  }) async {
    final error = errors['detail:${source.bookSourceUrl}'];
    if (error != null) throw error;
    return details[source.bookSourceUrl] ?? book.copyWith();
  }

  @override
  Future<List<BookChapter>> getChapterList(
    BookSource source,
    Book book, {
    int? chapterLimit,
    int? pageConcurrency,
    CancelToken? cancelToken,
    bool requireComplete = false,
  }) async {
    final error = errors['toc:${source.bookSourceUrl}'];
    if (error != null) throw error;
    return tocs[source.bookSourceUrl] ?? const [];
  }

  @override
  Future<String> getContent(
    BookSource source,
    Book book,
    BookChapter chapter, {
    String? nextChapterUrl,
    int? pageConcurrency,
    CancelToken? cancelToken,
  }) async {
    final error = errors['content:${source.bookSourceUrl}'];
    if (error != null) throw error;
    return contents[source.bookSourceUrl] ?? '';
  }
}

BookSource _source(String url, {String? name}) =>
    BookSource(bookSourceUrl: url, bookSourceName: name ?? url);

Book _book({String name = '斗破蒼穹', String origin = 's1'}) => Book(
  bookUrl: 'https://s1.test/book/1',
  tocUrl: 'https://s1.test/book/1',
  origin: origin,
  originName: origin,
  name: name,
  author: '作者甲',
);

List<BookChapter> _chapters(String bookUrl) => [
  BookChapter(url: '/c1', title: '第一章', bookUrl: bookUrl, index: 0),
  BookChapter(url: '/c2', title: '第二章', bookUrl: bookUrl, index: 1),
];

const _goodContent =
    '這是一段可以正常閱讀的小說正文內容，長度足夠通過第一章檢查，'
    '主角今天出發去冒險，遇見了許多有趣的事情，故事就這樣開始了。';

void main() {
  late _FakeSourceService service;
  late SourceQualityTracker quality;

  setUp(() {
    quality = SourceQualityTracker(
      store: InMemorySourceQualityStore(),
      now: () => DateTime(2026, 12, 28),
    );
    service = _FakeSourceService(
      details: {
        's1': _book().copyWith(coverUrl: 'https://s1.test/cover.jpg'),
        's2': _book(name: '斗破蒼穹', origin: 's2').copyWith(
          bookUrl: 'https://s2.test/book/1',
          tocUrl: 'https://s2.test/book/1',
          coverUrl: 'https://s2.test/cover.jpg',
        ),
      },
      tocs: {
        's1': _chapters('https://s1.test/book/1'),
        's2': _chapters('https://s2.test/book/1'),
      },
      contents: {'s1': _goodContent, 's2': _goodContent},
    );
  });

  BookPreflightService createService({List<BookSource> sources = const []}) {
    final byUrl = {for (final source in sources) source.bookSourceUrl: source};
    return BookPreflightService(
      service: service,
      enabledSources: () async => sources,
      sourceByUrl: (origin) async => byUrl[origin],
      qualityTracker: quality,
    );
  }

  group('BookPreflightService', () {
    test('succeeds when detail, toc and first chapter are readable', () async {
      final preflight = createService(sources: [_source('s1')]);
      final result = await preflight.prepare(_book());

      expect(result.ok, isTrue);
      expect(result.failure, PreflightFailureKind.none);
      expect(result.chapters.length, 2);
      expect(result.book.totalChapterNum, 2);
      expect(result.book.coverUrl, 'https://s1.test/cover.jpg');
      expect(result.assessment?.kind.name, 'clean');
    });

    test('repairs invalid title/author from book detail on add', () async {
      service.details['s1'] = _book(name: '原来我是仙道天骄')
          .copyWith(bookUrl: 'https://s1.test/book/1', author: '作者乙');
      final preflight = createService(sources: [_source('s1')]);
      final result = await preflight.prepare(
        _book(name: '全文检索 关键字：原来我是仙道天骄').copyWith(author: ''),
      );

      expect(result.ok, isTrue);
      expect(result.book.name, '原来我是仙道天骄');
      expect(result.book.author, '作者乙');
    });

    test('blocks invalid title when detail also has invalid title', () async {
      service.details['s1'] = _book(name: '全文检索 关键字');
      final preflight = createService(sources: [_source('s1')]);
      final result = await preflight.prepare(_book(name: '全文检索 关键字'));

      expect(result.ok, isFalse);
      expect(result.failure, PreflightFailureKind.invalidTitle);
      expect(result.reason, contains('書名無效'));
    });

    test('blocks empty first chapter content', () async {
      service.contents['s1'] = '   ';
      final preflight = createService(sources: [_source('s1')]);
      final result = await preflight.prepare(_book());

      expect(result.ok, isFalse);
      expect(result.failure, PreflightFailureKind.contentEmpty);
    });

    test('blocks login-required content and records source failure', () async {
      service.contents['s1'] = '請先登入後閱讀完整內容';
      final preflight = createService(sources: [_source('s1')]);
      final result = await preflight.prepare(_book(), allowFallback: false);

      expect(result.ok, isFalse);
      expect(result.failure, PreflightFailureKind.loginRequired);
      final record = await quality.recordOf('s1');
      expect(record.failures, 1);
      expect(record.consecutiveFailures, 1);
    });

    test('blocks empty table of contents', () async {
      service.tocs['s1'] = const [];
      final preflight = createService(sources: [_source('s1')]);
      final result = await preflight.prepare(_book(), allowFallback: false);

      expect(result.ok, isFalse);
      expect(result.failure, PreflightFailureKind.tocEmpty);
    });

    test('maps detail network errors to detailFailed/network', () async {
      service.errors['detail:s1'] = Exception('Failed host lookup: s1.test');
      final preflight = createService(sources: [_source('s1')]);
      final result = await preflight.prepare(_book(), allowFallback: false);

      expect(result.ok, isFalse);
      expect(result.failure, PreflightFailureKind.network);
    });

    test('falls back to a healthy alternative source', () async {
      service.contents['s1'] = '';
      final preflight = createService(sources: [_source('s1'), _source('s2')]);
      final result = await preflight.prepare(
        _book(),
        currentSource: _source('s1'),
        candidates: [
          SearchBook(
            bookUrl: 'https://s2.test/book/1',
            name: '斗破蒼穹',
            author: '作者甲',
            origin: 's2',
            originName: 's2',
          ),
        ],
      );

      expect(result.ok, isTrue);
      expect(result.changedSource, isTrue);
      expect(result.source?.bookSourceUrl, 's2');
      expect(result.candidate?.origin, 's2');
      expect(result.attempts.length, greaterThanOrEqualTo(2));
      expect((await quality.recordOf('s1')).failures, 1);
      expect((await quality.recordOf('s2')).successes, 1);
    });

    test('prefers a healthy alternative source over a degraded one', () async {
      service.contents['s1'] = '';
      service.details['s3'] = _book(origin: 's3').copyWith(
        bookUrl: 'https://s3.test/book/1',
        tocUrl: 'https://s3.test/book/1',
        coverUrl: 'https://s3.test/cover.jpg',
      );
      service.tocs['s3'] = _chapters('https://s3.test/book/1');
      service.contents['s3'] = _goodContent;
      await quality.recordFailure('s2', reason: 'timeout', elapsedMs: 9000);
      await quality.recordFailure('s2', reason: 'timeout', elapsedMs: 9000);
      final preflight = createService(
        sources: [_source('s1'), _source('s2'), _source('s3')],
      );
      final result = await preflight.prepare(
        _book(),
        currentSource: _source('s1'),
        candidates: [
          SearchBook(
            bookUrl: 'https://s2.test/book/1',
            name: '斗破蒼穹',
            author: '作者甲',
            origin: 's2',
            originName: 's2',
          ),
          SearchBook(
            bookUrl: 'https://s3.test/book/1',
            name: '斗破蒼穹',
            author: '作者甲',
            origin: 's3',
            originName: 's3',
          ),
        ],
      );

      expect(result.ok, isTrue);
      expect(result.source?.bookSourceUrl, 's3');
    });

    test('reports failure when all sources are unusable', () async {
      service.contents['s1'] = '';
      service.contents['s2'] = '請先登入';
      final preflight = createService(sources: [_source('s1'), _source('s2')]);
      final result = await preflight.prepare(
        _book(),
        currentSource: _source('s1'),
        candidates: [
          SearchBook(
            bookUrl: 'https://s2.test/book/1',
            name: '斗破蒼穹',
            author: '作者甲',
            origin: 's2',
            originName: 's2',
          ),
        ],
      );

      expect(result.ok, isFalse);
      expect(result.failure, PreflightFailureKind.allSourcesFailed);
      expect(result.reason, isNotEmpty);
    });
  });

  group('SourceQualityTracker', () {
    test('degrades after consecutive failures and ranks healthy first', () {
      final store = InMemorySourceQualityStore();
      final tracker = SourceQualityTracker(
        store: store,
        now: () => DateTime(2026, 12, 28),
      );

      expect(tracker.scoreOf(null, respondTime: 0), 50);
      final degraded = const SourceQualityRecord(
        successes: 0,
        failures: 3,
        consecutiveFailures: 3,
        lastFailureAt: 1790000000000,
      );
      final healthy = const SourceQualityRecord(
        successes: 5,
        failures: 0,
        totalElapsedMs: 5000,
      );

      expect(degraded.isDegraded, isTrue);
      expect(healthy.isDegraded, isFalse);
      expect(
        tracker.scoreOf(healthy, weight: 10, respondTime: 1000),
        greaterThan(tracker.scoreOf(degraded, weight: 100, respondTime: 90000)),
      );
    });
  });
}

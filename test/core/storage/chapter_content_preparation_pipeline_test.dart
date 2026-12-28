import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/engine/js/rule_js_budget.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/engine/web_book/illustration_fetcher.dart';
import 'package:night_reader/core/network/cloudflare.dart';
import 'package:night_reader/core/storage/book_illustration_storage.dart';
import 'package:night_reader/core/source/book_source_service.dart';
import 'package:night_reader/core/source/source_interaction.dart';
import 'package:night_reader/core/storage/chapter_content_preparation_pipeline.dart';
import 'package:night_reader/core/storage/reader_chapter_content_store.dart';

import '../../test_helper.dart';
import '../../support/temp_roots.dart';

/// 正文由 [reply] 決定的書源。
class _RepliesWith extends BookSourceService {
  _RepliesWith(this.reply);

  final FutureOr<String> Function() reply;

  @override
  Future<String> getContent(
    BookSource source,
    Book book,
    BookChapter chapter, {
    String? nextChapterUrl,
    int? pageConcurrency,
    CancelToken? cancelToken,
  }) async => reply();
}

/// 插圖在這裡直接抓（不經書源 isolate），記下被叫了幾次。
class _IllustratedSite extends BookSourceService {
  int fetches = 0;
  final List<bool> externalContents = [];

  @override
  Future<int> fetchIllustrations(
    BookSource source,
    Book book,
    String content, {
    required String dir,
    bool retryMissing = true,
    bool externalContent = false,
    CancelToken? cancelToken,
  }) {
    fetches += 1;
    externalContents.add(externalContent);
    return IllustrationFetcher.fetch(
      source,
      book,
      content,
      dir,
      retryMissing: retryMissing,
      externalContent: externalContent,
      cancelToken: cancelToken,
    );
  }
}

/// 正文抓得到，裡面的圖連不上。
class _UnreachableImages extends _RepliesWith {
  _UnreachableImages()
    : super(() => '前文\n<img src="https://s.example/1.png">\n後文');

  @override
  Future<int> fetchIllustrations(
    BookSource source,
    Book book,
    String content, {
    required String dir,
    bool retryMissing = true,
    bool externalContent = false,
    CancelToken? cancelToken,
  }) async => 1;
}

/// 抓的期間使用者從別的書源借來這一章（ADR 0080）：[onFetch] 在主書源回覆
/// 前寫進去，主書源回 [reply]，[fail] 時回錯誤。
class _BorrowedMeanwhile extends _RepliesWith {
  _BorrowedMeanwhile(
    Future<void> Function() onFetch, {
    String reply = '主書源的防盜章',
    bool fail = false,
  }) : super(() async {
         await onFetch();
         if (fail) throw DioException(requestOptions: RequestOptions());
         return reply;
       });
}

/// 記下被要了幾次正文；拿假網址去抓時網站回一般頁面的字。
class _CountingSite extends BookSourceService {
  int fetches = 0;

  @override
  Future<String> getContent(
    BookSource source,
    Book book,
    BookChapter chapter, {
    String? nextChapterUrl,
    int? pageConcurrency,
    CancelToken? cancelToken,
  }) async {
    fetches += 1;
    return '網站首頁的字';
  }
}

/// 只有開頭的 PNG（寬 300、高 200），夠讀出寬高。
final _png = Uint8List(24)
  ..setAll(0, [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
  ..setAll(16, [0, 0, 0x01, 0x2C, 0, 0, 0, 0xC8]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setupTestDI();
  late AppDatabase db;
  late ReaderChapterContentStore store;
  late ChapterContentPreparationPipeline pipeline;

  final source = BookSource.fromJson({
    'bookSourceName': '測試',
    'bookSourceUrl': 'https://s.example',
  });
  final book = Book(
    bookUrl: 'https://s.example/book/1',
    origin: 'https://s.example',
    name: '書',
  );
  BookChapter lockedChapter() => BookChapter(
    url: 'https://s.example/c/1.html',
    title: '第一章',
    bookUrl: book.bookUrl,
    isVip: true,
  );

  /// 用 [service] 抓這本書正文的流程。
  ChapterContentPreparationPipeline pipelineFor(
    BookSourceService service, {
    BookSource? from,
  }) => ChapterContentPreparationPipeline(
    book: book,
    contentStore: store,
    sourceDao: BookSourceDao(db),
    service: service,
    getSource: () => from ?? source,
  );

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    store = ReaderChapterContentStore(
      chapterDao: ChapterDao(db),
      contentDao: ReaderChapterContentDao(db),
    );
    pipeline = pipelineFor(
      // 網站把這本書改成付費：正文頁只回付費提示。
      _RepliesWith(() => '本章為付費章節，請訂閱後閱讀'),
    );
  });

  tearDown(() => db.close());

  group('整章重試', () {
    final chapter = BookChapter(
      bookUrl: book.bookUrl,
      url: '${book.origin}/chapter',
      title: '第一章',
    );
    late int requests;

    setUp(() async {
      requests = 0;
      await ChapterDao(db).insertChapters([chapter]);
    });

    Future<ChapterContentPreparationResult> prepare(
      FutureOr<String> Function() reply, {
      CancelToken? cancelToken,
    }) =>
        ChapterContentPreparationPipeline(
          book: book,
          contentStore: store,
          sourceDao: BookSourceDao(db),
          getSource: () => source,
          service: _RepliesWith(() {
            requests++;
            return reply();
          }),
          retryDelay: (_) => Duration.zero,
        ).prepare(
          chapterIndex: 0,
          chapter: chapter,
          maxAttempts: 3,
          cancelToken: cancelToken,
        );

    DioException response(int status) {
      final options = RequestOptions(path: chapter.url);
      return DioException.badResponse(
        statusCode: status,
        requestOptions: options,
        response: Response(requestOptions: options, statusCode: status),
      );
    }

    final tooLarge = ResourceLimitException('這一章超過大小上限');
    for (final (name, error) in [
      ('單頁超限', tooLarge),
      (
        '規則包住的超限',
        ParsingException(
          '規則失敗',
          originalError: DioException(
            requestOptions: RequestOptions(),
            error: tooLarge,
          ),
        ),
      ),
      ('書源程式超限', RuleJsResourceLimitException(RuleJsLimit.memory)),
      ('章節上鎖', LockedChapterException()),
      ('需要登入', LoginCheckException('正文需要登入後閱讀')),
      ('需要驗證', SourceVerificationException(null)),
      (
        '網站要求真人驗證',
        DioException(
          requestOptions: RequestOptions(),
          error: HumanVerificationRequiredException(),
        ),
      ),
      ('章節已移除', response(HttpStatus.gone)),
    ]) {
      test('$name只記一次失敗，不重抓', () async {
        final result = await prepare(() => throw error);
        expect(result.isFailed, isTrue);
        expect(requests, 1);
        final entry = await store.getContentEntry(book: book, chapter: chapter);
        expect(entry?.isFailed, isTrue);
        if (error == tooLarge || error is ParsingException) {
          expect(result.failureCause, same(tooLarge));
          expect(result.failureMessage, contains(tooLarge.message));
        }
      });
    }

    test('逾時和網站臨時出錯仍可接著重試，存入最後的完整正文', () async {
      final result = await prepare(
        () => switch (requests) {
          1 => throw TimeoutException('暫時沒回應'),
          2 => throw response(HttpStatus.serviceUnavailable),
          _ => '完整正文',
        },
      );
      expect(requests, 3);
      expect(result.content, '完整正文');
      final entry = await store.getContentEntry(book: book, chapter: chapter);
      expect(entry?.content, '完整正文');
    });

    test('網站暫時拒絕或限流，沒有明確要求驗證時仍可重試', () async {
      final result = await prepare(
        () => switch (requests) {
          1 => throw response(HttpStatus.forbidden),
          2 => throw response(HttpStatus.tooManyRequests),
          _ => '完整正文',
        },
      );
      expect(requests, 3);
      expect(result.content, '完整正文');
    });

    test('取消和超限同時到達不留失敗紀錄，重新打開照常抓取', () async {
      final token = CancelToken();
      await expectLater(
        prepare(() {
          token.cancel();
          throw tooLarge;
        }, cancelToken: token),
        throwsA(
          isA<DioException>().having(
            (e) => e.type,
            '取消',
            DioExceptionType.cancel,
          ),
        ),
      );
      expect(await store.getContentEntry(book: book, chapter: chapter), isNull);
      expect((await prepare(() => '正文')).content, '正文');
      expect(requests, 2);
    });
  });

  /// 真的書源服務：付費章節在送進書源 isolate 前就擋下（ADR 0057）。
  ChapterContentPreparationPipeline realService() =>
      pipelineFor(BookSourceService());

  // 同 Legado（WebBook.getContentAwait）：目錄給卷名的假網址（卷名＋序號）
  // 的分卷標題不向書源抓，正文是空的也不算失敗，那一章只有卷名。
  test('a volume title with a made-up address is not fetched and reads as '
      'an empty chapter', () async {
    final site = _CountingSite();
    final volume = BookChapter(
      url: '第一卷 風起0',
      title: '第一卷 風起',
      bookUrl: book.bookUrl,
      isVolume: true,
    );

    final result = await pipelineFor(site)
        .prepare(chapterIndex: 0, chapter: volume);

    expect(result.isReady, isTrue);
    expect(result.content, isEmpty);
    expect(site.fetches, 0);
  });

  group('有網址的網路分卷', () {
    final volume = BookChapter(
      url: 'https://s.example/intro',
      title: '第一卷',
      bookUrl: book.bookUrl,
      isVolume: true,
    );
    final configured = BookSource.fromJson({
      'bookSourceName': '測試',
      'bookSourceUrl': book.origin,
      'ruleContent': {'content': 'class.text@text'},
    });

    Future<ChapterContentPreparationResult> readEmpty(
      BookChapter chapter, {
      bool configuredRule = true,
      bool refresh = false,
    }) => pipelineFor(
      _BorrowedMeanwhile(() async {}, reply: '  '),
      from: configuredRule ? configured : null,
    ).prepare(chapterIndex: 0, chapter: chapter, forceRefresh: refresh);

    test('成功讀到空卷首可以翻過，且不把空白存成已下載', () async {
      final result = await readEmpty(volume);
      expect(result.isReady, isTrue);
      expect(result.content, isEmpty);
      expect(await store.getContentEntry(book: book, chapter: volume), isNull);
    });

    test('重抓空卷首不蓋掉已儲存的卷首語', () async {
      await store.saveRawContent(book: book, chapter: volume, content: '原文');
      await readEmpty(volume, refresh: true);
      expect(
        (await store.getContentEntry(book: book, chapter: volume))?.content,
        '原文',
      );
    });

    test('缺規則或普通章節仍回報空正文', () async {
      expect((await readEmpty(volume, configuredRule: false)).isReady, isFalse);
      final chapter = BookChapter(
        url: 'https://s.example/c',
        title: '一',
        bookUrl: book.bookUrl,
      );
      expect((await readEmpty(chapter)).isReady, isFalse);
    });
  });

  group('an automatic fetch that arrives after the reader borrowed the '
      'chapter hands back the borrowed text', () {
    final chapter = BookChapter(
      url: 'https://s.example/c/2.html',
      title: '第二章',
      bookUrl: book.bookUrl,
      index: 1,
    );
    Future<void> borrow() => store.saveRawContent(
      book: book,
      chapter: chapter,
      content: '借來的正文',
      replaceStored: true,
    );
    setUp(() => ChapterDao(db).insertChapters([chapter]));

    test('when the main source answers', () async {
      final result = await pipelineFor(_BorrowedMeanwhile(borrow))
          .prepare(chapterIndex: 1, chapter: chapter);

      expect(result.isReady, isTrue);
      expect(result.content, '借來的正文');
      expect(
        (await store.getContentEntry(book: book, chapter: chapter))?.content,
        '借來的正文',
      );
    });

    test('when the main source fails', () async {
      final result = await pipelineFor(_BorrowedMeanwhile(borrow, fail: true))
          .prepare(chapterIndex: 1, chapter: chapter);

      expect(result.isReady, isTrue);
      expect(result.content, '借來的正文');
    });

    test('but refetching the chapter replaces it', () async {
      final result = await pipelineFor(
        _BorrowedMeanwhile(borrow, reply: '主書源修好的正文'),
      ).prepare(chapterIndex: 1, chapter: chapter, forceRefresh: true);

      expect(result.content, '主書源修好的正文');
      expect(
        (await store.getContentEntry(book: book, chapter: chapter))?.content,
        '主書源修好的正文',
      );
    });
  });

  // 逾時不是 AppException：漏接的話一路丟到閱讀器開書，停在骨架沒有說明。
  test('a site too slow for the rule is a failed chapter like a connection '
      'timeout', () async {
    final chapter = BookChapter(
      url: 'https://s.example/c/3.html',
      title: '第三章',
      bookUrl: book.bookUrl,
      index: 2,
    );
    await ChapterDao(db).insertChapters([chapter]);
    final result = await pipelineFor(
      _RepliesWith(
        // 規則等網站等過這一段的時限。
        () => throw RuleJsStageTimeoutException(),
      ),
    ).prepare(chapterIndex: 2, chapter: chapter);

    expect(result.isFailed, isTrue);
    expect(result.failureMessage, '加載章節失敗: 連線逾時');
    expect(result.failureCause, isA<TimeoutException>());
  });

  test('a paid chapter not bought yet is not fetched nor stored', () async {
    final result = await realService().prepare(
      chapterIndex: 0,
      chapter: lockedChapter(),
    );

    expect(result.isFailed, isTrue);
    expect(result.failureMessage, lockedChapterNotice);
    expect(
      await store.getContentEntry(book: book, chapter: lockedChapter()),
      isNull,
    );
  });

  test('a snapshot from before the chapter turned paid neither stores the '
      'notice nor unlocks the chapter', () async {
    // 閱讀器或下載拿到的是免費時的快照；之後檢查更新把它標成付費。
    final snapshot = lockedChapter()..isVip = false;
    final chapterDao = ChapterDao(db);
    await chapterDao.insertChapters([snapshot.copyWith()]);
    await store.saveRawContent(
      book: book,
      chapter: snapshot,
      content: '免費時的正文',
    );
    await chapterDao.insertChapters([lockedChapter()]);

    final result = await pipeline.prepare(
      chapterIndex: 0,
      chapter: snapshot,
      forceRefresh: true,
    );

    expect(result.content, '本章為付費章節，請訂閱後閱讀');
    expect(
      (await store.getContentEntry(book: book, chapter: snapshot))!.content,
      '免費時的正文',
    );
    expect(
      (await chapterDao.getByUrl(snapshot.bookUrl, snapshot.url))!.isLocked,
      isTrue,
    );
  });

  test('a fresh chapter whose illustrations could not be reached is ready, '
      'and the book is marked for the shelf download to fetch them', () async {
    await useTempRoots();
    final offline = pipelineFor(_UnreachableImages());
    final chapter = BookChapter(
      url: 'https://s.example/c/3.html',
      title: '第三章',
      bookUrl: book.bookUrl,
    );

    final result = await offline.prepare(chapterIndex: 0, chapter: chapter);

    expect(result.isReady, isTrue);
    expect(await BookIllustrationStorage.isUnfetched(book), isTrue);
    expect(await offline.illustrationsSettled(result.content), isFalse);
  });

  test('stored text whose illustrations are not on this phone (restored from '
      'a backup) fetches them once before it is ready', () async {
    await useTempRoots();
    final site = _IllustratedSite();
    final illustrated = pipelineFor(site);
    final good = 'data:image/png;base64,${base64Encode(_png)}';
    final bad = 'data:image/png;base64,${base64Encode(utf8.encode('404'))}';
    final chapter = BookChapter(
      url: 'https://s.example/c/2.html',
      title: '第二章',
      bookUrl: book.bookUrl,
    );
    await store.saveRawContent(
      book: book,
      chapter: chapter,
      content: '前文\n<img src="$good">\n<img src="$bad">\n後文',
    );

    await illustrated.prepare(chapterIndex: 0, chapter: chapter);
    final dir = await BookIllustrationStorage.dirFor(book);
    expect(
      File(BookIllustrationStorage.pathFor(dir, good)).existsSync(),
      isTrue,
    );
    expect(site.fetches, 1);

    // 都抓過了（壞的那張記成確定抓不到）：再打開不再抓。
    await illustrated.prepare(chapterIndex: 0, chapter: chapter);
    expect(site.fetches, 1);
  });

  test('匯入書架檔帶回的正文：補抓插圖當成外來的，不帶書源的登入資料', () async {
    await useTempRoots();
    final site = _IllustratedSite();
    final good = 'data:image/png;base64,${base64Encode(_png)}';
    final chapter = BookChapter(
      url: 'https://s.example/c/4.html',
      title: '第四章',
      bookUrl: book.bookUrl,
    );
    await store.saveRawContent(
      book: book,
      chapter: chapter,
      content: '前文\n<img src="$good">\n後文',
    );
    await BookIllustrationStorage.markUnfetched(book, fromSource: false);

    await pipelineFor(site).prepare(chapterIndex: 0, chapter: chapter);

    expect(site.externalContents, [true]);
  });

  test('content stored while the chapter was free is kept', () async {
    final chapter = lockedChapter();
    await store.saveRawContent(
      book: book,
      chapter: chapter.copyWith(isVip: false),
      content: '免費時的正文',
    );

    final reread = await pipeline.prepare(chapterIndex: 0, chapter: chapter);
    final refreshed = await realService().prepare(
      chapterIndex: 0,
      chapter: chapter,
      forceRefresh: true,
    );

    expect(reread.content, '免費時的正文');
    expect(refreshed.failureMessage, lockedChapterNotice);
    expect(
      (await store.getContentEntry(book: book, chapter: chapter))!.content,
      '免費時的正文',
    );
  });
}

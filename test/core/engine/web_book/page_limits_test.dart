import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/download/book_update_service.dart';
import 'package:night_reader/core/engine/analyze_url.dart';
import 'package:night_reader/core/engine/web_book/complete_content_fetcher.dart';
import 'package:night_reader/core/engine/web_book/web_book_pages.dart';
import 'package:night_reader/core/network/backstage_webview.dart';
import 'package:night_reader/core/engine/web_book/web_book_service.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/network/network_service.dart';
import 'package:night_reader/core/network/response_limits.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../test_helper.dart';

void main() {
  NetworkTestBinding.ensureInitialized();
  final skipJs = quickJsUnavailableReason();
  late HttpServer server;
  late String host;
  late AppDatabase db;
  final pages = <String, String>{};
  final requests = <String>[];
  void Function(String path)? onRequest;

  setUpAll(() async {
    await NetworkService().init(ephemeral: true);
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    host = 'http://${server.address.address}:${server.port}';
    server.listen((request) async {
      final path = request.uri.path;
      requests.add(path);
      onRequest?.call(path);
      request.response.headers.contentType = ContentType.html;
      final body = pages[path];
      if (body == null) {
        request.response.statusCode = HttpStatus.notFound;
      } else {
        request.response.add(utf8.encode(body));
      }
      await request.response.close();
    });
  });
  tearDownAll(() => server.close(force: true));

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    registerDatabase(db);
    SharedPreferences.setMockInitialValues({});
    getIt.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
    pages.clear();
    requests.clear();
    onRequest = null;
  });
  tearDown(() async {
    ResponseLimits.maxBatchBytes = ResponseLimits.defaultMaxBatchBytes;
    ResponseLimits.maxTextBytes = ResponseLimits.defaultMaxTextBytes;
    await getIt.reset();
    await db.close();
  });

  BookSource source({
    bool reverse = false,
    String? formatJs,
    String content = 'tag.p@text',
    String? replace,
  }) => BookSource.fromJson({
    'bookSourceName': '測試',
    'bookSourceUrl': host,
    'ruleToc': {
      'chapterList': '${reverse ? '-' : ''}class.list@a',
      'chapterName': 'a@text',
      'chapterUrl': 'a@href',
      'nextTocUrl': 'class.next@href',
      'formatJs': ?formatJs,
    },
    'ruleContent': {
      'content': content,
      'title': 'tag.h1@text',
      'nextContentUrl': 'class.next@href',
      'replaceRegex': ?replace,
    },
  });

  Book book() => Book(
    bookUrl: '$host/first',
    origin: host,
    name: '測試書',
    isInBookshelf: true,
  );

  String next(Iterable<String> paths) =>
      paths.map((p) => '<a class="next" href="$p">下一頁</a>').join();

  String toc(String id, [List<String> links = const []]) =>
      '<div class="list"><a href="/c/$id">第$id章</a></div>${next(links)}';

  final overLimit = throwsA(isA<ResourceLimitException>());

  group('先送出表單再交給網頁處理的同一份回應只計一次', () {
    tearDown(() => BackstageWebView.delegate = null);
    Future<void> include(
      WebBookPages section,
      String path, {
      bool post = true,
    }) async {
      final request = AnalyzeUrl(
        '$host$path,${jsonEncode({'webView': true, 'method': post ? 'POST' : 'GET', 'body': 'a=1'})}',
        source: source(),
      );
      final response = await request.getStrResponse(budget: section.responses);
      section.includePage(response);
    }

    for (final count in [1, 2]) {
      test('共 $count 頁剛好用完額度', () async {
        ResponseLimits.maxBatchBytes = 1024;
        final section = WebBookPages('正文');
        BackstageWebView.delegate = (request) async => {'body': request.html};
        for (var i = 0; i < count; i++) {
          pages['/$i'] = 'a' * (1024 ~/ count);
          await include(section, '/$i');
        }
        expect(section.responses.received, 1024);
      });
    }
    test('網頁處理後展開超過上限仍拒絕，直接載入的頁也計入', () async {
      ResponseLimits.maxBatchBytes = 1024;
      final section = WebBookPages('目錄');
      BackstageWebView.delegate = (request) async => {
        'body': request.html == null ? 'a' * 512 : '漢' * 171,
      };
      await include(section, '/site', post: false);
      expect(section.responses.received, 512);
      pages['/form'] = 'a' * 20;
      await expectLater(include(section, '/form'), overLimit);
      expect(section.responses.received, 1025);
    });
  });

  test('並行目錄只抓這次需要的頁，前幾章齊了就不再送下一批', () async {
    pages['/first'] = toc('1', ['/2', '/3', '/4']);
    for (var i = 2; i <= 4; i++) {
      pages['/$i'] = toc('$i');
    }
    final chapters = await WebBook.getChapterListAwait(
      source(),
      book(),
      chapterLimit: 2,
      pageConcurrency: 1,
    );
    expect(chapters.map((c) => c.title), ['第1章', '第2章']);
    expect(requests, ['/first', '/2']);
  });

  test('一頁已超限時不略過那一頁或繼續派送', () async {
    pages['/first'] = toc('1', ['/2', '/3']);
    pages['/2'] = toc('很' * 200);
    pages['/3'] = toc('3');
    ResponseLimits.maxTextBytes = 512;
    await expectLater(
      WebBook.getChapterListAwait(source(), book(), pageConcurrency: 1),
      overLimit,
    );
    expect(requests, ['/first', '/2']);
  });

  test('並行目錄的多批回應要合計，失敗不覆蓋書架上的完整目錄', () async {
    final saved = book()..infoHtml = toc('1', ['/2', '/3', '/4', '/5', '/6']);
    await db.bookSourceDao.upsert(source());
    await db.bookDao.upsert(saved);
    await db.chapterDao.insertChapters([
      for (var i = 0; i < 3; i++)
        BookChapter(
          bookUrl: saved.bookUrl,
          url: '$host/old/$i',
          title: '舊$i',
          index: i,
        ),
    ]);
    for (var i = 2; i <= 6; i++) {
      pages['/$i'] = toc('$i');
    }
    // 每一頁都不大，只有加上詳情頁帶來的第一頁才超過。
    ResponseLimits.maxBatchBytes =
        utf8.encode(saved.infoHtml! + pages.values.join()).length - 1;
    var queued = false;
    final service = BookUpdateService(
      keepDownloaded: (_, {hasNewChapters = false}) async {
        queued = true;
      },
    );
    final result = await service.check(saved);
    expect(result.error, isA<ResourceLimitException>());
    final kept = await db.chapterDao.getByBook(saved.bookUrl);
    expect(kept.map((c) => c.title), ['舊0', '舊1', '舊2']);
    expect(queued, isFalse);
  });

  test('取消正在抓的目錄就不再派送，立刻重開仍可抓到完整內容', () async {
    final old = book()..tocHtml = toc('舊', ['/2', '/3', '/4']);
    final started = Completer<void>();
    final cancel = CancelToken();
    onRequest = (path) {
      if (path == '/2') {
        started.complete();
        cancel.cancel();
      }
    };
    pages['/2'] = toc('舊二');
    pages['/first'] = toc('新');
    final cancelled = expectLater(
      WebBook.getChapterListAwait(
        source(),
        old,
        cancelToken: cancel,
        pageConcurrency: 1,
      ),
      throwsA(
        isA<DioException>().having(
          (e) => e.type,
          '取消',
          DioExceptionType.cancel,
        ),
      ),
    );
    await started.future;
    final fresh = await WebBook.getChapterListAwait(source(), book());
    await cancelled;
    expect(fresh.single.title, '第新章');
    expect(requests, ['/2', '/first']);
  });

  test('目錄項目超過上限不能只回傳前半份，重複網址也要計入解析量', () async {
    final large = book()
      ..tocHtml = jsonEncode({
        'list': List.filled(50001, {'title': '章'}),
      });
    final jsonSource = BookSource.fromJson({
      'bookSourceName': '測試',
      'bookSourceUrl': host,
      'ruleToc': {'chapterList': r'$.list[*]', 'chapterName': 'title'},
    });
    await expectLater(
      WebBook.getChapterListAwait(jsonSource, large),
      throwsA(
        isA<ResourceLimitException>().having(
          (e) => e.message,
          '項目上限',
          contains('50000'),
        ),
      ),
    );
  });

  test('目錄循序翻頁不停產生新網址，章節卻一直重複，整份失敗', () async {
    pages['/first'] = toc('1', ['/2']);
    for (var i = 2; i <= 30; i++) {
      pages['/$i'] = toc('1', i == 30 ? [] : ['/${i + 1}']);
    }
    await expectLater(
      WebBook.getChapterListAwait(source(), book(), requireComplete: true),
      overLimit,
    );
    expect(requests.length, lessThan(30));
  });

  test('短暫重疊仍會繼續，網址相同保留原來規則指定的那一筆，同名不同網址都保留', () async {
    pages['/first'] = toc('1', ['/2']);
    pages['/2'] = toc('1', ['/3']);
    pages['/3'] =
        '<div class="list"><a href="/c/2">同名</a>'
        '<a href="/c/1">改名</a><a href="/c/3">同名</a></div>';
    for (final reverse in [false, true]) {
      final chapters = await WebBook.getChapterListAwait(
        source(reverse: reverse),
        book(),
      );
      expect(
        chapters.map((c) => c.url.split('/').last),
        reverse ? ['3', '2', '1'] : ['2', '1', '3'],
      );
      expect(chapters.map((c) => c.index), [0, 1, 2]);
      expect(
        chapters.singleWhere((c) => c.url.endsWith('/1')).title,
        reverse ? '第1章' : '改名',
      );
    }
  });

  test('章名規則展開後也要算入總量，不能把超限當成可略過的改名失敗', () async {
    pages['/first'] = toc('1');
    ResponseLimits.maxBatchBytes = 512;
    await expectLater(
      WebBook.getChapterListAwait(source(formatJs: '"章".repeat(200)'), book()),
      overLimit,
    );
  }, skip: skipJs);

  test('一章合計大小包含所有分頁，超過時不繼續抓也不換章名', () async {
    pages['/first'] = '<h1>新章名</h1><p>一</p>${next(['/2'])}';
    pages['/2'] = '<p>二</p>${next(['/3'])}';
    pages['/3'] = '<p>三</p>';
    final chapter = BookChapter(url: '$host/first', title: '原章名');
    ResponseLimits.maxBatchBytes =
        utf8.encode(pages['/first']! + pages['/2']!).length - 1;
    await expectLater(
      CompleteContentFetcher.fetch(source(), book(), chapter),
      overLimit,
    );
    expect(requests, ['/first', '/2']);
    expect(chapter.title, '原章名');
  });

  test('同一批有一頁先逾時，另一頁超限，整章不能只回報可重試的逾時', () async {
    pages['/first'] = '<p>一</p>${next(['/slow', '/large'])}';
    pages['/large'] = '<p>${'文' * 200}</p>';
    ResponseLimits.maxTextBytes = 512;
    final timeout = InterceptorsWrapper(
      onRequest: (options, handler) {
        if (options.uri.path == '/slow') {
          handler.reject(
            DioException(
              requestOptions: options,
              type: DioExceptionType.receiveTimeout,
            ),
          );
        } else {
          handler.next(options);
        }
      },
    );
    final interceptors = NetworkService().dio.interceptors;
    interceptors.add(timeout);
    addTearDown(() => interceptors.remove(timeout));
    await expectLater(
      CompleteContentFetcher.fetch(
        source(),
        book(),
        BookChapter(url: '$host/first'),
      ),
      overLimit,
    );
    expect(requests, ['/first', '/large']);
  });

  test('同一批有一頁找不到，另一頁超限，仍要明確回報超限', () async {
    pages['/first'] = '<p>一</p>${next(['/missing', '/large'])}';
    pages['/large'] = '<p>${'文' * 200}</p>';
    ResponseLimits.maxTextBytes = 512;
    await expectLater(
      CompleteContentFetcher.fetch(
        source(),
        book(),
        BookChapter(url: '$host/first'),
      ),
      overLimit,
    );
  });

  test('多頁正文剛好等於上限，合併仍保持原順序', () async {
    pages['/first'] = '<p>一</p>${next(['/2', '/3'])}';
    pages['/2'] = '<p>二</p>';
    pages['/3'] = '<p>三</p>';
    ResponseLimits.maxBatchBytes = utf8.encode(pages.values.join()).length;
    final chapter = BookChapter(url: '$host/first', title: '第一章');
    expect(
      await CompleteContentFetcher.fetch(source(), book(), chapter),
      '一\n二\n三',
    );
  });

  test('規則展開的多頁正文包含分隔換行，剛好到限仍可讀，多一個位元組就失敗', () async {
    pages['/first'] = '<p>一</p>${next(['/2'])}';
    pages['/2'] = '<p>二</p>';
    final expanded = source(content: '@js:"Aé文😀".repeat(100)');
    final chapter = BookChapter(url: '$host/first', title: '第一章');
    final expected = '${'Aé文😀' * 100}\n${'Aé文😀' * 100}';
    ResponseLimits.maxBatchBytes = utf8.encode(expected).length;
    expect(
      await CompleteContentFetcher.fetch(expanded, book(), chapter),
      expected,
    );
    ResponseLimits.maxBatchBytes--;
    await expectLater(
      CompleteContentFetcher.fetch(expanded, book(), chapter),
      overLimit,
    );
  }, skip: skipJs);

  test('正文替換後的文字超限也不存成完整一章', () async {
    final chapter = BookChapter(url: '$host/first', title: '原章名');
    ResponseLimits.maxBatchBytes = 512;
    await expectLater(
      CompleteContentFetcher.fetch(
        source(replace: '@js:"文".repeat(200)'),
        book()..tocHtml = '<h1>新章名</h1><p>短</p>',
        chapter,
      ),
      overLimit,
    );
    expect(chapter.title, '原章名');
  }, skip: skipJs);

  for (final isToc in [true, false]) {
    test('${isToc ? '目錄' : '正文'}一次列出過多下一頁，先拒絕，不能派送到截斷為止', () async {
      final first = book()
        ..tocHtml = '<p>一</p>${next([for (var i = 1; i <= 1000; i++) "/$i"])}';
      final cancel = CancelToken();
      // 舊版會把所有網址排進去，第一個請求一到就取消，不必真的下載千頁。
      onRequest = (_) => cancel.cancel();
      final fetch = isToc
          ? WebBook.getChapterListAwait(
              source(),
              first,
              cancelToken: cancel,
              pageConcurrency: 1,
            )
          : CompleteContentFetcher.fetch(
              source(),
              first,
              BookChapter(url: first.bookUrl),
              cancelToken: cancel,
              pageConcurrency: 1,
            );
      await expectLater(fetch, overLimit);
      expect(requests, isEmpty);
    });
  }
}

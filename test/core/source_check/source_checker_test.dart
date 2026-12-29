import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_js/flutter_js.dart' show JsInterruptFlag;
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/constant/source_type.dart';
import 'package:night_reader/core/engine/js/js_engine.dart';
import 'package:night_reader/core/engine/js/rule_js_budget.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/network/cloudflare.dart';
import 'package:night_reader/core/network/request_log.dart';
import 'package:night_reader/core/network/secret_text.dart';
import 'package:night_reader/core/source/book_source_service.dart';
import 'package:night_reader/core/source_check/source_check_isolate.dart';
import 'package:night_reader/core/source_check/source_check_verdict.dart';
import 'package:night_reader/core/source_check/source_checker.dart';
import 'package:night_reader/core/source/source_interaction.dart';

import '../../features/comic_reader/comic_test_pages.dart';
import '../../test_helper.dart';

const _readable = '這是一段足夠長的正文內容，用來確認校驗會把它當成可以閱讀的章節。';

/// 各階段回傳什麼由測試指定；沒指定的階段給一本正常的書。搜那個不可能有
/// 的詞（[nonsenseKeyword]）照 [nonsense]，沒指定時和正常的網站一樣搜不到。
class _FakeBookSourceService extends BookSourceService {
  _FakeBookSourceService({
    this.search,
    this.searchFor,
    this.nonsense,
    this.explore,
    this.info,
    this.chapters,
    this.content,
  });

  final Future<List<SearchBook>> Function()? search;
  final Future<List<SearchBook>> Function(String key)? searchFor;
  final Future<List<SearchBook>> Function()? nonsense;
  final Future<List<SearchBook>> Function()? explore;
  final List<String> exploredUrls = <String>[];
  final List<String> searchedKeys = <String>[];
  final Future<Book> Function(Book book)? info;
  final Future<List<BookChapter>> Function(Book book)? chapters;
  final Future<String> Function(BookChapter chapter)? content;

  final List<String> contentRequests = <String>[];
  final List<String> tocRequests = <String>[];
  final List<int?> tocLimits = <int?>[];
  final List<bool> tocComplete = <bool>[];

  @override
  Future<List<SearchBook>> searchBooks(
    BookSource source,
    String key, {
    int page = 1,
    bool Function(String name, String author)? filter,
    bool Function(int size)? shouldBreak,
    CancelToken? cancelToken,
  }) async {
    searchedKeys.add(key);
    if (key == nonsenseKeyword) {
      return nonsense?.call() ?? const <SearchBook>[];
    }
    final search = this.search;
    if (search != null) return search();
    if (searchFor case final searchFor?) return searchFor(key);
    return [
      SearchBook(
        bookUrl: 'https://site.example/book/1',
        name: '測試書',
        origin: source.bookSourceUrl,
      ),
    ];
  }

  @override
  Future<List<SearchBook>> exploreBooks(
    BookSource source,
    String url, {
    int? page = 1,
    CancelToken? cancelToken,
  }) async {
    exploredUrls.add(url);
    return explore?.call() ?? const <SearchBook>[];
  }

  @override
  Future<Book> getBookInfo(
    BookSource source,
    Book book, {
    CancelToken? cancelToken,
  }) async {
    final info = this.info;
    if (info != null) return info(book);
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
  }) async {
    tocRequests.add(book.name);
    tocLimits.add(chapterLimit);
    tocComplete.add(requireComplete);
    final chapters = this.chapters;
    if (chapters != null) return chapters(book);
    return [
      for (var i = 0; i < 3; i++)
        BookChapter(
          url: 'https://site.example/book/1/$i.html',
          title: '第${i + 1}章',
          index: i,
        ),
    ];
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
    contentRequests.add(chapter.title);
    final content = this.content;
    if (content != null) return content(chapter);
    return _readable;
  }
}

/// 假裝網路層記下網站的一個回應（真正的請求由 `AppInterceptor` 記）。
void _siteAnswered(int status, String body) {
  final uri = Uri.parse('https://site.example/api');
  recordRequestUrl('GET', uri);
  recordResponse(
    Response<dynamic>(
      requestOptions: RequestOptions(path: uri.toString()),
      statusCode: status,
      data: body,
    ),
  );
}

/// 只校驗搜尋，每一段最多 [seconds] 秒。
IsolateCheckConfig _searchWithin(int seconds) => IsolateCheckConfig(
  keyword: '我的',
  timeoutSeconds: seconds,
  checkSearch: true,
  checkDiscovery: false,
  checkInfo: true,
  checkCategory: true,
  checkContent: true,
);

final _searchOnly = _searchWithin(5);

BookSource _source({String name = '測試書源', String? group}) => BookSource(
  bookSourceUrl: 'https://site.example',
  bookSourceName: name,
  bookSourceGroup: group,
  searchUrl: '/search?q={{key}}',
);

Future<(SourceCheckIsolateResult, BookSource)> _check(
  _FakeBookSourceService service, {
  BookSource? source,
  bool networkUp = true,
  IsolateCheckConfig? config,
  Future<Uint8List> Function(String url)? image,
}) async {
  final result = await SourceChecker(
    source: source ?? _source(),
    config: config ?? _searchOnly,
    service: service,
    networkCheck: () async => networkUp,
    fetchImage: (source, book, url, {cancelToken}) async =>
        image == null ? stripedPng(2, 2, 0, 0) : await image(url),
  ).run();
  return (result, BookSource.fromJson(result.updatedSourceJson));
}

void main() {
  setupTestDI();
  test('書源原有的 Cookie 在回應開頭遮掉，原書源設定不變', () async {
    const value = 'fake-saved-login';
    const header = '{"Cookie":"a=fake-other; sid=$value"}';
    final source = _source()..header = header;
    final (result, checked) = await _check(
      _FakeBookSourceService(
        search: () async {
          recordRenderedPage(source.bookSourceUrl, '${'a' * 151}$value');
          return [];
        },
      ),
      source: source,
    );
    expect(result.diagnostics.single, contains(hiddenSecret));
    expect(result.diagnostics.single, isNot(contains('fake-')));
    expect(checked.header, header);
  });

  test('單次校驗的起始值和臨時值都在錯誤、程式與註解截短前遮掉', () async {
    const start = 'fake-original-login';
    const fresh = 'fake-temporary-login';
    final result = await SourceChecker(
      source: _source(),
      config: _searchOnly,
      secrets: const {start},
      service: _FakeBookSourceService(
        search: () async {
          noteSecrets([fresh]);
          throw RuleJsException(
            '${'e' * 205}$fresh $start',
            code: '${'x' * 2986}$start $fresh',
          );
        },
      ),
    ).run();
    final stored = BookSource.fromJson(result.updatedSourceJson);
    expect(stored.runtimeHealth.category, SourceHealthCategory.searchBroken);
    for (final text in [
      result.message,
      stored.errorComment!,
      result.logs.join(),
      result.diagnostics.single,
    ]) {
      expect(text, isNot(contains('fake-')));
      expect(text, contains(hiddenSecret));
    }
    expect(result.diagnostics.single, contains('實際執行的 JS:'));
  });

  test('章名和正文裡的登入值先遮再節錄，照原文判斷章節重複', () async {
    const secret = 'fake-temporary-login';
    final (result, checked) = await _check(
      _FakeBookSourceService(
        chapters: (_) async {
          noteSecrets([secret]);
          return [
            for (var i = 1; i <= 12; i++)
              BookChapter(
                url: 'https://site.example/c/$i',
                title: '${'篇' * 30}$secret $i',
                index: i - 1,
              ),
          ];
        },
        content: (_) async => '${'文' * 22}$secret$_readable',
      ),
    );
    expect(checked.runtimeHealth.category, SourceHealthCategory.contentBroken);
    expect(result.message, contains('同一段文字'));
    expect(result.message, contains(hiddenSecret));
    expect(result.toMap().toString(), isNot(contains('fake-')));
  });

  test('a source that searches, opens and reads is healthy', () async {
    final (result, checked) = await _check(_FakeBookSourceService());

    expect(result.isHealthy, isTrue);
    expect(checked.runtimeHealth.category, SourceHealthCategory.healthy);
    expect(checked.bookSourceGroup, isNull);
  });

  test(
    'a new check drops the previous status tags but keeps user groups',
    () async {
      final (_, checked) = await _check(
        _FakeBookSourceService(),
        source: _source(group: '精選,$searchBrokenSourceGroupTag,異常'),
      );

      expect(checked.groupTags, {'精選'});
    },
  );

  // 更新時間是規則這一版的時間，校驗只標結果（同 Legado；匯入預覽靠它分新舊）。
  test('a check keeps when the rules were changed', () async {
    final (_, checked) = await _check(
      _FakeBookSourceService(),
      source: _source()..lastUpdateTime = 1000,
    );

    expect(checked.lastUpdateTime, 1000);
  });

  test('an empty search marks search broken, still readable', () async {
    final (result, checked) = await _check(
      _FakeBookSourceService(search: () async => const <SearchBook>[]),
    );

    expect(result.isHealthy, isFalse);
    expect(checked.groupTags, contains(searchBrokenSourceGroupTag));
    expect(checked.runtimeHealth.allowsSearch, isFalse);
    expect(checked.runtimeHealth.allowsReading, isTrue);
  });

  group('a search that returns the same books for any word', () {
    List<SearchBook> books(List<String> names) => [
      for (final (i, name) in names.indexed)
        SearchBook(
          bookUrl: 'https://site.example/book/$i',
          name: name,
          origin: 'https://site.example',
        ),
    ];
    final fixed = books(['熱門一', '熱門二', '熱門三', '熱門四', '熱門五', '熱門六']);

    test('marks search broken, still readable, and names the books', () async {
      final service = _FakeBookSourceService(
        search: () async => fixed,
        nonsense: () async => fixed,
      );
      final (result, checked) = await _check(service);

      expect(service.searchedKeys, ['我的', nonsenseKeyword]);
      expect(result.isHealthy, isFalse);
      expect(result.stage, 'search');
      expect(checked.groupTags, contains(searchBrokenSourceGroupTag));
      expect(checked.groupTags, contains(abnormalSourceGroupTag));
      expect(checked.runtimeHealth.allowsSearch, isFalse);
      expect(checked.runtimeHealth.allowsReading, isTrue);
      expect(result.message, contains(searchIgnoresKeywordMessage));
      expect(result.message, contains('熱門五'));
      expect(result.message, isNot(contains('熱門六')));
    });

    test('only the first five titles are compared', () async {
      final (result, _) = await _check(
        _FakeBookSourceService(
          search: () async => fixed,
          nonsense: () async => books(['熱門一', '熱門二', '熱門三', '熱門四', '熱門五']),
        ),
      );

      expect(result.isHealthy, isFalse);
    });

    test('other books for the impossible word are fine: a site may show its '
        'recommendations when nothing matches', () async {
      final (result, _) = await _check(
        _FakeBookSourceService(
          search: () async => fixed,
          nonsense: () async => books(['推薦一', '推薦二']),
        ),
      );

      expect(result.isHealthy, isTrue);
    });

    test('an error or a timeout for the impossible word passes: some rules '
        'fail when a site finds nothing, as in Legado', () async {
      for (final nonsense in <Future<List<SearchBook>> Function()>[
        () async => throw Exception("TypeError: cannot read property '1'"),
        () => Completer<List<SearchBook>>().future,
      ]) {
        final (result, checked) = await _check(
          _FakeBookSourceService(search: () async => fixed, nonsense: nonsense),
          config: _searchWithin(1),
        );

        expect(result.isHealthy, isTrue, reason: result.message);
        expect(checked.bookSourceGroup, isNull);
      }
    });
  });

  test('a site that blocks Night Reader quarantines the source', () async {
    for (final reason in [
      ChallengeNotPassedException(),
      HumanVerificationRequiredException(),
      SiteBlockedException(),
    ]) {
      final (result, checked) = await _check(
        _FakeBookSourceService(
          search: () => Future.error(
            DioException(
              requestOptions: RequestOptions(path: 'https://site.example'),
              type: DioExceptionType.unknown,
              error: reason,
              message: reason.message,
            ),
          ),
        ),
      );

      expect(checked.runtimeHealth.quarantined, isTrue, reason: reason.message);
      expect(checked.runtimeHealth.allowsReading, isFalse);
      expect(result.message, contains(reason.message));
    }
  });

  test('a search timeout quarantines the source', () async {
    final (_, checked) = await _check(
      _FakeBookSourceService(
        search: () => Future.error(TimeoutException('搜尋超時')),
      ),
    );

    expect(checked.groupTags, contains(quarantineSourceGroupTag));
    expect(checked.runtimeHealth.quarantined, isTrue);
    expect(checked.runtimeHealth.allowsReading, isFalse);
  });

  // #693：回應超過夜讀的大小上限不是網站一時的問題，重試只會再抓一次大的；
  // 標成異常、隔離，說明寫出上限。
  test(
    'a response over the size limit quarantines the source without retry',
    () async {
      var searches = 0;
      final (result, checked) = await _check(
        _FakeBookSourceService(
          search: () {
            searches++;
            return Future.error(
              DioException(
                requestOptions: RequestOptions(
                  path: 'https://site.example/search?q=我的',
                ),
                type: DioExceptionType.unknown,
                error: ResourceLimitException(
                  '這一頁的內容太大，超過夜讀的大小上限（24 MiB），沒有載入',
                ),
              ),
            );
          },
        ),
      );

      expect(searches, 1, reason: '超過大小上限不重試');
      expect(checked.groupTags, contains(quarantineSourceGroupTag));
      expect(checked.runtimeHealth.quarantined, isTrue);
      expect(result.message, contains('超過夜讀的大小上限'));
    },
  );

  test(
    'a stage running past the time limit says the limit and the keyword',
    () async {
      // 2026-11-13 范例书屋：搜尋要 48 秒，AI 不知道校驗只等 20 秒。
      final quick = _searchWithin(1);
      final (result, _) = await _check(
        _FakeBookSourceService(
          search: () => Completer<List<SearchBook>>().future,
        ),
        config: quick,
      );

      expect(
        result.diagnostics.join('\n'),
        contains('搜尋「我的」檢查超時：超過 1 秒（校驗設定的時限）'),
      );
    },
  );

  // #693：校驗等多久，書源程式就跑多久；跑不完是書源程式的問題，不是網站慢。
  test(
    'a rule program running past the stage is too long, not a timeout',
    () async {
      final quick = _searchWithin(1);
      final (result, checked) = await _check(
        _FakeBookSourceService(
          search: () async {
            final engine = JsEngine();
            try {
              engine.evaluate('while (true) {} 1');
            } finally {
              engine.dispose();
            }
            return const <SearchBook>[];
          },
        ),
        config: quick,
      );

      expect(checked.runtimeHealth.quarantined, isTrue);
      expect(result.message, contains('書源程式執行太久'));
      expect(result.message, isNot(contains('超時')));
    },
    skip:
        quickJsUnavailableReason() ??
        (JsInterruptFlag.supported ? null : '這個平台停不下正在跑的 JS'),
  );

  // 校驗一段 20 秒：網站慢、規則之前的請求用掉大半，規則開始時只剩一點
  // 點就被時限打斷，是網站慢，不是書源程式跑不完。時間用假的時鐘推進。
  group('when the stage runs out because the site was slow', () {
    final twenty = _searchWithin(20);
    late DateTime now;
    setUp(() {
      now = DateTime(2026, 12, 2);
      RuleJsBudget.clock = () => now;
      addTearDown(() => RuleJsBudget.clock = DateTime.now);
    });

    /// 規則 JS 每呼叫一次 `java.log`，假的時鐘走一秒。
    void logAdvancesClock() {
      final original = debugPrint;
      debugPrint = (message, {wrapWidth}) {
        if (message != null && message.startsWith('JS_LOG')) {
          now = now.add(const Duration(seconds: 1));
        }
      };
      addTearDown(() => debugPrint = original);
    }

    String runJs(String code) {
      final engine = JsEngine();
      try {
        return '${engine.evaluate(code)}';
      } finally {
        engine.dispose();
      }
    }

    test('a short rule after a 19.5 second answer is a timeout', () async {
      logAdvancesClock();
      final (result, _) = await _check(
        _FakeBookSourceService(
          search: () async {
            now = now.add(const Duration(milliseconds: 19500));
            runJs('java.log("解析"); "短的"');
            return const <SearchBook>[];
          },
        ),
        config: twenty,
      );

      final diagnostics = result.diagnostics.join('\n');
      expect(diagnostics, contains('搜尋「我的」檢查超時'));
      expect(result.message, isNot(contains('書源程式執行太久')));
    }, skip: quickJsUnavailableReason());

    test('a timeout the rule code catches still fails the stage', () async {
      final (result, _) = await _check(
        _FakeBookSourceService(
          search: () async {
            now = now.add(const Duration(seconds: 21));
            try {
              runJs('"只拿到一部分"');
            } on TimeoutException {
              // 例如目錄只拿到一部分就交出去。
            }
            return const <SearchBook>[];
          },
        ),
        config: twenty,
      );

      expect(result.diagnostics.join('\n'), contains('搜尋「我的」檢查超時'));
      expect(result.message, isNot(contains('書源程式執行太久')));
    }, skip: quickJsUnavailableReason());
  });

  test('a rule asking for web verification only marks the source', () async {
    final (_, checked) = await _check(
      _FakeBookSourceService(
        info: (_) => Future.error(
          SourceVerificationException(
            const SourceBrowseRequest(
              url: 'https://site.example/verify',
              title: '驗證',
              headers: {},
            ),
          ),
        ),
      ),
    );

    // 校驗不跳畫面、不隔離，只標狀態；書源照樣參加搜尋、照樣能開書，閱讀時
    // 遇到再去網頁上驗證（ADR 0038）。
    expect(checked.groupTags, contains(verificationRequiredSourceGroupTag));
    expect(checked.runtimeHealth.quarantined, isFalse);
    expect(checked.runtimeHealth.cleanupCandidate, isFalse);
    expect(checked.isSearchEnabledByRuntime, isTrue);
    expect(checked.isReadingEnabledByRuntime, isTrue);
  });

  test(
    'a login wall on the content marks the source as needing login',
    () async {
      final (_, checked) = await _check(
        _FakeBookSourceService(
          content: (_) async => throw LoginCheckException('正文需要登入後閱讀'),
        ),
      );

      expect(checked.groupTags, contains(loginRequiredSourceGroupTag));
      // 要登入是書源的狀態，不是壞掉：照樣參加搜尋、照樣能開書，不列入清理
      // （ADR 0038）。
      expect(checked.runtimeHealth.cleanupCandidate, isFalse);
      expect(checked.isSearchEnabledByRuntime, isTrue);
      expect(checked.isReadingEnabledByRuntime, isTrue);
    },
  );

  test('a readable chapter that mentions subscribing is healthy', () async {
    // 手机看书第一章的作者後記：抓得到的正文提到「订阅」不是登入牆。
    final (result, _) = await _check(
      _FakeBookSourceService(content: (_) async => '$_readable（在这里求收藏，求追更，订阅）'),
    );

    expect(result.isHealthy, isTrue);
  });

  // 付費章節不抓（ADR 0057）：只抽查免費章節。
  test('a paid chapter in the table of contents marks the whole source as '
      'paid, left out and up for removal, without reading it', () async {
    // 使用者 2026-11-13：只要有付費、VIP 章節就丟掉（ADR 0057）。
    final service = _FakeBookSourceService(
      chapters: (_) async => [
        BookChapter(url: 'https://site.example/1.html', title: '第一章'),
        BookChapter(
          url: 'https://site.example/2.html',
          title: '第二章',
          isVip: true,
        ),
      ],
    );
    final (result, checked) = await _check(service);

    expect(checked.groupTags, contains(paidSourceGroupTag));
    expect(checked.runtimeHealth.cleanupCandidate, isTrue);
    expect(checked.runtimeHealth.allowsSearch, isFalse);
    expect(checked.runtimeHealth.allowsReading, isFalse);
    expect(result.message, contains('目錄有付費章節: 第二章'));
    expect(service.contentRequests, isEmpty);
  });

  test('a book of only paid chapters is paid too', () async {
    final (_, checked) = await _check(
      _FakeBookSourceService(
        chapters: (_) async => [
          BookChapter(
            url: 'https://site.example/1.html',
            title: '第一章',
            isVip: true,
          ),
        ],
      ),
    );

    expect(checked.groupTags, contains(paidSourceGroupTag));
    expect(checked.groupTags, isNot(contains(loginRequiredSourceGroupTag)));
  });

  test('a VIP chapter the source marks as bought, or a title that only says '
      'VIP, keeps the source', () async {
    final service = _FakeBookSourceService(
      chapters: (_) async => [
        BookChapter(url: 'https://site.example/1.html', title: '第一章'),
        BookChapter(
          url: 'https://site.example/2.html',
          title: '第二章',
          isVip: true,
          isPay: true,
        ),
        BookChapter(url: 'https://site.example/3.html', title: '第三章 VIP包厢'),
      ],
    );
    final (result, checked) = await _check(service);

    expect(result.isHealthy, isTrue);
    expect(checked.groupTags, isNot(contains(paidSourceGroupTag)));
    expect(service.contentRequests, contains('第一章'));
  });

  // ADR 0057：章名的字樣只用來挑章，不單憑章名丟掉書源。每一章的章名都
  // 寫了 VIP 這類字樣、書源沒標付費時，照樣讀正文。
  test('when every title says VIP the chapters are still read', () async {
    final service = _FakeBookSourceService(
      chapters: (_) async => [
        BookChapter(url: 'https://site.example/1.html', title: 'VIP包廂'),
      ],
    );
    final (result, checked) = await _check(service);

    expect(service.contentRequests, contains('VIP包廂'));
    expect(result.isHealthy, isTrue);
    expect(checked.groupTags, isNot(contains(loginRequiredSourceGroupTag)));
  });

  test(
    'a book served as a download file marks a download-only source',
    () async {
      final (_, checked) = await _check(
        _FakeBookSourceService(
          info: (book) async =>
              book.copyWith(tocUrl: 'https://site.example/down/1.txt'),
        ),
      );

      expect(checked.groupTags, contains(downloadOnlySourceGroupTag));
      expect(checked.runtimeHealth.cleanupCandidate, isTrue);
    },
  );

  test(
    'short content in every probed chapter quarantines as content broken',
    () async {
      final service = _FakeBookSourceService(content: (_) async => '太短');
      final (result, checked) = await _check(service);

      expect(checked.groupTags, contains(contentBrokenSourceGroupTag));
      expect(checked.runtimeHealth.quarantined, isTrue);
      expect(result.message, contains('前 3 個候選章節'));
      expect(service.contentRequests, hasLength(3));
    },
  );

  test('one readable chapter is enough after a short one', () async {
    final service = _FakeBookSourceService(
      content: (chapter) async => chapter.title == '第1章' ? '太短' : _readable,
    );
    final (result, _) = await _check(service);

    expect(result.isHealthy, isTrue);
    expect(service.contentRequests, ['第1章', '第2章']);
  });

  group('chapters past the first are sampled too', () {
    // 使用者 2026-11-14：只看前段正文時，前幾章免費、後面付費，或後半段全是
    // 別本書的廣告的書源都會過。第 1 章照舊在前 5 章裡找第一個讀得到的，
    // 再抽中段、後段（50%、75%、90%）；章名寫了 VIP 這類字樣的優先抽。
    List<BookChapter> book(int count, {Set<int> vipTitles = const {}}) => [
      for (var i = 0; i < count; i++)
        BookChapter(
          url: 'https://site.example/book/1/$i.html',
          title: '第${i + 1}章${vipTitles.contains(i) ? ' VIP' : ''}',
          index: i,
        ),
    ];
    // 真正的章節有幾千字，跟別章共用的一句只佔一小段。
    String chapterText(BookChapter chapter) {
      final i = chapter.index;
      return '${chapter.title}的正文。$_readable這一章講的是第$i件事：主角在第$i天'
          '走進第$i座城，遇見第$i個人，聽他說了第$i個故事，跟別章都不一樣。';
    }

    test('the whole table of contents is read, so the samples are the '
        'book\'s middle and end', () async {
      // 2026-11-14 改前改後整批校驗：目錄原本只讀前 8 章，「中後段」抽到的是
      // 第 6～8 章；第 8 章沒有下一章當停止點，跟著「下一章」走的翻頁規則一路
      // 翻到 100 頁上限，47 個書源判成逾時。
      final service = _FakeBookSourceService(
        chapters: (_) async => book(40),
        content: (chapter) async => chapterText(chapter),
      );
      await _check(service);

      expect(service.tocLimits, everyElement(isNull));
      // 目錄有一頁抓不到時不拿殘缺的目錄抽樣（程式審查）。
      expect(service.tocComplete, everyElement(isTrue));
    });

    test('a whole book that reads fine at every sample is healthy', () async {
      final service = _FakeBookSourceService(
        chapters: (_) async => book(40),
        content: (chapter) async => chapterText(chapter),
      );
      final (result, _) = await _check(service);

      expect(result.isHealthy, isTrue);
      expect(service.contentRequests, ['第1章', '第21章', '第31章', '第37章']);
    });

    test('a broken chapter in the middle marks the content broken', () async {
      final service = _FakeBookSourceService(
        chapters: (_) async => book(40),
        content: (chapter) async => chapter.index == 20 || chapter.index == 21
            ? ''
            : chapterText(chapter),
      );
      final (result, checked) = await _check(service);

      expect(checked.groupTags, contains(contentBrokenSourceGroupTag));
      expect(result.message, contains('第21章'));
    });

    test(
      'when several later chapters fail at once, the result names one',
      () async {
        // 2026-11-14 整批校驗：三章同時抓都失敗時，結論串成三段一長串。
        final service = _FakeBookSourceService(
          chapters: (_) async => book(40),
          content: (chapter) async =>
              chapter.index < 5 ? chapterText(chapter) : '',
        );
        final (result, _) = await _check(service);

        expect('正文內容過短或為空'.allMatches(result.message).length, 1);
      },
    );

    test('a short notice among the samples of a short book falls back to the '
        'next chapter', () async {
      // 程式審查：8 章的書抽第 6、7、8 章，第 6 章是短公告；同時抓時第 7 章
      // 已被別的抽樣佔走，往後試不到，就判失效。
      final service = _FakeBookSourceService(
        chapters: (_) async => book(8),
        content: (chapter) async =>
            chapter.index == 5 ? '請假一天' : chapterText(chapter),
      );
      final (result, _) = await _check(service);

      expect(result.isHealthy, isTrue);
    });

    test('an author\'s note shared by chapters with repeated lines is not '
        'half of them', () async {
      // 程式審查：章內重複的句子先去重再算比例，作者的話實際只佔 18%，
      // 卻算成 70%，還因為「訂閱」被判成付費。
      const note = '作者的話：感謝各位讀者長期以來的支持與鼓勵，歡迎訂閱並繼續關注本書';
      final service = _FakeBookSourceService(
        chapters: (_) async => book(40),
        content: (chapter) async {
          final line = '第${chapter.index}章的主角又說了同一句台詞';
          return '${List.filled(10, line).join('。')}。$note';
        },
      );
      final (result, _) = await _check(service);

      expect(result.isHealthy, isTrue);
    });

    test('a short sampled chapter is followed by the next one', () async {
      final service = _FakeBookSourceService(
        chapters: (_) async => book(40),
        content: (chapter) async =>
            chapter.index == 20 ? '請假一天' : chapterText(chapter),
      );
      final (result, _) = await _check(service);

      expect(result.isHealthy, isTrue);
      expect(service.contentRequests, contains('第22章'));
    });

    test(
      'later chapters that are the same paid notice mark the source paid',
      () async {
        const notice =
            '本章为VIP章节，订阅后即可阅读全文。开通会员可免费阅读全站作品，'
            '每日签到还能领取阅读币，快来支持作者吧！';
        final service = _FakeBookSourceService(
          chapters: (_) async => book(40),
          content: (chapter) async => chapter.index < 25
              ? chapterText(chapter)
              : '${chapter.title}\n$notice',
        );
        final (result, checked) = await _check(service);

        expect(checked.groupTags, contains(paidSourceGroupTag));
        expect(result.message, contains('付費提示'));
        // 結論附上那段共同文字的開頭，人和 AI 都核對得了。
        expect(result.message, contains('本章为VIP章节'));
      },
    );

    test(
      'a chapter that runs on into another is told so, not called paid',
      () async {
        // 2026-11-14 改後整批校驗：独行小说第 97 章 26,810 字、把第 98 章也抓
        // 進來（下一頁的規則跨到下一章）；何以笙箫默同樣，共同的故事裡有一句
        // 頁尾帶「訂閱」，原本被判成付費提示。
        final service = _FakeBookSourceService(
          chapters: (_) async => book(40),
          content: (chapter) async {
            if (chapter.index != 30) return chapterText(chapter);
            // 真的跨章：第 97 章 26,810 字裡 23,723 字是第 98 章。
            final next = book(40)[36];
            return '${chapter.title}的開頭。${chapterText(next)}歡迎訂閱本書。';
          },
        );
        final (result, checked) = await _check(service);

        expect(checked.groupTags, isNot(contains(paidSourceGroupTag)));
        expect(checked.groupTags, contains(contentBrokenSourceGroupTag));
        expect(result.message, contains('第31章的正文把第37章也抓進來了'));
      },
    );

    test('later chapters repeating the same other text mark the content '
        'broken', () async {
      // 看到後半段整章是別本書的廣告、一章一章重複的書。
      const ad =
          '推荐阅读：《都市夜行医》林安意外获得上古传承，从此纵横都市。'
          '《山河旧梦》少年林远重回八百年后。《星河破晓》秦川三十年河东。';
      final service = _FakeBookSourceService(
        chapters: (_) async => book(40),
        content: (chapter) async =>
            chapter.index < 25 ? chapterText(chapter) : ad,
      );
      final (result, checked) = await _check(service);

      expect(checked.groupTags, contains(contentBrokenSourceGroupTag));
      expect(result.message, contains('重複'));
    });

    test('chapters titled VIP are sampled first and their shared notice '
        'marks the source paid', () async {
      const notice =
          '该章节为付费章节，请购买后阅读。购买后可永久阅读本章内容，'
          '支持正版，支持作者，感谢您的支持与理解。';
      final service = _FakeBookSourceService(
        chapters: (_) async => book(40, vipTitles: {32, 33}),
        content: (chapter) async =>
            chapter.title.contains('VIP') ? notice : chapterText(chapter),
      );
      final (_, checked) = await _check(service);

      expect(service.contentRequests, containsAll(['第33章 VIP', '第34章 VIP']));
      expect(checked.groupTags, contains(paidSourceGroupTag));
    });
  });

  test('an empty TOC quarantines as TOC broken', () async {
    final (_, checked) = await _check(
      _FakeBookSourceService(chapters: (_) async => const <BookChapter>[]),
    );

    expect(checked.groupTags, contains(tocBrokenSourceGroupTag));
    expect(checked.runtimeHealth.quarantined, isTrue);
  });

  group('a domain that no longer resolves', () {
    DioException lookupFailed() => DioException(
      requestOptions: RequestOptions(path: 'https://gone.example/s'),
      type: DioExceptionType.connectionError,
      error: const SocketException(
        "Failed host lookup: 'gone.example'",
        osError: OSError('No address associated with hostname', 7),
      ),
    );

    test('marks the site gone at once, without retrying', () async {
      var attempts = 0;
      final service = _FakeBookSourceService(
        search: () async {
          attempts++;
          throw lookupFailed();
        },
      );
      final (result, source) = await _check(service);

      expect(attempts, 1);
      expect(result.message, contains('網域查不到'));
      expect(source.groupTags, containsAll(['異常', '網站失效', '已隔離']));
      expect(source.groupTags, isNot(contains('校驗超時')));
      expect(source.runtimeHealth.label, '網站失效');
    });

    test(
      'is only a connection problem when the phone itself is offline',
      () async {
        final service = _FakeBookSourceService(
          search: () async => throw lookupFailed(),
        );
        final (_, source) = await _check(service, networkUp: false);

        expect(source.groupTags, isNot(contains('網站失效')));
        expect(source.runtimeHealth.quarantined, isTrue);
      },
    );
  });

  group('a site that refuses the connection or fails the TLS handshake', () {
    // 2026-11-13 示范文、示范乡①：連線被拒與加密連線失敗原本都標「校驗超時」。
    DioException refused() => DioException(
      requestOptions: RequestOptions(path: 'https://m.site.example/s'),
      type: DioExceptionType.connectionError,
      message: 'The connection errored: Connection refused',
      error: SocketException(
        'Connection refused',
        osError: const OSError('Connection refused', 111),
        address: InternetAddress('38.63.223.204'),
        port: 54550,
      ),
    );
    DioException handshake() => DioException(
      requestOptions: RequestOptions(path: 'https://m.site.example/s'),
      error: const HandshakeException(
        'Handshake error in client',
        OSError('WRONG_VERSION_NUMBER', 1),
      ),
    );

    for (final (name, error) in [
      ('refused', refused),
      ('failed handshake', handshake),
    ]) {
      test('$name is a site problem, not a timeout', () async {
        final (result, source) = await _check(
          _FakeBookSourceService(search: () async => throw error()),
        );

        expect(source.runtimeHealth.label, '上游異常');
        expect(source.groupTags, isNot(contains('校驗超時')));
        expect(result.message, isNot(contains('超時')));
      });
    }

    test('the local port is not written as the site\'s port', () async {
      final (result, _) = await _check(
        _FakeBookSourceService(search: () async => throw refused()),
      );

      expect(result.message, contains('Connection refused'));
      expect(result.message, isNot(contains('54550')));
      expect(result.message, contains('m.site.example:443'));
    });
  });

  test('a request that times out by itself is retried once', () async {
    for (final type in [
      DioExceptionType.connectionTimeout,
      DioExceptionType.receiveTimeout,
    ]) {
      for (final recovers in [true, false]) {
        var tries = 0;
        final (result, checked) = await _check(
          _FakeBookSourceService(
            info: (book) async {
              if (++tries > 1 && recovers) return book;
              throw DioException(
                requestOptions: RequestOptions(path: 'https://site.example/b'),
                type: type,
              );
            },
          ),
        );

        expect(tries, 2);
        expect(result.isHealthy, recovers, reason: result.logs.join('\n'));
        if (!recovers) {
          expect(checked.runtimeHealth.label, timeoutSourceGroupTag);
        }
      }
    }
  });

  test('a dropped connection is retried once before judging', () async {
    var attempts = 0;
    final service = _FakeBookSourceService(
      content: (_) async {
        if (attempts++ == 0) {
          throw DioException(
            requestOptions: RequestOptions(path: 'https://site.example/1'),
            type: DioExceptionType.connectionError,
          );
        }
        return _readable;
      },
    );
    final (result, _) = await _check(service);

    expect(result.isHealthy, isTrue);
    expect(service.contentRequests, ['第1章', '第1章']);
    expect(result.logs, contains(contains('重試一次')));
  });

  test('an empty response that breaks JSON.parse is retried once', () async {
    var attempts = 0;
    final service = _FakeBookSourceService(
      chapters: (book) async {
        if (attempts++ == 0) {
          _siteAnswered(200, '');
          throw ParsingException(
            '解析字串失敗',
            originalError: RuleJsException(
              'SyntaxError: unexpected end of input',
              code: 'JSON.parse(result)',
            ),
          );
        }
        return [BookChapter(url: 'https://site.example/1.html', title: '一')];
      },
    );
    final (result, _) = await _check(service);

    expect(result.isHealthy, isTrue);
    expect(service.tocRequests, hasLength(2));
  });

  test('a 503 the rule JS fetched itself is retried once', () async {
    // 規則 JS 用 java.ajax 抓 API：503 的錯誤頁交給規則，規則解析 JSON 失敗；
    // 校驗看的是網站回了 503，不是解析錯誤的文字。
    var attempts = 0;
    final service = _FakeBookSourceService(
      chapters: (book) async {
        if (attempts++ == 0) {
          _siteAnswered(503, '<html>Service Unavailable</html>');
          throw ParsingException(
            '解析字串失敗',
            originalError: RuleJsException("SyntaxError: unexpected token '<'"),
          );
        }
        return [BookChapter(url: 'https://site.example/1.html', title: '一')];
      },
    );
    final (result, _) = await _check(service);

    expect(result.isHealthy, isTrue);
    expect(service.tocRequests, hasLength(2));
  });

  test('an empty TOC from an empty page is fetched again', () async {
    var attempts = 0;
    final service = _FakeBookSourceService(
      chapters: (book) async {
        if (attempts++ == 0) {
          _siteAnswered(200, '');
          return const <BookChapter>[];
        }
        return [BookChapter(url: 'https://site.example/1.html', title: '一')];
      },
    );
    final (result, _) = await _check(service);

    expect(result.isHealthy, isTrue);
    expect(service.tocRequests, hasLength(2));
  });

  test('an empty TOC from a page with content is not retried', () async {
    final service = _FakeBookSourceService(
      chapters: (book) async {
        _siteAnswered(200, '<html><body>沒有章節</body></html>');
        return const <BookChapter>[];
      },
    );
    final (_, checked) = await _check(service);

    expect(checked.groupTags, contains(tocBrokenSourceGroupTag));
    expect(service.tocRequests, hasLength(1));
  });

  test(
    'a TOC retry fetches again instead of reusing the stored page',
    () async {
      // 詳情頁和目錄是同一頁：詳情那一段網站回了空白，存下的頁面就是壞的。
      final pagesSeen = <String?>[];
      final service = _FakeBookSourceService(
        info: (book) async {
          _siteAnswered(200, '');
          return book.copyWith()..tocHtml = '';
        },
        chapters: (book) async {
          pagesSeen.add(book.tocHtml);
          return book.tocHtml == null
              ? [BookChapter(url: 'https://site.example/1.html', title: '一')]
              : const <BookChapter>[];
        },
      );
      final (result, _) = await _check(service);

      expect(result.isHealthy, isTrue);
      expect(pagesSeen, ['', null]);
    },
  );

  test('a rule error is not retried and its diagnosis shows the JS', () async {
    final service = _FakeBookSourceService(
      chapters: (_) async => throw ParsingException(
        '解析字串失敗',
        originalError: RuleJsException(
          'SyntaxError: invalid increment/decrement operand',
          code: 'java.put("bid",2024--01)',
        ),
      ),
    );
    final (result, checked) = await _check(service);

    expect(checked.groupTags, contains(tocBrokenSourceGroupTag));
    expect(service.tocRequests, hasLength(1));
    expect(result.diagnostics.single, contains('java.put("bid",2024--01)'));
  });

  test('a timeout is not retried: a slow site is just as slow again', () async {
    var searches = 0;
    await _check(
      _FakeBookSourceService(
        search: () {
          searches++;
          return Future.error(TimeoutException('搜尋超時'));
        },
      ),
    );

    expect(searches, 1);
  });

  group('when the first book will not open', () {
    final twoBooks = [
      for (final (i, name) in ['第一本', '第二本'].indexed)
        SearchBook(
          bookUrl: 'https://site.example/book/${i + 1}',
          name: name,
          origin: 'https://site.example',
        ),
    ];

    test('a second book that opens keeps the source healthy', () async {
      final service = _FakeBookSourceService(
        search: () async => twoBooks,
        chapters: (book) async => book.name == '第一本'
            ? const <BookChapter>[]
            : [BookChapter(url: 'https://site.example/2/1.html', title: '一')],
      );
      final (result, checked) = await _check(service);

      expect(result.isHealthy, isTrue);
      expect(checked.runtimeHealth.quarantined, isFalse);
      expect(service.tocRequests, ['第一本', '第二本']);
    });

    test('a second book that also fails quarantines the source', () async {
      final service = _FakeBookSourceService(
        search: () async => twoBooks,
        chapters: (_) async => const <BookChapter>[],
      );
      final (_, checked) = await _check(service);

      expect(checked.groupTags, contains(tocBrokenSourceGroupTag));
      expect(checked.runtimeHealth.quarantined, isTrue);
      expect(service.tocRequests, ['第一本', '第二本']);
    });

    // #693：再試一次、換一本書，書源程式一樣跑不完。
    test('a rule that runs too long is not a reason to try another', () async {
      final service = _FakeBookSourceService(
        search: () async => twoBooks,
        chapters: (_) async => throw ParsingException(
          '解析目錄失敗',
          originalError: RuleJsResourceLimitException(RuleJsLimit.time),
        ),
      );
      final (result, checked) = await _check(service);

      expect(checked.runtimeHealth.quarantined, isTrue);
      expect(result.message, contains('書源程式執行太久'));
      expect(service.tocRequests, ['第一本']);
    });

    test('a book needing login is not a reason to try another', () async {
      final service = _FakeBookSourceService(
        search: () async => twoBooks,
        content: (_) async => throw LoginCheckException('正文需要登入後閱讀'),
      );
      final (_, checked) = await _check(service);

      expect(checked.groupTags, contains(loginRequiredSourceGroupTag));
      expect(service.tocRequests, ['第一本']);
    });
  });

  test('a diagnosis lists the requests and what the site answered', () async {
    final service = _FakeBookSourceService(
      chapters: (_) async {
        final uri = Uri.parse('https://mirror.example/api/toc');
        recordRequestUrl('GET', uri);
        recordResponse(
          Response<dynamic>(
            requestOptions: RequestOptions(path: uri.toString()),
            statusCode: 200,
            data: '',
            headers: Headers.fromMap({
              Headers.contentTypeHeader: ['application/json'],
            }),
          ),
        );
        return const <BookChapter>[];
      },
    );
    final (result, _) = await _check(service);

    expect(
      result.diagnostics.single,
      allOf(
        contains('https://mirror.example/api/toc'),
        contains('← https://mirror.example/api/toc 200 application/json，0 字'),
      ),
    );
  });

  // AI 修書源的開場校驗：診斷的回應開頭截字前先遮秘密，跨過截字處的秘密
  // 兩半都不留（#529 第 47 條）。
  test('a diagnosis hides a secret before cutting a response short', () async {
    const left = 'LEFTq7Wk';
    const right = 'RIGHTz3Pm';
    final service = _FakeBookSourceService(
      chapters: (_) async {
        final uri = Uri.parse('https://mirror.example/api/toc');
        recordRequestUrl('GET', uri);
        recordResponse(
          Response<dynamic>(
            requestOptions: RequestOptions(path: uri.toString()),
            statusCode: 200,
            data: '${'x' * (RequestLog.diagnosisPreview - 4)}$left$right',
          ),
        );
        return const <BookChapter>[];
      },
    );
    final result = await SourceChecker(
      source: _source(),
      config: _searchOnly,
      service: service,
      networkCheck: () async => true,
      secrets: const {'$left$right'},
    ).run();

    final diagnosis = result.diagnostics.join('\n');
    expect(diagnosis, contains('https://mirror.example/api/toc'));
    expect(diagnosis, isNot(contains(left.substring(0, 4))));
    expect(diagnosis, isNot(contains(right)));
  });

  test('an unsupported source is filtered before any request', () async {
    final service = _FakeBookSourceService(
      search: () => fail('unsupported sources should not be searched'),
    );
    final (_, checked) = await _check(
      service,
      source: _source(name: '某某影視')..bookSourceType = SourceType.video,
    );

    expect(checked.groupTags, contains(nonNovelSourceGroupTag));
    expect(checked.runtimeHealth.cleanupCandidate, isTrue);
  });

  group('the chapter content decides the kind', () {
    const pictures =
        '　　<img src="https://img.example/1.jpg">\n'
        '　　<img src="https://img.example/2.jpg">\n'
        '　　<img src="https://img.example/3.jpg">';
    final prose = '　　${'夜色很深，' * 60}';

    test('a text source whose chapters are pictures becomes a comic '
        'source', () async {
      final (result, checked) = await _check(
        _FakeBookSourceService(content: (_) async => pictures),
      );

      expect(result.isHealthy, isTrue);
      expect(checked.sourceKind, BookSourceKind.comic);
      expect(checked.runtimeHealth.cleanupCandidate, isFalse);
      expect(result.logs.join('\n'), contains('改寫書源類型'));
    });

    test(
      'a comic source is checked like any other and stays a comic',
      () async {
        final service = _FakeBookSourceService(content: (_) async => pictures);
        final (result, checked) = await _check(
          service,
          source: _source(name: '某某漫畫')..bookSourceType = 2,
        );

        expect(result.isHealthy, isTrue);
        expect(service.contentRequests, isNotEmpty);
        expect(checked.bookSourceType, 2);
      },
    );

    test('an aggregate source keeps its type whatever its chapters are; '
        'its book decides an unclear chapter', () async {
      // 聚合源切在漫畫模式：正文是圖片，書源類型照作者寫的 0。
      final aggregate = _source(name: '聚合')
        ..ruleToc = TocRule(chapterList: '<js>book.type = 64; result</js>');
      final (result, checked) = await _check(
        _FakeBookSourceService(content: (_) async => pictures),
        source: aggregate,
      );

      expect(result.isHealthy, isTrue);
      expect(checked.bookSourceType, SourceType.book);
      expect(result.logs.join('\n'), isNot(contains('改寫書源類型')));
    });

    test('a comic source whose chapters are prose becomes a novel', () async {
      final (_, checked) = await _check(
        _FakeBookSourceService(content: (_) async => prose),
        source: _source(name: '範例漫畫網')
          ..bookSourceType = 2
          ..lastUpdateTime = 1000,
      );

      expect(checked.sourceKind, BookSourceKind.novel);
      // 類型是規則的一部分：改了就是新的一版，匯到別台才認得出來。
      expect(checked.lastUpdateTime, greaterThan(1000));
    });

    test('an unclear chapter keeps the type', () async {
      final (result, checked) = await _check(
        _FakeBookSourceService(
          content: (_) async => '<img src="https://img.example/1.jpg">',
        ),
        source: _source()..bookSourceType = 2,
      );

      expect(result.isHealthy, isTrue);
      expect(checked.bookSourceType, 2);
    });

    test('a comic source without pictures has broken content', () async {
      final (_, checked) = await _check(
        _FakeBookSourceService(content: (_) async => ''),
        source: _source()..bookSourceType = 2,
      );

      expect(checked.groupTags, contains(contentBrokenSourceGroupTag));
      expect(checked.bookSourceType, 2);
    });
  });

  group('a source whose keyword finds nothing', () {
    BookSource source({String? explore = '排行::/rank'}) =>
        _source()..exploreUrl = explore;
    SearchBook book(String name) => SearchBook(
      bookUrl: 'https://site.example/book/$name',
      name: name,
      origin: 'https://site.example',
    );
    Future<String> pictures(BookChapter _) async =>
        '<img src="https://img.example/1.jpg">\n'
        '<img src="https://img.example/2.jpg">';

    test(
      'is searched again with a title from its own discovery page',
      () async {
        for (final (keyword, type) in [
          (null, SourceType.book),
          ('書源自己寫的', SourceType.book),
          (null, SourceType.image),
        ]) {
          final service = _FakeBookSourceService(
            searchFor: (key) async => key == '站上的書' ? [book(key)] : [],
            explore: () async => [book(' '), book('站上的書'), book('第二本')],
            content: type == SourceType.image ? pictures : null,
          );
          final checking = source()
            ..ruleSearch = SearchRule(checkKeyWord: keyword);
          final (result, _) = await _check(service, source: checking);

          expect(result.isHealthy, isTrue, reason: result.logs.join('\n'));
          expect(service.searchedKeys, [
            keyword ?? '我的',
            '站上的書',
            nonsenseKeyword,
          ]);
          expect(service.exploredUrls, ['/rank']);
          expect(service.contentRequests, isNotEmpty);
        }
      },
    );

    test('still fails when any word brings the same books back', () async {
      final (result, checked) = await _check(
        _FakeBookSourceService(
          searchFor: (key) async => key == '站上的書' ? [book('固定')] : [],
          nonsense: () async => [book('固定')],
          explore: () async => [book('站上的書')],
        ),
        source: source(),
      );

      expect(checked.runtimeHealth.category, SourceHealthCategory.searchBroken);
      expect(result.message, contains(searchIgnoresKeywordMessage));
      expect(result.message, contains('站上的書'));
    });

    for (final (name, exploreUrl, explore, again) in [
      ('has no discovery page', null, null, null),
      (
        'has a discovery page without books',
        '排行::/rank',
        () async => <SearchBook>[],
        null,
      ),
      (
        'has a discovery page whose books have no title',
        '排行::/rank',
        () async => [book('')],
        null,
      ),
      (
        'has a discovery page that fails',
        '排行::/rank',
        () async => throw StateError('壞掉'),
        null,
      ),
      (
        'finds nothing by that title either',
        '排行::/rank',
        () async => [book('站上的書')],
        () async => <SearchBook>[],
      ),
      (
        'fails to search that title',
        '排行::/rank',
        () async => [book('站上的書')],
        () async => throw StateError('壞掉'),
      ),
    ]) {
      test('keeps the empty search conclusion when it $name', () async {
        final (result, checked) = await _check(
          _FakeBookSourceService(
            searchFor: (key) async => key == '站上的書' ? await again!() : const [],
            explore: explore,
          ),
          source: source(explore: exploreUrl),
        );

        expect(result.message, '搜尋: 搜尋結果為空 (我的)');
        expect(result.diagnostics, hasLength(1));
        expect(
          checked.runtimeHealth.category,
          SourceHealthCategory.searchBroken,
        );
        expect(checked.runtimeHealth.allowsReading, isTrue);
      });
    }

    test('is not searched again when the search itself fails', () async {
      final service = _FakeBookSourceService(
        searchFor: (_) async => throw StateError('壞掉'),
        explore: () async => [book('站上的書')],
      );
      await _check(service, source: source());

      expect(service.exploredUrls, isEmpty);
      expect(service.searchedKeys, ['我的']);
    });

    test('is not searched again when the keyword finds books', () async {
      final service = _FakeBookSourceService(
        explore: () async => [book('站上的書')],
      );
      final (result, _) = await _check(service, source: source());

      expect(result.isHealthy, isTrue);
      expect(service.exploredUrls, isEmpty);
      expect(service.searchedKeys, ['我的', nonsenseKeyword]);
    });

    test('has its discovery page fetched only once', () async {
      final service = _FakeBookSourceService(
        searchFor: (key) async => key == '站上的書' ? [book(key)] : [],
        explore: () async => [book('站上的書')],
      );
      final (result, _) = await _check(
        service,
        source: source(),
        config: const IsolateCheckConfig(
          keyword: '我的',
          timeoutSeconds: 5,
          checkSearch: true,
          checkDiscovery: true,
          checkInfo: true,
          checkCategory: true,
          checkContent: true,
        ),
      );

      expect(result.isHealthy, isTrue, reason: result.logs.join('\n'));
      expect(service.exploredUrls, ['/rank']);
    });
  });

  group('a picture of the first chapter is really opened', () {
    const first = 'https://img.example/1.jpg';
    const second = 'https://img.example/2.jpg';
    const pictures =
        '<img src="$first">\n<img src="$second">\n'
        '<img src="https://img.example/3.jpg">';
    BookSource comic() => _source()..bookSourceType = SourceType.image;

    Future<(SourceCheckIsolateResult, BookSource, List<String>)> open(
      Future<Uint8List> Function(String url) image, {
      String content = pictures,
      BookSource? source,
      bool networkUp = true,
    }) async {
      final asked = <String>[];
      final (result, checked) = await _check(
        _FakeBookSourceService(content: (_) async => content),
        source: source ?? comic(),
        networkUp: networkUp,
        image: (url) {
          asked.add(url);
          return image(url);
        },
      );
      return (result, checked, asked);
    }

    test('one that opens is enough', () async {
      final (result, _, asked) = await open(
        (_) async => stripedPng(2, 2, 0, 0),
      );

      expect(result.isHealthy, isTrue, reason: result.logs.join('\n'));
      expect(asked, [first]);
    });

    test('a broken first one is followed by another', () async {
      final (result, _, asked) = await open(
        (url) async => url == first
            ? throw FormatException('網站回的不是圖：$url')
            : stripedPng(2, 2, 0, 0),
      );

      expect(result.isHealthy, isTrue, reason: result.logs.join('\n'));
      expect(asked, [first, second]);
    });

    test('two broken ones mark the content broken and say why', () async {
      final (result, checked, asked) = await open((url) async {
        _siteAnswered(200, '第 ${url == first ? 1 : 2} 張');
        throw FormatException('網站回的不是圖：$url');
      });

      expect(asked, [first, second]);
      expect(result.stage, 'content');
      expect(result.message, '正文: 第1章的圖片打不開：網站回的不是圖');
      expect(checked.groupTags, contains(contentBrokenSourceGroupTag));
      expect(
        result.diagnostics.single,
        allOf(contains('第 1 張'), contains('第 2 張')),
      );
    });

    test('two pictures that time out are asked for once each', () async {
      final (result, checked, asked) = await open(
        (url) async => throw DioException(
          requestOptions: RequestOptions(path: url),
          type: DioExceptionType.receiveTimeout,
        ),
      );

      expect(asked, [first, second]);
      expect(checked.runtimeHealth.label, timeoutSourceGroupTag);
      expect(result.message, contains('圖片打不開'));
    });

    test('a chapter with a single picture tries only that one', () async {
      for (final content in [
        '<img src="$first">',
        '<img src="$first">\n<img src="$first">',
      ]) {
        final (result, _, asked) = await open(
          (url) async => throw FormatException('網站回的不是圖：$url'),
          content: content,
        );
        expect(result.isHealthy, isFalse);
        expect(asked, [first]);
      }
    });

    test('an embedded picture or its address decides nothing: the text of the '
        'address stays out of the result', () async {
      const embedded = 'data:image/png;base64,Y2xvdWRmbGFyZSB0aW1lb3V0';
      final (result, checked, _) = await open(
        (url) async => throw FormatException('網站回的不是圖：$url cloudflare timeout'),
        content: '<img src="$embedded">',
      );

      expect(checked.groupTags, contains(contentBrokenSourceGroupTag));
      expect(result.toMap().toString(), isNot(contains('Y2xvdWRm')));
    });

    test('a blocked site, a timeout and a phone without network keep their own '
        'labels', () async {
      DioException dio(Object error) => DioException(
        requestOptions: RequestOptions(path: first),
        error: error,
      );
      for (final (error, networkUp, label) in [
        (dio(SiteBlockedException()), true, upstreamBlockedSourceGroupTag),
        (TimeoutException('太慢'), true, timeoutSourceGroupTag),
        (
          dio(const SocketException('Failed host lookup: img.example')),
          false,
          upstreamBlockedSourceGroupTag,
        ),
        (
          dio(const SocketException('Failed host lookup: img.example')),
          true,
          siteBrokenSourceGroupTag,
        ),
      ]) {
        final (result, checked, _) = await open(
          (_) async => throw error,
          networkUp: networkUp,
        );
        expect(checked.runtimeHealth.label, label, reason: result.message);
        expect(result.message, contains('圖片打不開'));
      }
    });

    test('a novel that opens with a chapter of broken illustrations stays a '
        'novel', () async {
      for (final chapters in [12, 3]) {
        final asked = <String>[];
        final (result, checked) = await _check(
          _FakeBookSourceService(
            chapters: (_) async => [
              for (var i = 0; i < chapters; i++)
                BookChapter(
                  url: 'https://site.example/c/$i',
                  title: i == 0 ? '插圖' : '第$i章',
                  index: i,
                ),
            ],
            content: (chapter) async => chapter.title == '插圖'
                ? pictures
                : '　　${'${chapter.title}的夜色很深，' * 60}',
          ),
          source: _source(),
          image: (url) async {
            asked.add(url);
            throw FormatException('網站回的不是圖：$url');
          },
        );

        expect(asked, isEmpty);
        expect(result.isHealthy, isTrue, reason: result.logs.join('\n'));
        // 只抽得到開頭那一章時，類型照舊照它看起來的改（ADR 0051）。
        if (chapters == 12) {
          expect(checked.bookSourceType, SourceType.book);
        }
      }
    });

    test('a source marked as novels whose every sample is pictures is a comic '
        'and has one opened', () async {
      final asked = <String>[];
      final (result, checked) = await _check(
        _FakeBookSourceService(
          chapters: (_) async => [
            for (var i = 1; i <= 12; i++)
              BookChapter(
                url: 'https://site.example/c/$i',
                title: '第$i章',
                index: i - 1,
              ),
          ],
          content: (_) async => pictures,
        ),
        source: _source(),
        image: (url) async {
          asked.add(url);
          throw FormatException('網站回的不是圖：$url');
        },
      );

      expect(asked, [first, second]);
      expect(checked.bookSourceType, SourceType.image);
      expect(result.message, contains('圖片打不開'));
    });

    test('novels, audiobooks and aggregates open none', () async {
      for (final (source, content) in [
        (_source(), _readable),
        (_source(), '$_readable\n<img src="$first">'),
        (
          _source()..bookSourceType = SourceType.audio,
          'https://a.example/1.mp3',
        ),
        (comic(), '　　${'夜色很深，' * 60}'),
        (
          comic()
            ..ruleToc = TocRule(chapterList: '<js>book.type = 64; result</js>'),
          pictures,
        ),
      ]) {
        final (result, _, asked) = await open(
          (_) async => throw StateError('不該抓圖'),
          source: source,
          content: content,
        );
        expect(result.isHealthy, isTrue, reason: result.logs.join('\n'));
        expect(asked, isEmpty);
      }
    });
  });

  group('picture addresses without an extension', () {
    Future<(SourceCheckIsolateResult, BookSource)> read(
      int type,
      String Function(BookChapter chapter) content, {
      int chapters = 3,
    }) => _check(
      _FakeBookSourceService(
        chapters: (_) async => [
          for (var i = 1; i <= chapters; i++)
            BookChapter(
              url: 'https://site.example/c/$i',
              title: '第$i章',
              index: i - 1,
            ),
        ],
        content: (chapter) async => content(chapter),
      ),
      source: _source()..bookSourceType = type,
    );

    test('are pictures to a comic source, as in the comic reader', () async {
      final (result, checked) = await read(
        SourceType.image,
        (_) => 'https://img.example/get?id=1\nhttps://img.example/get?id=2',
      );

      expect(result.isHealthy, isTrue, reason: result.logs.join('\n'));
      expect(checked.bookSourceType, SourceType.image);
    });

    test('that differ only after the question mark are not the same chapter '
        'again', () async {
      for (final pages in [1, 2]) {
        for (final tag in [false, true]) {
          final (result, _) = await read(SourceType.image, (chapter) {
            final id = chapter.url.split('/').last;
            return [
              for (var page = 1; page <= pages; page++)
                if ('https://img.example/a/long/way/to/get?id=$id-$page'
                    case final url)
                  tag ? '<img src="$url">' : url,
            ].join('\n');
          }, chapters: 12);

          expect(result.isHealthy, isTrue, reason: result.message);
        }
      }
    });

    test('shown in every chapter alike are still caught', () async {
      final (result, _) = await read(
        SourceType.image,
        (_) => 'https://img.example/get?id=placeholder',
        chapters: 12,
      );

      expect(result.message, contains('同一段文字'));
    });

    test('are still not enough for a novel source', () async {
      final (result, checked) = await read(
        SourceType.book,
        (_) => 'https://img.example/get?id=1\nhttps://img.example/get?id=2',
      );

      // 小說的判斷照舊：一行網址也算字，讀得到。
      expect(checked.bookSourceType, SourceType.book);
      expect(result.logs.join('\n'), isNot(contains('改寫書源類型')));
    });
  });

  group('發現頁連不上', () {
    IsolateCheckConfig config({bool search = true}) => IsolateCheckConfig(
      keyword: '我的',
      timeoutSeconds: 5,
      checkSearch: search,
      checkDiscovery: true,
      checkInfo: true,
      checkCategory: true,
      checkContent: true,
    );
    BookSource source({String? searchUrl = '/search?q={{key}}'}) => BookSource(
      bookSourceUrl: 'https://site.example',
      bookSourceName: '測試書源',
      searchUrl: searchUrl,
      exploreUrl: '最新::/list/{{page}}',
    );
    DioException status(int code) {
      final request = RequestOptions(path: 'https://site.example/list/1');
      return DioException.badResponse(
        statusCode: code,
        requestOptions: request,
        response: Response<dynamic>(requestOptions: request, statusCode: code),
      );
    }

    final down = <String, Object>{
      '逾時': TimeoutException('太慢'),
      '斷線': const HttpException('Connection closed while receiving data'),
      '回錯誤': status(403),
      '回 500': status(500),
      '被擋': SiteBlockedException(),
      '網域查不到': Exception("Failed host lookup: 'list.example'"),
      '連不上': const SocketException('Connection refused'),
    };
    for (final MapEntry(key: name, value: error) in down.entries) {
      test('$name、搜尋到正文正常：只標發現失效，結果說是連不上', () async {
        final (result, checked) = await _check(
          _FakeBookSourceService(explore: () async => throw error),
          source: source(),
          config: config(),
        );
        final health = checked.runtimeHealth;
        expect(health.label, discoveryBrokenSourceGroupTag);
        expect(health.allowsSearch && health.allowsReading, isTrue);
        expect(checked.groupTags, isNot(contains(quarantineSourceGroupTag)));
        expect(result.stage, 'discovery');
        expect(result.message, startsWith('發現: '));
        expect(result.discoveryUnreachable, isTrue);
        // 結果從書源 worker 傳回來也帶著。
        expect(
          SourceCheckIsolateResult.fromMap(result.toMap()).discoveryOutage,
          name == '逾時' || name == '斷線'
              ? SiteOutage.passing
              : SiteOutage.refused,
        );
      });
    }

    test('發現頁沒有書、書源程式超過上限：只標發現失效，不算連不上', () async {
      for (final explore in [
        () async => const <SearchBook>[],
        () async => throw RuleJsResourceLimitException(RuleJsLimit.time),
      ]) {
        final (result, checked) = await _check(
          _FakeBookSourceService(explore: explore),
          source: source(),
          config: config(),
        );
        expect(checked.runtimeHealth.label, discoveryBrokenSourceGroupTag);
        expect(checked.runtimeHealth.allowsReading, isTrue);
        expect(result.discoveryUnreachable, isFalse);
      }
    });

    test('發現頁要登入、要驗證：照舊標需要登入、需要驗證', () async {
      for (final (error, label) in [
        (
          LoginCheckException('${LoginCheckException.marker}後閱讀'),
          loginRequiredSourceGroupTag,
        ),
        (SourceVerificationException(null), verificationRequiredSourceGroupTag),
      ]) {
        final (result, checked) = await _check(
          _FakeBookSourceService(explore: () async => throw error),
          source: source(),
          config: config(),
        );
        expect(checked.runtimeHealth.label, label);
        expect(result.discoveryUnreachable, isFalse);
      }
    });

    test('沒有搜尋、或搜尋本來就失效：仍不能搜', () async {
      Future<List<SearchBook>> explore() async => throw TimeoutException('太慢');
      for (final (service, checking) in [
        (_FakeBookSourceService(explore: explore), source(searchUrl: null)),
        (
          _FakeBookSourceService(
            search: () async => throw ParsingException('規則壞了'),
            explore: explore,
          ),
          source(),
        ),
        (
          _FakeBookSourceService(search: () async => [], explore: explore),
          source(),
        ),
      ]) {
        final (result, checked) = await _check(
          service,
          source: checking,
          config: config(),
        );
        expect(checked.runtimeHealth.label, searchBrokenSourceGroupTag);
        expect(checked.runtimeHealth.allowsSearch, isFalse);
        expect(result.discoveryUnreachable, isTrue);
      }
    });

    test('只校驗發現、沒有驗過搜尋：不知道能不能搜，照舊隔離', () async {
      for (final service in [
        _FakeBookSourceService(
          explore: () async => throw TimeoutException('太慢'),
        ),
        _FakeBookSourceService(
          explore: () async => [
            SearchBook(
              bookUrl: 'https://site.example/book/1',
              name: '測試書',
              origin: 'https://site.example',
            ),
          ],
          chapters: (_) async => throw TimeoutException('太慢'),
        ),
      ]) {
        final (result, checked) = await _check(
          service,
          source: source(searchUrl: null),
          config: config(search: false),
        );
        expect(checked.runtimeHealth.label, timeoutSourceGroupTag);
        expect(checked.runtimeHealth.allowsSearch, isFalse);
        expect(result.discoveryUnreachable, isTrue);
      }
    });

    test('搜尋斷線、回 500：標搜尋失效，結果另外說是網站的事', () async {
      for (final (error, outage) in [
        (
          const HttpException('Connection closed while receiving data'),
          SiteOutage.passing,
        ),
        (status(500), SiteOutage.refused),
        (ParsingException('規則壞了'), null),
      ]) {
        final (result, checked) = await _check(
          _FakeBookSourceService(search: () async => throw error),
        );
        expect(checked.runtimeHealth.label, searchBrokenSourceGroupTag);
        expect(
          SourceCheckIsolateResult.fromMap(result.toMap()).readingOutage,
          outage,
        );
        expect(result.discoveryOutage, isNull);
      }
    });

    test('搜尋到的書連不上：照舊隔離，發現不看，也不算發現頁連不上', () async {
      final (result, checked) = await _check(
        _FakeBookSourceService(
          chapters: (_) async => throw TimeoutException('太慢'),
        ),
        source: source(),
        config: config(),
      );
      expect(checked.runtimeHealth.label, timeoutSourceGroupTag);
      expect(result.discoveryUnreachable, isFalse);
      expect(result.readingOutage, SiteOutage.passing);
    });
  });
}

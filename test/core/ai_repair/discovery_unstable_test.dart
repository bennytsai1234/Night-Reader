import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_repair/ai_chat_client.dart';
import 'package:night_reader/core/ai_repair/ai_repair_backups.dart';
import 'package:night_reader/core/ai_repair/ai_repair_session.dart';
import 'package:night_reader/core/ai_repair/repair_verdict.dart';
import 'package:night_reader/core/ai_repair/site_check.dart';
import 'package:night_reader/core/ai_repair/source_probe.dart';
import 'package:night_reader/core/ai_repair/source_repair_batch.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source/book_source_service.dart';
import 'package:night_reader/core/source_check/check_source_service.dart';
import 'package:night_reader/core/source_check/source_check_isolate.dart';
import 'package:night_reader/core/source_check/source_checker.dart';

import '../../support/fake_ai.dart';

BookSource _source({String url = 'https://site.example', String? content}) =>
    BookSource(
      bookSourceUrl: url,
      bookSourceName: url.split('//').last,
      searchUrl: '/s?q={{key}}',
      exploreUrl: '最新::/list/{{page}}',
      ruleSearch: SearchRule(bookList: 'class.book', name: 'a@text'),
      ruleContent: ContentRule(content: content ?? 'class.txt@text'),
    );

/// 一個網站：[searchFails]、[exploreFails] 說第幾次校驗（從 1 起）的那一段
/// 沒有回應；正文規則是 `class.txt@text` 才抓得到。
class _Site extends BookSourceService {
  _Site({
    this.searchFails = const {},
    this.exploreFails = const {},
    this.comic = false,
    this.onlyKeyword,
  });

  final Set<int> searchFails;
  final Set<int> exploreFails;

  /// 正文是漫畫，圖床一直沒有回應。
  final bool comic;

  /// 站上只搜得到這個書名；null 是搜什麼都有。
  final String? onlyKeyword;

  /// 發現頁沒回應時的錯誤。
  Object failure = TimeoutException('太慢');
  int checks = 0;

  Future<SourceCheckIsolateResult?> check(BookSource source) {
    checks++;
    return SourceChecker(
      source: BookSource.fromJson(source.toJson()),
      config: const IsolateCheckConfig(
        keyword: '測試',
        timeoutSeconds: 5,
        checkSearch: true,
        checkDiscovery: true,
        checkInfo: true,
        checkCategory: true,
        checkContent: true,
      ),
      service: this,
      fetchImage: (_, _, _, {cancelToken}) => throw failure,
    ).run();
  }

  List<SearchBook> _books(BookSource source) => [
    SearchBook(
      bookUrl: 'https://site.example/book/1',
      name: '測試書',
      origin: source.bookSourceUrl,
    ),
  ];

  @override
  Future<List<SearchBook>> searchBooks(
    BookSource source,
    String key, {
    int page = 1,
    bool Function(String name, String author)? filter,
    bool Function(int size)? shouldBreak,
    CancelToken? cancelToken,
  }) async {
    if (key == nonsenseKeyword) return const [];
    if (searchFails.contains(checks)) throw failure;
    if (onlyKeyword case final only? when key != only) return const [];
    return _books(source);
  }

  @override
  Future<List<SearchBook>> exploreBooks(
    BookSource source,
    String url, {
    int? page = 1,
    CancelToken? cancelToken,
  }) async {
    if (exploreFails.contains(checks)) throw failure;
    return _books(source);
  }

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
  }) async => [
    for (var i = 0; i < 3; i++)
      BookChapter(
        url: 'https://site.example/book/1/$i.html',
        title: '第${i + 1}章',
        index: i,
      ),
  ];

  @override
  Future<String> getContent(
    BookSource source,
    Book book,
    BookChapter chapter, {
    String? nextChapterUrl,
    int? pageConcurrency,
    CancelToken? cancelToken,
  }) async => comic
      ? [
          for (var i = 0; i < 4; i++)
            '<img src="https://img.example/${chapter.index}/$i.jpg">',
        ].join('\n')
      : source.ruleContent?.content == 'class.txt@text'
      ? '這是一段足夠長的正文內容，用來確認校驗會把它當成可以閱讀的章節。'
      : '';
}

String _submit([Map<String, Object?> patch = const {}]) =>
    jsonEncode({'action': 'submit', 'patch': patch});

String _giveUp(String why) =>
    jsonEncode({'action': 'give_up', 'why': why, 'reason': '看到的證據'});

/// 讀者真的用得到的部分都正常、只有發現頁時好時壞：不算「網站不穩定」。
/// 校驗用真的 [SourceChecker]。
void main() {
  late List<BookSource> applied;
  late List<List<AiMessage>> asked;

  setUp(() {
    applied = [];
    asked = [];
  });

  AiRepairSession session(
    _Site site,
    List<String> replies, {
    BookSource? source,
    AiRepairPriorCheck? priorCheck,
  }) => AiRepairSession(
    source: source ?? _source(),
    service: testAiService,
    priorCheck: priorCheck,
    check: (source, _) => site.check(source),
    probe: (_, _, {start}) async => const SourceProbeReport(
      logs: [(40, '︽正文頁解析完成 (內容長度: 3214)'), (1000, '︽解析完成')],
      requests: [],
      contentUsable: true,
    ),
    ask: (messages, _) async {
      asked.add([...messages]);
      return fakeAiReply(replies[asked.length - 1]);
    },
    apply: (repaired, _) async => applied.add(repaired),
    secrets: (_) async => const {},
    backups: AiRepairBackups(),
    recheckDelay: Duration.zero,
  );

  void expectOnlyDiscovery(AiRepairSession s) {
    expect(s.job.giveUpWhy, 'discovery_unstable');
    expect(s.job.confirmedUnfixable, isFalse);
    expect(s.job.outcome, AiRepairOutcome.failed);
    expect(s.job.explanation, contains('只有發現頁不穩定'));
    expect(applied, isEmpty);
  }

  final failures = <String, Object>{
    '逾時': TimeoutException('太慢'),
    '被限流': Exception('bad response: 429'),
  };
  for (final MapEntry(key: name, value: failure) in failures.entries) {
    test('開場都正常、交出後的校驗只有發現頁$name：一輪就記成只有發現頁', () async {
      final s = session(_Site(exploreFails: {2})..failure = failure, [
        _submit(),
      ]);
      await s.start();
      expect(asked, hasLength(1));
      expectOnlyDiscovery(s);
    });
  }

  test('開場只有發現頁逾時，規則沒改再校驗就過了：不判整個網站不穩定', () async {
    final s = session(_Site(exploreFails: {1}), [_submit()]);
    await s.start();
    expectOnlyDiscovery(s);
  });

  test('整批剛校驗過、只有發現頁連不上：照那次的結果看', () async {
    final site = _Site(exploreFails: {1});
    final source = _source();
    final prior = (await site.check(source))!;
    final marked = BookSource.fromJson(prior.updatedSourceJson);
    expect(marked.runtimeHealth.label, discoveryBrokenSourceGroupTag);

    final s = session(
      site,
      [_submit()],
      source: marked,
      priorCheck: (result: prior),
    );
    await s.start();
    expectOnlyDiscovery(s);
  });

  test('以前標了校驗超時，這次只有發現頁連不上：以前的也當成發現頁', () async {
    final s = session(
      _Site(exploreFails: {2}),
      [_submit()],
      source: _source()..addHealthGroups(upstreamHealth(timeoutSourceGroupTag)),
    );
    await s.start();
    expectOnlyDiscovery(s);
  });

  test('搜尋時好時壞照舊：規則沒改再校驗就過了，仍是網站不穩定', () async {
    // 第二次只有發現頁壞也一樣：搜尋已經壞過一次。
    for (final exploreFails in [
      <int>{},
      <int>{2},
    ]) {
      asked.clear();
      final s = session(_Site(searchFails: {1}, exploreFails: exploreFails), [
        _submit(),
      ]);
      await s.start();
      expect(s.job.giveUpWhy, 'site_unstable');
      expect(s.job.confirmedUnfixable, isTrue);
    }
  });

  test('修復途中搜尋也連不上過：放棄或原樣再交出，都不能只算發現頁', () async {
    for (final replies in [
      [_submit(), _giveUp('discovery_unstable'), _giveUp('site_unstable')],
      [
        _submit(),
        _submit({
          'ruleContent': {'content': 'id.old@text'},
        }),
        _submit({
          'ruleContent': {'content': 'class.txt@text'},
        }),
      ],
    ]) {
      asked.clear();
      final s = session(
        // 開場只有發現頁連不上；原樣交出的兩次校驗搜尋都連不上。
        _Site(exploreFails: {1}, searchFails: {2, 3}),
        replies,
      );
      await s.start();
      expect(asked, hasLength(3));
      expect(s.job.giveUpWhy, 'site_unstable');
      expect(s.job.confirmedUnfixable, isTrue);
      expect(applied, isEmpty);
    }
  });

  test('站上沒有校驗關鍵字、發現頁又連不上：換了關鍵字驗得到搜尋就收下', () async {
    final s = session(_Site(exploreFails: {1, 2, 3}, onlyKeyword: '測試書'), [
      _giveUp('discovery_unstable'),
      _submit({
        'ruleSearch': {'checkKeyWord': '測試書'},
      }),
    ]);
    await s.start();
    expect(asked.last.last.content, contains('checkKeyWord'));
    expect(s.job.outcome, AiRepairOutcome.repaired);
    final health = applied.single.runtimeHealth;
    expect(health.label, discoveryBrokenSourceGroupTag);
    expect(health.allowsSearch && health.allowsReading, isTrue);
  });

  test('漫畫搜尋得到、圖片一直連不上：是閱讀壞了，不算只有發現頁', () async {
    final result = await _Site(
      comic: true,
      exploreFails: {1},
    ).check(_source()..bookSourceType = 2);
    expect(result!.logs.join('\n'), contains('測試搜尋圖片'));
    expect(
      BookSource.fromJson(result.updatedSourceJson).runtimeHealth.category,
      SourceHealthCategory.upstreamUnstable,
    );
    expect(onlyDiscoveryDown(result), isFalse);
  });

  for (final (name, failure) in [
    ('斷線', const HttpException('Connection closed while receiving data')),
    (
      '回 500',
      DioException.badResponse(
        statusCode: 500,
        requestOptions: RequestOptions(path: 'https://site.example/s'),
        response: Response<dynamic>(
          requestOptions: RequestOptions(path: 'https://site.example/s'),
          statusCode: 500,
        ),
      ),
    ),
  ]) {
    test('開場搜尋$name過、之後只剩發現頁連不上：仍是網站不穩定', () async {
      for (final replies in [
        [_submit()],
        [_giveUp('discovery_unstable'), _submit()],
      ]) {
        asked.clear();
        final s = session(
          _Site(searchFails: {1}, exploreFails: {1, 2, 3})..failure = failure,
          replies,
        );
        await s.start();
        expect(asked, hasLength(replies.length));
        expect(s.job.giveUpWhy, 'site_unstable');
        expect(s.job.confirmedUnfixable, isTrue);
        expect(applied, isEmpty);
      }
    });
  }

  test('AI 把只有發現頁的問題說成網站不穩定：先問它一次', () async {
    final s = session(_Site(exploreFails: {1}), [
      _giveUp('site_unstable'),
      _giveUp('discovery_unstable'),
    ]);
    await s.start();
    expect(asked, hasLength(2));
    expect(asked.last.last.content, contains('連不上的只有發現頁'));
    expectOnlyDiscovery(s);
  });

  test('問過了還是說網站不穩定：照 AI 看到的', () async {
    final s = session(_Site(exploreFails: {1}), [
      _giveUp('site_unstable'),
      _giveUp('site_unstable'),
    ]);
    await s.start();
    expect(s.job.giveUpWhy, 'site_unstable');
    expect(s.job.confirmedUnfixable, isTrue);
  });

  test('搜尋壞著卻說只有發現頁不穩定：不收，不會把搜不到的書源放回來', () async {
    final s = session(_Site(searchFails: {1}), [
      _giveUp('discovery_unstable'),
      _giveUp('site_unstable'),
    ]);
    await s.start();
    expect(asked, hasLength(2));
    expect(s.job.giveUpWhy, 'site_unstable');
  });

  test('正文改好了、發現頁還連不上：修好的收下，書源照樣能搜能讀', () async {
    final s = session(_Site(exploreFails: {2, 3}), [
      _submit({
        'ruleContent': {'content': 'class.txt@text'},
      }),
    ], source: _source(content: 'id.old@text'));
    await s.start();
    expect(s.job.outcome, AiRepairOutcome.repaired);
    final health = applied.single.runtimeHealth;
    expect(health.label, discoveryBrokenSourceGroupTag);
    expect(health.allowsSearch && health.allowsReading, isTrue);
  });

  test('整批修復：只標這一個書源，同網站的不跟著標、不列入可刪', () async {
    final site = _Site(exploreFails: {1});
    final sources = [
      _source(url: 'https://site.example#a'),
      _source(url: 'https://site.example#b'),
    ];
    final prior = (await site.check(sources.first))!;
    final health = BookSource.fromJson(prior.updatedSourceJson).runtimeHealth;
    final marked = <String>[];
    final batch = SourceRepairBatch(
      sources: sources,
      service: testAiService,
      recheck: (urls, _, onResult) async => [
        for (final url in urls)
          () {
            onResult(url, prior);
            return SourceCheckEntry(
              sourceUrl: url,
              sourceName: url,
              stage: prior.stage,
              message: prior.message,
              health: health,
            );
          }(),
      ],
      checkSite: (_) async => const SiteCheck(SiteVerdict.alive, '網站正常回應'),
      check: (source, _) => site.check(source),
      markUnfixable: (source, reason) async =>
          marked.add('${source.bookSourceUrl}:$reason'),
      session: (source, item) => session(
        site,
        [_submit()],
        source: source,
        priorCheck: item.priorCheck,
      ),
    );
    addTearDown(batch.dispose);

    await batch.start();

    expect(marked, ['https://site.example#a:discovery_unstable']);
    expect(batch.items.last.outcome, RepairOutcome.notTried);
    expect(batch.items.last.detail, contains('只有發現頁不穩定'));
    expect(batch.unstableLeft, isEmpty);
  });
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/background_work/work_phase.dart';
import 'package:night_reader/core/ai_find/ai_find_library.dart';
import 'package:night_reader/core/ai_find/ai_find_prompt.dart';
import 'package:night_reader/core/ai_find/ai_find_privacy.dart';
import 'package:night_reader/core/ai_find/ai_find_progress.dart';
import 'package:night_reader/core/ai_find/ai_find_session.dart';
import 'package:night_reader/core/ai_repair/agent_loop.dart';
import 'package:night_reader/core/ai_repair/ai_chat_client.dart';
import 'package:night_reader/core/ai_repair/ai_repair_log.dart';
import 'package:night_reader/core/ai_repair/ai_repair_secrets.dart';
import 'package:night_reader/core/ai_repair/ai_repair_step.dart';
import 'package:night_reader/core/models/search/ai_find_record.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source_logic.dart';
import 'package:night_reader/core/chinese/chinese_utils.dart';

import '../../support/fake_claude.dart';

SearchBook _book(String name, {String author = '作者', int type = 0}) =>
    SearchBook(
      bookUrl: 'https://a.test/$name',
      name: name,
      author: author,
      origin: 'https://a.test',
      originName: 'A 站',
      type: type,
      intro: '$name 的簡介',
    );

/// 記憶體裡的書庫：搜尋照 [results] 回；[searchGate] 給了時搜尋等它完成或
/// 被取消（測停止）。
class _Library implements AiFindLibrary {
  _Library(this.results);

  final Map<String, List<SearchBook>> results;
  final List<String> calls = [];
  @override
  final Set<String> secrets = {};

  /// 存在手機裡、還沒讀進 [secrets] 的秘密，照書源。
  final Map<String, String> storedSecrets = {};
  @override
  Future<void> learnSecrets(Iterable<String> origins) async =>
      secrets.addAll([for (final url in origins) ?storedSecrets[url]]);

  Completer<void>? searchGate;
  String? detailIntro;
  String? chapterText;
  int pending = 0;

  /// 指定某本在搜尋頁的哪一段。
  Map<String, int> tierOf = {};
  bool searchCancelled = false;

  @override
  Future<AiFindSearchResult> search(
    String keyword,
    BookSourceKind kind,
    CancelToken cancelToken,
  ) async {
    calls.add('search $keyword ${kind.name}');
    final gate = searchGate;
    if (gate != null) {
      await Future.any([gate.future, cancelToken.whenCancel]);
      if (cancelToken.isCancelled) {
        searchCancelled = true;
        throw DioException.requestCancelled(
          requestOptions: RequestOptions(),
          reason: '已停止',
        );
      }
    }
    final books = results[keyword] ?? const <SearchBook>[];
    return (
      books: books,
      // 沒指定的都算部分相符（假書庫的書名不一定含關鍵字）。
      tiers: [for (final book in books) tierOf[book.name] ?? 1],
      sources: 3,
      failed: 1,
      pending: pending,
    );
  }

  @override
  Future<Book> detail(SearchBook book, CancelToken cancelToken) async {
    calls.add('detail ${book.name}');
    return Book(
      name: book.name,
      author: book.author ?? '',
      intro: detailIntro ?? '${book.name}：穿越後獵影升級',
      kind: '玄幻,完結',
    );
  }

  @override
  Future<AiFindChapter> chapter(
    SearchBook book,
    int number,
    CancelToken cancelToken,
  ) async {
    calls.add('chapter ${book.name} $number');
    final index = number == aiFindLastChapter ? 2 : number;
    if (index > 2) throw const AiFindUnreadable('沒有這一章，共 2 章');
    return (
      title: '第$index章',
      text: chapterText ?? '字' * 4500,
      number: index,
      total: 2,
    );
  }

  /// 發現頁有幾個分類（測一次給太多字時截短）。
  int exploreCategoryCount = 2;

  /// 給了時用在發現頁的第一個書源名、第一個分類名與第一本的作者。
  String? exploreSourceName;
  String? exploreCategory;
  String? exploreAuthor;

  /// 條目的開頭（沒給時是固定的一段）。
  String? workIntro;

  @override
  Future<List<AiFindExploreSource>> exploreSources() async => [
    (
      url: 'https://a.test',
      name: exploreSourceName ?? 'A 站',
      kind: BookSourceKind.novel,
    ),
  ];

  @override
  Future<List<String>> exploreCategories(
    AiFindExploreSource source,
    CancelToken cancelToken,
  ) async => [
    for (var i = 0; i < exploreCategoryCount; i++)
      switch (i) {
        0 => exploreCategory ?? '月票榜',
        1 => '完結',
        _ => '分類$i',
      },
  ];

  @override
  Future<List<SearchBook>> exploreBooks(
    AiFindExploreSource source,
    int category,
    int page,
    CancelToken cancelToken,
  ) async => [_book('獵影人', author: exploreAuthor ?? '作者'), _book('排行新書')];

  @override
  Future<AiFindWorkNames?> workNames(
    String name,
    CancelToken cancelToken,
  ) async => name == '鐵鋸人'
      ? (
          title: '鐵鋸人',
          names: {'台灣': '鐵鋸人', '中國大陸': '钢锯人'},
          aliases: ['鋼鋸人', 'Chainsaw Man'],
          intro: workIntro ?? '《鐵鋸人》是由日本漫畫家藤本樹所創作的黑暗奇幻少年漫畫。',
          others: ['鐵鋸人角色列表'],
        )
      : null;

  /// 給了時書架上是這一本（有書源、有分類與簡介），不然是沒有書源的霧港之主。
  SearchBook? shelfBook;

  /// 書架那本的簡介（沒給時是固定的一句）。
  String? shelfIntro;

  /// 書架有幾本（測一次給太多字時截短）。
  int shelfCount = 1;

  @override
  Future<List<AiFindShelfEntry>> shelf() async => [
    for (var i = 0; i < shelfCount; i++)
      if (i == 0)
        (
          name: shelfBook?.name ?? '霧港之主',
          author: shelfBook?.author ?? '海鯨',
          kind: BookSourceKind.novel,
          onShelf: true,
          local: false,
          readSeconds: 7200,
          chapter: '第100章',
          chapterIndex: 100,
          chapterTotal: 1400,
          category: shelfBook == null ? null : '都市,後宮',
          intro: shelfBook == null ? null : shelfIntro ?? '穿越後的豔遇人生',
          book: shelfBook,
        )
      else
        (
          name: '書架上的書 $i',
          author: '作者 $i',
          kind: BookSourceKind.novel,
          onShelf: true,
          local: false,
          readSeconds: 0,
          chapter: null,
          chapterIndex: null,
          chapterTotal: null,
          category: null,
          intro: null,
          book: null,
        ),
  ];
}

/// 書架上有幾千本：整理要花好幾段。[target] 時最後一本是「目標書」，整理到
/// 一半時發現頁或搜尋從別的書源拿回同一本。
class _BigShelf extends _Library {
  _BigShelf({this.target = false}) : super({});

  final bool target;

  /// 整理到一半時做什麼。
  void Function()? midway;
  final Completer<void> _started = Completer<void>();

  static SearchBook _target(String site) => SearchBook(
    bookUrl: 'https://$site.test/target',
    name: '目標書',
    author: '作者',
    origin: 'https://$site.test',
    originName: site,
  );

  Future<List<SearchBook>> _other() async {
    await _started.future;
    calls.add('途中');
    midway?.call();
    return [_target('other')];
  }

  @override
  Future<AiFindSearchResult> search(
    String keyword,
    BookSourceKind kind,
    CancelToken cancelToken,
  ) async =>
      (books: await _other(), tiers: [0], sources: 1, failed: 0, pending: 0);

  @override
  Future<List<SearchBook>> exploreBooks(
    AiFindExploreSource source,
    int category,
    int page,
    CancelToken cancelToken,
  ) => _other();

  @override
  Future<List<AiFindShelfEntry>> shelf() async {
    // 交回去、登記了第一段之後才輪到計時器。
    Timer.run(_started.complete);
    return [
      for (var i = 0; i < 3000; i++) _entry(_book('書$i')),
      if (target) _entry(_target('shelf')),
    ];
  }

  static AiFindShelfEntry _entry(SearchBook book) => (
    name: book.name,
    author: '作者',
    kind: BookSourceKind.novel,
    onShelf: true,
    local: false,
    readSeconds: 0,
    chapter: null,
    chapterIndex: null,
    chapterTotal: null,
    category: null,
    intro: null,
    book: book,
  );
}

/// 發現頁一次拿回六千本：存檔要分段編好。編到一半時查別名的都出錯結束，讓出
/// 位子給讀章節，它也出錯。
class _BigExplore extends _Library {
  _BigExplore()
    : super({
        '穿越': [_book('獵影人')],
      });

  final Completer<void> _started = Completer<void>();

  @override
  Future<List<SearchBook>> exploreBooks(
    AiFindExploreSource source,
    int category,
    int page,
    CancelToken cancelToken,
  ) async {
    // 交回去、編好第一段之後才輪到計時器。
    Timer.run(_started.complete);
    return [for (var i = 0; i < 6000; i++) _book('書$i')];
  }

  @override
  Future<AiFindWorkNames?> workNames(
    String name,
    CancelToken cancelToken,
  ) async {
    await _started.future;
    throw StateError('查別名出錯');
  }

  @override
  Future<AiFindChapter> chapter(
    SearchBook book,
    int number,
    CancelToken cancelToken,
  ) async {
    calls.add('chapter ${book.name} $number');
    throw StateError('讀章節出錯');
  }
}

/// 一次呼叫好幾個工具的回覆：`(名稱, 參數)`。
AiReply _calls(List<(String, Map<String, Object?>)> calls) => AiReply(
  content: '',
  toolCalls: [
    for (final (i, (name, args)) in calls.indexed)
      AiToolCall(id: 'call_$i', name: name, arguments: jsonEncode(args)),
  ],
  reasoning: '',
  usage: (prompt: 1000, cached: 0, completion: 100, reasoning: 0),
  firstData: Duration.zero,
);

/// 照順序回 [script] 的假 AI，記下每一輪收到的對話。
class _Ai {
  _Ai(this.script);
  final List<AiReply> script;
  final List<List<AiMessage>> seen = [];
  var _next = 0;

  Future<AiReply> call(List<AiMessage> messages, CancelToken token) async {
    seen.add([...messages]);
    if (_next >= script.length) {
      return _calls([
        ('submit', {'books': [], 'summary': '劇本用完'}),
      ]);
    }
    return script[_next++];
  }

  /// 第 [round] 輪（從 1 數）送出時，最後幾句工具結果的內容。
  List<String> toolResults(int round) {
    final messages = seen[round - 1];
    final results = <String>[];
    for (final message in messages.reversed) {
      if (message.role != 'tool') break;
      results.insert(0, message.content);
    }
    return results;
  }
}

/// 只收每一輪開頭存的那份；同一輪後來補上用量的不收。
void Function(AiFindProgress) _eachRound(List<String> saved) {
  final rounds = <Object?>{};
  return (progress) {
    final text = progress.text;
    final loop = (jsonDecode(text) as Map)['loop'] as Map;
    if (rounds.add(loop['round'])) saved.add(text);
  };
}

void main() {
  late Directory logs;
  final sessions = <AiFindSession>[];
  setUp(() => AiAgentKnobs.debugResendDelay = Duration.zero);
  tearDown(() => AiAgentKnobs.debugResendDelay = null);
  setUp(() => logs = Directory.systemTemp.createTempSync('ai-find-log'));
  tearDown(() async {
    // 紀錄一面做一面寫：等寫完再刪資料夾。
    for (final find in sessions) {
      await find.log.file();
    }
    sessions.clear();
    logs.deleteSync(recursive: true);
  });

  AiFindSession session(
    _Library library,
    _Ai ai, {
    AiFindDepth depth = AiFindDepth.normal,
    int count = aiFindDefaultCount,
    List<String> avoid = const [],
    AgentAsk? ask,
  }) {
    final find = AiFindSession(
      description: '爽文、穿越，想要更刺激的',
      depth: depth,
      count: count,
      avoid: avoid,
      library: library,
      ask: ask ?? ai.call,
      log: AiRepairLog.find(description: '爽文、穿越', directory: () async => logs),
    );
    sessions.add(find);
    return find;
  }

  test('search, detail, a rejected submit, reading, then an accepted '
      'submit: the picks are the books the tools found', () async {
    final library = _Library({
      '穿越': [_book('獵影人'), _book('斬獸'), _book('漫畫獵影', type: 2)],
    });
    final ai = _Ai([
      _calls([
        ('search', {'keyword': '穿越'}),
        ('shelf', {}),
      ]),
      _calls([
        ('detail', {'book': 'b1'}),
        ('detail', {'book': '2'}),
      ]),
      _calls([
        (
          'submit',
          {
            'books': [
              {'book': 'b1', 'reason': '獵影'},
              {'book': 'b2', 'reason': '斬獸'},
              {'book': 'b9', 'reason': '編的'},
            ],
            'summary': '先交',
          },
        ),
      ]),
      _calls([
        ('read', {'book': 'b1', 'chapter': 1}),
        ('read', {'book': 'b1', 'chapter': -1}),
        ('read', {'book': 'b2', 'chapter': -1}),
        ('read', {'book': 'b2', 'chapter': 3}),
      ]),
      _calls([
        ('read', {'book': 'b1', 'chapter': 1, 'from': 3000}),
      ]),
      _calls([
        (
          'submit',
          {
            'books': [
              {'book': 'b1', 'reason': '穿越後獵影，節奏快'},
              {'book': 'b2', 'reason': '升級爽文'},
            ],
            'summary': '搜了穿越，讀過兩本',
          },
        ),
      ]),
    ]);
    final find = session(library, ai, depth: AiFindDepth.deep);
    await find.start();

    expect(find.outcome, AiFindOutcome.found);
    expect(find.picks.map((p) => p.book.name), ['獵影人', '斬獸']);
    expect(find.picks.first.reason, '穿越後獵影，節奏快');
    expect(find.summary, '搜了穿越，讀過兩本');
    expect(find.tokens, 6 * 1100, reason: '每輪送出加回覆');
    expect(find.rounds, hasLength(6));

    final search = ai.toolResults(2).first;
    expect(search, contains('共 3 本'));
    expect(search, contains('b1｜獵影人｜作者'));
    expect(search, contains('1 個書源'));
    expect(
      ai.toolResults(2).last,
      contains('霧港之主｜海鯨｜小說｜讀了 2.0 小時｜讀到第 100／1400 章'),
    );

    final rejected = ai.toolResults(4).single;
    expect(rejected, contains('交出被退回'));
    expect(rejected, contains('b1《獵影人》：還沒讀過正文'), reason: '一次列出每本不合的');
    expect(rejected, contains('b2《斬獸》：還沒讀過正文'));
    expect(rejected, contains('b9：沒有這個編號'));

    final reads = ai.toolResults(5);
    expect(reads.first, contains('這章共 4500 字，這是 0 到 3000，下一段從 3000 讀'));
    expect(reads[1], contains('第 2／2 章（最後一章） 第2章'));
    expect(reads.last, contains('第 3 章讀不到：沒有這一章'));
    expect(ai.toolResults(6).single, contains('這是 3000 到 4500，這章讀完了'));
    expect(library.calls, isNot(contains('chapter 漫畫獵影 1')));
  });

  test(
    'the same book found again keeps its number and what was checked',
    () async {
      final library = _Library({
        '穿越': [_book('獵影人')],
      });
      final ai = _Ai([
        _calls([
          ('search', {'keyword': '穿越'}),
        ]),
        _calls([
          ('detail', {'book': 'b1'}),
        ]),
        _calls([('explore', {})]),
        _calls([
          ('explore', {'source': 's1'}),
        ]),
        _calls([
          ('explore', {'source': 's1', 'category': 0}),
        ]),
        _calls([
          (
            'submit',
            {
              'books': [
                {'book': 'b1', 'reason': '排行也有'},
              ],
              'summary': '搜尋與排行都有',
            },
          ),
        ]),
      ]);
      final find = session(library, ai);
      await find.start();

      expect(ai.toolResults(4).single, contains('s1｜A 站｜小說'));
      expect(ai.toolResults(5).single, contains('0｜月票榜'));
      final ranking = ai.toolResults(6).single;
      expect(ranking, contains('b1｜獵影人'), reason: '排行裡的同一本還是 b1');
      expect(ranking, contains('b2｜排行新書'));
      expect(find.outcome, AiFindOutcome.found);
      expect(find.picks.single.book.name, '獵影人');
    },
  );

  test('a quick search takes books without details; zero books can be '
      'handed in with a reason', () async {
    final quick = _Ai([
      _calls([
        ('search', {'keyword': '穿越'}),
      ]),
      _calls([
        (
          'submit',
          {
            'books': [
              {'book': 'b1', 'reason': '書名就是'},
            ],
            'summary': '快速',
          },
        ),
      ]),
    ]);
    final found = session(
      _Library({
        '穿越': [_book('獵影人')],
      }),
      quick,
      depth: AiFindDepth.quick,
    );
    await found.start();
    expect(found.picks, hasLength(1));

    final none = _Ai([
      _calls([
        ('search', {'keyword': '文言文太空歌劇'}),
      ]),
      _calls([
        ('submit', {'books': [], 'summary': '你的書源裡沒有'}),
      ]),
    ]);
    final empty = session(_Library({}), none);
    await empty.start();
    expect(empty.outcome, AiFindOutcome.found);
    expect(empty.picks, isEmpty);
    expect(empty.summary, '你的書源裡沒有');
    expect(none.toolResults(2).single, contains('沒有搜到書'));
  });

  test('deep: a novel read only from the start is sent back to read its last '
      'chapter; reading the last chapter by number counts too', () async {
    final ai = _Ai([
      _calls([
        ('search', {'keyword': '穿越'}),
      ]),
      _calls([
        ('detail', {'book': 'b1'}),
        ('detail', {'book': 'b2'}),
        ('read', {'book': 'b1', 'chapter': 1}),
        ('read', {'book': 'b2', 'chapter': 2}),
      ]),
      _calls([
        (
          'submit',
          {
            'books': [
              {'book': 'b1', 'reason': '獵影'},
              {'book': 'b2', 'reason': '斬獸'},
            ],
            'summary': '先交',
          },
        ),
      ]),
      _calls([
        ('read', {'book': 'b1', 'chapter': -1}),
      ]),
      _calls([
        (
          'submit',
          {
            'books': [
              {'book': 'b1', 'reason': '獵影，最後一章是斷更公告，可能太監'},
              {'book': 'b2', 'reason': '斬獸'},
            ],
            'summary': '讀過頭尾',
          },
        ),
      ]),
    ]);
    final find = session(
      _Library({
        '穿越': [_book('獵影人'), _book('斬獸')],
      }),
      ai,
      depth: AiFindDepth.deep,
    );
    await find.start();
    final rejected = ai.toolResults(4).single;
    expect(rejected, contains('b1《獵影人》：還沒讀過最後一章'));
    expect(rejected, isNot(contains('b2')), reason: '讀了第 2／2 章就是最後一章');
    expect(find.picks.map((p) => p.book.name), ['獵影人', '斬獸']);
  });

  test('the AI is told how many books to find; handing in more is sent back '
      'to pick the best ones', () async {
    final ai = _Ai([
      _calls([
        ('search', {'keyword': '穿越'}),
      ]),
      _calls([
        (
          'submit',
          {
            'books': [
              {'book': 'b1', 'reason': '獵影'},
              {'book': 'b2', 'reason': '斬獸'},
            ],
            'summary': '兩本',
          },
        ),
      ]),
      _calls([
        (
          'submit',
          {
            'books': [
              {'book': 'b2', 'reason': '斬獸'},
            ],
            'summary': '最合的一本',
          },
        ),
      ]),
    ]);
    final find = session(
      _Library({
        '穿越': [_book('獵影人'), _book('斬獸')],
      }),
      ai,
      depth: AiFindDepth.quick,
      count: 1,
    );
    await find.start();
    expect(ai.seen.first[1].content, contains('# 本數\n1'));
    expect(ai.toolResults(3).single, contains('交了 2 本，使用者要 1 本：挑最合的 1 本再交'));
    expect(find.picks.map((p) => p.book.name), ['斬獸']);
  });

  test('submit reads passed leniently: missing or broken is empty, broken '
      'entries are skipped, and the call still goes through', () {
    AiFindSubmit parse(Object? passed, {bool include = true}) {
      final command = AiFindCommand.fromCall('submit', {
        'books': [
          {'book': 'b1', 'reason': '推薦'},
        ],
        'summary': '說明',
        if (include) 'passed': passed,
      });
      expect(command, isA<AiFindSubmit>());
      return command! as AiFindSubmit;
    }

    expect(parse(null).passed, isEmpty);
    expect(parse(null, include: false).passed, isEmpty);
    expect(parse('不是陣列').passed, isEmpty);
    expect(parse(42).passed, isEmpty);

    final passed = parse([
      {'book': 2, 'reason': ' 太慢 '},
      {'book': 'b3'},
      {'book': 'b4', 'reason': '   '},
      '壞掉的一筆',
      {'book': 'b5', 'reason': '不合'},
    ]).passed;
    expect(passed.map((p) => p.book), ['b2', 'b5']);
    expect(passed.first.reason, '太慢');
  });

  test('a submit whose passed is not a list still goes through with nothing '
      'marked as passed', () async {
    final ai = _Ai([
      _calls([
        ('search', {'keyword': '穿越'}),
      ]),
      _calls([
        (
          'submit',
          {
            'books': [
              {'book': 'b1', 'reason': '推薦'},
            ],
            'passed': '壞掉的欄位',
            'summary': '交',
          },
        ),
      ]),
    ]);
    final find = session(
      _Library({
        '穿越': [_book('獵影人')],
      }),
      ai,
      depth: AiFindDepth.quick,
    );
    await find.start();
    expect(find.outcome, AiFindOutcome.found);
    expect(find.passed, isEmpty);
    expect(find.record!.outcome, AiFindOutcome.found);
  });

  test(
    'a submit can list books it saw but does not recommend: unknown, '
    'duplicate and picked ones are dropped, then the first 20 kept',
    () async {
      final library = _Library({
        '穿越': [for (var i = 1; i <= 25; i++) _book('書$i')],
      });
      final ai = _Ai([
        _calls([
          ('search', {'keyword': '穿越'}),
        ]),
        _calls([
          (
            'submit',
            {
              'books': [
                {'book': 'b1', 'reason': '推薦'},
              ],
              'passed': [
                {'book': 'b1', 'reason': '和推薦重複'},
                {'book': 'b99', 'reason': '沒回過'},
                for (var i = 2; i <= 25; i++)
                  {'book': 'b$i', 'reason': '理由 $i'},
                {'book': 'b3', 'reason': 'passed 內重複'},
                {'book': 'b2'},
                '壞掉的一筆',
              ],
              'summary': '看過這些',
            },
          ),
        ]),
      ]);
      final find = session(library, ai, depth: AiFindDepth.quick);
      await find.start();
      expect(find.outcome, AiFindOutcome.found);
      expect(find.picks.single.book.name, '書1');
      expect(find.passed, hasLength(aiFindMaxPassed));
      expect(find.passed.map((p) => p.book.name), [
        for (var i = 2; i <= 21; i++) '書$i',
      ]);
      expect(find.passed.first.reason, '理由 2');
      expect(find.record!.passed, hasLength(aiFindMaxPassed));
      expect(find.log.summary, contains('看過沒推薦 20 本：書2、書3'));
    },
  );

  test('searches in one reply run at the same time, the same search runs '
      'once, and the results come back in call order', () async {
    final library = _Library({
      '穿越': [_book('獵影人')],
      '爽文': [_book('斬獸')],
    })..searchGate = Completer<void>();
    final ai = _Ai([
      _calls([
        ('search', {'keyword': '穿越'}),
        ('search', {'keyword': '爽文'}),
        ('search', {'keyword': '穿越'}),
      ]),
    ]);
    final find = session(library, ai);
    final running = find.start();
    await pumpEventQueue();
    expect(library.calls, [
      'search 穿越 novel',
      'search 爽文 novel',
    ], reason: '兩個都已經送出，第三個等第一個');
    library.searchGate!.complete();
    await running;
    final results = ai.toolResults(2);
    expect(results, hasLength(3));
    expect(results[0], contains('搜尋「穿越」'));
    expect(results[1], contains('搜尋「爽文」'));
    expect(results[2], contains('b1｜獵影人'));
    expect(find.rounds.first.detail, contains('搜尋「穿越」小說，找到 1 本'));
    expect(find.rounds.first.detail, isNot(contains('…')));
  });

  test(
    'a keyword with 「；」 in it still swaps its "…" line for the result',
    () async {
      final ai = _Ai([
        _calls([
          ('search', {'keyword': '穿越；獵影'}),
          ('shelf', <String, Object?>{}),
        ]),
      ]);
      final find = session(_Library({}), ai);
      await find.start();
      expect(find.rounds.first.detail, '搜尋「穿越；獵影」小說，找到 0 本；看書架與閱讀紀錄');
    },
  );

  test('stop cancels the search that is running', () async {
    final library = _Library({})..searchGate = Completer<void>();
    final ai = _Ai([
      _calls([
        ('search', {'keyword': '穿越'}),
      ]),
    ]);
    final find = session(library, ai);
    final running = find.start();
    await pumpEventQueue();
    expect(library.calls, ['search 穿越 novel']);
    find.stop();
    await running.timeout(const Duration(seconds: 5));
    expect(library.searchCancelled, isTrue);
    expect(find.outcome, AiFindOutcome.stopped);
  });

  test('unreadable calls and a book number that was never given are told '
      'back to the AI', () async {
    final ai = _Ai([
      _calls([
        ('detail', {'book': 'b7'}),
        ('dance', {}),
        ('search', {}),
      ]),
      _calls([
        ('submit', {'books': [], 'summary': '沒找到'}),
      ]),
    ]);
    final find = session(_Library({}), ai);
    await find.start();
    final results = ai.toolResults(2);
    expect(results[0], contains('沒有編號 b7 的書'));
    expect(
      results[1],
      allOf(startsWith(aiFindBadCall), contains('沒有叫 dance 的工具')),
    );
    expect(results[2], allOf(contains('少了必要的參數'), contains('keyword')));
  });

  test('a search says how many sources were asked, how many failed and '
      'how long it took', () async {
    final ai = _Ai([
      _calls([
        ('search', {'keyword': '穿越'}),
      ]),
    ]);
    await session(
      _Library({
        '穿越': [_book('獵影人')],
      }),
      ai,
    ).start();
    expect(
      ai.toolResults(2).single,
      matches(RegExp(r'送了 3 個書源，1 個出錯或逾時，花 \d+\.\d 秒')),
    );
  });

  test('only books the AI was shown get a number, and a field with a line '
      'break stays on its book line', () async {
    final library = _Library({
      '穿越': [for (var i = 0; i < 40; i++) _book('穿越$i')],
      '爽文': [
        SearchBook(
          bookUrl: 'https://a.test/爽',
          name: '爽文',
          author: '作者',
          origin: 'https://a.test',
          kind: '完结\n{{\$..shortName',
        ),
      ],
    });
    final ai = _Ai([
      _calls([
        ('search', {'keyword': '穿越'}),
        ('search', {'keyword': '爽文'}),
      ]),
    ]);
    await session(library, ai).start();
    final results = ai.toolResults(2);
    expect(results.first, contains('b30｜穿越29'));
    expect(results.first, isNot(contains('b31')));
    expect(
      results.last,
      contains('b31｜爽文｜作者｜完结 {{\$..shortName｜1 個書源'),
      reason: '第一次只給看了 30 本，下一本接 b31',
    );
  });

  test('search results are split into the search page tiers, each book '
      'shows the start of its intro, and sources cut off by the time limit '
      'are counted', () async {
    final library =
        _Library({
            '符術迴響': [_book('符術迴響'), _book('符術迴響：反派第一人'), _book('我在忍界搞符術')],
          })
          ..pending = 40
          ..tierOf = {'符術迴響': 0, '符術迴響：反派第一人': 1, '我在忍界搞符術': 2};
    final ai = _Ai([
      _calls([
        ('search', {'keyword': '符術迴響'}),
      ]),
    ]);
    await session(library, ai).start();
    final result = ai.toolResults(2).single;
    expect(result, contains('40 個到時限還沒回來、不等了'));
    final lines = result.split('\n');
    expect(lines.sublist(1), [
      '## 完全相符',
      startsWith('b1｜符術迴響｜'),
      '## 部分相符',
      startsWith('b2｜符術迴響：反派第一人｜'),
    ]);
    expect(lines.first, contains('另有 1 本書名與作者都不含這個詞，沒列出'));
    expect(lines[2], endsWith('｜簡介：符術迴響 的簡介'));
  });

  test('a filter keeps the searched books whose name, category or intro has '
      'every group, in simplified or traditional, without searching again', () {
    // App 裡搜尋開始前就載好字典（SearchModel）；這裡只給比對用到的字。
    ChineseUtils.initializeFromDictionaryData(['', '', '', '後\t后\n宮\t宫\n']);
    SearchBook withIntro(String name, String intro, {String? kind}) =>
        _book(name)
          ..intro = intro
          ..kind = kind;
    final library = _Library({
      '穿越': [
        withIntro('穿越射鷹', '郭靖的兄弟', kind: '武俠,後宮'),
        withIntro('穿越之夜行', '回到錦庸的世界，一路后宫'),
        withIntro('穿越錦庸', '一心練武，無女主'),
        withIntro('穿越末世', '末世求生，後宮'),
      ],
    })..tierOf = {'穿越射鷹': 0};
    final ai = _Ai([
      _calls([
        ('search', {'keyword': '穿越', 'filter': '後宮 錦庸|射鷹'}),
        ('search', {'keyword': '穿越', 'filter': '星際'}),
      ]),
    ]);
    return session(library, ai).start().then((_) {
      final results = ai.toolResults(2);
      final lines = results.first.split('\n');
      expect(lines.first, contains('篩選「後宮 錦庸|射鷹」：4 本裡符合 2 本'));
      expect(lines.sublist(1), [
        '## 完全相符',
        startsWith('b1｜穿越射鷹｜'),
        '## 部分相符',
        startsWith('b2｜穿越之夜行｜'),
      ]);
      expect(results.last, contains('篩選「星際」：4 本裡符合 0 本'));
      expect(
        library.calls.where((call) => call.startsWith('search')),
        hasLength(1),
        reason: '換篩選詞用同一次搜尋的結果',
      );
    });
  });

  test('the same search with another filter is not the same call', () {
    AiToolCall call(Map<String, Object?> args) =>
        AiToolCall(id: 'c', name: 'search', arguments: jsonEncode(args));
    expect(
      readAiFindCall(call({'keyword': '穿越', 'filter': '後宮'})).key,
      isNot(readAiFindCall(call({'keyword': '穿越', 'filter': '錦庸'})).key),
    );
    expect(
      readAiFindCall(call({'keyword': '穿越', 'filter': ' | '})).key,
      readAiFindCall(call({'keyword': '穿越'})).key,
      reason: '沒有一個詞的篩選詞當沒給',
    );
  });

  test('filter groups split on spaces, commas and 、; words in a group on '
      'a half or full width bar', () {
    expect(aiFindFilterGroups('後宮　錦庸|射鷹、ABC｜銀河'), [
      ['後宮'],
      ['錦庸', '射鷹'],
      ['ABC', '銀河'],
    ]);
    expect(aiFindFilterGroups('|｜'), isEmpty);
  });

  test('the shelf tells each book its category and the start of its intro, '
      'and a shelf book with a source gets a number to look at and '
      'recommend', () async {
    final library = _Library({})
      ..shelfBook = _book('夜行高手', author: '小刀')
      ..detailIntro = '穿越到錦庸的世界';
    final ai = _Ai([
      _calls([('shelf', {})]),
      _calls([
        ('detail', {'book': 'b1'}),
        ('read', {'book': 'b1'}),
      ]),
      _calls([
        (
          'submit',
          {
            'books': [
              {'book': 'b1', 'reason': '在你書架上'},
            ],
            'summary': '照書架',
          },
        ),
      ]),
    ]);
    final find = session(library, ai, count: 1);
    await find.start();
    final shelf = ai.toolResults(2).single;
    expect(
      shelf,
      contains(
        'b1｜夜行高手｜小刀｜小說｜讀了 2.0 小時｜讀到第 100／1400 章｜'
        '分類：都市,後宮｜簡介：穿越後的豔遇人生',
      ),
    );
    expect(library.calls, containsAll(['detail 夜行高手', 'chapter 夜行高手 1']));
    expect(find.picks.single.book.name, '夜行高手');
  });

  test('a book on the shelf found again by a search keeps its number and '
      'takes the sources and the longer intro the search found, even when '
      'the shelf has no author', () async {
    ChineseUtils.initializeFromDictionaryData(['', '', '', '']);
    final found = _book('夜行高手', author: '六空和尚')
      ..intro = '主角變成宋清畫，錦庸十四本小說的大亂世'
      ..addOrigin('https://b.test', name: 'B 站');
    final library = _Library({
      '夜行': [found],
    })..shelfBook = _book('夜行高手', author: '');
    final ai = _Ai([
      _calls([('shelf', {})]),
      _calls([
        ('search', {'keyword': '夜行', 'filter': '錦庸'}),
      ]),
    ]);
    await session(library, ai).start();
    final search = ai.toolResults(3).single;
    expect(search, contains('符合 1 本'));
    expect(search, contains('b1｜夜行高手｜六空和尚'), reason: '同一個網址，作者補上');
    expect(search, contains('2 個書源'));
    expect(search, contains('錦庸十四本'));
    expect(search, isNot(contains('b2')));
  });

  test('a secret in a shelf intro is masked before the intro is cut, so no '
      'piece of it is left', () async {
    const secret = 'token-abc-123456';
    final library = _Library({})
      ..shelfBook = _book('夜行高手')
      ..shelfIntro = '${'穿' * 55}$secret 之後的故事'
      ..secrets.add(secret);
    final ai = _Ai([
      _calls([('shelf', {})]),
    ]);
    await session(library, ai).start();
    final shelf = ai.toolResults(2).single;
    expect(shelf, isNot(contains('token-abc')));
    expect(shelf, contains(aiRepairRedacted));
  });

  // 每一種會截短的內容都試：秘密從截短處前面開始、跨過截短處。送出的、畫面
  // 摘要與完整紀錄都不能留下前半段。
  group('秘密跨過截短處時，前半段也不留下', () {
    const secret = 'HALFLEAK-example-fake-1234';
    // 摘要只留每則結果的開頭 400 字，換成那個位置再試一次。
    for (final at in [390, 2990, 3990]) {
      for (final (what, tool, args, put) in [
        (
          '詳情的簡介',
          'detail',
          {'book': 'b1'},
          (_Library l, String text) => l.detailIntro = text,
        ),
        (
          '發現頁的書源',
          'explore',
          <String, Object?>{},
          (_Library l, String text) => l.exploreSourceName = text,
        ),
        (
          '發現頁的分類',
          'explore',
          {'source': 's1'},
          (_Library l, String text) => l.exploreCategory = text,
        ),
        (
          '發現頁的書',
          'explore',
          {'source': 's1', 'category': 0},
          (_Library l, String text) => l.exploreAuthor = text,
        ),
        (
          '書架',
          'shelf',
          <String, Object?>{},
          (_Library l, String text) => l.shelfBook = _book('夜行', author: text),
        ),
      ]) {
        // 結果前面的標題長短不一：往前錯開幾個字，總有一次跨在正中間。
        test('$what，第 $at 字附近', () async {
          for (var shift = 0; shift < 80; shift += 10) {
            final library = _Library({
              '穿越': [_book('獵影人')],
            })..secrets.add(secret);
            put(library, '${'字' * (at - shift)}$secret${'尾' * 1500}');
            final ai = _Ai([
              _calls([
                ('search', {'keyword': '穿越'}),
              ]),
              _calls([(tool, args)]),
            ]);
            final find = session(library, ai);
            await find.start();
            expect(ai.seen.length, greaterThan(2));
            for (final (where, text) in [
              ('送出', ai.toolResults(3).single),
              ('摘要', find.log.summary),
              ('紀錄', await (await find.log.file())!.readAsString()),
            ]) {
              expect(text, isNot(contains('HALF')), reason: '$where $shift');
            }
          }
        });
      }
    }

    test('作品別名的條目開頭', () async {
      final library = _Library({})
        ..secrets.add(secret)
        ..workIntro = '${'字' * 290}$secret${'尾' * 100}';
      final ai = _Ai([
        _calls([
          ('names', {'name': '鐵鋸人'}),
        ]),
      ]);
      await session(library, ai).start();
      expect(ai.toolResults(2).single, contains(aiRepairRedacted));
      expect(ai.toolResults(2).single, isNot(contains('HALF')));
    });
  });

  test('deep: reading only the last chapter of a longer novel is not '
      'reading it', () async {
    final ai = _Ai([
      _calls([
        ('search', {'keyword': '穿越'}),
      ]),
      _calls([
        ('detail', {'book': 'b1'}),
        ('read', {'book': 'b1', 'chapter': -1}),
      ]),
      _calls([
        (
          'submit',
          {
            'books': [
              {'book': 'b1', 'reason': '獵影'},
            ],
            'summary': '先交',
          },
        ),
      ]),
    ]);
    await session(
      _Library({
        '穿越': [_book('獵影人')],
      }),
      ai,
      depth: AiFindDepth.deep,
      count: 1,
    ).start();
    expect(ai.toolResults(4).single, contains('b1《獵影人》：還沒讀過正文'));
  });

  test('a submit before a detail in the same reply is judged before that '
      'detail runs', () async {
    final library = _Library({
      '穿越': [_book('獵影人')],
    });
    final ai = _Ai([
      _calls([
        ('search', {'keyword': '穿越'}),
      ]),
      _calls([
        (
          'submit',
          {
            'books': [
              {'book': 'b1', 'reason': '獵影'},
            ],
            'summary': '先交',
          },
        ),
        ('detail', {'book': 'b1'}),
      ]),
    ]);
    await session(library, ai).start();
    final results = ai.toolResults(3);
    expect(results.first, contains('b1《獵影人》：還沒看過詳情'));
    expect(results.last, contains('# b1 的詳情'));
  });

  test('the same book spelled with different width or spaces keeps one '
      'number and cannot be recommended twice', () async {
    final library = _Library({
      '獵影': [_book('獵影人')],
      '人': [
        SearchBook(
          bookUrl: 'https://b.test/x',
          name: '獵影 人',
          author: '作者',
          origin: 'https://b.test',
        ),
      ],
    });
    final ai = _Ai([
      _calls([
        ('search', {'keyword': '獵影'}),
        ('search', {'keyword': '人'}),
      ]),
    ]);
    await session(library, ai, depth: AiFindDepth.quick).start();
    final results = ai.toolResults(2);
    expect(results.last, contains('b1｜'), reason: '第二次搜到的同一本還是 b1');
    expect(results.last, isNot(contains('b2')));
  });

  test('a detail says how many chapters the book has, or that the page does '
      'not say', () async {
    final ai = _Ai([
      _calls([
        ('search', {'keyword': '穿越'}),
      ]),
      _calls([
        ('detail', {'book': 'b1'}),
      ]),
    ]);
    await session(
      _Library({
        '穿越': [_book('獵影人')],
      }),
      ai,
    ).start();
    expect(ai.toolResults(3).single, contains('章數：詳情頁沒寫'));
  });

  test('names tells every regional name of a work, or that there is no '
      'entry', () async {
    final ai = _Ai([
      _calls([
        ('names', {'name': '鐵鋸人'}),
        ('names', {'name': '沒有這部'}),
      ]),
    ]);
    await session(_Library({}), ai).start();
    final results = ai.toolResults(2);
    expect(results.first, contains('條目《鐵鋸人》'));
    expect(results.first, contains('中國大陸：钢锯人'));
    expect(results.first, contains('開頭：《鐵鋸人》是由日本漫畫家'));
    expect(results.first, contains('別名（轉到這個條目的名稱）：鋼鋸人、Chainsaw Man'));
    expect(results.first, contains('同一個詞搜到的其他條目：鐵鋸人角色列表'));
    expect(results.last, contains('中文維基百科沒有「沒有這部」的條目'));
  });

  test('a detail with HTML tags and line breaks reads as plain text', () async {
    final library = _Library({
      '穿越': [_book('獵影人')],
    })..detailIntro = '<div class="intro">獵影人：<br>穿越後<b>獵影</b>升級</div>';
    final ai = _Ai([
      _calls([
        ('search', {'keyword': '穿越'}),
      ]),
      _calls([
        ('detail', {'book': 'b1'}),
      ]),
    ]);
    await session(library, ai).start();
    final detail = ai.toolResults(3).single;
    expect(detail, contains('簡介：獵影人：\n穿越後獵影升級'));
    expect(detail, isNot(contains('<')));
  });

  test('secrets of the sources the tools touched are masked in what the AI '
      'reads and in the log', () async {
    const secret = 'token-abc-123456';
    final library = _Library({
      '穿越': [_book('獵影人$secret')],
    })..secrets.add(secret);
    final ai = _Ai([
      _calls([
        ('search', {'keyword': '穿越'}),
      ]),
    ]);
    final find = session(library, ai);
    await find.start();
    final result = ai.toolResults(2).single;
    expect(result, isNot(contains(secret)));
    expect(result, contains(aiRepairRedacted));
    final log = await (await find.log.file())!.readAsString();
    expect(log, isNot(contains(secret)));
  });

  test('推薦的書帶著別的書源補的封面：沒含登入值的留著，含的不留', () {
    const secret = 'token-old-login-123456';
    CoverRef? kept(CoverRef cover) =>
        AiFindPrivacy({secret})
            .picks([(book: _book('獵影人')..cover = cover, reason: '可讀')])
            .single
            .book
            .cover;

    const safe = (url: 'https://b.test/1.jpg', origin: 'https://b.test');
    expect(kept(safe), safe);
    expect(kept((url: 'https://b.test/$secret', origin: safe.origin)), isNull);
  });

  test('找書的暫停、補條件、推薦與差一點的書都遮住登入值，重開後不再送出原文', () async {
    const secret = 'token-old-login-123456';
    final first = _book('獵影人')
      ..intro = '穿越 $secret 的故事'
      ..kind = '武俠 $secret'
      ..originName = '書站 $secret'
      ..coverUrl = 'https://a.test/cover?t=$secret'
      ..variable = jsonEncode({'login': secret})
      ..addOrigin('https://b.test', name: '另一站 $secret');
    final second = _book('斬獸')..intro = '也有 $secret';
    final library =
        _Library({
            '穿越': [first, second],
          })
          ..detailIntro = '網站詳情 $secret'
          ..secrets.add(secret);
    final submit = _calls([
      (
        'submit',
        {
          'books': [
            {'book': 'b1', 'reason': '可讀'},
          ],
          'passed': [
            {'book': 'b2', 'reason': '太短'},
          ],
          'summary': '完成',
        },
      ),
    ]);
    final ai = _Ai([
      _calls([
        ('search', {'keyword': '穿越'}),
      ]),
      _calls([
        ('detail', {'book': 'b1'}),
      ]),
      submit,
    ]);
    final saved = <String>[];
    final find = session(library, ai, depth: AiFindDepth.quick)
      ..onCheckpoint = ((progress) => saved.add(progress.text));
    await find.start();
    expect(find.canFollowUp, isTrue);
    final history = find.record!;
    expect(history.picks.single.book.bookUrl, first.bookUrl);
    expect(history.passed.single.book.bookUrl, second.bookUrl);
    expect(history.picks.single.book.intro, contains(aiRepairRedacted));
    expect(history.picks.single.book.coverUrl, isNull);
    expect(first.intro, contains(secret), reason: '不改動來源交來的書卡');
    final followUp = find.followUpProgress('繼續找').text;
    for (final data in [...saved, followUp, jsonEncode(history.toJson())]) {
      expect(data, isNot(contains(secret)));
    }
    // 換一份書庫，原登入值已刪除。重搜時簡介較短，會保留上次的。
    final nextAi = _Ai([
      _calls([
        ('search', {'keyword': '重搜'}),
      ]),
      submit,
    ]);
    final next = AiFindSession.restore(
      AiFindProgress.parse(followUp),
      library: (_) => _Library({
        '重搜': [_book('獵影人')..intro = null],
      }),
      ask: nextAi.call,
      log: find.log,
    );
    sessions.add(next);
    await next.start();
    expect(nextAi.toolResults(2).single, contains('b1｜'));
    expect(nextAi.toolResults(2).single, contains(aiRepairRedacted));
    expect(nextAi.toolResults(2).single, isNot(contains(secret)));
  });

  // 每一輪都存檔，查過的書會到上百本：沒變的給同一份，才不用每輪重編。
  test('存檔時沒變過的書給同一份，讀過簡介的那本才換新的；接著做也一樣', () async {
    final library = _Library({
      '穿越': [_book('獵影人'), _book('守夜人')],
    });
    final ai = _Ai([
      _calls([
        ('search', {'keyword': '穿越'}),
      ]),
      _calls([
        ('detail', {'book': 'b1'}),
      ]),
      _calls([
        ('search', {'keyword': '沒有這種書'}),
      ]),
    ]);
    List<Object?> books(AiFindProgress progress) =>
        (progress.data['agent']! as Map)['books'] as List<Object?>;
    final saved = <AiFindProgress>[];
    final find = session(library, ai, depth: AiFindDepth.quick)
      ..onCheckpoint = saved.add;
    await find.start();
    final found = saved.firstWhere((progress) => books(progress).length == 2);
    expect(books(saved.last).first, isNot(same(books(found).first)));
    expect(books(saved.last).last, same(books(found).last));

    final again = <AiFindProgress>[];
    final next = AiFindSession.restore(
      saved.last,
      library: (_) => library,
      ask: _Ai(const []).call,
      log: find.log,
    )..onCheckpoint = again.add;
    sessions.add(next);
    await next.start();
    for (final (i, book) in books(saved.last).indexed) {
      expect(books(again.last)[i], same(book));
    }
  });

  // 書架一段一段登記；同一本由先登記的決定書源，別的工具不能插隊。
  for (final tool in ['explore', 'search']) {
    test('整理書架的途中 $tool 找到同一本，推薦的仍是書架上那本', () async {
      final library = _BigShelf(target: true);
      final asked = <List<AiMessage>>[];
      final find = session(
        library,
        _Ai(const []),
        depth: AiFindDepth.quick,
        ask: (messages, _) async {
          asked.add([...messages]);
          if (asked.length == 1) {
            return _calls([
              ('shelf', {}),
              if (tool == 'explore')
                ('explore', {'source': 's1', 'category': 0})
              else
                ('search', {'keyword': '目標書'}),
            ]);
          }
          final id = RegExp(r'(b\d+)｜目標書')
              .firstMatch(messages.last.content)!
              .group(1);
          return _calls([
            (
              'submit',
              {
                'books': [
                  {'book': id, 'reason': '合'},
                ],
                'summary': '說明',
              },
            ),
          ]);
        },
      );
      await find.start();
      expect(library.calls, contains('途中'));
      expect(find.picks.single.book.origin, 'https://shelf.test');
    });
  }

  test('整理書架的途中按暫停或結束，等著登記的工具不會卡住', () async {
    for (final stop in [false, true]) {
      final library = _BigShelf(target: true);
      late final AiFindSession find;
      library.midway = () => stop ? find.stop() : find.pause();
      find = session(
        library,
        _Ai([
          _calls([
            ('shelf', {}),
            ('explore', {'source': 's1', 'category': 0}),
          ]),
        ]),
        depth: AiFindDepth.quick,
      )..onCheckpoint = (_) {};
      await find.start().timeout(const Duration(seconds: 10));
      expect(library.calls, contains('途中'));
      expect(find.phase, stop ? WorkPhase.finished : WorkPhase.paused);
    }
  });

  test('存檔分段整理到一半，讀章節開始又出錯結束，之後每份存檔都記得讀過', () async {
    final library = _BigExplore();
    final ai = _Ai([
      _calls([
        ('search', {'keyword': '穿越'}),
      ]),
      _calls([
        ('names', {'name': '甲'}),
        ('explore', {'source': 's1', 'category': 0}),
        ('names', {'name': '乙'}),
        ('names', {'name': '丙'}),
        ('read', {'book': 'b1', 'chapter': 1}),
      ]),
    ]);
    final read = <bool>[];
    final find = session(library, ai, depth: AiFindDepth.quick)
      ..onCheckpoint = (progress) {
        final agent = (jsonDecode(progress.text) as Map)['agent'] as Map;
        final books = agent['books'] as List;
        if (books.length > 1) {
          read.add((books.first as Map)['readTried'] as bool);
        }
      };
    await find.start();
    expect(library.calls, contains('chapter 獵影人 1'));
    expect(read, isNotEmpty);
    expect(read, everyElement(isTrue));
  });

  test('書很多、存檔要分段整理時，交出推薦後馬上按暫停，結果照樣留著', () async {
    final library = _BigShelf();
    final ai = _Ai([
      _calls([('shelf', {})]),
      _calls([
        (
          'submit',
          {
            'books': [
              {'book': 'b1', 'reason': '合'},
            ],
            'summary': '說明',
          },
        ),
      ]),
    ]);
    final find = session(library, ai, depth: AiFindDepth.quick)
      ..onCheckpoint = (_) {};
    var pressed = false;
    find.addListener(() {
      if (pressed || !find.now.startsWith('交出')) return;
      pressed = true;
      Timer.run(find.pause);
    });
    await find.start();
    expect(pressed, isTrue);
    expect(find.outcome, AiFindOutcome.found);
    expect(find.picks.single.book.name, '書0');
  });

  test('先看有沒有可能含登入值再遮，結果和每段都走整套一樣', () {
    const secrets = {'a+b/祕 密"x', '短碼1234', 'k%2Fy'};
    final privacy = AiFindPrivacy(secrets);
    for (final value in [
      '',
      '沒有登入值的一段字',
      '前短碼1234後',
      'https://a.test/?t=a%2Bb%2F%E7%A5%95+%E5%AF%86%22x&n=1',
      'https://a.test/?t=a%2bb%2f%e7%a5%95%20%e5%af%86%22x',
      r'{"t":"a+b/祕 密\"x"}',
      'k%2fy 與 k%2Fy',
      '只有百分號 100%',
    ]) {
      expect(privacy.text(value), redactAiRepairSecrets(value, secrets));
    }
  });

  test('敏感網址不寫進找書紀錄，接續搜尋不把舊書號交給別本書', () async {
    const secret = 'only-this-login-token';
    final library = _Library({
      '穿越': [_book('書一')..bookUrl = 'https://a.test/1?t=$secret', _book('書二')],
    })..secrets.add(secret);
    final ai = _Ai([
      _calls([
        ('search', {'keyword': '穿越'}),
      ]),
    ]);
    final find = session(library, ai, depth: AiFindDepth.quick);
    await find.start();
    final progress = find.followUpProgress('換一種').text;
    expect(progress, isNot(contains(secret)));
    final nextAi = _Ai([
      _calls([
        ('search', {'keyword': '武俠'}),
      ]),
    ]);
    final next = AiFindSession.restore(
      AiFindProgress.parse(progress),
      library: (_) => _Library({
        '武俠': [_book('書三')],
      }),
      ask: nextAi.call,
      log: find.log,
    );
    sessions.add(next);
    await next.start();
    expect(nextAi.toolResults(2).single, contains('b3｜'));
  });

  // 章節先遮秘密再分段：秘密剛好跨過分段處時，兩半都不留（#529 第 47 條）。
  test('a secret across where a chapter is cut is masked whole', () async {
    const left = 'LEFTq7Wk';
    const right = 'RIGHTz3Pm';
    final library =
        _Library({
            '穿越': [_book('獵影人')],
          })
          ..secrets.add('$left$right')
          ..chapterText = '${'字' * 2996}$left$right${'尾' * 1000}';
    final ai = _Ai([
      _calls([
        ('search', {'keyword': '穿越'}),
      ]),
      _calls([
        ('read', {'book': 'b1', 'chapter': 1}),
      ]),
    ]);
    await session(library, ai).start();

    final read = ai.toolResults(3).single;
    expect(read, isNot(contains(left.substring(0, 4))));
    expect(read, isNot(contains(right)));
  });

  test('arguments that are not JSON are dropped and the same conversation '
      'is sent again', () async {
    final ai = _Ai([
      AiReply(
        content: '',
        toolCalls: [
          AiToolCall(id: 'bad', name: 'search', arguments: '{"keyword">"x"}'),
        ],
        reasoning: '',
        usage: null,
        firstData: Duration.zero,
      ),
    ]);
    final find = session(_Library({}), ai);
    await find.start();
    expect(find.outcome, AiFindOutcome.found);
    expect(ai.seen[1], hasLength(ai.seen[0].length), reason: '寫壞的那則沒有接進對話');
  });

  group('every way of not converging ends as unfinished', () {
    AiReply noTool() => AiReply(
      content: '我想想',
      toolCalls: const [],
      reasoning: '',
      usage: null,
      firstData: Duration.zero,
    );
    // 每次交不同的編號：同樣的交出算同一個呼叫，第 4 次就先停了。
    AiReply submitUnknown(int i) => _calls([
      (
        'submit',
        {
          'books': [
            {'book': 'b${90 + i}', 'reason': '編的'},
          ],
          'summary': '交',
        },
      ),
    ]);

    for (final (name, script, reason) in [
      (
        'no tool call three rounds in a row',
        [for (var i = 0; i < 3; i++) noTool()],
        '連續 3 輪沒有呼叫工具',
      ),
      (
        'the same search four times',
        [
          for (var i = 0; i < 4; i++)
            _calls([
              ('search', {'keyword': '穿越'}),
            ]),
        ],
        '同樣的工具與參數第 4 次',
      ),
      (
        'a submit rejected five times',
        [for (var i = 0; i < 5; i++) submitUnknown(i)],
        '交出連續被退 5 次',
      ),
      (
        'rounds running out',
        [
          for (var i = 0; i < AiAgentKnobs.maxRounds; i++)
            _calls([
              ('search', {'keyword': '關鍵字$i'}),
            ]),
        ],
        '用完 ${AiAgentKnobs.maxRounds} 輪還沒交出',
      ),
    ]) {
      test(name, () async {
        final find = session(_Library({}), _Ai(script));
        await find.start();
        expect(find.outcome, AiFindOutcome.unfinished);
        expect(find.failure, contains(reason));
        expect(find.phase.active, isFalse);
        expect(
          find.rounds.where((r) => r.state == AiRepairStepState.running),
          isEmpty,
          reason: '頁面上沒有停在進行中的那一輪',
        );
      });
    }
  });

  test('every tool says which arguments it needs', () {
    for (final tool in aiFindTools) {
      if (tool.parameters.isEmpty) continue;
      final properties = tool.parameters['properties']! as Map;
      for (final name in tool.parameters['required']! as List) {
        expect(properties.keys, contains(name), reason: tool.name);
      }
    }
  });

  group('limits', () {
    test('one reply runs at most 10 tool calls; the rest are told they did '
        'not run and are not counted as bad commands', () async {
      final keywords = [for (var i = 1; i <= 12; i++) '關鍵字$i'];
      final library = _Library({
        for (final keyword in keywords) keyword: [_book('書$keyword')],
      });
      final ai = _Ai([
        _calls([
          for (final keyword in keywords) ('search', {'keyword': keyword}),
        ]),
        _calls([
          ('submit', {'books': [], 'summary': '交'}),
        ]),
      ]);
      final find = session(library, ai);
      await find.start();

      expect(library.calls, hasLength(aiFindMaxToolCallsPerReply));
      final results = ai.toolResults(2);
      expect(results, hasLength(12));
      expect(results.take(10), everyElement(contains('共 1 本')));
      expect(results.skip(10), everyElement(contains('這一輪最多 10 個呼叫，這項沒有執行')));
      expect(
        find.stats!.toolCalls,
        aiFindMaxToolCallsPerReply + 1,
        reason: '十個執行的加上下一輪的交出',
      );
      expect(find.stats!.badCommands, 0);
    });

    test(
      'a nearly used read budget adds a reminder with the characters left',
      () async {
        final library = _Library({
          '穿越': [_book('獵影人')],
        });
        final ai = _Ai([
          _calls([
            ('search', {'keyword': '穿越'}),
          ]),
          _calls([
            ('submit', {'books': [], 'summary': '交'}),
          ]),
        ]);
        final find = session(library, ai);
        find.readChars = aiFindReadBudget - aiFindReadWarnLeft - 10;
        await find.start();

        expect(ai.toolResults(2).single, contains('還剩約'));
      },
    );

    test('at the read budget no more reading runs; a submit without the deep '
        'checks is still accepted', () async {
      final library = _Library({
        '穿越': [_book('獵影人')],
      });
      final ai = _Ai([
        _calls([
          ('search', {'keyword': '穿越'}),
        ]),
        _calls([
          ('detail', {'book': 'b1'}),
        ]),
        _calls([
          (
            'submit',
            {
              'books': [
                {'book': 'b1', 'reason': '穿越'},
              ],
              'summary': '照看過的書交',
            },
          ),
        ]),
      ]);
      final find = session(library, ai, depth: AiFindDepth.deep);
      find.readChars = aiFindReadBudget - 1;
      await find.start();

      expect(ai.toolResults(2).single, contains('讀取額度用完了'));
      expect(ai.toolResults(3).single, contains('不能再讀'));
      expect(library.calls.where((call) => call.startsWith('detail')), isEmpty);
      expect(find.outcome, AiFindOutcome.found);
      expect(find.picks.single.book.name, '獵影人');
    });

    test('a huge detail intro, explore list and shelf are cut to one call\'s '
        'length', () async {
      final library =
          _Library({
              '穿越': [_book('獵影人')],
            })
            ..detailIntro = '介' * (aiFindDetailIntroLength + 500)
            ..exploreCategoryCount = 1000
            ..shelfCount = 1000;
      final ai = _Ai([
        _calls([
          ('search', {'keyword': '穿越'}),
          ('shelf', {}),
        ]),
        _calls([
          ('explore', {'source': 's1'}),
          ('detail', {'book': 'b1'}),
        ]),
        _calls([
          ('submit', {'books': [], 'summary': '交'}),
        ]),
      ]);
      final find = session(library, ai);
      await find.start();

      final first = ai.toolResults(2);
      expect(
        first.firstWhere((text) => text.contains('# 書架')).length,
        lessThan(aiFindShelfLength + 200),
      );
      final second = ai.toolResults(3);
      expect(
        second.firstWhere((text) => text.contains('的分類')).length,
        lessThan(aiFindExploreLength + 200),
      );
      expect(
        second.firstWhere((text) => text.contains('的詳情')).length,
        lessThan(aiFindDetailIntroLength + 500),
      );
    });

    test(
      'the read count is saved with the paused find and resumed from it',
      () async {
        final library = _Library({
          '穿越': [_book('獵影人')],
        });
        final ai = _Ai([
          _calls([
            ('search', {'keyword': '穿越'}),
          ]),
          _calls([
            ('submit', {'books': [], 'summary': '交'}),
          ]),
        ]);
        final find = session(library, ai);
        find.readChars = 1234;
        final saved = <String>[];
        find.onCheckpoint = _eachRound(saved);
        await find.start();

        int count(String progress) =>
            ((jsonDecode(progress) as Map)['agent'] as Map)['readChars'] as int;
        expect(count(saved[0]), 1234);
        final afterSearch = count(saved[1]);
        expect(afterSearch, greaterThan(1234));

        final resumed = AiFindSession.restore(
          AiFindProgress.parse(saved[1]),
          library: (_) => library,
          ask: _Ai([
            _calls([
              ('submit', {'books': [], 'summary': '交'}),
            ]),
          ]).call,
          log: AiRepairLog.find(
            description: '爽文、穿越',
            directory: () async => logs,
          ),
        );
        sessions.add(resumed);
        await resumed.start();
        expect(resumed.readChars, afterSearch);
        expect(resumed.outcome, AiFindOutcome.found);
      },
    );

    test('a save from before the read count resumes from 0', () async {
      final ai = _Ai([
        _calls([('shelf', {})]),
        _calls([
          ('submit', {'books': [], 'summary': '交'}),
        ]),
      ]);
      final full = session(_Library({}), ai);
      final saved = <String>[];
      full.onCheckpoint = ((progress) => saved.add(progress.text));
      await full.start();

      final json = jsonDecode(saved.first) as Map<String, Object?>;
      final agent = {...json['agent']! as Map<String, Object?>}
        ..remove('readChars');
      final next = _Ai([
        _calls([('shelf', {})]),
        _calls([
          ('submit', {'books': [], 'summary': '交'}),
        ]),
      ]);
      final resumed = AiFindSession.restore(
        AiFindProgress.parse(jsonEncode({...json, 'agent': agent})),
        library: (_) => _Library({}),
        ask: next.call,
        log: AiRepairLog.find(
          description: '爽文、穿越',
          directory: () async => logs,
        ),
      );
      sessions.add(resumed);
      await resumed.start();

      expect(resumed.outcome, AiFindOutcome.found);
      expect(resumed.readChars, greaterThan(0), reason: '舊存檔當 0，接著加書架的字');
    });
  });

  group('pause and resume', () {
    _Library library() => _Library({
      '穿越': [_book('獵影人'), _book('斬獸')],
    });
    List<AiReply> script() => [
      _calls([
        ('search', {'keyword': '穿越'}),
        ('shelf', {}),
      ]),
      _calls([
        ('explore', {}),
        ('detail', {'book': 'b1'}),
      ]),
      _calls([
        ('explore', {'source': 's1', 'category': 0}),
      ]),
      _calls([
        (
          'submit',
          {
            'books': [
              {'book': 'b1', 'reason': '獵影'},
              {'book': 'b2', 'reason': '斬獸'},
            ],
            'summary': '先交',
          },
        ),
      ]),
      _calls([
        ('detail', {'book': 'b2'}),
        ('read', {'book': 'b1', 'chapter': 1}),
        ('read', {'book': 'b2', 'chapter': 1}),
        ('read', {'book': 'b1', 'chapter': -1}),
        ('read', {'book': 'b2', 'chapter': -1}),
      ]),
      _calls([
        (
          'submit',
          {
            'books': [
              {'book': 'b1', 'reason': '穿越後獵影'},
              {'book': 'b2', 'reason': '升級爽文'},
            ],
            'summary': '讀過兩本',
          },
        ),
      ]),
    ];
    String sent(List<AiMessage> messages) =>
        jsonEncode([for (final m in messages) agentMessageToJson(m)]);

    test(
      'stopping before any round and resuming from what was saved sends '
      'what an uninterrupted find sends and ends with the same picks',
      () async {
        // 深入：交出要看過詳情、讀過正文，接著做時看過什麼要從存檔讀回來；
        // 發現頁的書源編號與書的編號也要接得上；「不想看的」清單也一樣。
        final ai = _Ai(script());
        final full = session(
          library(),
          ai,
          depth: AiFindDepth.deep,
          avoid: ['女頻', '後宮'],
        );
        final saved = <String>[];
        full.onCheckpoint = _eachRound(saved);
        await full.start();
        expect(ai.seen.first[1].content, endsWith('# 不想看的\n女頻、後宮'));
        expect(full.outcome, AiFindOutcome.found);
        expect(full.picks.map((p) => p.book.name), ['獵影人', '斬獸']);
        expect(saved, hasLength(6));

        for (final (k, progress) in saved.indexed) {
          final next = _Ai(script().sublist(k));
          final resumed = AiFindSession.restore(
            AiFindProgress.parse(progress),
            library: (_) => library(),
            ask: next.call,
            log: AiRepairLog.find(
              description: '爽文、穿越',
              directory: () async => logs,
            ),
          );
          sessions.add(resumed);
          final again = <String>[];
          resumed.onCheckpoint = ((progress) => again.add(progress.text));
          expect(resumed.rounds, hasLength(k));
          expect(resumed.nextRound, k + 1);
          await resumed.start();
          expect(
            next.seen.map(sent),
            ai.seen.sublist(k).map(sent),
            reason: '從第 ${k + 1} 輪前接著做',
          );
          expect(resumed.outcome, full.outcome);
          expect(resumed.picks.map((p) => p.book.name), ['獵影人', '斬獸']);
          expect(
            resumed.picks.first.book.origins,
            full.picks.first.book.origins,
          );
          expect(resumed.tokens, full.tokens);
          expect(resumed.rounds, hasLength(full.rounds.length));
          expect(resumed.record!.id, full.record!.id);
        }
      },
    );

    test('別的書源補的封面帶著給它的書源，暫停再接著做也是；紀錄裡不記', () async {
      const cover = (url: 'https://b.test/cover.jpg', origin: 'https://b.test');
      _Library covered() => _Library({
        '穿越': [
          SearchBook.aggregate([
            _book('獵影人')..latestChapterTitle = '第9章',
            SearchBook(
              bookUrl: 'https://b.test/1',
              name: '獵影人',
              author: '作者',
              origin: 'https://b.test',
              coverUrl: cover.url,
            ),
          ]),
        ],
      });
      List<AiReply> replies() => [
        _calls([
          ('search', {'keyword': '穿越'}),
        ]),
        _calls([
          (
            'submit',
            {
              'books': [
                {'book': 'b1', 'reason': '獵影'},
              ],
              'summary': '交出',
            },
          ),
        ]),
      ];
      final saved = <String>[];
      final find = session(covered(), _Ai(replies()), depth: AiFindDepth.quick)
        ..onCheckpoint = ((progress) => saved.add(progress.text));
      await find.start();
      expect(find.picks.single.book.cover, cover);
      expect(find.record!.picks.single.book.toJson()['coverUrl'], isNull);

      final resumed = AiFindSession.restore(
        AiFindProgress.parse(saved.last),
        library: (_) => covered(),
        ask: _Ai(replies().sublist(1)).call,
        log: AiRepairLog.find(description: '穿越', directory: () async => logs),
      );
      sessions.add(resumed);
      await resumed.start();
      expect(resumed.picks.single.book.cover, cover);

      // 以前只留了圖片網址，沒有給圖的書源；詳情也沒有記書源。
      final old = jsonDecode(saved.last) as Map<String, dynamic>;
      final candidate = old['agent']['books'].first as Map<String, dynamic>;
      candidate.remove('cover');
      candidate['book']['coverUrl'] = cover.url;
      candidate['detail'] = {'coverUrl': cover.url};
      final legacy = AiFindSession.restore(
        AiFindProgress.parse(jsonEncode(old)),
        library: (_) => covered(),
        ask: _Ai(replies().sublist(1)).call,
        log: AiRepairLog.find(description: '穿越', directory: () async => logs),
      );
      sessions.add(legacy);
      await legacy.start();
      expect(legacy.picks.single.book.cover, isNull);
      expect(legacy.picks.single.book.toBook().coverUrl, isNull);
    });

    test('找書偏好的金鑰與登入資料不進對話、接續存檔或完整紀錄', () async {
      final ai = _Ai([script().first, script().last]);
      final saved = <String>[];
      final find = AiFindSession(
        description: '想看穿越',
        preference:
            '喜歡群像 test-secret-key known-secret\nCookie: sid=private-cookie',
        depth: AiFindDepth.quick,
        library: library()..secrets.add('known-secret'),
        service: (
          baseUrl: 'https://ai.example',
          model: 'm',
          apiKey: 'test-secret-key',
          effort: '',
        ),
        ask: ai.call,
        log: AiRepairLog.find(description: '穿越', directory: () async => logs),
      )..onCheckpoint = ((progress) => saved.add(progress.text));
      sessions.add(find);
      await find.start();
      final followUp = find.followUpProgress('只留第二本').text;
      for (final text in [
        ...ai.seen.map(sent),
        ...saved,
        followUp,
        await (await find.log.file())!.readAsString(),
      ]) {
        expect(text, contains('喜歡群像'));
        for (final secret in [
          'test-secret-key',
          'known-secret',
          'private-cookie',
        ]) {
          expect(text.contains(secret), isFalse, reason: secret);
        }
      }
    });

    for (final retryable in [true, false]) {
      test('服務中斷保留最後完整一輪、用量和對話標籤，繼續不重查（retryable=$retryable）', () async {
        // 一時的錯補送過一次，兩次的用量都算。
        final tries = retryable ? 2 : 1;
        final saved = <String>[];
        final seen = <String>[];
        final find = AiFindSession(
          description: '想看穿越',
          preference: '喜歡群像',
          depth: AiFindDepth.quick,
          library: library(),
          ask: (messages, _) async {
            seen.add(sent(messages));
            if (seen.length == 1) return script().first;
            throw AiServiceException(
              '出錯的原始內容',
              retryable: retryable,
              usage: (prompt: 70, cached: 60, completion: 2, reasoning: 1),
            );
          },
          log: AiRepairLog.find(description: '穿越', directory: () async => logs),
        )..onCheckpoint = ((progress) => saved.add(progress.text));
        sessions.add(find);
        await find.start();
        expect(find.isPaused, isTrue);
        expect(find.record, isNull);
        expect(saved.last, isNot(contains('出錯的原始內容')));
        expect(seen.first, contains('喜歡群像'));
        final ai = _Ai([script().last]);
        final next = AiFindSession.restore(
          AiFindProgress.parse(saved.last),
          library: (_) => library(),
          ask: ai.call,
          log: find.log,
        );
        sessions.add(next);
        expect(next.interrupted, isTrue);
        expect(next.conversationId, find.conversationId);
        expect(next.id, find.id);
        expect(next.rounds, hasLength(1));
        expect(seen, hasLength(1 + tries));
        expect(next.tokens, 1100 + 72 * tries);
        await next.start();
        expect(sent(ai.seen.single), seen.last);
        expect(next.interrupted, isFalse);
        expect(next.outcome, AiFindOutcome.found);
        expect(next.picks.map((pick) => pick.book.name), ['獵影人', '斬獸']);
        expect(next.tokens, 2200 + 72 * tries);
        expect(next.stats!.cached, 60 * tries);
      });
    }

    test('系統斷線保留最後實報，重開後從同一輪繼續，不重查書源', () async {
      const privateText = 'fake-login-in-connection-error';
      Stream<Uint8List> interrupted() async* {
        yield utf8.encode(
          'data: {"type":"message_start","message":{"usage":{"input_tokens":17,'
          '"cache_read_input_tokens":80,"output_tokens":1}}}\n\n'
          'data: {"type":"message_delta","usage":{"output_tokens":7}}\n\n',
        );
        throw const SocketException(privateText);
      }

      final service = FakeClaude([
        claudeCall('a', 'search', {'keyword': '穿越'}),
        // 補送的那次也斷。
        for (var i = 0; i < 2; i++)
          ResponseBody(
            interrupted(),
            200,
            headers: {
              Headers.contentTypeHeader: ['text/event-stream'],
            },
          ),
        claudeCall('b', 'submit', {
          'books': [
            {'book': 'b1', 'reason': '符合條件'},
          ],
          'summary': '找到一本',
        }),
      ]);
      AgentAsk ask(AiChatClient client) =>
          (messages, token) =>
              client.complete(messages, tools: aiFindTools, cancelToken: token);
      final saved = <String>[];
      final books = library();
      final find = session(
        books,
        _Ai([]),
        depth: AiFindDepth.quick,
        ask: ask(service.client()),
      )..onCheckpoint = ((progress) => saved.add(progress.text));
      await find.start();
      expect(service.requests, hasLength(3));
      expect(find.isPaused, isTrue);
      expect(find.interrupted, isTrue);
      expect(find.record, isNull);
      expect(find.tokens, 12 + 2 * (97 + 7));
      expect(books.calls, hasLength(1));
      expect(saved, everyElement(isNot(contains(privateText))));
      expect(find.log.summary, isNot(contains(privateText)));

      final reopened = library();
      final next = AiFindSession.restore(
        AiFindProgress.parse(saved.last),
        library: (_) => reopened,
        ask: ask(service.client()),
        log: find.log,
      );
      sessions.add(next);
      expect(next.nextRound, 2);
      expect(next.tokens, find.tokens);
      expect(next.conversationId, find.conversationId);
      await next.start();
      expect(service.requests, hasLength(4));
      expect(service.requests.last, service.requests[1]);
      expect(reopened.calls, isEmpty);
      expect(next.outcome, AiFindOutcome.found);
      expect(next.picks.single.book.name, books.results['穿越']!.first.name);
      expect(next.tokens, 12 + 2 * (97 + 7) + 12);
      expect(next.stats!.cached, 160);
      expect(next.stats!.toolCalls, 2);
      expect(
        await (await next.log.file())!.readAsString(),
        isNot(contains(privateText)),
      );
    });

    for (final empty in [false, true]) {
      test('中斷前只回文字的次數繼續計算（空白回覆=$empty）', () async {
        final saved = <String>[];
        const text = AiReply(content: '我想想');
        var asked = 0;
        final find = session(
          library(),
          _Ai([]),
          ask: (_, _) async {
            if (++asked <= 2) return text;
            if (empty) throw const AiEmptyReply();
            throw const AiServiceException('斷線', retryable: true);
          },
        )..onCheckpoint = ((progress) => saved.add(progress.text));
        await find.start();
        expect(find.interrupted, isTrue);
        expect(asked, empty ? 3 : 4, reason: '斷線補送過一次');

        var retried = 0;
        final next = AiFindSession.restore(
          AiFindProgress.parse(saved.last),
          library: (_) => library(),
          ask: (_, _) async {
            retried++;
            return text;
          },
          log: find.log,
        )..onCheckpoint = ((progress) => saved.add(progress.text));
        sessions.add(next);
        await next.start();
        expect(retried, 1);
        expect(next.interrupted, isFalse);
        expect(next.outcome, AiFindOutcome.unfinished);
      });
    }

    test('連續收到空白回覆時暫停，繼續沿用對話、書號和用量', () async {
      final saved = <String>[];
      final seen = <String>[];
      final find = session(
        library(),
        _Ai([]),
        depth: AiFindDepth.quick,
        ask: (messages, _) async {
          seen.add(sent(messages));
          if (seen.length == 1) return script().first;
          throw const AiEmptyReply(
            usage: (prompt: 70, cached: 60, completion: 2, reasoning: 0),
          );
        },
      )..onCheckpoint = ((progress) => saved.add(progress.text));
      await find.start();
      expect(find.interrupted, isTrue);
      expect(find.isPaused, isTrue);
      expect(find.record, isNull);
      expect(seen, hasLength(4));
      expect(seen.skip(1), everyElement(seen[1]));

      var asked = 0;
      final next = AiFindSession.restore(
        AiFindProgress.parse(saved.last),
        library: (_) => library(),
        ask: (messages, _) async {
          expect(sent(messages), seen.last);
          if (++asked == 1) throw const AiEmptyReply();
          return script().last;
        },
        log: find.log,
      )..onCheckpoint = ((progress) => saved.add(progress.text));
      sessions.add(next);
      expect(next.conversationId, find.conversationId);
      expect(next.id, find.id);
      expect(next.tokens, 1100 + 3 * 72);
      await next.start();
      expect(asked, 2);
      expect(next.tokens, 2200 + 3 * 72);
      expect(next.stats!.cached, 180);
      expect(next.outcome, AiFindOutcome.found);
      expect(next.picks.map((pick) => pick.book.name), ['獵影人', '斬獸']);
    });

    group('補送之前那次的用量', () {
      Future<AiReply> Function(List<AiMessage>, CancelToken) flaky(
        List<String> seen,
      ) => (messages, _) async {
        seen.add(sent(messages));
        return switch (seen.length) {
          1 => script().first,
          2 => throw const AiServiceException(
            '忙',
            retryable: true,
            usage: (prompt: 70, cached: 60, completion: 2, reasoning: 0),
          ),
          _ => AiReply(
            content: '',
            toolCalls: script().last.toolCalls,
            usage: (prompt: 80, cached: 50, completion: 3, reasoning: 0),
          ),
        };
      };

      test('補送成功時兩次各算一次，算在同一輪', () async {
        final seen = <String>[];
        final find = session(
          library(),
          _Ai([]),
          depth: AiFindDepth.quick,
          ask: flaky(seen),
        );
        await find.start();
        expect(find.outcome, AiFindOutcome.found);
        expect(seen, hasLength(3));
        expect(seen[2], seen[1]);
        expect(find.rounds, hasLength(2));
        expect(find.tokens, 1100 + 155);
        expect(find.stats!.cached, 110);
        expect(
          find.rounds.map((round) => round.state),
          everyElement(AiRepairStepState.done),
        );
        final log = await (await find.log.file())!.readAsString();
        expect(log, contains('補送一次'));
      });

      for (final act in ['pause', 'stop']) {
        test('等著補送時按下（$act）：馬上停、不再送，花掉的已經存下', () async {
          AiAgentKnobs.debugResendDelay = const Duration(minutes: 1);
          final seen = <String>[];
          final saved = <String>[];
          final find = session(
            library(),
            _Ai([]),
            depth: AiFindDepth.quick,
            ask: flaky(seen),
          );
          find.onCheckpoint = (progress) {
            saved.add(progress.text);
            // 兩輪的開頭、第一輪花掉的，第四份是等著補送。
            if (saved.length == 4) {
              Future<void>.microtask(act == 'pause' ? find.pause : find.stop);
            }
          };
          await find.start().timeout(const Duration(seconds: 5));
          expect(seen, hasLength(2));
          expect(find.isPaused, act == 'pause');
          final loop = (jsonDecode(saved.last) as Map)['loop'] as Map;
          expect((loop['stats'] as Map)['cached'], 60);
          final next = AiFindSession.restore(
            AiFindProgress.parse(saved.last),
            library: (_) => library(),
            ask: _Ai([script().last]).call,
            log: find.log,
          );
          sessions.add(next);
          expect(next.tokens, 1172);
          expect(next.rounds, hasLength(1));
          await next.start();
          expect(next.outcome, AiFindOutcome.found);
          expect(next.stats!.cached, 60);
        });
      }
    });

    test('卡住而中斷後繼續：卡住的次數重新數，再卡一次不會又停下', () async {
      final saved = <String>[];
      Future<AiReply> stalled(List<AiMessage> _, CancelToken _) async =>
          throw const AiStalled('沒有回應');
      final find = session(library(), _Ai([]), ask: stalled)
        ..onCheckpoint = ((progress) => saved.add(progress.text));
      await find.start();
      expect(find.interrupted, isTrue);
      var asked = 0;
      final next = AiFindSession.restore(
        AiFindProgress.parse(saved.last),
        library: (_) => library(),
        ask: (_, _) async => ++asked == 1
            ? throw const AiStalled('沒有回應')
            : _calls([
                ('submit', {'books': [], 'summary': '沒有合適的'}),
              ]),
        log: find.log,
      )..onCheckpoint = ((progress) => saved.add(progress.text));
      sessions.add(next);
      await next.start();
      expect(next.isPaused, isFalse);
      expect(next.outcome, AiFindOutcome.found);
    });

    test('補充條件保留完整前綴、成功交件、未執行回執和書號，另算用量且不改原報告', () async {
      final submit = script().last;
      final last = AiReply(
        content: '挑這兩本',
        reasoning: '都讀過',
        reasoningDetails: const [
          {'type': 'reasoning.encrypted', 'data': 'opaque'},
        ],
        responseItems: const [
          {'type': 'reasoning', 'encrypted_content': 'opaque'},
        ],
        toolCalls: [
          AiToolCall(
            id: 'accepted',
            name: 'submit',
            arguments: submit.toolCalls.single.arguments,
            extra: const {'signed': 'original'},
          ),
          const AiToolCall(
            id: 'skipped',
            name: 'search',
            arguments: '{"keyword":"不會執行"}',
          ),
        ],
        usage: submit.usage,
      );
      final before = _Ai([...script().take(5), last]);
      final find = session(library(), before, depth: AiFindDepth.deep);
      await find.start();
      expect(find.canFollowUp, isTrue);
      final progress = find.followUpProgress('  只留第二本  ').text;
      final after = _Ai([
        _calls([
          (
            'submit',
            {
              'books': [
                {'book': 'b2', 'reason': '依新條件'},
              ],
              'summary': '只留第二本',
            },
          ),
        ]),
      ]);
      final next = AiFindSession.restore(
        AiFindProgress.parse(progress),
        library: (_) => library(),
        ask: after.call,
        log: AiRepairLog.find(description: '補充', directory: () async => logs),
      );
      sessions.add(next);
      expect(next.conversationId, find.conversationId);
      expect(next.id, isNot(find.id));
      expect(next.description, endsWith('補充：只留第二本'));
      expect(next.tokens, 0);
      await next.start();
      final sentBefore = before.seen.last;
      final sentAfter = after.seen.single;
      expect(
        sent(sentAfter.take(sentBefore.length).toList()),
        sent(sentBefore),
      );
      final suffix = sentAfter.skip(sentBefore.length).toList();
      expect(suffix.map((m) => m.role), ['assistant', 'tool', 'tool', 'user']);
      expect(
        agentMessageToJson(suffix.first),
        agentMessageToJson(AiMessage.reply(last)),
      );
      expect(suffix[1].toolCallId, 'accepted');
      expect(suffix[2].toolCallId, 'skipped');
      expect(suffix[2].content, contains('未執行'));
      expect(suffix.last.content, contains('只留第二本'));
      expect(next.outcome, AiFindOutcome.found);
      expect(next.record!.picks.single.book.name, '斬獸');
      expect(next.record!.rounds, 1);
      expect(next.tokens, 1100);
      expect(find.record!.picks, hasLength(2));
      expect(find.record!.description, isNot(contains('只留第二本')));
      expect(jsonEncode(next.record!.toJson()), isNot(contains('opaque')));
      expect(
        jsonEncode(next.record!.toJson()),
        isNot(contains(find.conversationId)),
      );
    });

    test('找書途中才認出的秘密，暫停檔與補充條件帶走的舊對話都遮掉', () async {
      const secret = 'late-secret-fake';
      final shelf = library()..searchGate = Completer<void>();
      final saved = <String>[];
      final first = session(
        shelf..shelfBook = _book('夜行', author: secret),
        _Ai([
          _calls([('shelf', {})]),
          script().first,
        ]),
      )..onCheckpoint = ((progress) => saved.add(progress.text));
      final running = first.start();
      while (!shelf.calls.contains('search 穿越 novel')) {
        await Future<void>.delayed(Duration.zero);
      }
      shelf.secrets.add(secret);
      first.pause();
      await running;
      expect(first.isPaused, isTrue);
      final loop = (jsonDecode(saved.last) as Map)['loop'];
      expect(jsonEncode(loop), contains('夜行'));
      expect(jsonEncode(loop), isNot(contains(secret)));
      expect(saved.last, isNot(contains(secret)));

      final late = library()..shelfBook = _book('夜行', author: secret);
      final done = session(
        late,
        _Ai([
          _calls([('shelf', {})]),
          _calls([
            ('submit', {'books': [], 'summary': '沒有'}),
          ]),
        ]),
      );
      await done.start();
      late.secrets.add(secret);
      final followUp = jsonDecode(done.followUpProgress('再找').text) as Map;
      expect(jsonEncode(followUp['loop']), contains('夜行'));
      expect(jsonEncode(followUp['loop']), isNot(contains(secret)));
      expect(jsonEncode(followUp), isNot(contains(secret)));
    });

    test('接著做時先讀回查過的書源的秘密，舊對話重送前就遮得到', () async {
      const secret = 'late-secret-fake';
      final saved = <String>[];
      final find = session(
        library()..shelfBook = _book('夜行', author: secret),
        _Ai([
          _calls([('shelf', {})]),
        ]),
      )..onCheckpoint = _eachRound(saved);
      await find.start();
      final ai = _Ai([]);
      final next = AiFindSession.restore(
        AiFindProgress.parse(saved[1]),
        library: (_) => library()..storedSecrets['https://a.test'] = secret,
        ask: ai.call,
        log: find.log,
      );
      sessions.add(next);
      await next.start();
      expect(sent(ai.seen.single), contains('夜行'));
      expect(sent(ai.seen.single), isNot(contains(secret)));
    });

    test('新找書各有標籤，換路徑或模型清掉舊標籤與服務資料，舊存檔仍可讀', () async {
      const service = (
        baseUrl: 'https://ai.example/one/v1',
        model: 'm',
        effort: '',
        apiKey: '',
      );
      final original = AiFindSession(
        description: '想找書',
        depth: AiFindDepth.quick,
        library: library(),
        service: service,
        serviceLabel: 'ai.example · m',
        ask: (_, _) async => AiReply(
          content: '',
          reasoning: '完成',
          reasoningDetails: const [
            {'data': 'opaque'},
          ],
          toolCalls: [
            _calls([
              ('submit', {'books': [], 'summary': '結束'}),
            ]).toolCalls.single,
          ],
          usage: null,
        ),
        log: AiRepairLog.find(description: '原本', directory: () async => logs),
      );
      sessions.add(original);
      await original.start();
      final data = original.followUpProgress('再找').text;
      expect(data, isNot(contains(service.baseUrl)));
      expect(
        session(library(), _Ai([])).conversationId,
        isNot(original.conversationId),
      );
      for (final (url, model, changed) in [
        ('https://ai.example/one/v1/', 'm', false),
        ('https://ai.example/two/v1', 'm', true),
        ('https://ai.example/one/v1', 'other', true),
      ]) {
        final ai = _Ai([]);
        final next = AiFindSession.restore(
          AiFindProgress.parse(data),
          library: (_) => library(),
          service: (baseUrl: url, model: model, effort: '', apiKey: ''),
          serviceLabel: 'ai.example · $model',
          ask: ai.call,
          log: AiRepairLog.find(description: '接續', directory: () async => logs),
        );
        sessions.add(next);
        expect(next.serviceChanged, changed);
        expect(next.conversationId == original.conversationId, !changed);
        await next.start();
        expect(
          ai.seen.single
              .firstWhere((m) => m.role == 'assistant')
              .reasoningDetails
              .isEmpty,
          changed,
        );
      }
      final old = jsonDecode(data) as Map<String, dynamic>
        ..remove('conversationId')
        ..remove('serviceStamp');
      final resumed = AiFindSession.restore(
        AiFindProgress.parse(jsonEncode(old)),
        service: service,
        library: (_) => library(),
        ask: _Ai([]).call,
        log: original.log,
      );
      expect(resumed.serviceChanged, isTrue);
      expect(resumed.conversationId, isNotEmpty);
      expect(resumed.description, contains('再找'));
      resumed.dispose();
    });

    test('resuming with another service or model drops what only the old '
        'service reads; the same service gets it back', () async {
      final first = _calls([
        ('search', {'keyword': '穿越'}),
      ]);
      final withData = AiReply(
        content: first.content,
        toolCalls: [
          for (final call in first.toolCalls)
            AiToolCall(
              id: call.id,
              name: call.name,
              arguments: call.arguments,
              extra: const {
                'extra_content': {
                  'google': {'thought_signature': 'sig'},
                },
              },
            ),
        ],
        reasoning: '先搜',
        reasoningDetails: const [
          {'type': 'reasoning.encrypted', 'data': 'enc'},
        ],
        usage: first.usage,
      );
      final ai = _Ai([withData]);
      final full = session(library(), ai);
      final saved = <String>[];
      full.onCheckpoint = _eachRound(saved);
      await full.start();

      // 第 2 輪開頭存的那份，對話裡有第 1 輪帶著服務資料的回覆。
      Future<AiMessage> resumedReply(String label) async {
        final next = _Ai([]);
        final resumed = AiFindSession.restore(
          AiFindProgress.parse(saved[1]),
          library: (_) => library(),
          ask: next.call,
          serviceLabel: label,
          log: AiRepairLog.find(
            description: '爽文、穿越',
            directory: () async => logs,
          ),
        );
        sessions.add(resumed);
        await resumed.start();
        return next.seen.first.firstWhere((m) => m.role == 'assistant');
      }

      final same = await resumedReply('');
      expect(same.reasoningDetails, isNotEmpty);
      expect(same.toolCalls.single.extra, isNotEmpty);
      final other = await resumedReply('api.deepseek.com · deepseek-flash');
      expect(other.reasoningDetails, isEmpty);
      expect(other.toolCalls.single.extra, isEmpty);
      expect(other.reasoning, '先搜', reason: '思考文字各家都收，照留');
    });

    test('pause stops the running search and leaves the find paused, not '
        'ended', () async {
      final lib = _Library({})..searchGate = Completer<void>();
      final ai = _Ai([
        _calls([
          ('search', {'keyword': '穿越'}),
        ]),
      ]);
      final find = session(lib, ai);
      final saved = <String>[];
      find.onCheckpoint = _eachRound(saved);
      final running = find.start();
      await pumpEventQueue();
      find.pause();
      expect(find.phase, WorkPhase.pausing);
      await running.timeout(const Duration(seconds: 5));
      expect(lib.searchCancelled, isTrue);
      expect(find.isPaused, isTrue);
      expect(find.isFinished, isFalse);
      expect(find.record, isNull, reason: '暫停不是結束，不存成過去的找書');
      expect(saved, hasLength(1), reason: '第一輪開頭就存了');
    });

    test('搜尋途中暫停：這一輪花掉的已經存下，接續重問這一輪只再加新的', () async {
      const usage = (prompt: 70, cached: 60, completion: 2, reasoning: 0);
      final lib = _Library({})..searchGate = Completer<void>();
      var saved = '';
      final find = session(
        lib,
        _Ai([]),
        ask: (_, _) async => AiReply(
          content: '',
          toolCalls: _calls([
            ('search', {'keyword': '穿越'}),
          ]).toolCalls,
          usage: usage,
        ),
      )..onCheckpoint = ((progress) => saved = progress.text);
      final running = find.start();
      await pumpEventQueue();
      find.pause();
      await running.timeout(const Duration(seconds: 5));
      final progress = jsonDecode(saved) as Map;
      expect(find.tokens, 72);
      expect(progress['tokens'], 72);
      expect(progress['rounds'], isEmpty, reason: '做到一半的這輪不留');
      expect(((progress['loop'] as Map)['stats'] as Map)['prompt'], 70);

      final next = AiFindSession.restore(
        AiFindProgress.parse(saved),
        library: (_) => _Library({}),
        ask: (_, _) async => throw const AiServiceException(
          '額度用完',
          usage: (prompt: 10, cached: 0, completion: 1, reasoning: 0),
        ),
        log: find.log,
      )..onCheckpoint = ((progress) => saved = progress.text);
      sessions.add(next);
      await next.start();
      final again = jsonDecode(saved) as Map;
      expect(again['tokens'], 83);
      expect(((again['loop'] as Map)['stats'] as Map)['prompt'], 80);
    });

    test('補存用量時只有用量不同，其餘和這一輪開頭存下的一字不差', () async {
      var at = 0;
      final replies = script();
      final find = session(
        library(),
        _Ai([]),
        ask: (_, _) async => AiReply(
          content: '',
          toolCalls: replies[at++].toolCalls,
          usage: (prompt: 70, cached: 60, completion: 2, reasoning: 0),
        ),
      );
      final saves = <Map<String, Object?>>[];
      find.onCheckpoint = (progress) =>
          saves.add(jsonDecode(progress.text) as Map<String, Object?>);
      await find.start().timeout(const Duration(seconds: 5));
      expect(find.isFinished, isTrue);

      Map<String, Object?> withoutSpending(Map<String, Object?> save) => {
        ...save,
        'tokens': null,
        'loop': {...save['loop']! as Map<String, Object?>, 'stats': null},
      };
      int roundsOf(Map<String, Object?> save) =>
          (save['rounds']! as List<Object?>).length;
      var again = 0;
      for (var i = 1; i < saves.length; i++) {
        if (roundsOf(saves[i]) != roundsOf(saves[i - 1])) continue;
        again++;
        expect(saves[i]['tokens'], isNot(saves[i - 1]['tokens']));
        expect(withoutSpending(saves[i]), withoutSpending(saves[i - 1]));
      }
      expect(again, greaterThan(1));
    });

    test('ending a paused find records it as ended', () async {
      final ai = _Ai(script());
      final find = session(library(), ai);
      final saved = <String>[];
      find.onCheckpoint = _eachRound(saved);
      await find.start();
      final paused = AiFindSession.restore(
        AiFindProgress.parse(saved[2]),
        library: (_) => library(),
        ask: _Ai(const []).call,
        log: AiRepairLog.find(
          description: '爽文、穿越',
          directory: () async => logs,
        ),
      );
      sessions.add(paused);
      paused.stop();
      expect(paused.outcome, AiFindOutcome.stopped);
      expect(paused.record!.failure, '已結束');
      expect(paused.record!.rounds, 2);
    });

    test('a save from another version is not resumed but still tells what '
        'the find was', () {
      final progress = jsonEncode({
        'version': aiFindProgressVersion + 1,
        'id': 'x',
        'description': '想看的',
        'depth': 'normal',
        'startedAt': 1,
        'rounds': [{}, {}],
        'tokens': 5,
      });
      expect(
        () => AiFindSession.restore(
          AiFindProgress.parse(progress),
          library: (_) => library(),
          ask: _Ai(const []).call,
        ),
        throwsFormatException,
      );
      final record = AiFindSession.brokenRecord(progress, '接不下去')!;
      expect(record.outcome, AiFindOutcome.unfinished);
      expect(record.description, '想看的');
      expect(record.rounds, 2);
      expect(AiFindSession.brokenRecord('不是 JSON', '接不下去'), isNull);
    });
  });
}

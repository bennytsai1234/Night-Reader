import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_find/ai_find_library.dart';
import 'package:night_reader/core/ai_find/ai_find_prompt.dart';
import 'package:night_reader/core/ai_find/ai_find_session.dart';
import 'package:night_reader/core/ai_repair/ai_chat_client.dart';
import 'package:night_reader/core/ai_repair/ai_repair_log.dart';
import 'package:night_reader/core/background_work/work_phase.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source_logic.dart';

import '../../support/chinese_dictionary.dart';

const _count = 4000;

/// 記下簡介被讀了幾次的書。
final class _Card extends SearchBook {
  _Card(int i, String intro)
    : super(
        bookUrl: 'https://books.example/$i',
        name: '燈下明月$i',
        author: '作者$i',
        origin: 'https://books.example',
        intro: intro,
      );

  static int reads = 0;

  @override
  String? get intro {
    reads++;
    return super.intro;
  }
}

/// 搜「燈下」是 [_count] 本，頭尾兩本的簡介有「選中」；搜別的只有頭尾兩本，
/// 簡介換成更長的新版。
final class _Library implements AiFindLibrary {
  @override
  final Set<String> secrets = {};
  void Function()? afterSearch;
  int searches = 0;

  final _books = [
    for (var i = 0; i < _count; i++)
      _Card(i, i == 0 || i == _count - 1 ? '選中' : '小說故事' * 50),
  ];

  @override
  Future<AiFindSearchResult> search(
    String keyword,
    BookSourceKind kind,
    CancelToken cancelToken,
  ) async {
    searches++;
    if (afterSearch case final then?) Timer.run(then);
    final books = keyword == '燈下'
        ? _books
        : [
            for (final i in [0, _count - 1]) _Card(i, '新詞與更長的簡介'),
          ];
    return (
      books: books,
      tiers: List.filled(books.length, 1),
      sources: 1,
      failed: 0,
      pending: 0,
    );
  }

  @override
  Future<void> learnSecrets(Iterable<String> origins) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

AiReply _calls(List<(String, Map<String, Object?>)> calls) => AiReply(
  content: '',
  toolCalls: [
    for (final (i, (name, arguments)) in calls.indexed)
      AiToolCall(id: 'call$i', name: name, arguments: jsonEncode(arguments)),
  ],
);

/// 一次搜尋上萬本時，篩選分成小段做：同一批書用同一刻的資料，停了就真的停。
void main() {
  setUpAll(loadChineseDictionary);

  late Directory logs;
  setUp(() {
    logs = Directory.systemTemp.createTempSync('ai-find-filter');
    _Card.reads = 0;
  });
  tearDown(() => logs.deleteSync(recursive: true));

  AiFindSession session(_Library library, Future<AiReply> Function(int) reply) {
    var round = 0;
    final session = AiFindSession(
      description: '燈下',
      depth: AiFindDepth.normal,
      library: library,
      log: AiRepairLog.find(description: '測試', directory: () async => logs),
      ask: (messages, _) {
        _lastResults = [
          for (final message in messages)
            if (message.role == 'tool') message.content,
        ];
        return reply(++round);
      },
    );
    addTearDown(() async {
      session.dispose();
      await session.log.file();
    });
    return session;
  }

  test('篩到一半，另一個搜尋替頭尾兩本補了新簡介：這批照開始時的資料', () async {
    final library = _Library();
    late String filtered;
    late String again;
    await session(library, (round) async {
      switch (round) {
        case 1:
          return _calls([
            ('search', {'keyword': '燈下', 'filter': '選中'}),
          ]);
        case 2:
          expect(_lastResults.last, contains('符合 2 本'));
          return _calls([
            ('search', {'keyword': '燈下', 'filter': '新詞'}),
            ('search', {'keyword': '明月'}),
          ]);
        case 3:
          filtered = _lastResults[1];
          return _calls([
            ('search', {'keyword': '燈下', 'filter': '新詞'}),
          ]);
        default:
          again = _lastResults.last;
          return _calls([
            ('submit', {'books': <Object>[], 'summary': '結束'}),
          ]);
      }
    }).start();

    expect(filtered, contains('符合 0 本'));
    expect(again, contains('符合 2 本'), reason: '下一次篩看得到新資料');
    expect(library.searches, 2);
  });

  for (final (name, act, phase) in [
    ('停止', (AiFindSession s) => s.stop(), WorkPhase.finished),
    ('暫停', (AiFindSession s) => s.pause(), WorkPhase.paused),
  ]) {
    test('篩到一半按$name：不再往下比、不扣讀取額度、不問下一輪', () async {
      final library = _Library();
      var asked = 0;
      late AiFindSession find;
      var readsThen = -1;
      library.afterSearch = () {
        readsThen = _Card.reads;
        act(find);
      };
      find = session(library, (round) async {
        asked = round;
        return _calls([
          ('search', {'keyword': '燈下', 'filter': '選中'}),
        ]);
      });
      await find.start();

      expect(find.phase, phase);
      expect(asked, 1);
      expect(find.readChars, 0);
      expect(readsThen, isNonNegative);
      expect(_Card.reads - readsThen, lessThan(5));
      expect(find.log.summary, isNot(contains('符合')));
    });
  }
}

List<String> _lastResults = const [];

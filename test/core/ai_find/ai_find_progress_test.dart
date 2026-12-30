import 'dart:collection';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_find/ai_find_privacy.dart';
import 'package:night_reader/core/ai_find/ai_find_progress.dart';
import 'package:night_reader/core/ai_repair/agent_loop.dart';
import 'package:night_reader/core/ai_repair/ai_chat_client.dart';

/// 記得被看過幾次的一個內容區塊：編過的對話又被拿出來處理時會增加。區塊裡
/// 沒有登入值時，遮過的那一句留著同一個區塊，接著做時也數得到。
class _Watched extends MapBase<String, Object?> {
  _Watched(this._block);
  final Map<String, Object?> _block;
  int reads = 0;

  @override
  Iterable<String> get keys => _block.keys;

  @override
  Object? operator [](Object? key) {
    reads++;
    return _block[key];
  }

  @override
  void operator []=(String key, Object? value) => throw UnsupportedError('只讀');

  @override
  Object? remove(Object? key) => throw UnsupportedError('只讀');

  @override
  void clear() => throw UnsupportedError('只讀');
}

AgentCheckpoint _loop(List<AiMessage> messages, {String result = '沒有結果'}) =>
    AgentCheckpoint(
      attempt: 1,
      round: messages.length,
      messages: messages,
      noCommand: 0,
      badCommand: 1,
      rejections: 0,
      calls: {'search {"keyword":"金鑰-甲"}': 2},
      lastResult: {
        'search {"keyword":"金鑰-甲"}': result,
        'detail {"book":"b1"}': '另一段 $result',
      },
      stats: {'prompt': messages.length, 'rounds': 1},
    );

Map<String, Object?> _head({int tokens = 3}) => {
  'version': 2,
  'description': '想看「金鑰-甲」\n的書',
  'serviceLabel': 'ai.example · 金鑰-乙',
  'avoid': ['女頻', '金鑰-乙'],
  'tokens': tokens,
  'rounds': [
    {'title': '第 1 輪', 'detail': '搜尋「金鑰-甲」', 'state': 'done'},
  ],
};

Map<String, Object?> _tools() => {
  'books': [
    {
      'id': 'b1',
      'book': {'bookUrl': 'https://a.test/1', 'name': '書一 金鑰-甲', 'type': 0},
      'origins': [
        ['https://a.test', '書站'],
        ['https://b.test/金鑰-甲', '另一站'],
      ],
    },
    {
      'id': 'b2',
      'book': {'bookUrl': 'https://a.test/2?t=金鑰-乙', 'name': '書二'},
    },
  ],
  'exploreSources': [
    {'url': 'https://a.test/金鑰-乙', 'name': '書站', 'kind': 'novel'},
  ],
  'readChars': 12,
};

/// 整份一次遮、一次編的樣子。
String _whole(
  Map<String, Object?> head,
  AgentCheckpoint loop,
  Map<String, Object?> agent,
  Set<String> secrets,
) {
  final json = loop.toJson();
  if (secrets.isNotEmpty) AgentCheckpoint.hideSecretsIn(json, secrets);
  final privacy = AiFindPrivacy(secrets);
  return jsonEncode({
    ...privacy.head(head),
    'loop': json,
    'agent': {
      ...privacy.agent(agent),
      'books': [
        for (final book in agent['books']! as List<Object?>)
          privacy.candidate(book! as Map<String, Object?>),
      ],
    },
  });
}

List<AiMessage> _talk({List<Object?>? items}) => [
  const AiMessage.system('你幫人找書'),
  const AiMessage.user('想看「金鑰-甲」的書 "引號" \\ 與換行\n'),
  AiMessage(
    'assistant',
    '先搜尋',
    reasoning: '想一想 金鑰-乙',
    toolCalls: [
      AiToolCall(
        id: 'c1',
        name: 'search',
        arguments: jsonEncode({'keyword': '金鑰-乙'}),
      ),
    ],
    responseItems:
        items ??
        [
          {'type': 'thinking', 'thinking': '想', 'signature': '甲'},
          {'type': 'text', 'text': '先搜尋'},
        ],
  ),
  const AiMessage.tool('c1', '找到 金鑰-乙 與 3 本'),
];

void main() {
  test('每一輪都和整份一次遮、一次編的一字不差：對話變長、登入值途中變多也一樣', () {
    final encoder = AiFindProgressEncoder();
    final talk = _talk();
    final more = [
      ...talk,
      const AiMessage(
        'assistant',
        '再看詳情',
        responseItems: [
          {'type': 'thinking', 'thinking': '再想', 'signature': '乙'},
          {'type': 'text', 'text': '再看詳情'},
        ],
        dropsThinking: true,
      ),
      const AiMessage.tool('c2', '金鑰-甲 的簡介'),
    ];
    for (final (messages, secrets) in [
      (talk.take(2).toList(), <String>{}),
      (talk, <String>{}),
      (talk, {'金鑰-乙'}),
      (more, {'金鑰-乙'}),
      (more, {'金鑰-乙', '金鑰-甲'}),
      (more, {'金鑰-甲', '金鑰-乙'}),
    ]) {
      final loop = _loop(messages, result: '金鑰-甲 金鑰-乙 "書"');
      final agent = _tools();
      final progress = encoder.encode(
        head: _head(),
        loop: loop,
        agent: agent,
        secrets: secrets,
      );
      expect(progress.text, _whole(_head(), loop, agent, secrets));
      for (final secret in secrets) {
        expect(progress.text, isNot(contains(secret)));
      }
      // 直接接著用的和從檔案讀回的是同一份。
      final read = AiFindProgress.parse(progress.text);
      expect({...read.data}..remove('loop'), progress.data);
      expect(read.loop.toJson(), progress.loop.toJson());
    }
  });

  test('存過的舊對話不再處理：下一輪、補用量與接著做的那一次都只編新的', () {
    final block = _Watched({'type': 'text', 'text': '先搜尋'});
    final talk = _talk(items: [block]);
    final encoder = AiFindProgressEncoder();
    final agent = _tools();
    const secrets = {'金鑰-甲', '金鑰-乙'};
    AiFindProgress save(AiFindProgressEncoder encoder, List<AiMessage> talk) =>
        encoder.encode(
          head: _head(tokens: talk.length),
          loop: _loop(talk),
          agent: agent,
          secrets: {...secrets},
        );

    final first = save(encoder, talk);
    expect(block.reads, greaterThan(0));
    block.reads = 0;
    save(encoder, talk);
    const extra = AiMessage.user('換一種');
    final next = save(encoder, [...talk, extra]);
    expect(block.reads, 0);
    expect(
      next.text,
      _whole(_head(tokens: 5), _loop([...talk, extra]), agent, secrets),
    );

    // 接著做時拿到的是遮過的那幾句。
    block.reads = 0;
    final masked = first.loop.messages;
    final reply = masked[2];
    expect(reply, isNot(same(talk[2])), reason: '這一句遮過');
    expect(reply.responseItems.single, same(block));
    final resumed = save(first.encoder!, [...masked, extra]);
    expect(block.reads, 0);
    expect(resumed.text, next.text);
  });

  test('沒變過的書不再處理，變過的那一本才重編', () {
    final book = _Watched({
      'id': 'b1',
      'book': {'bookUrl': 'https://a.test/1', 'name': '書一'},
    });
    Map<String, Object?> agent(bool tried) => {
      'books': [
        book,
        {
          'id': 'b2',
          'book': {'bookUrl': 'https://a.test/2', 'name': '書二 金鑰-甲'},
          'detailTried': tried,
        },
      ],
      'readChars': tried ? 9 : 0,
    };
    final encoder = AiFindProgressEncoder();
    AiFindProgress save(Map<String, Object?> agent) => encoder.encode(
      head: _head(),
      loop: _loop(_talk()),
      agent: agent,
      secrets: {'金鑰-甲'},
    );

    final first = save(agent(false));
    expect(book.reads, greaterThan(0));
    book.reads = 0;
    final changed = agent(true);
    final next = save(changed);
    expect(book.reads, 0);
    expect(next.text, _whole(_head(), _loop(_talk()), changed, {'金鑰-甲'}));

    // 接著做時拿到的是遮過的那幾本。
    final masked = first.data['agent']! as Map<String, Object?>;
    book.reads = 0;
    expect(save({...masked}).text, first.text);
    expect(book.reads, 0);
  });

  test('先編好的書存檔時直接用；之後才知道的登入值照樣遮掉', () {
    final book = _Watched({
      'id': 'b1',
      'book': {'bookUrl': 'https://a.test/1', 'name': '書一 金鑰-甲'},
    });
    final agent = <String, Object?>{
      'books': [book],
      'readChars': 0,
    };
    final encoder = AiFindProgressEncoder()..prepare(book, {'金鑰-乙'});
    AiFindProgress save(Set<String> secrets) => encoder.encode(
      head: _head(),
      loop: _loop(_talk()),
      agent: agent,
      secrets: secrets,
    );
    expect(book.reads, greaterThan(0));
    book.reads = 0;
    final first = save({'金鑰-乙'});
    expect(book.reads, 0);
    expect(first.text, _whole(_head(), _loop(_talk()), agent, {'金鑰-乙'}));
    expect(save({'金鑰-乙', '金鑰-甲'}).text, isNot(contains('書一 金鑰-甲')));
  });

  test('讀不出來的進度丟格式錯誤', () {
    for (final text in ['不是 JSON', '[]', '{}', '{"loop":{}}']) {
      expect(() => AiFindProgress.parse(text), throwsFormatException);
    }
  });
}

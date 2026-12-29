import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_repair/agent_loop.dart';
import 'package:night_reader/core/ai_repair/ai_chat_client.dart';
import 'package:night_reader/core/network/secret_text.dart';

import '../../support/fake_claude.dart';

/// 開場照 [preference]，叫工具照樣回，叫 `submit` 就做完；記下每次存檔。
final class _Job extends AgentTask<String> {
  _Job(this.preference, {this.learns, this.onSave});

  final String preference;

  /// 第一個工具做完才認出來的秘密。
  final String? learns;
  final void Function()? onSave;
  final List<String> saved = [];
  @override
  final Set<String> secrets = {};

  Map<String, Object?> get lastSaved =>
      jsonDecode(saved.last) as Map<String, Object?>;

  @override
  String redact(String text) => hideSecrets(text, secrets);

  @override
  List<AiMessage> opening() => [
    const AiMessage.system('規則'),
    AiMessage.user('偏好：$preference'),
  ];

  @override
  void checkpoint(AgentCheckpoint state) {
    saved.add(jsonEncode(state.toJson()));
    onSave?.call();
  }

  @override
  void restart(int attempt, String why) {}

  @override
  AgentParse<String> parse(AiToolCall call) =>
      AgentCommand(call.name, '${call.name} ${call.arguments}');

  @override
  String noToolCall(AiReply reply) => '沒有叫工具';

  @override
  Future<AgentResult> execute(String command) async {
    if (command == 'submit') return const AgentAccepted();
    final result = AgentToolResult('$command 的結果');
    if (learns case final secret?) secrets.add(secret);
    return result;
  }
}

/// 思考的簽章認它前面的每一個字（[FakeClaude]）：接著做時換了偏好、遮掉
/// 後來才認出的秘密，原本整段對話會被拒收，怎麼按繼續都一樣。
void main() {
  setUp(() => AiAgentKnobs.debugResendDelay = Duration.zero);
  tearDown(() => AiAgentKnobs.debugResendDelay = null);
  ResponseBody busy() => claudeError(529, 'overloaded_error', 'busy');
  Future<AgentEnd> run(
    FakeClaude claude,
    _Job job, {
    Map<String, Object?>? resume,
    AiChatClient? client,
  }) {
    final api = client ?? claude.client();
    final from = resume == null ? null : AgentCheckpoint.fromJson(resume);
    from?.messages.setRange(0, 2, job.opening());
    return runAgent(
      job,
      ask: (messages, token) => api.complete(messages, cancelToken: token),
      cancelToken: CancelToken(),
      resume: from,
    );
  }

  test('對話照原樣接著問時不用請服務丟思考', () async {
    final claude = FakeClaude([
      claudeCall('a', 'look'),
      claudeCall('b', 'submit'),
    ]);
    expect((await run(claude, _Job('短篇'))).kind, AgentEndKind.completed);
    expect(claude.statuses, [200, 200]);
    expect(claude.drops(1), isFalse);
  });

  test('接著做時改了偏好：被拒一次後請服務丟掉對不上的思考，之後都這樣送，'
      '再存檔、再接續也記得', () async {
    final claude = FakeClaude([
      claudeCall('a', 'look'),
      claudeCall('b', 'look'),
      claudeCall('c', 'look'),
      claudeCall('d', 'submit'),
    ]);
    final first = _Job('短篇');
    final replies = [...claude.replies.skip(1)];
    claude.replies.length = 1;
    // 第二輪服務中斷，存的是第一輪問完的樣子。
    claude.replies.addAll([busy(), busy()]);
    await run(claude, first);
    expect(claude.statuses, [200, 529, 529]);

    claude.replies.addAll(replies.take(2));
    claude.replies.addAll([busy(), busy()]);
    final second = _Job('長篇');
    await run(claude, second, resume: first.lastSaved);
    // 被拒、丟掉思考重送、再問一輪、服務中斷。
    expect(claude.statuses.skip(3), [400, 200, 200, 529, 529]);
    expect(
      [for (var i = 3; i < 8; i++) claude.drops(i)],
      [false, true, true, true, true],
    );

    claude.replies.add(replies.last);
    final end = await run(claude, _Job('長篇'), resume: second.lastSaved);
    expect(end.kind, AgentEndKind.completed);
    expect(claude.statuses.last, 200);
    expect(claude.statuses, hasLength(9), reason: '記得要丟，不用再被拒一次');
    expect(claude.drops(8), isTrue);
    // 接上備援模型的 beta，兩個都送。
    expect(claude.betas.last, contains('server-side-fallback-2026-07-01,'));
  });

  test('思考被拒當下就記住，補送仍忙碌時重開第一封就能接著問', () async {
    ResponseBody busy() => claudeError(529, 'overloaded_error', 'busy');
    final claude = FakeClaude([claudeCall('a', 'look'), busy(), busy()]);
    final first = _Job('短篇');
    await run(claude, first);

    claude
      ..replies.add(claudeCall('b', 'submit'))
      ..afterMismatch = busy();
    final second = _Job('長篇');
    final end = await run(claude, second, resume: first.lastSaved);
    expect(end.serviceInterrupted, isTrue);
    expect(claude.statuses, [200, 529, 529, 400, 529]);
    expect(claude.drops(4), isTrue);

    final last = await run(claude, _Job('長篇'), resume: second.lastSaved);
    expect(last.kind, AgentEndKind.completed);
    expect(claude.statuses.skip(5), [200]);
    expect(claude.drops(5), isTrue);
    final before = AgentCheckpoint.fromJson(second.lastSaved);
    expect(before.round, first.lastSaved['round']);
    expect(
      before.withoutServiceData().messages.any((m) => m.dropsThinking),
      isFalse,
    );
  });

  test('思考被拒當下就存，補送直接交件前已記住選項和拒收那次的用量', () async {
    final claude = FakeClaude([
      claudeCall('a', 'look'),
      ResponseBody.fromString(
        jsonEncode({
          'error': {
            'message': 'The block is bound to a different conversation.',
          },
          'usage': {'input_tokens': 17, 'output_tokens': 1},
        }),
        400,
      ),
      claudeCall('b', 'submit'),
    ]);
    final savedAt = <int>[];
    final job = _Job('長篇', onSave: () => savedAt.add(claude.statuses.length));
    final end = await run(claude, job);
    expect(end.kind, AgentEndKind.completed);
    expect(claude.statuses, [200, 400, 200]);
    expect(savedAt, [0, 1, 2]);
    final saved = AgentCheckpoint.fromJson(job.lastSaved);
    expect(saved.messages.any((m) => m.dropsThinking), isTrue);
    expect(saved.round, 1);
    expect(saved.stats['rounds'], 1);
    expect(saved.stats['prompt'], 27);
    expect(saved.stats['completion'], 3);
    expect(end.stats.prompt, 37);
    expect(end.stats.completion, 5);
  });

  test('重送後還是同一個錯就停，不一直重送', () async {
    const message =
        'messages.1: The block is bound to a different conversation.';
    final claude = FakeClaude([
      for (var i = 0; i < 3; i++)
        claudeError(400, 'invalid_request_error', message),
    ]);
    final end = await run(claude, _Job('短篇'));
    expect(end.serviceInterrupted, isTrue);
    expect(claude.requests, hasLength(2));
  });

  test('其他的 400 不重送', () async {
    for (final message in [
      'messages.1.content.0: Invalid `signature` in `thinking` block',
      'thinking.block_binding: Extra inputs are not permitted',
      'You have reached your specified API usage limits.',
    ]) {
      final claude = FakeClaude([
        claudeError(400, 'invalid_request_error', message),
        claudeCall('a', 'submit'),
      ]);
      final end = await run(claude, _Job('短篇'));
      expect(end.serviceInterrupted, isTrue);
      expect(claude.requests, hasLength(1), reason: message);
    }
  });

  test('思考對不上和一時的錯碰在同一輪：先後怎樣都最多送兩次，再繼續就好了', () async {
    for (final mismatchFirst in [true, false]) {
      final claude = FakeClaude([claudeCall('a', 'look'), busy(), busy()]);
      final first = _Job('短篇');
      await run(claude, first);

      final second = _Job('長篇');
      // 一筆 [busy] 不檢查對話就回忙；對不上的那次由假服務自己判斷。
      if (mismatchFirst) {
        claude
          ..replies.add(claudeCall('b', 'submit'))
          ..afterMismatch = busy();
      } else {
        claude.replies.addAll([busy(), claudeCall('b', 'submit')]);
      }
      final end = await run(claude, second, resume: first.lastSaved);
      expect(end.serviceInterrupted, isTrue);
      expect(claude.statuses.skip(3), mismatchFirst ? [400, 529] : [529, 400]);

      final last = await run(claude, _Job('長篇'), resume: second.lastSaved);
      expect(last.kind, AgentEndKind.completed);
      expect(claude.statuses.skip(5), [200], reason: '已經記得，不再被拒一次');
    }
  });

  test('問到一半遮掉先前對話裡的秘密：之後的思考送出前就拿掉，不會被拒', () async {
    const secret = 'late-secret-fake';
    final claude = FakeClaude([
      claudeCall('a', 'look', {'q': secret}),
      claudeCall('b', 'look'),
      claudeCall('c', 'submit'),
    ]);
    final job = _Job('短篇', learns: secret);
    expect((await run(claude, job)).kind, AgentEndKind.completed);

    expect(claude.statuses, [200, 200, 200]);
    expect(jsonEncode(claude.requests[1]), isNot(contains(secret)));
    // 第一則的思考在改到的地方前面，留著；第二則的思考是照遮過的對話想的。
    expect(claude.blockTypes(1), [
      'text',
      'thinking',
      'tool_use',
      'tool_result',
    ]);
    expect(claude.blockTypes(2).where((type) => type == 'thinking'), [
      'thinking',
      'thinking',
    ]);
  });

  test('舊存檔裡的秘密接續時才遮：改到的地方之後的思考拿掉，不會被拒', () async {
    const secret = 'late-secret-fake';
    final claude = FakeClaude([
      claudeCall('a', 'look'),
      claudeCall('b', 'look'),
      busy(),
      busy(),
    ]);
    final first = _Job('喜歡 $secret');
    await run(claude, first);
    claude.replies.add(claudeCall('c', 'submit'));

    final next = _Job('喜歡 $secret')..secrets.add(secret);
    final end = await run(claude, next, resume: first.lastSaved);
    expect(end.kind, AgentEndKind.completed);
    expect(claude.statuses, [200, 200, 529, 529, 200]);
    expect(jsonEncode(claude.requests.last), isNot(contains(secret)));
    expect(claude.blockTypes(4), isNot(contains('thinking')));
    expect(claude.drops(4), isFalse);
  });

  test('新回覆的思考含已知登入值，存檔與下一輪都不帶回原值', () async {
    const secret = 'SYNTHETIC_LOGIN';
    final claude = FakeClaude([
      [
        {'type': 'thinking', 'thinking': secret, 'signature': 'fake'},
        ...claudeCall('a', 'look'),
      ],
      claudeCall('b', 'submit'),
    ]);
    final job = _Job('短篇')..secrets.add(secret);
    expect((await run(claude, job)).kind, AgentEndKind.completed);
    expect(job.saved.last, isNot(contains(secret)));
    expect(jsonEncode(claude.requests[1]), isNot(contains(secret)));
    expect(claude.statuses, [200, 200]);
  });

  test('秘密只在帶簽章的思考時，從那一段起拿掉，不改先前的簽章', () {
    const secret = 'SYNTHETIC_LOGIN';
    const kept = {'type': 'thinking', 'thinking': '已讀', 'signature': 'fake'};
    const text = {'type': 'text', 'text': '繼續'};
    final restored = hideSecretsInMessages(
      const [
        AiMessage(
          'assistant',
          '繼續',
          responseItems: [
            kept,
            {'type': 'thinking', 'thinking': secret, 'signature': 'fake-2'},
            {'type': 'redacted_thinking', 'data': 'fake-data'},
            text,
          ],
        ),
        AiMessage.user('再查'),
        AiMessage(
          'assistant',
          '繼續',
          reasoning: secret,
          responseItems: [
            {'type': 'thinking', 'thinking': secret, 'signature': 'fake-3'},
            text,
          ],
        ),
      ],
      {secret},
    );
    expect(restored.first.responseItems, [kept, text]);
    expect(restored.last.responseItems, [text]);
    expect(restored.last.reasoning, hiddenSecret);
    expect(
      jsonEncode(restored.map(agentMessageToJson).toList()),
      isNot(contains(secret)),
    );
    expect(
      jsonEncode(AiChatClient.anthropicInput(restored).turns),
      isNot(contains(secret)),
    );
  });

  test('登入值和工具名稱、編號或參數名重疊，只遮參數值，回執仍配對', () {
    const id = 'call_fakeabc';
    const call = AiToolCall(
      id: id,
      name: 'search',
      arguments: '{"search":["fakeabc"]}',
    );
    const block = {'type': 'tool_use', 'id': id, 'name': 'search'};
    final data = hideSecretsInMessages(
      const [
        AiMessage(
          'assistant',
          '',
          toolCalls: [call],
          responseItems: [
            {
              ...block,
              'input': {
                'search': ['fakeabc'],
              },
            },
          ],
        ),
        AiMessage.tool(id, '查到'),
      ],
      {'search', 'fakeabc', 'tool_use'},
    );
    final turns = AiChatClient.anthropicInput(data).turns;
    expect(turns.first['content'], [
      {
        ...block,
        'input': {
          'search': [hiddenSecret],
        },
      },
    ]);
    expect(turns.last['content'], [
      {'type': 'tool_result', 'tool_use_id': id, 'content': '查到'},
    ]);
    expect(
      data.first.toolCalls.single.arguments,
      '{"search":["$hiddenSecret"]}',
    );
  });

  test('其他服務只遮可讀文字與參數值，原始指令和結果的編號一致', () {
    const call = {
      'type': 'function_call',
      'name': 'search',
      'call_id': 'call_fakeabc',
    };
    final data = hideSecretsInMessages(
      const [
        AiMessage(
          'assistant',
          'fakeabc',
          responseItems: [
            {
              'type': 'message',
              'content': [
                {'type': 'output_text', 'text': 'fakeabc'},
              ],
            },
            {...call, 'arguments': '{"search":"fakeabc"}'},
          ],
        ),
        AiMessage.tool('call_fakeabc', '查到'),
      ],
      {'search', 'fakeabc', 'message'},
    );
    final input = AiChatClient.responsesInput(data);
    expect(input.first, {
      'type': 'message',
      'content': [
        {'type': 'output_text', 'text': hiddenSecret},
      ],
    });
    expect(input[1], {...call, 'arguments': '{"search":"$hiddenSecret"}'});
    expect(input.last['call_id'], input[1]['call_id']);
  });

  test('推理細節命中登入值時略過不能改寫的簽章段，保留其他簽章與密文', () {
    const secret = 'SYNTHETIC_LOGIN';
    const kept = {'type': 'reasoning.encrypted', 'data': 'fake-opaque'};
    final safe = hideSecretsInMessages(
      const [
        AiMessage(
          'assistant',
          '回覆',
          reasoningDetails: [
            {'type': 'reasoning.text', 'text': secret, 'signature': 'fake-sig'},
            {'type': 'reasoning.summary', 'summary': secret},
            kept,
          ],
        ),
      ],
      {secret},
    ).single;
    expect(safe.reasoningDetails, [
      {'type': 'reasoning.summary', 'summary': hiddenSecret},
      kept,
    ]);
    expect(safe.reasoning, contains(hiddenSecret));
    expect(jsonEncode(agentMessageToJson(safe)), isNot(contains(secret)));
  });

  test('改過對話時，別家服務的工具簽章、推理細節與原始回覆不動', () {
    const secret = 'late-secret-fake';
    const reply = AiMessage(
      'assistant',
      '',
      toolCalls: [
        AiToolCall(
          id: 'a',
          name: 'look',
          arguments: '{}',
          extra: {
            'extra_content': {
              'google': {'thought_signature': 'vendor-signature'},
            },
          },
        ),
      ],
      reasoningDetails: [
        {'type': 'reasoning.text', 'text': 'x', 'signature': 'vendor'},
      ],
      responseItems: [
        {'type': 'reasoning', 'encrypted_content': 'vendor-reasoning'},
      ],
    );
    final hidden = hideSecretsInMessages(
      [const AiMessage.user('看 $secret'), reply],
      {secret},
    );
    expect(hidden.first.content, '看 $hiddenSecret');
    expect(hidden.last, same(reply));
  });
}

import 'dart:async';
import 'dart:convert';
import 'dart:io' show HttpException;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_repair/agent_loop.dart';
import 'package:night_reader/core/ai_repair/ai_chat_client.dart';
import 'package:night_reader/core/network/secret_text.dart';

import '../../support/fake_claude.dart';

/// 假任務：AI 呼叫 `tool:x` 是工具 x、`submit:ok` 交出通過、`submit:bad`
/// 交出被退、`bad` 讀不懂；回的話沒有呼叫工具是沒有指令（[_reply]）。
final class _Task extends AgentTask<String> {
  final List<String> restarts = [];
  final List<String> facts = [];
  var openings = 0;

  @override
  List<AiMessage> opening() {
    openings++;
    return [const AiMessage.system('規則'), const AiMessage.user('這一件')];
  }

  @override
  void restart(int attempt, String why) => restarts.add(why);

  @override
  AgentParse<String> parse(AiToolCall call) {
    if (call.name == 'bad') return const AgentBadCommand('讀不懂');
    if (call.name == 'broken') {
      return const AgentBadCommand('參數寫壞', malformed: true);
    }
    return AgentCommand(call.name, call.name);
  }

  @override
  String noToolCall(AiReply reply) => '沒有指令';

  @override
  Future<AgentResult> execute(String command) async => switch (command) {
    'submit:ok' => const AgentAccepted(),
    _ when command.startsWith('submit:bad') => const AgentRejected('校驗沒過'),
    _ => AgentToolResult('$command 的結果'),
  };

  @override
  void factAdded(String fact) => facts.add(fact);
}

/// 每一輪開頭把迴圈狀態存成 JSON 文字的假任務（同步存，像真的任務）。
final class _Saving extends _Task {
  final List<String> saved = [];

  @override
  void checkpoint(AgentCheckpoint state) =>
      saved.add(jsonEncode(state.toJson()));
}

/// 存的狀態去掉計時（兩次跑的毫秒數本來就不同）。
Map<String, Object?> _untimed(String saved) {
  final json = jsonDecode(saved) as Map<String, Object?>;
  final stats = {...json['stats']! as Map<String, Object?>}
    ..remove('modelMs')
    ..remove('toolsMs')
    ..remove('otherMs');
  return {...json, 'stats': stats};
}

/// 開場與工具結果都帶著金鑰的假任務：遮蔽要在迴圈接進對話時做。
final class _Leaky extends _Task {
  @override
  List<AiMessage> opening() => [const AiMessage.user('金鑰 sk-secret')];

  @override
  Future<AgentResult> execute(String command) async => command == 'submit:ok'
      ? const AgentAccepted()
      : const AgentToolResult('回應裡有 sk-secret');

  @override
  String redact(String text) => text.replaceAll('sk-secret', '***');
}

/// 做到一半才認出秘密的假任務：跑過 `tool:learn` 之後才知道 [late]。
final class _LateSecret extends _Saving {
  _LateSecret(this.late, {Set<String>? known}) : secrets = {...?known};

  final String late;
  @override
  final Set<String> secrets;

  @override
  List<AiMessage> opening() => [
    const AiMessage.system('規則'),
    AiMessage.user('這一件 $late'),
  ];

  @override
  String redact(String text) => hideSecrets(text, secrets);

  @override
  Future<AgentResult> execute(String command) async {
    if (command == 'tool:learn') secrets.add(late);
    return super.execute(command);
  }
}

/// 記下每一輪紀錄的假任務。
final class _Recording extends _Task {
  _Recording(this.rounds);
  final List<AgentRoundRecord> rounds;

  @override
  void roundEnded(AgentRoundRecord record) => rounds.add(record);
}

/// 一則回覆最多三個呼叫。
final class _Capped extends _Task {
  @override
  int get maxToolCallsPerReply => 3;
}

/// 一起跑的最多兩個：工具等 [gate]，記下同時跑了幾個。
final class _Parallel extends _Task {
  _Parallel(this.gate);

  final Completer<void> gate;
  int active = 0;
  int maxActive = 0;

  @override
  int get maxParallelTools => 2;

  @override
  bool runsAlongside(String command) => !command.startsWith('submit');

  @override
  Future<AgentResult> execute(String command) async {
    if (command.startsWith('submit')) return super.execute(command);
    active++;
    if (active > maxActive) maxActive = active;
    await gate.future;
    active--;
    return AgentToolResult('$command 的結果');
  }
}

/// 假 AI 回的一次：`tool:`、`submit:` 開頭或 `bad` 是呼叫那個工具，用 `|`
/// 隔開是同一次呼叫好幾個；其他是沒有呼叫工具的話。
AiReply _reply(String content) {
  final calls = content.split('|');
  final isCall = calls.every(
    (name) =>
        name == 'bad' ||
        name == 'broken' ||
        name.startsWith('tool:') ||
        name.startsWith('submit:'),
  );
  return AiReply(
    content: isCall ? '' : content,
    toolCalls: [
      if (isCall)
        for (final (i, name) in calls.indexed)
          AiToolCall(id: 'call_$i', name: name, arguments: '{}'),
    ],
    reasoning: '',
    usage: null,
    firstData: Duration.zero,
  );
}

/// 照順序回 [script] 的假 AI：字串是回的話，例外就丟出來；用完了一直回
/// [rest]。
AgentAsk _ai(List<Object> script, {Object rest = 'tool:more'}) {
  var next = 0;
  return (messages, _) async {
    final step = next < script.length ? script[next++] : rest;
    if (step is Exception) throw step;
    return _reply(step as String);
  };
}

void main() {
  late _Task task;
  setUp(() => task = _Task());
  setUp(() => AiAgentKnobs.debugResendDelay = Duration.zero);
  tearDown(() => AiAgentKnobs.debugResendDelay = null);

  // 重跑的機制照技能的預設 3 次測；目前設定是一次（AiAgentKnobs.attempts）。
  Future<AgentEnd> run(AgentAsk ask, {CancelToken? cancel}) => runAgent(
    task,
    ask: ask,
    cancelToken: cancel ?? CancelToken(),
    attempts: 3,
  );

  test('a submission that passes completes the case', () async {
    final end = await run(_ai(['tool:a', 'submit:ok']));
    expect(end.kind, AgentEndKind.completed);
    expect(end.stats.rounds, 2);
    expect(end.stats.toolCalls, 2);
  });

  test('a reply whose arguments are not JSON is dropped and the same '
      'conversation is sent again', () async {
    // 2026-11-14 一個書源：寫壞的回覆留在對話裡，模型下一輪照抄自己寫壞的
    // 開頭，連續三次一字不差。丟掉它重送，模型從還沒寫壞的地方重寫。
    final sent = <int>[];
    final script = ['tool:a', 'broken', 'broken', 'submit:ok'];
    var next = 0;
    final end = await run((messages, _) async {
      sent.add(messages.length);
      return _reply(script[next++]);
    });
    expect(end.kind, AgentEndKind.completed);
    expect(sent, [2, 4, 4, 4], reason: '寫壞的兩次都沒接進對話');
    expect(end.stats.badCommands, 2);
  });

  test('arguments broken three times in a row restart the case', () async {
    final end = await run(
      _ai(['broken', 'broken', 'broken'], rest: 'submit:ok'),
    );
    expect(task.restarts, ['連續 3 次工具參數寫壞']);
    expect(end.kind, AgentEndKind.completed);
  });

  test('a stall is sent again with the same conversation; two in a row '
      'restart the case', () async {
    final seen = <int>[];
    var calls = 0;
    final end = await runAgent(
      task,
      cancelToken: CancelToken(),
      ask: (messages, _) async {
        seen.add(messages.length);
        calls++;
        if (calls == 1) throw const AiStalled('卡住');
        if (calls == 2) return _reply('submit:ok');
        throw StateError('不該再問');
      },
    );
    expect(end.kind, AgentEndKind.completed);
    expect(seen, [2, 2], reason: '原封不動重送');

    final again = _Task();
    final stalls = await runAgent(
      again,
      cancelToken: CancelToken(),
      attempts: 3,
      ask: _ai([
        const AiStalled('卡住'),
        const AiStalled('卡住'),
      ], rest: 'submit:ok'),
    );
    expect(stalls.kind, AgentEndKind.completed);
    expect(again.restarts.single, startsWith('連續卡住 2 次'));
    expect(again.openings, 2);
  });

  test('a runaway restarts with a fresh conversation', () async {
    final end = await run(_ai([const AiRunaway('重複', tail: '…'), 'submit:ok']));
    expect(end.kind, AgentEndKind.completed);
    expect(task.restarts, ['重複']);
  });

  test('空白回覆的用量照服務回報，有文字卻沒做事仍按原本的上限停下', () async {
    final rounds = <AgentRoundRecord>[];
    final end = await runAgent(
      _Recording(rounds),
      ask: _ai([
        const AiEmptyReply(
          usage: (prompt: 70, cached: 60, completion: 2, reasoning: 0),
        ),
        '等一下',
        '再等一下',
      ]),
      cancelToken: CancelToken(),
      attempts: 1,
    );
    expect(rounds, hasLength(3));
    expect(rounds.first.estimated, isFalse);
    expect(end.stats.cached, 60);
    expect(end.kind, AgentEndKind.unconfirmed);
    expect(end.serviceInterrupted, isFalse);
  });

  test('最後一次收到空白回覆時已取消，尊重停止操作', () async {
    final cancel = CancelToken();
    var asked = 0;
    final end = await runAgent(
      task,
      ask: (_, _) async {
        if (++asked == AiAgentKnobs.noCommandLimit) cancel.cancel();
        throw const AiEmptyReply();
      },
      cancelToken: cancel,
      attempts: 1,
    );
    expect(end.kind, AgentEndKind.cancelled);
    expect(end.serviceInterrupted, isFalse);
  });

  for (final (name, limited, expected) in [
    ('已收實報才取消', false, AgentEndKind.cancelled),
    ('已收實報才報錯', false, AgentEndKind.failed),
    ('已收實報後系統直接報斷線', false, AgentEndKind.unconfirmed),
    ('服務回報輸出上限後斷線', true, AgentEndKind.unconfirmed),
    ('服務回報輸出上限後取消', true, AgentEndKind.cancelled),
  ]) {
    test('$name，照實記一次，不執行先到的工具', () async {
      final cancel = CancelToken();
      final rounds = <AgentRoundRecord>[];
      Uint8List event(Map<String, Object?> data) =>
          utf8.encode('data: ${jsonEncode(data)}\n\n');
      Stream<Uint8List> stream() async* {
        yield event({
          'type': 'message_start',
          'message': {
            'usage': {
              'input_tokens': 17,
              'cache_read_input_tokens': 80,
              'output_tokens': 1,
            },
          },
        });
        yield event({
          'type': 'content_block_start',
          'index': 0,
          'content_block': claudeCall('a', 'submit:ok').single,
        });
        yield event({'type': 'content_block_stop', 'index': 0});
        if (limited) {
          yield event({
            'type': 'message_delta',
            'delta': {'stop_reason': 'max_tokens'},
          });
          yield event({
            'type': 'message_delta',
            'usage': {'output_tokens': 42},
          });
        }
        if (expected == AgentEndKind.cancelled) {
          await Future<void>.delayed(Duration.zero);
          cancel.cancel();
          await Future<void>.delayed(Duration.zero);
        } else if (expected == AgentEndKind.unconfirmed) {
          throw const HttpException('測試回覆途中斷線');
        } else {
          yield event({
            'type': 'error',
            'error': {'type': 'authentication_error', 'message': '錯誤'},
          });
        }
      }

      // 途中斷線的補送一次，兩次都照實記。
      final times = expected == AgentEndKind.unconfirmed && !limited ? 2 : 1;
      AiAgentKnobs.debugResendDelay = Duration.zero;
      addTearDown(() => AiAgentKnobs.debugResendDelay = null);
      final service = FakeClaude([
        for (var i = 0; i < times; i++)
          ResponseBody(
            stream(),
            200,
            headers: {
              Headers.contentTypeHeader: ['text/event-stream'],
            },
          ),
      ]);
      final client = service.client();
      final end = await runAgent(
        _Recording(rounds),
        cancelToken: cancel,
        ask: (messages, token) => client.complete(messages, cancelToken: token),
      );
      expect(service.requests, hasLength(times));
      expect(end.kind, expected);
      if (expected == AgentEndKind.unconfirmed) {
        expect(end.serviceInterrupted, !limited);
        expect(end.reason, contains(limited ? '服務的單次輸出上限' : 'AI 服務的連線中斷了'));
      }
      expect(end.stats.toolCalls, 0);
      expect(end.stats.prompt, 97 * times);
      expect(end.stats.cached, 80 * times);
      expect(end.stats.completion, (limited ? 42 : 1) * times);
      expect(rounds.single.usage, (
        prompt: 97,
        cached: 80,
        completion: limited ? 42 : 1,
        reasoning: 0,
      ));
      expect(rounds.single.estimated, isFalse);
      expect(rounds.single.reply, isNull);
    });
  }

  test('收到完整回覆時已取消，只回報實際用量，不交出待處理的指令', () async {
    final cancel = CancelToken();
    final rounds = <AgentRoundRecord>[];
    const usage = (prompt: 37, cached: 8, completion: 2, reasoning: 1);
    final end = await runAgent(
      _Recording(rounds),
      cancelToken: cancel,
      ask: (_, _) async {
        cancel.cancel();
        return AiReply(
          content: '',
          toolCalls: _reply('submit:ok').toolCalls,
          usage: usage,
        );
      },
    );
    expect(end.kind, AgentEndKind.cancelled);
    expect(end.stats.toolCalls, 0);
    expect(rounds.single.usage, usage);
    expect(rounds.single.reply, isNull);
    expect(rounds.single.estimated, isFalse);
  });

  test('the estimated usage of a reply cut off midway still counts', () async {
    final rounds = <AgentRoundRecord>[];
    final recording = _Recording(rounds);
    final end = await runAgent(
      recording,
      ask: _ai([
        const AiRunaway(
          '重複',
          tail: '…',
          usage: (prompt: 100, cached: 0, completion: 40, reasoning: 30),
        ),
      ]),
      cancelToken: CancelToken(),
      attempts: 1,
    );
    expect(end.stats.prompt, 100);
    expect(end.stats.completion, 40);
    expect(rounds.single.usage?.prompt, 100);
    expect(rounds.single.estimated, isTrue);
  });

  test('everything put into the conversation passes through the task\'s '
      'redaction, the opening and every tool result', () async {
    final seen = <List<AiMessage>>[];
    final leaky = _Leaky();
    await runAgent(
      leaky,
      ask: (messages, _) async {
        seen.add(List.of(messages));
        return _reply(seen.length == 1 ? 'tool:a' : 'submit:ok');
      },
      cancelToken: CancelToken(),
      attempts: 1,
    );
    final sent = [for (final m in seen.last) m.content].join('\n');
    expect(sent, isNot(contains('sk-secret')));
    expect(sent, contains('***'));
    expect(seen.last.last.role, 'tool');
  });

  test('做到一半才認出的秘密，先前的對話下一輪送出前也遮掉', () async {
    const secret = 'late-secret-fake';
    final task = _LateSecret(secret);
    final sent = <String>[];
    var asked = 0;
    await runAgent(
      task,
      ask: (messages, _) async {
        sent.add(jsonEncode([for (final m in messages) m.toJson()]));
        return _reply(switch (++asked) {
          1 => 'tool:look',
          2 => 'tool:learn',
          _ => 'submit:ok',
        });
      },
      cancelToken: CancelToken(),
    );
    expect(sent[1], contains(secret));
    expect(sent[2], isNot(contains(secret)));
    expect(sent[2], contains(hiddenSecret));
    expect(task.saved.last, isNot(contains(secret)));
  });

  test('接續存檔裡留著的秘密，重送前遮掉，AI 自己寫過的也算', () async {
    const secret = 'late-secret-fake';
    final first = _LateSecret(secret);
    var asked = 0;
    await runAgent(
      first,
      ask: (_, _) async => switch (++asked) {
        1 => const AiReply(
          content: '看到 $secret',
          reasoning: '想過 $secret',
          toolCalls: [
            AiToolCall(
              id: 'call_0',
              name: 'tool:look',
              arguments: '{"text":"$secret"}',
            ),
          ],
        ),
        _ => _reply('submit:ok'),
      },
      cancelToken: CancelToken(),
    );
    expect(first.saved.last, contains(secret));

    String? sent;
    await runAgent(
      _LateSecret(secret, known: {secret}),
      ask: (messages, _) async {
        sent = jsonEncode([for (final m in messages) m.toJson()]);
        return _reply('submit:ok');
      },
      cancelToken: CancelToken(),
      resume: AgentCheckpoint.fromJson(
        jsonDecode(first.saved.last) as Map<String, Object?>,
      ),
    );
    expect(sent, contains('call_0'));
    expect(sent, isNot(contains(secret)));
  });

  test('the thinking goes back in the conversation as it was', () async {
    final seen = <List<AiMessage>>[];
    await run((messages, _) async {
      seen.add(List.of(messages));
      final reply = _reply(seen.length == 1 ? 'tool:a' : 'submit:ok');
      return AiReply(
        content: reply.content,
        toolCalls: reply.toolCalls,
        reasoning: '第 ${seen.length} 輪的思考',
        usage: null,
        firstData: Duration.zero,
      );
    });
    final assistant = seen[1].firstWhere((m) => m.role == 'assistant');
    expect(assistant.reasoning, '第 1 輪的思考');
  });

  test('every call of a reply gets its own tool result, in order', () async {
    final seen = <List<AiMessage>>[];
    final end = await run((messages, _) async {
      seen.add(List.of(messages));
      return _reply(seen.length == 1 ? 'tool:a|bad|tool:b' : 'submit:ok');
    });
    expect(end.kind, AgentEndKind.completed);
    final second = seen[1];
    final asked = second[second.length - 4];
    expect(asked.role, 'assistant');
    expect(asked.toolCalls.map((call) => call.id), [
      'call_0',
      'call_1',
      'call_2',
    ]);
    expect(
      [
        for (final message in second.skip(second.length - 3))
          (message.role, message.toolCallId, message.content),
      ],
      [
        ('tool', 'call_0', 'tool:a 的結果'),
        ('tool', 'call_1', '讀不懂'),
        ('tool', 'call_2', 'tool:b 的結果'),
      ],
      reason: '讀不懂的呼叫也回哪裡不對，服務才收下一輪的對話',
    );
  });

  test('calls past the reply limit each get a result, are not bad commands, '
      'and do not run', () async {
    final capped = _Capped();
    final end = await runAgent(
      capped,
      ask: _ai(['tool:a|tool:b|tool:c|tool:d|tool:e', 'submit:ok']),
      cancelToken: CancelToken(),
      attempts: 1,
    );
    expect(end.kind, AgentEndKind.completed);
    expect(capped.facts.take(5), [
      'tool:a 的結果',
      'tool:b 的結果',
      'tool:c 的結果',
      '這一輪最多 3 個呼叫，這項沒有執行',
      '這一輪最多 3 個呼叫，這項沒有執行',
    ]);
    expect(end.stats.toolCalls, 4, reason: '三個執行的加上下一輪的交出');
    expect(end.stats.badCommands, 0);
  });

  test('a broken call past the reply limit is answered, not treated as a bad '
      'command', () async {
    final capped = _Capped();
    final end = await runAgent(
      capped,
      ask: _ai(['tool:a|tool:b|tool:c|broken', 'submit:ok']),
      cancelToken: CancelToken(),
      attempts: 1,
    );
    expect(end.kind, AgentEndKind.completed);
    expect(capped.facts.last, contains('這一輪最多 3 個呼叫，這項沒有執行'));
    expect(end.stats.badCommands, 0);
  });

  test('alongside calls wait for a free slot when the task caps how many '
      'run at once', () async {
    final gate = Completer<void>();
    final parallel = _Parallel(gate);
    final running = runAgent(
      parallel,
      ask: _ai(['tool:a|tool:b|tool:c|tool:d', 'submit:ok']),
      cancelToken: CancelToken(),
      attempts: 1,
    );
    await pumpEventQueue();
    expect(parallel.active, 2, reason: '同一個時間最多兩個');
    gate.complete();
    final end = await running;
    expect(parallel.maxActive, 2);
    expect(end.kind, AgentEndKind.completed);
  });

  test('three rounds without a command restart the case', () async {
    final end = await run(_ai(['我想想', '我想想', '我想想'], rest: 'submit:ok'));
    expect(end.kind, AgentEndKind.completed);
    expect(task.restarts.single, '連續 3 輪沒有呼叫工具');
    expect(task.facts.first, '沒有指令', reason: '只回事實，不加指示');
  });

  test('three unreadable commands in a row restart the case', () async {
    final end = await run(_ai(['bad', 'bad', 'bad'], rest: 'submit:ok'));
    expect(end.kind, AgentEndKind.completed);
    expect(task.restarts.single, '連續 3 次工具呼叫讀不懂');
  });

  test('the same call again says so; the fourth time restarts', () async {
    final end = await run(
      _ai(['tool:x', 'tool:x', 'tool:x', 'tool:x'], rest: 'submit:ok'),
    );
    expect(end.kind, AgentEndKind.completed);
    expect(task.facts[1], contains('這是同樣參數的第 2 次，結果與前幾次相同'));
    expect(task.restarts.single, '同樣的工具與參數第 4 次');
  });

  test('five rejected submissions restart the case, even with checks in '
      'between', () async {
    final end = await run(
      _ai([
        for (var i = 0; i < 5; i++) ...['tool:look$i', 'submit:bad$i'],
      ], rest: 'submit:ok'),
    );
    expect(end.kind, AgentEndKind.completed);
    expect(task.restarts.single, '交出連續被退 5 次');
  });

  test('running out of rounds restarts; the last rounds say how many are '
      'left', () async {
    var n = 0;
    final end = await runAgent(
      task,
      cancelToken: CancelToken(),
      ask: (_, _) async => _reply('tool:${n++}'),
      attempts: 3,
    );
    expect(task.restarts.first, '用完 ${AiAgentKnobs.maxRounds} 輪還沒交出');
    expect(task.facts, contains(endsWith('（剩 1 輪）')));
    expect(end.kind, AgentEndKind.unconfirmed, reason: '每次都用完，跑滿 3 次');
    expect(end.stats.attempts, 3);
    expect(end.reason, startsWith('跑了 3 次都沒有結果'));

    // 目前的設定只跑一次：用完就結束，不重跑。
    var m = 0;
    final once = await runAgent(
      _Task(),
      cancelToken: CancelToken(),
      ask: (_, _) async => _reply('tool:${m++}'),
    );
    expect(once.stats.attempts, 1);
    expect(once.stats.rounds, AiAgentKnobs.maxRounds);
    expect(once.reason, '沒有結果：用完 ${AiAgentKnobs.maxRounds} 輪還沒交出');
  });

  test('a service still busy after one resend is retried with a fresh '
      'conversation; a wrong key ends the case at once', () async {
    const error = AiServiceException('忙', retryable: true);
    final busy = await run(_ai([error, error], rest: 'submit:ok'));
    expect(busy.kind, AgentEndKind.completed);
    expect(task.restarts, ['忙']);

    final key = await runAgent(
      _Task(),
      cancelToken: CancelToken(),
      ask: _ai([const AiServiceException('金鑰不對')]),
    );
    expect(key.kind, AgentEndKind.failed);
    expect(key.reason, '金鑰不對');
  });

  test('stopping ends as cancelled', () async {
    final cancel = CancelToken();
    final end = await runAgent(
      task,
      cancelToken: cancel,
      ask: (_, _) async {
        cancel.cancel();
        return _reply('tool:x');
      },
    );
    expect(end.kind, AgentEndKind.cancelled);
  });

  test('stopping before any round and resuming from what was saved sends '
      'exactly what an uninterrupted run sends', () async {
    // 重跑、重複的參數、讀不懂、沒呼叫工具、交出被退、一則好幾個呼叫都走一次：
    // 接著跑時這些計數也要從存的地方接著數。
    const script = [
      'tool:a',
      'tool:a',
      'bad',
      'hello',
      'submit:bad',
      'tool:a|tool:b',
      'submit:ok',
    ];
    AgentAsk ai(List<String> sent) => (messages, _) async {
      sent.add(jsonEncode([for (final m in messages) agentMessageToJson(m)]));
      final round = messages.where((m) => m.role == 'assistant').length;
      return _reply(script[round]);
    };

    final full = _Saving();
    final fullSent = <String>[];
    final fullEnd = await runAgent(
      full,
      ask: ai(fullSent),
      cancelToken: CancelToken(),
    );
    expect(fullEnd.kind, AgentEndKind.completed);
    expect(full.saved, hasLength(script.length));

    for (final (k, saved) in full.saved.indexed) {
      final resumed = _Saving();
      final sent = <String>[];
      final end = await runAgent(
        resumed,
        ask: ai(sent),
        cancelToken: CancelToken(),
        resume: AgentCheckpoint.fromJson(
          jsonDecode(saved) as Map<String, Object?>,
        ),
      );
      expect(sent, fullSent.sublist(k), reason: '從第 ${k + 1} 輪前接著跑');
      expect(resumed.openings, 0, reason: '接著跑不再開場');
      expect(end.kind, fullEnd.kind);
      expect(end.stats.rounds, fullEnd.stats.rounds);
      expect(end.stats.toolCalls, fullEnd.stats.toolCalls);
      expect(end.stats.rejections, fullEnd.stats.rejections);
      expect(end.stats.badCommands, fullEnd.stats.badCommands);
      expect(end.stats.noCommands, fullEnd.stats.noCommands);
      expect(
        resumed.saved.map(_untimed),
        full.saved.sublist(k).map(_untimed),
        reason: '接著跑時每一輪存的和沒中斷時一樣',
      );
    }
  });

  test('a message keeps every field through the save format, unlike the '
      'wire format', () {
    const messages = [
      AiMessage.system('規則'),
      AiMessage(
        'assistant',
        '',
        toolCalls: [
          AiToolCall(
            id: 'c1',
            name: 'search',
            arguments: '{"q":"x"}',
            // 服務要原樣送回的資料，續跑時也要在（Gemini 的思考簽章）。
            extra: {
              'extra_content': {
                'google': {'thought_signature': 'sig'},
              },
            },
          ),
        ],
        reasoning: '想一下',
        reasoningDetails: [
          {'type': 'reasoning.encrypted', 'data': 'enc'},
        ],
        responseItems: [
          {'type': 'reasoning', 'encrypted_content': 'enc'},
        ],
      ),
      AiMessage.tool('c1', '結果'),
    ];
    for (final message in messages) {
      final back = agentMessageFromJson(
        jsonDecode(jsonEncode(agentMessageToJson(message))),
      );
      expect(back.role, message.role);
      expect(back.content, message.content);
      expect(back.reasoning, message.reasoning);
      expect(back.toolCallId, message.toolCallId);
      expect(back.toolCalls, message.toolCalls);
      expect(back.reasoningDetails, message.reasoningDetails);
      expect(back.responseItems, message.responseItems);
    }
  });
}

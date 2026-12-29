import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_repair/agent_loop.dart';
import 'package:night_reader/core/ai_repair/ai_chat_client.dart';

/// 叫什麼工具就做什麼，叫 `submit` 就做完；記下做過的、每一輪與每次補送。
final class _Job extends AgentTask<String> {
  final List<String> done = [];
  final List<AgentRoundRecord> rounds = [];
  final List<(AgentRoundRecord, Duration)> resends = [];
  @override
  final Set<String> secrets = {};

  @override
  List<AiMessage> opening() => [const AiMessage.user('這一件')];

  @override
  void restart(int attempt, String why) {}

  @override
  AgentParse<String> parse(AiToolCall call) =>
      AgentCommand(call.name, call.name);

  @override
  String noToolCall(AiReply reply) => '沒有叫工具';

  @override
  void resending(AgentRoundRecord record, Duration wait) =>
      resends.add((record, wait));

  @override
  void roundEnded(AgentRoundRecord record) => rounds.add(record);

  @override
  Future<AgentResult> execute(String command) async {
    done.add(command);
    return command == 'submit'
        ? const AgentAccepted()
        : AgentToolResult('$command 的結果');
  }
}

AiReply _call(String name, {AiUsage? usage}) => AiReply(
  content: '',
  toolCalls: [AiToolCall(id: name, name: name, arguments: '{}')],
  usage: usage,
);

const _text = AiReply(content: '我想想');

AiServiceException _busy({int? after, AiUsage? usage}) => AiServiceException(
  '忙',
  retryable: true,
  retryAfter: after == null ? null : Duration(seconds: after),
  usage: usage,
);

/// 照順序回的假服務，記下送過幾次、每次送的對話。
final class _Service {
  _Service(this.script);

  final List<Object> script;
  final List<List<AiMessage>> sent = [];

  Future<AiReply> ask(List<AiMessage> messages, CancelToken _) async {
    sent.add([...messages]);
    final next = script.removeAt(0);
    if (next is Exception) throw next;
    return next as AiReply;
  }
}

/// 一輪問到一時的錯時補送一次，還是不行才停（ADR 0054）。
void main() {
  Future<AgentEnd> run(
    _Job job,
    _Service service, {
    CancelToken? cancel,
    AiSendGate? gate,
  }) => runAgent(
    job,
    ask: service.ask,
    cancelToken: cancel ?? CancelToken(),
    gate: gate,
  );

  group('不等', () {
    setUp(() => AiAgentKnobs.debugResendDelay = Duration.zero);
    tearDown(() => AiAgentKnobs.debugResendDelay = null);

    test('第一輪與最後一輪都補送一次，不多算一輪', () async {
      final job = _Job();
      final service = _Service([
        _busy(),
        for (var i = 1; i < AiAgentKnobs.maxRounds; i++) _call('look$i'),
        _busy(),
        _call('submit'),
      ]);
      final end = await run(job, service);
      expect(end.kind, AgentEndKind.completed);
      expect(end.stats.rounds, AiAgentKnobs.maxRounds);
      expect(job.rounds, hasLength(AiAgentKnobs.maxRounds));
      expect(service.sent, hasLength(AiAgentKnobs.maxRounds + 2));
      expect(service.sent[1], service.sent[0], reason: '同一段對話');
    });

    test('補送後還是不行就停；每次送的用量各算一次', () async {
      final job = _Job();
      const first = (prompt: 70, cached: 60, completion: 2, reasoning: 0);
      const second = (prompt: 80, cached: 50, completion: 3, reasoning: 0);
      final service = _Service([_busy(usage: first), _busy(usage: second)]);
      final end = await run(job, service);
      expect(service.sent, hasLength(2));
      expect(end.serviceInterrupted, isTrue);
      expect(end.reason, contains('忙'));
      expect(end.stats.prompt + end.stats.completion, 155);
      expect(end.stats.cached, 110);
      expect(job.resends.single.$1.usage, first);
      expect(job.rounds.single.usage, second);
    });

    test('沒有回應和一時的錯共用這一次', () async {
      for (final script in <List<Object>>[
        [const AiStalled('沒有回應'), _busy()],
        [_busy(), const AiStalled('沒有回應')],
        [const AiStalled('沒有回應'), const AiStalled('沒有回應')],
      ]) {
        final service = _Service([...script, _call('submit')]);
        final end = await run(_Job(), service);
        expect(service.sent, hasLength(2));
        expect(end.serviceInterrupted, isTrue);
      }
    });

    test('失控、金鑰不對、額度用完與要等太久的都不補送', () async {
      for (final error in [
        const AiRunaway('重複', tail: ''),
        const AiServiceException('金鑰不對'),
        _busy(after: 61),
      ]) {
        final service = _Service([error, _call('submit')]);
        await run(_Job(), service);
        expect(service.sent, hasLength(1), reason: error.message);
      }
    });

    test('等補送時才認出的登入資料，補送前也遮掉', () async {
      final job = _Job();
      final sent = <String>[];
      final end = await runAgent(
        job,
        ask: (messages, _) async {
          sent.add(messages.last.content);
          if (sent.length > 1) return _call('submit');
          job.secrets.add('這一件');
          throw _busy();
        },
        cancelToken: CancelToken(),
      );
      expect(end.kind, AgentEndKind.completed);
      expect(sent.first, contains('這一件'));
      expect(sent.last, isNot(contains('這一件')));
    });

    test('服務要求等超過 60 秒：同批的下一件到時間才送，之前直接停下', () async {
      var now = DateTime(2026);
      final gate = AiSendGate(now: () => now);
      addTearDown(gate.close);
      final first = _Service([_busy(after: 61), _call('submit')]);
      await run(_Job(), first, gate: gate);
      expect(first.sent, hasLength(1));

      final next = _Service([_call('submit')]);
      final held = await run(_Job(), next, gate: gate);
      expect(next.sent, isEmpty);
      expect(held.kind, AgentEndKind.failed);
      expect(held.stats.sent, 0);
      expect(held.reason, contains('分鐘後再試'));

      now = now.add(const Duration(seconds: 61));
      expect(
        (await run(_Job(), next, gate: gate)).kind,
        AgentEndKind.completed,
      );
    });

    test('做過的工具不因為下一輪補送而再做一次', () async {
      final job = _Job();
      final service = _Service([_call('look'), _busy(), _call('submit')]);
      final end = await run(job, service);
      expect(job.done, ['look', 'submit']);
      expect(end.stats.rounds, 2);
      expect(service.sent, hasLength(3));
      expect(service.sent[2], service.sent[1]);
    });

    test('補送不影響連續三輪沒做事就停的算法', () async {
      final job = _Job();
      final mixed = _Service([const AiEmptyReply(), _busy(), _text, _text]);
      final end = await run(job, mixed);
      expect(end.kind, AgentEndKind.unconfirmed);
      expect(end.serviceInterrupted, isFalse);
      expect(end.stats.rounds, 3);
      expect(mixed.sent, hasLength(4));

      const blank = AiEmptyReply();
      final empty = _Service([blank, blank, blank, _call('submit')]);
      final stopped = await run(_Job(), empty);
      expect(empty.sent, hasLength(3), reason: '空白回覆不另外補送');
      expect(stopped.serviceInterrupted, isTrue);
    });
  });

  testWidgets('服務沒說時等 3 秒，有說的照它', (tester) async {
    for (final (after, seconds) in [(null, 3), (8, 8), (60, 60)]) {
      final service = _Service([_busy(after: after), _call('submit')]);
      final job = _Job();
      final end = run(job, service);
      await tester.pump(Duration(milliseconds: seconds * 1000 - 1));
      expect(service.sent, hasLength(1));
      await tester.pump(const Duration(milliseconds: 1));
      expect(service.sent, hasLength(2));
      expect((await end).kind, AgentEndKind.completed);
      expect(job.resends.single.$2, Duration(seconds: seconds));
    }
  });

  testWidgets('等的時候停止：馬上停、不再送，也不留計時器', (tester) async {
    final cancel = CancelToken();
    final service = _Service([_busy(after: 60), _call('submit')]);
    AgentEnd? end;
    unawaited(
      run(_Job(), service, cancel: cancel).then((value) => end = value),
    );
    await tester.pump(const Duration(seconds: 1));
    expect(end, isNull);
    cancel.cancel();
    await tester.pump();
    expect(end!.kind, AgentEndKind.cancelled);
    expect(service.sent, hasLength(1));
  });

  testWidgets('整批共用送出時間：都等到最晚的那個才送，別批不受影響', (tester) async {
    final gate = AiSendGate();
    addTearDown(gate.close);
    final services = [
      for (final after in [2, 8, 5])
        _Service([_busy(after: after), _call('submit')]),
    ];
    final ends = [
      for (final service in services) run(_Job(), service, gate: gate),
    ];
    await tester.pump(const Duration(seconds: 1));
    // 還在等時才輪到的那個，第一次送也要等。
    final late = _Service([_call('submit')]);
    ends.add(run(_Job(), late, gate: gate));
    final other = _Service([_call('submit')]);
    expect((await run(_Job(), other)).kind, AgentEndKind.completed);

    await tester.pump(const Duration(milliseconds: 6999));
    expect(services.map((service) => service.sent.length), [1, 1, 1]);
    expect(late.sent, isEmpty);
    await tester.pump(const Duration(milliseconds: 1));
    expect(services.map((service) => service.sent.length), [2, 2, 2]);
    expect(late.sent, hasLength(1));
    for (final end in ends) {
      expect((await end).kind, AgentEndKind.completed);
    }
  });
}

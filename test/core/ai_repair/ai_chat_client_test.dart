import 'dart:async';
import 'dart:convert';
import 'dart:io' show HttpDate, SocketException;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_repair/agent_loop.dart';
import 'package:night_reader/core/ai_repair/ai_chat_client.dart';

enum _Disconnect { dio, system }

/// 一段一段送 [chunks] 的服務；[hangAfter] 段之後就不再送（卡住）。
class _Stream implements HttpClientAdapter {
  _Stream(
    this.chunks, {
    this.hangAfter,
    this.disconnect,
    this.status = 200,
    this.contentType = 'text/event-stream',
  });

  final List<String> chunks;
  final int? hangAfter;
  final _Disconnect? disconnect;
  final int status;
  final String contentType;
  RequestOptions? request;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    request = options;
    final controller = StreamController<Uint8List>();
    unawaited(() async {
      for (final (i, chunk) in chunks.indexed) {
        if (hangAfter != null && i >= hangAfter!) return;
        await Future<void>.delayed(Duration.zero);
        if (controller.isClosed) return;
        controller.add(Uint8List.fromList(utf8.encode(chunk)));
      }
      if (disconnect case final cause?) {
        await Future<void>.delayed(Duration.zero);
        if (controller.isClosed) return;
        controller.addError(switch (cause) {
          _Disconnect.dio => DioException.connectionError(
            requestOptions: options,
            reason: '測試斷線',
          ),
          _Disconnect.system => const SocketException('測試斷線'),
        });
      }
      await controller.close();
    }());
    unawaited(cancelFuture?.then((_) => controller.close()));
    return ResponseBody(
      controller.stream,
      status,
      headers: {
        Headers.contentTypeHeader: [contentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

String _event(Map<String, Object?> data) => 'data: ${jsonEncode(data)}\n\n';

String _delta({String? content, String? reasoning, String? finish}) => _event({
  'choices': [
    {
      'delta': {'content': ?content, 'reasoning_content': ?reasoning},
      'finish_reason': finish,
    },
  ],
});

class _Service implements HttpClientAdapter {
  _Service(this.status, this.body, {this.retryAfter});

  final String? retryAfter;
  final int status;
  final Object body;
  RequestOptions? request;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    request = options;
    return ResponseBody.fromString(
      jsonEncode(body),
      status,
      headers: {
        'retry-after': [?retryAfter],
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

/// 不逐字送的一則回覆，內容是 [content]。
Map<String, Object> _okChat(String content) => {
  'choices': [
    {
      'message': {'role': 'assistant', 'content': content},
    },
  ],
};

AiChatClient _client(
  HttpClientAdapter adapter, {
  String apiKey = 'sk-1',
  String effort = '',
  String baseUrl = 'https://ai.example/v1/',
  String model = 'm',
  String? conversationId,
}) => AiChatClient(
  (baseUrl: baseUrl, apiKey: apiKey, model: model, effort: effort),
  dio: Dio()..httpClientAdapter = adapter,
  conversationId: conversationId,
);

void main() {
  test('the endpoint is the base URL plus chat/completions, once', () {
    expect(
      AiChatClient.endpoint('https://ai.example/v1/'),
      'https://ai.example/v1/chat/completions',
    );
    expect(
      AiChatClient.endpoint('http://localhost:11434/v1/chat/completions'),
      'http://localhost:11434/v1/chat/completions',
    );
  });

  test('sends the model and conversation, reads the first choice', () async {
    final service = _Service(200, _okChat('{"action":"give_up"}'));

    final reply = await _client(service)
        .complete([const AiMessage.system('說明'), const AiMessage.user('書源')]);

    expect(reply.content, '{"action":"give_up"}');
    expect(
      service.request!.uri.toString(),
      'https://ai.example/v1/chat/completions',
    );
    expect(service.request!.headers['Authorization'], 'Bearer sk-1');
    expect(service.request!.data, containsPair('model', 'm'));
    expect(service.request!.data, containsPair('stream', true));
    expect(service.request!.data, isNot(contains('temperature')));
  });

  test(
    'tools are sent and the model decides whether to call them; earlier '
    'calls, their thinking and results go back in the conversation',
    () async {
      final service = _Service(200, {
        'choices': [
          {
            'message': {
              'role': 'assistant',
              'content': null,
              'tool_calls': [
                {
                  'id': 'call_2',
                  'type': 'function',
                  'function': {'name': 'read', 'arguments': '{"page":1}'},
                },
              ],
            },
          },
        ],
      });
      const fetch = AiToolCall(
        id: 'call_1',
        name: 'fetch',
        arguments: '{"url":"/"}',
      );

      final reply = await _client(service).complete(
        [
          const AiMessage.user('書源'),
          const AiMessage.assistant('', toolCalls: [fetch], reasoning: '先看首頁'),
          const AiMessage.tool('call_1', '頁 1'),
        ],
        tools: [
          (
            name: 'read',
            description: '讀頁',
            parameters: {'type': 'object', 'properties': {}},
          ),
        ],
      );

      expect(reply.content, '');
      expect(reply.toolCalls, [
        AiToolCall(id: 'call_2', name: 'read', arguments: '{"page":1}'),
      ]);
      final data = service.request!.data as Map<String, dynamic>;
      expect(data.containsKey('tool_choice'), isFalse);
      expect((data['tools'] as List).single, {
        'type': 'function',
        'function': {
          'name': 'read',
          'description': '讀頁',
          'parameters': {'type': 'object', 'properties': {}},
        },
      });
      expect((data['messages'] as List).skip(1), [
        {
          'role': 'assistant',
          'content': null,
          'reasoning_content': '先看首頁',
          'tool_calls': [
            {
              'id': 'call_1',
              'type': 'function',
              'function': {'name': 'fetch', 'arguments': '{"url":"/"}'},
            },
          ],
        },
        {'role': 'tool', 'content': '頁 1', 'tool_call_id': 'call_1'},
      ]);
    },
  );

  test('a streamed tool call is put together from its pieces', () async {
    Map<String, Object?> piece(Map<String, Object?> call) => {
      'choices': [
        {
          'delta': {
            'tool_calls': [call],
          },
        },
      ],
    };
    final service = _Stream([
      _event(
        piece({
          'index': 0,
          'id': 'call_9',
          'function': {'name': 'fetch', 'arguments': ''},
        }),
      ),
      _event(
        piece({
          'index': 0,
          'function': {'arguments': '{"url":'},
        }),
      ),
      _event(
        piece({
          'index': 0,
          'function': {'arguments': '"/s"}'},
        }),
      ),
      'data: [DONE]\n\n',
    ]);

    final reply = await _client(service).complete([const AiMessage.user('hi')]);

    expect(reply.toolCalls, [
      AiToolCall(id: 'call_9', name: 'fetch', arguments: '{"url":"/s"}'),
    ]);
  });

  test('the thinking effort is sent only when one is chosen, and the usage '
      'is reported', () async {
    Map<String, Object> reply() => {
      'choices': [
        {
          'message': {'role': 'assistant', 'content': 'OK'},
        },
      ],
      'usage': {
        'prompt_tokens': 100,
        'completion_tokens': 20,
        'prompt_cache_hit_tokens': 60,
      },
    };
    final plain = _Service(200, reply());
    await _client(plain).complete([const AiMessage.user('hi')]);
    expect(plain.request!.data, isNot(contains('reasoning_effort')));

    final low = _Service(200, reply());
    final answer = await _client(
      low,
      effort: 'low',
    ).complete([const AiMessage.user('hi')]);
    expect(low.request!.data, containsPair('reasoning_effort', 'low'));
    expect(answer.usage, (
      prompt: 100,
      cached: 60,
      completion: 20,
      reasoning: 0,
    ));
  });

  test('空白回覆也保留服務回報的用量', () async {
    final service = _Service(200, {
      ..._okChat('  \n'),
      'usage': {
        'prompt_tokens': 70,
        'completion_tokens': 2,
        'prompt_cache_hit_tokens': 60,
      },
    });
    await expectLater(
      _client(service).complete([const AiMessage.user('找書')]),
      throwsA(
        isA<AiEmptyReply>().having((e) => e.usage, 'usage', (
          prompt: 70,
          cached: 60,
          completion: 2,
          reasoning: 0,
        )),
      ),
    );
  });

  test('a local service without a key sends no Authorization', () async {
    final service = _Service(200, _okChat('ok'));

    await _client(service, apiKey: '').complete([const AiMessage.user('hi')]);

    expect(service.request!.headers.containsKey('Authorization'), isFalse);
  });

  test('找書接續時只有支援的端點收到同一個匿名標籤，其他相容服務維持原格式', () async {
    const tag = '9c05df48-b11f-437c-8854-683adff1f913';
    for (final base in [
      'https://opencode.ai/inference/go/openai/v1',
      'https://openrouter.ai/api/v1',
      'https://api.openai.com/v1',
      'https://ai.example/v1',
    ]) {
      final service = _Service(
        200,
        base.contains('api.openai.com')
            ? {
                'output': [
                  {
                    'type': 'message',
                    'role': 'assistant',
                    'content': [
                      {'type': 'output_text', 'text': '好'},
                    ],
                  },
                ],
              }
            : _okChat('好'),
      );
      for (final condition in ['第一次', '接著問']) {
        await _client(
          service,
          baseUrl: base,
          apiKey: '',
          conversationId: tag,
        ).complete([AiMessage.user(condition)]);
        final request = service.request!;
        final data = request.data as Map;
        expect(
          request.headers['x-opencode-session'],
          base.contains('opencode.ai') ? 'ses_$tag' : null,
        );
        expect(data['session_id'], base.contains('openrouter.ai') ? tag : null);
        expect(
          data['prompt_cache_key'],
          base.contains('api.openai.com') ? tag : null,
        );
        if (base.contains('ai.example')) {
          expect(jsonEncode(data), isNot(contains(tag)));
          expect(request.headers.toString(), isNot(contains(tag)));
        }
      }
    }
  });

  test('OpenCode requests reuse a session within one conversation', () async {
    final service = _Service(200, _okChat('OK'));
    const baseUrl = 'https://opencode.ai/inference/go/openai/v1';
    final client = _client(service, baseUrl: baseUrl);

    await client.complete([const AiMessage.user('first')]);
    final firstSession = service.request!.headers['x-opencode-session'];
    expect(firstSession, isA<String>());
    expect(firstSession, startsWith('ses_'));
    expect(service.request!.headers['User-Agent'], 'NightReader-AIRepair/1.0');
    expect(service.request!.uri.toString(), '$baseUrl/chat/completions');

    await client.complete([const AiMessage.user('second')]);
    expect(service.request!.headers['x-opencode-session'], firstSession);

    await _client(
      service,
      baseUrl: baseUrl,
    ).complete([const AiMessage.user('a different repair')]);
    expect(service.request!.headers['x-opencode-session'], isNot(firstSession));
  });

  test('the OpenCode header never leaks to other providers', () async {
    final response = _okChat('OK');
    final regular = _Service(200, response);
    await _client(regular).complete([const AiMessage.user('hi')]);
    expect(regular.request!.headers.containsKey('x-opencode-session'), isFalse);
    expect(regular.request!.headers.containsKey('User-Agent'), isFalse);

    final unrelatedPath = _Service(200, response);
    await _client(
      unrelatedPath,
      baseUrl: 'https://opencode.ai/another-api/v1',
    ).complete([const AiMessage.user('hi')]);
    expect(
      unrelatedPath.request!.headers.containsKey('x-opencode-session'),
      isFalse,
    );

    final payg = _Service(200, response);
    await _client(
      payg,
      baseUrl: 'https://opencode.ai/inference/openai/v1',
    ).complete([const AiMessage.user('hi')]);
    expect(payg.request!.headers['x-opencode-session'], startsWith('ses_'));
  });

  test('a service message that echoes the key does not carry it out', () async {
    // 審查：相容服務的 401 會把收到的金鑰原樣寫回錯誤訊息。
    const key = 'sk-secret-key-123456';
    final service = _Service(401, {
      'error': {'message': 'Incorrect API key provided: $key'},
    });

    await expectLater(
      () =>
          _client(service, apiKey: key).complete([const AiMessage.user('hi')]),
      throwsA(
        isA<AiServiceException>()
            .having((e) => e.message, 'message', isNot(contains(key)))
            .having((e) => e.message, 'message', contains('«已遮蔽»')),
      ),
    );
  });

  test('整份錯誤與串流出錯都先遮掉網址編碼的金鑰，再截短', () async {
    const key = 'FAKE+VALUE/ONLY= A';
    for (final encoded in [
      Uri.encodeQueryComponent(key),
      Uri.encodeComponent(key).replaceAll('%2F', '%2f'),
    ]) {
      final error = {
        'error': {'message': '${'x' * 105} $encoded'},
      };
      for (final service in [
        _Service(401, error),
        _Stream([_event(error)]),
      ]) {
        await expectLater(
          _client(service, apiKey: key).complete([const AiMessage.user('hi')]),
          throwsA(
            isA<AiServiceException>()
                .having((e) => e.message, '回顯', isNot(contains('FAKE')))
                .having((e) => e.message, '已遮', contains('«已遮蔽»')),
          ),
        );
      }
    }
  });

  test('errors say what to fix, with the service message', () async {
    final service = _Service(401, {
      'error': {'message': 'Incorrect API key provided'},
    });

    expect(
      () => _client(service).complete([const AiMessage.user('hi')]),
      throwsA(
        isA<AiServiceException>().having(
          (e) => e.message,
          'message',
          '金鑰不對或沒有權限：Incorrect API key provided',
        ),
      ),
    );
  });

  group('streaming', () {
    const limits = (
      stall: Duration(milliseconds: 200),
      total: Duration(seconds: 5),
      maxOutputChars: 2000,
      repeatedSentences: 5,
    );

    test('the reply and the thinking are put together from the chunks, with '
        'the usage from the last one', () async {
      final service = _Stream([
        _delta(reasoning: '先看搜尋頁。'),
        _delta(reasoning: '規則選錯了。'),
        _delta(content: '{"action":'),
        // 一段資料切在一行的中間。
        _delta(content: '"read"}').substring(0, 10),
        _delta(content: '"read"}').substring(10),
        _event({
          'choices': <Object>[],
          'usage': {
            'prompt_tokens': 50,
            'completion_tokens': 30,
            'completion_tokens_details': {'reasoning_tokens': 12},
          },
        }),
        'data: [DONE]\n\n',
      ]);

      final reply = await _client(service)
          .complete([const AiMessage.user('hi')], limits: limits);

      expect(reply.content, '{"action":"read"}');
      expect(reply.reasoning, '先看搜尋頁。規則選錯了。');
      expect(reply.usage, (
        prompt: 50,
        cached: 0,
        completion: 30,
        reasoning: 12,
      ));
    });

    test('no data for the stall time is a stall, retried with the same '
        'conversation', () async {
      final service = _Stream([
        _delta(reasoning: '想一下。'),
        _delta(content: '{}'),
      ], hangAfter: 1);

      await expectLater(
        _client(service).complete([const AiMessage.user('hi')], limits: limits),
        throwsA(
          isA<AiStalled>().having((e) => e.retryable, 'retryable', isTrue),
        ),
      );
    });

    test('the same sentences over and over is a runaway, with the tail '
        'kept', () async {
      final service = _Stream([
        _delta(reasoning: '我要先檢查搜尋規則。'),
        for (var i = 0; i < 8; i++) _delta(reasoning: '我要先檢查搜尋規則。'),
        _delta(content: '{}'),
      ]);

      await expectLater(
        _client(service).complete([const AiMessage.user('hi')], limits: limits),
        throwsA(
          isA<AiRunaway>()
              .having((e) => e.tail, 'tail', startsWith('思考的最後一段：\n'))
              .having((e) => e.tail, 'tail', contains('檢查搜尋規則'))
              // 服務來不及回報用量：照字數估，送出的 2 字、失控時思考的
              // 60 字（第 6 句是第 5 次重複），每 token 2.5 字。
              .having((e) => e.usage?.prompt, 'prompt', 1)
              .having((e) => e.usage?.reasoning, 'reasoning', 24),
        ),
      );
    });

    test('服務在回覆裡回顯金鑰，失控時保留的尾段不會切出半段', () async {
      const key = 'FAKE+VALUE/ONLY=';
      final service = _Stream([
        _delta(content: '${'x' * 1000}${Uri.encodeComponent(key)}${'y' * 990}'),
      ]);
      await expectLater(
        _client(
          service,
          apiKey: key,
        ).complete([const AiMessage.user('hi')], limits: limits),
        throwsA(
          isA<AiRunaway>()
              .having((e) => e.tail, '尾段', isNot(contains('ONLY')))
              .having((e) => e.tail, '已遮', contains('«已遮蔽»')),
        ),
      );
    });

    test('quoting the same line now and then is not a runaway', () async {
      final service = _Stream([
        for (var i = 0; i < 8; i++) ...[
          _delta(reasoning: '規則是 class.txt@text。'),
          _delta(reasoning: '第 $i 次試的是新的寫法。'),
        ],
        _delta(content: '{"action":"read"}'),
        'data: [DONE]\n\n',
      ]);

      final reply = await _client(service)
          .complete([const AiMessage.user('hi')], limits: limits);
      expect(reply.content, '{"action":"read"}');
    });

    test(
      'hitting the output limit, ours or the service\'s, is a runaway',
      () async {
        await expectLater(
          _client(_Stream([_delta(content: 'x' * 2500)]))
              .complete([const AiMessage.user('hi')], limits: limits),
          throwsA(isA<AiRunaway>()),
        );
        await expectLater(
          _client(_Stream([_delta(content: '{"a":', finish: 'length')]))
              .complete([const AiMessage.user('hi')], limits: limits),
          throwsA(isA<AiRunaway>()),
        );
      },
    );

    test('報錯的同一段也先讀用量，整份與非成功回覆都保留實報', () async {
      const problem = {
        'error': {'message': '測試忙碌', 'code': 'server_error'},
        'usage': {
          'prompt_tokens': 37,
          'prompt_tokens_details': {'cached_tokens': 8},
          'completion_tokens': 2,
          'completion_tokens_details': {'reasoning_tokens': 1},
        },
      };
      for (final service in [
        _Stream([_delta(content: '先查'), _event(problem)]),
        _Service(200, problem),
        _Service(503, problem),
      ]) {
        await expectLater(
          _client(service).complete([const AiMessage.user('hi')]),
          throwsA(
            isA<AiServiceException>().having((e) => e.usage, '實報', (
              prompt: 37,
              cached: 8,
              completion: 2,
              reasoning: 1,
            )),
          ),
        );
      }
    });

    test('the usage a service reported before an error is kept', () async {
      await expectLater(
        _client(
          _Stream([
            _event({
              'choices': <Object>[],
              'usage': {'prompt_tokens': 50, 'completion_tokens': 3},
            }),
            _event({
              'error': {'message': 'busy'},
            }),
          ]),
        ).complete([const AiMessage.user('hi')], limits: limits),
        throwsA(
          isA<AiServiceException>().having((e) => e.usage, 'usage', (
            prompt: 50,
            cached: 0,
            completion: 3,
            reasoning: 0,
          )),
        ),
      );
    });

    // 連線半路斷掉、服務沒說這則回完了：前半段的指令可能不完整，不執行。
    test('a stream that closes without an ending is a dropped connection, '
        'even with a complete call', () async {
      String call([String? finish]) => _event({
        'choices': [
          {
            'delta': {
              'tool_calls': [
                {
                  'index': 0,
                  'id': 'a',
                  'function': {'name': 'search', 'arguments': '{"q":"x"}'},
                },
              ],
            },
            'finish_reason': finish,
          },
        ],
      });

      for (final cut in [
        [call()],
        [_delta(content: '{"action":"read"}')],
        <String>[],
      ]) {
        await expectLater(
          _client(_Stream(cut))
              .complete([const AiMessage.user('hi')], limits: limits),
          throwsA(
            isA<AiServiceException>()
                .having((e) => e.message, 'message', 'AI 服務的連線中斷了')
                .having((e) => e.retryable, 'retryable', isTrue),
          ),
        );
      }
      // 相容服務有的只給結束原因，有的只給結尾標記。
      for (final ended in [
        [call('tool_calls')],
        [call(), 'data: [DONE]\n\n'],
        [call(), 'data: [DONE]'],
      ]) {
        final reply = await _client(_Stream(ended))
            .complete([const AiMessage.user('hi')], limits: limits);
        expect(reply.toolCalls.single.id, 'a');
      }
    });

    /// 服務回 [status]、[error] 與 `Retry-After`（[after]）時丟出來的錯。
    Future<AiServiceException> failure(
      int status, {
      Map<String, Object?> error = const {},
      String? after,
    }) async {
      try {
        await _client(
          _Service(status, {
            'error': {'message': 'x', ...error},
          }, retryAfter: after),
        ).complete([const AiMessage.user('hi')], limits: limits);
      } on AiServiceException catch (error) {
        return error;
      }
      fail('應該出錯');
    }

    test('額度用完的 429 不補送，太頻繁的才補送', () async {
      for (final error in <Map<String, Object?>>[
        {'code': 'insufficient_quota'},
        {'type': 'insufficient_quota'},
        {
          'type': 'rate_limit_error',
          'details': {'error_code': 'enforced_spend_limit_reached'},
        },
      ]) {
        final spent = await failure(429, error: error, after: '5');
        expect(spent.retryable, isFalse, reason: '$error');
        expect(spent.resendWait, isNull);
      }
      final busy = await failure(429, error: {'type': 'rate_limit_error'});
      expect(busy.resendWait, const Duration(seconds: 3));
      expect((await failure(401, after: '5')).resendWait, isNull);
      expect((await failure(400, after: '5')).resendWait, isNull);
    });

    test('等多久照服務說的；讀不懂當沒說，超過 60 秒不自動等，也說清楚', () async {
      String at(Duration from) =>
          HttpDate.format(DateTime.now().toUtc().add(from));
      const fallback = Duration(seconds: 3);
      for (final (after, wait) in [
        ('0', Duration.zero),
        ('8', const Duration(seconds: 8)),
        (' 60 ', const Duration(seconds: 60)),
        ('61', null),
        ('999999999999999999999999', null),
        ('-5', fallback),
        ('1.5', fallback),
        ('soon', fallback),
        ('', fallback),
        (at(const Duration(minutes: -5)), Duration.zero),
        (at(const Duration(minutes: 5)), null),
      ]) {
        final error = await failure(503, after: after);
        expect(error.resendWait, wait, reason: after);
        expect(error.message.contains('分鐘後再試'), wait == null, reason: after);
      }
      final soon = await failure(429, after: at(const Duration(seconds: 30)));
      expect(soon.resendWait!.inSeconds, inInclusiveRange(20, 30));
      expect((await failure(503, after: '301')).message, contains('約 6 分鐘後'));
    });

    test('串流途中報錯，一時的才補送', () async {
      for (final (Object error, retryable) in [
        ({'message': 'x', 'code': 502}, true),
        ({'message': 'x', 'code': 'server_error'}, true),
        ({'message': 'x', 'type': 'rate_limit_error'}, true),
        ({'message': 'x'}, false),
        ('x', false),
        ({'message': 'x', 'code': 'insufficient_quota'}, false),
        ({'message': 'x', 'code': 429, 'type': 'insufficient_quota'}, false),
        ({'message': 'x', 'code': 400}, false),
        ({'message': 'x', 'type': 'invalid_request_error'}, false),
      ]) {
        await expectLater(
          _client(
            _Stream([
              _delta(content: '一半'),
              _event({'error': error}),
            ]),
          ).complete([const AiMessage.user('hi')], limits: limits),
          throwsA(
            isA<AiServiceException>().having(
              (e) => e.resendWait != null,
              '補送',
              retryable,
            ),
          ),
          reason: '$error',
        );
      }
    });

    const tool = {
      'index': 0,
      'id': 'a',
      'function': {'name': 'submit', 'arguments': '{}'},
    };
    final call = _event({
      'choices': [
        {
          'delta': {
            'tool_calls': [tool],
          },
        },
      ],
    });
    final usage = _event({
      'choices': <Object>[],
      'usage': {'prompt_tokens': 37, 'completion_tokens': 2},
    });
    const done = 'data: [DONE]\n\n';
    final limited = _delta(content: '暫時的回覆', finish: 'length');
    final reported = _event({
      'choices': <Object>[],
      'usage': {
        'prompt_tokens': 3072,
        'prompt_tokens_details': {'cached_tokens': 1500},
        'completion_tokens': 128,
      },
    });
    for (final (name, service) in [
      ('同批', _Stream(['$limited$reported$done'])),
      ('分批', _Stream([limited, reported, done])),
      ('結尾斷線', _Stream([limited, reported], disconnect: _Disconnect.dio)),
      ('結尾卡住', _Stream([limited, reported, done], hangAfter: 2)),
      (
        '後面又送工具和正常結束原因',
        _Stream([usage, limited, call, _delta(finish: 'stop'), reported, done]),
      ),
    ]) {
      test('服務回報輸出上限仍以最後實報記一次（$name）', () async {
        await expectLater(
          _client(service)
              .complete([const AiMessage.user('合成測試')], limits: limits),
          throwsA(
            isA<AiRunaway>()
                .having((e) => e.message, '原因', contains('服務的單次輸出上限'))
                .having((e) => e.tail, '尾段', '回覆的最後一段：\n暫時的回覆')
                .having((e) => e.estimated, '估算', isFalse)
                .having((e) => e.usage, '用量', (
                  prompt: 3072,
                  cached: 1500,
                  completion: 128,
                  reasoning: 0,
                )),
          ),
        );
      });
    }

    test('上限後斷線且沒有實報，只估算上限前的內容', () async {
      await expectLater(
        _client(_Stream([limited, call], disconnect: _Disconnect.dio))
            .complete([const AiMessage.user('合成測試')], limits: limits),
        throwsA(
          isA<AiRunaway>().having((e) => e.estimated, '估算', isTrue).having(
            (e) => e.usage,
            '用量',
            (prompt: 2, cached: 0, completion: 2, reasoning: 0),
          ),
        ),
      );
    });

    test('本機先攔下過長回覆，不等服務後面的用量', () async {
      final long = _delta(content: 'x' * 2500, finish: 'length');
      await expectLater(
        _client(_Stream([long, reported, done]))
            .complete([const AiMessage.user('hi')], limits: limits),
        throwsA(
          isA<AiRunaway>()
              .having((e) => e.message, '原因', contains('超過 2000 字'))
              .having((e) => e.estimated, '估算', isTrue)
              .having((e) => e.usage?.completion, '輸出', 1000),
        ),
      );
    });

    for (final (name, bad) in [
      ('壞掉的第二段', 'data: {"choices":[{"delta":{"tool_calls":\n\n'),
      (
        '錯誤的工具片段',
        _event({
          'choices': [
            {
              'delta': {
                'tool_calls': [null],
              },
            },
          ],
        }),
      ),
      ('被過濾', _delta(finish: 'content_filter')),
      ('空白結束原因', _delta(finish: '')),
      ('不明結束原因', _delta(finish: 'error')),
      ('正常結束後又送工具', _delta(finish: 'tool_calls') + call),
    ]) {
      test('$name，即使有結尾標記也不執行前面的工具或補送', () async {
        await expectLater(
          _client(_Stream([call, bad, usage, done]))
              .complete([const AiMessage.user('hi')]),
          throwsA(
            isA<AiServiceException>()
                .having((e) => e.retryable, '可重試', isFalse)
                .having((e) => e.usage?.prompt, '用量', 37),
          ),
        );
      });
    }

    test('等結束原因後面的用量，正式結束後斷線仍交回唯一的完整指令', () async {
      final response = [call, _delta(finish: 'tool_calls'), usage];
      for (final service in [
        _Stream(response),
        _Stream([...response, done], disconnect: _Disconnect.dio),
        _Stream(response, disconnect: _Disconnect.system),
      ]) {
        final reply = await _client(service)
            .complete([const AiMessage.user('hi')]);
        expect(reply.toolCalls.single.id, 'a');
        expect(reply.usage?.prompt, 37);
      }
    });

    test('系統斷線不蓋掉服務先前的額度錯誤和用量', () async {
      final error = _event({
        'error': {
          'code': 'insufficient_quota',
          'type': 'rate_limit_error',
          'message': '測試額度用完',
        },
      });
      await expectLater(
        _client(_Stream([call, error, usage], disconnect: _Disconnect.system))
            .complete([const AiMessage.user('hi')]),
        throwsA(
          isA<AiServiceException>()
              .having((e) => e.message, '服務錯誤', contains('測試額度用完'))
              .having((e) => e.retryable, '可重試', isFalse)
              .having((e) => e.usage?.prompt, '實報', 37),
        ),
      );
    });

    for (final (status, finish, reason, retryable) in [
      (200, 'tool_calls', 'AI 服務的連線中斷了', true),
      (200, 'length', 'AI 回覆碰到服務的單次輸出上限', true),
      (200, 'content_filter', 'AI 服務擋下了這次回覆', false),
      (401, null, '金鑰不對或沒有權限', false),
      (429, null, '請求太頻繁或額度用完', false),
    ]) {
      test('整份回覆尾端系統斷線，保留實報和停下原因，不交出工具（${finish ?? status}）', () async {
        final body = jsonEncode({
          if (finish != null)
            'choices': [
              {
                'message': {
                  'tool_calls': [tool],
                },
                'finish_reason': finish,
              },
            ]
          else
            'error': {
              'code': status == 401 ? 'invalid_api_key' : 'insufficient_quota',
            },
          'usage': {'prompt_tokens': 37, 'completion_tokens': 2},
        });
        final service = _Stream(
          [body],
          status: status,
          contentType: Headers.jsonContentType,
          disconnect: _Disconnect.system,
        );
        await expectLater(
          _client(service).complete([const AiMessage.user('hi')]),
          throwsA(
            isA<AiServiceException>()
                .having((e) => e.message, '停下原因', reason)
                .having((e) => e is AiRunaway, '超過上限', finish == 'length')
                .having((e) => e.retryable, '可重試', retryable)
                .having((e) => e.estimated, '估算', isFalse)
                .having((e) => e.usage, '實報', (
                  prompt: 37,
                  cached: 0,
                  completion: 2,
                  reasoning: 0,
                )),
          ),
        );
      });
    }

    test('只有錯誤文字或未知種類不當成忙碌，額度與憑證錯誤也不重試', () async {
      for (final (failure, retryable) in [
        ({'message': 'Invalid API key for this account'}, false),
        ({'type': 'unknown_error', 'message': 'busy'}, false),
        ({'code': 'invalid_api_key'}, false),
        ({'code': 'insufficient_quota', 'type': 'rate_limit_error'}, false),
        ({'code': 'server_error'}, true),
        ({'code': 503}, true),
      ]) {
        final error = _event({'error': failure});
        await expectLater(
          _client(_Stream([call, error, done], disconnect: _Disconnect.dio))
              .complete([const AiMessage.user('hi')]),
          throwsA(
            isA<AiServiceException>().having(
              (e) => e.retryable,
              '可重試',
              retryable,
            ),
          ),
          reason: '$failure',
        );
      }
    });

    test('busy and server errors can be retried; a wrong key cannot', () async {
      for (final (status, retryable) in [
        (429, true),
        (503, true),
        (401, false),
      ]) {
        await expectLater(
          _client(
            _Service(status, {
              'error': {'message': 'x'},
            }),
          ).complete([const AiMessage.user('hi')], limits: limits),
          throwsA(
            isA<AiServiceException>().having(
              (e) => e.retryable,
              'retryable',
              retryable,
            ),
          ),
          reason: '$status',
        );
      }
    });
  });

  test(
    'the model menu lists what the service lists, asking with the key',
    () async {
      final service = _Service(200, {
        'data': [
          {'id': 'deepseek-v4.1-flash'},
          {'id': 'other-model'},
          {'object': 'model'},
        ],
      });
      final models = await _client(
        service,
        baseUrl: 'https://ai.example/v1/chat/completions',
      ).listModels();
      expect(models, ['deepseek-v4.1-flash', 'other-model']);
      expect(service.request!.uri.toString(), 'https://ai.example/v1/models');
      expect(service.request!.headers['Authorization'], 'Bearer sk-1');
    },
  );

  test('a service without a model list says so', () async {
    await expectLater(
      _client(_Service(404, {'error': 'no'})).listModels(),
      throwsA(
        isA<AiServiceException>().having(
          (e) => e.message,
          'message',
          '服務回了 404',
        ),
      ),
    );
    await expectLater(
      _client(_Service(200, {'models': []})).listModels(),
      throwsA(isA<AiServiceException>()),
    );
  });

  group('each service\'s format', () {
    Map<String, Object?> piece(Map<String, Object?> delta) => {
      'choices': [
        {'delta': delta},
      ],
    };

    test(
      'a tool without parameters is sent without a parameter schema',
      () async {
        final service = _Service(200, _okChat('ok'));
        await _client(service).complete(
          [const AiMessage.user('hi')],
          tools: [(name: 'shelf', description: '書架', parameters: const {})],
        );
        final data = service.request!.data as Map<String, dynamic>;
        expect((data['tools'] as List).single, {
          'type': 'function',
          'function': {'name': 'shelf', 'description': '書架'},
        });
      },
    );

    test('once any reply carried thinking, every reply sends the thinking '
        'field (DeepSeek wants it on each)', () async {
      final service = _Service(200, _okChat('ok'));
      await _client(service).complete([
        const AiMessage.user('hi'),
        const AiMessage.assistant('a', reasoning: '想'),
        const AiMessage.user('again'),
        const AiMessage.assistant('b'),
        const AiMessage.user('more'),
      ]);
      final sent = (service.request!.data as Map)['messages'] as List;
      expect((sent[1] as Map)['reasoning_content'], '想');
      expect((sent[3] as Map)['reasoning_content'], '');
      expect((sent[0] as Map).containsKey('reasoning_content'), isFalse);

      final plain = _Service(200, _okChat('ok'));
      await _client(plain).complete([
        const AiMessage.user('hi'),
        const AiMessage.assistant('a'),
        const AiMessage.user('again'),
      ]);
      final plainSent = (plain.request!.data as Map)['messages'] as List;
      expect((plainSent[1] as Map).containsKey('reasoning_content'), isFalse);
    });

    test('Gemini: calls in separate chunks without an index stay apart, and '
        'the thought signature goes back on its call', () async {
      const signature = {
        'google': {'thought_signature': 'sig-1'},
      };
      final service = _Stream([
        _event(
          piece({
            'tool_calls': [
              {
                'id': 'g1',
                'type': 'function',
                'function': {'name': 'search', 'arguments': '{"keyword":"a"}'},
                'extra_content': signature,
              },
            ],
          }),
        ),
        _event(
          piece({
            'tool_calls': [
              {
                'id': 'g2',
                'type': 'function',
                'function': {'name': 'search', 'arguments': '{"keyword":"b"}'},
              },
            ],
          }),
        ),
        'data: [DONE]\n\n',
      ]);

      final reply = await _client(service)
          .complete([const AiMessage.user('hi')]);

      expect(reply.toolCalls, [
        const AiToolCall(
          id: 'g1',
          name: 'search',
          arguments: '{"keyword":"a"}',
          extra: {'extra_content': signature},
        ),
        const AiToolCall(
          id: 'g2',
          name: 'search',
          arguments: '{"keyword":"b"}',
        ),
      ]);

      final next = _Service(200, _okChat('ok'));
      await _client(next).complete([
        const AiMessage.user('hi'),
        AiMessage.reply(reply),
        const AiMessage.tool('g1', '1'),
        const AiMessage.tool('g2', '2'),
      ]);
      final calls =
          (((next.request!.data as Map)['messages'] as List)[1]
                  as Map)['tool_calls']
              as List;
      expect(calls.first, {
        'extra_content': signature,
        'id': 'g1',
        'type': 'function',
        'function': {'name': 'search', 'arguments': '{"keyword":"a"}'},
      });
      expect((calls.last as Map).containsKey('extra_content'), isFalse);
    });

    test('calls without an index or an id are told apart by their name; a '
        'missing id is filled in', () async {
      final service = _Stream([
        _event(
          piece({
            'tool_calls': [
              {
                'id': '',
                'function': {'name': 'read', 'arguments': '{"page"'},
              },
            ],
          }),
        ),
        _event(
          piece({
            'tool_calls': [
              {
                'function': {'arguments': ':1}'},
              },
            ],
          }),
        ),
        _event(
          piece({
            'tool_calls': [
              {
                'function': {'name': 'read', 'arguments': '{"page":2}'},
              },
            ],
          }),
        ),
        'data: [DONE]\n\n',
      ]);

      final reply = await _client(service)
          .complete([const AiMessage.user('hi')]);

      expect(
        [for (final c in reply.toolCalls) c.arguments],
        ['{"page":1}', '{"page":2}'],
      );
      expect([for (final c in reply.toolCalls) c.id], everyElement(isNotEmpty));
      expect(reply.toolCalls.first.id, isNot(reply.toolCalls.last.id));
    });

    test('a service that repeats the id and name on every chunk does not '
        'double them', () async {
      final service = _Stream([
        for (final part in ['{"url":', '"/"}'])
          _event(
            piece({
              'tool_calls': [
                {
                  'index': 0,
                  'id': 'call_1',
                  'function': {'name': 'fetch', 'arguments': part},
                },
              ],
            }),
          ),
        'data: [DONE]\n\n',
      ]);

      final reply = await _client(service)
          .complete([const AiMessage.user('hi')]);

      expect(reply.toolCalls, [
        const AiToolCall(id: 'call_1', name: 'fetch', arguments: '{"url":"/"}'),
      ]);
    });

    test(
      'two calls both marked index 0 with different ids stay apart',
      () async {
        final service = _Stream([
          for (final (id, page) in [('c1', 1), ('c2', 2)])
            _event(
              piece({
                'tool_calls': [
                  {
                    'index': 0,
                    'id': id,
                    'function': {'name': 'read', 'arguments': '{"page":$page}'},
                  },
                ],
              }),
            ),
          'data: [DONE]\n\n',
        ]);

        final reply = await _client(service)
            .complete([const AiMessage.user('hi')]);

        expect(reply.toolCalls, [
          const AiToolCall(id: 'c1', name: 'read', arguments: '{"page":1}'),
          const AiToolCall(id: 'c2', name: 'read', arguments: '{"page":2}'),
        ]);
      },
    );

    test('OpenRouter: reasoning details are put together like its SDK does '
        'and go back on the reply', () async {
      final service = _Stream([
        _event(
          piece({
            'reasoning': '先',
            'reasoning_details': [
              {
                'type': 'reasoning.text',
                'text': '先',
                'format': 'anthropic-claude-v1',
                'index': 0,
              },
            ],
          }),
        ),
        _event(
          piece({
            'reasoning': '看',
            'reasoning_details': [
              {'type': 'reasoning.text', 'text': '看', 'signature': 'sig'},
            ],
          }),
        ),
        _event(
          piece({
            'reasoning_details': [
              {'type': 'reasoning.encrypted', 'data': 'enc', 'id': 'r1'},
            ],
          }),
        ),
        _event(piece({'content': 'ok'})),
        'data: [DONE]\n\n',
      ]);

      final reply = await _client(service)
          .complete([const AiMessage.user('hi')]);

      expect(reply.reasoning, '先看');
      expect(reply.reasoningDetails, [
        {
          'type': 'reasoning.text',
          'text': '先看',
          'format': 'anthropic-claude-v1',
          'index': 0,
          'signature': 'sig',
        },
        {'type': 'reasoning.encrypted', 'data': 'enc', 'id': 'r1'},
      ]);

      final next = _Service(200, _okChat('ok'));
      await _client(next).complete([
        const AiMessage.user('hi'),
        AiMessage.reply(reply),
        const AiMessage.user('again'),
      ]);
      final sent = ((next.request!.data as Map)['messages'] as List)[1] as Map;
      expect(sent['reasoning_details'], reply.reasoningDetails);
      expect(sent['reasoning_content'], '先看');
    });

    test('OpenRouter: unsigned Anthropic and Gemini thinking text is not sent '
        'back', () {
      const message = AiMessage(
        'assistant',
        'ok',
        reasoningDetails: [
          {'type': 'reasoning.text', 'text': 'x', 'format': 'google-gemini-v1'},
          {'type': 'reasoning.text', 'text': 'y', 'format': 'unknown'},
        ],
      );
      expect(message.toJson()['reasoning_details'], [
        {'type': 'reasoning.text', 'text': 'y', 'format': 'unknown'},
      ]);
    });
  });

  group('OpenAI responses', () {
    const base = 'https://api.openai.com/v1';

    test('only OpenAI itself goes to responses', () {
      expect(AiChatClient.endpoint(base), '$base/responses');
      expect(
        AiChatClient.endpoint('$base/chat/completions'),
        '$base/responses',
      );
      expect(
        AiChatClient.endpoint('https://openrouter.ai/api/v1'),
        'https://openrouter.ai/api/v1/chat/completions',
      );
    });

    String event(Map<String, Object?> data) =>
        'event: ${data['type']}\ndata: ${jsonEncode(data)}\n\n';

    const reasoningItem = {
      'type': 'reasoning',
      'id': 'rs_1',
      'summary': <Object?>[],
      'encrypted_content': 'enc',
    };
    const callItem = {
      'type': 'function_call',
      'id': 'fc_1',
      'call_id': 'call_1',
      'name': 'fetch',
      'arguments': '{"url":"/"}',
      'status': 'completed',
    };

    test('a streamed reply: text, the call, the items to send back and the '
        'usage', () async {
      final service = _Stream([
        event({'type': 'response.created', 'response': <String, Object?>{}}),
        event({
          'type': 'response.output_item.done',
          'output_index': 0,
          'item': reasoningItem,
        }),
        event({
          'type': 'response.output_text.delta',
          'output_index': 1,
          'delta': '先看首頁',
        }),
        event({
          'type': 'response.output_item.added',
          'output_index': 2,
          'item': {...callItem, 'arguments': ''},
        }),
        event({
          'type': 'response.function_call_arguments.delta',
          'output_index': 2,
          'delta': '{"url":',
        }),
        event({
          'type': 'response.function_call_arguments.delta',
          'output_index': 2,
          'delta': '"/"}',
        }),
        event({
          'type': 'response.output_item.done',
          'output_index': 2,
          'item': callItem,
        }),
        event({
          'type': 'response.completed',
          'response': {
            'usage': {
              'input_tokens': 100,
              'input_tokens_details': {'cached_tokens': 40},
              'output_tokens': 30,
              'output_tokens_details': {'reasoning_tokens': 10},
            },
          },
        }),
      ]);

      final reply = await _client(
        service,
        baseUrl: base,
      ).complete([const AiMessage.user('hi')]);

      expect(reply.content, '先看首頁');
      expect(reply.toolCalls, [
        const AiToolCall(id: 'call_1', name: 'fetch', arguments: '{"url":"/"}'),
      ]);
      expect(reply.responseItems, [reasoningItem, callItem]);
      expect(reply.usage, (
        prompt: 100,
        cached: 40,
        completion: 30,
        reasoning: 10,
      ));
    });

    test('the request: stateless, tools without strict mode, the items sent '
        'back in order and the tool results', () async {
      final service = _Service(200, {
        'output': [
          {
            'type': 'message',
            'role': 'assistant',
            'content': [
              {'type': 'output_text', 'text': 'ok'},
            ],
          },
        ],
        'usage': {'input_tokens': 5, 'output_tokens': 1},
      });

      final reply = await _client(service, baseUrl: base, effort: 'low')
          .complete(
            [
              const AiMessage.system('規則'),
              const AiMessage.user('書源'),
              const AiMessage(
                'assistant',
                '',
                toolCalls: [
                  AiToolCall(
                    id: 'call_1',
                    name: 'fetch',
                    arguments: '{"url":"/"}',
                  ),
                ],
                responseItems: [reasoningItem, callItem],
              ),
              const AiMessage.tool('call_1', '頁 1'),
              // 沒有原本項目的（換服務前存下的）照話與呼叫組出來。
              const AiMessage.assistant(
                '再看',
                toolCalls: [
                  AiToolCall(id: 'call_2', name: 'read', arguments: '{}'),
                ],
              ),
              const AiMessage.tool('call_2', '頁 2'),
            ],
            tools: [
              (
                name: 'fetch',
                description: '看網頁',
                parameters: const {
                  'type': 'object',
                  'properties': {
                    'url': {'type': 'string'},
                  },
                },
              ),
              (name: 'shelf', description: '書架', parameters: const {}),
            ],
          );

      expect(reply.content, 'ok');
      expect(reply.usage?.prompt, 5);
      expect(service.request!.uri.toString(), '$base/responses');
      final data = service.request!.data as Map<String, dynamic>;
      expect(data['store'], isFalse);
      expect(data['include'], ['reasoning.encrypted_content']);
      expect(data['reasoning'], {'effort': 'low'});
      expect(data.containsKey('tool_choice'), isFalse);
      expect(data.containsKey('messages'), isFalse);
      expect(data['tools'], [
        {
          'type': 'function',
          'name': 'fetch',
          'description': '看網頁',
          'parameters': {
            'type': 'object',
            'properties': {
              'url': {'type': 'string'},
            },
          },
          'strict': false,
        },
        {
          'type': 'function',
          'name': 'shelf',
          'description': '書架',
          'parameters': {'type': 'object', 'properties': <String, Object?>{}},
          'strict': false,
        },
      ]);
      expect(data['input'], [
        {'role': 'system', 'content': '規則'},
        {'role': 'user', 'content': '書源'},
        reasoningItem,
        callItem,
        {'type': 'function_call_output', 'call_id': 'call_1', 'output': '頁 1'},
        {'role': 'assistant', 'content': '再看'},
        {
          'type': 'function_call',
          'call_id': 'call_2',
          'name': 'read',
          'arguments': '{}',
        },
        {'type': 'function_call_output', 'call_id': 'call_2', 'output': '頁 2'},
      ]);
    });

    test('a stream that ends before the response is done is a broken '
        'connection, not a call to run', () async {
      await expectLater(
        _client(
          _Stream([
            event({
              'type': 'response.output_item.added',
              'output_index': 0,
              'item': {...callItem, 'arguments': ''},
            }),
            event({
              'type': 'response.function_call_arguments.delta',
              'output_index': 0,
              'delta': '{"url":"/"}',
            }),
          ]),
          baseUrl: base,
        ).complete([const AiMessage.user('hi')]),
        throwsA(
          isA<AiServiceException>()
              .having((e) => e.retryable, 'retryable', isTrue)
              .having((e) => e.message, 'message', contains('中斷')),
        ),
      );
    });

    test('失敗、中斷或只收到工具開頭，不能把先前的呼叫當成完成', () async {
      for (final end in [
        'response.failed',
        'response.incomplete',
        'response.completed',
      ]) {
        final service = _Stream([
          event({
            'type': 'response.output_item.added',
            'output_index': 0,
            'item': callItem,
          }),
          event({
            'type': end,
            'response': {
              if (end != 'response.completed') 'output': [callItem],
            },
          }),
        ]);
        await expectLater(
          _client(
            service,
            baseUrl: base,
          ).complete([const AiMessage.user('hi')]),
          throwsA(
            isA<AiServiceException>().having(
              (e) => e.retryable,
              '可重試',
              isFalse,
            ),
          ),
          reason: end,
        );
      }
    });

    test('已收到拒答片段，最後列出完整工具也不執行', () async {
      for (final type in ['response.refusal.delta', 'response.refusal.done']) {
        final service = _Stream([
          event({'type': type, 'delta': '拒答', 'refusal': '拒答'}),
          event({
            'type': 'response.completed',
            'response': {
              'output': [callItem],
            },
          }),
        ]);
        await expectLater(
          _client(
            service,
            baseUrl: base,
          ).complete([const AiMessage.user('hi')]),
          throwsA(
            isA<AiServiceException>().having(
              (e) => e.retryable,
              '可重試',
              isFalse,
            ),
          ),
          reason: type,
        );
      }
    });

    test('錯誤事件本身的用量也要留下', () async {
      await expectLater(
        _client(
          _Stream([
            event({
              'type': 'error',
              'code': 'server_error',
              'message': 'busy',
              'usage': {'input_tokens': 37, 'output_tokens': 2},
            }),
          ]),
          baseUrl: base,
        ).complete([const AiMessage.user('hi')]),
        throwsA(
          isA<AiServiceException>().having((e) => e.usage, '實報', (
            prompt: 37,
            cached: 0,
            completion: 2,
            reasoning: 0,
          )),
        ),
      );
    });

    test('the output the done response carries is the one kept', () async {
      final reply = await _client(
        _Stream([
          event({
            'type': 'response.output_item.added',
            'output_index': 0,
            'item': {...callItem, 'arguments': ''},
          }),
          event({
            'type': 'response.completed',
            'response': {
              'output': [reasoningItem, callItem],
            },
          }),
        ]),
        baseUrl: base,
      ).complete([const AiMessage.user('hi')]);

      expect(reply.responseItems, [reasoningItem, callItem]);
      expect(reply.toolCalls, [
        const AiToolCall(id: 'call_1', name: 'fetch', arguments: '{"url":"/"}'),
      ]);
    });

    test('服務回報輸出上限時工具被截斷，仍以原本的上限原因和實報收尾', () async {
      final service = _Stream([
        event({
          'type': 'response.incomplete',
          'response': {
            'incomplete_details': {'reason': 'max_output_tokens'},
            'output': [
              {...callItem, 'status': 'incomplete', 'arguments': '{"s":'},
            ],
            'usage': {'input_tokens': 97, 'output_tokens': 42},
          },
        }),
      ]);
      await expectLater(
        _client(service, baseUrl: base).complete([const AiMessage.user('hi')]),
        throwsA(
          isA<AiRunaway>()
              .having((e) => e.estimated, '估算', isFalse)
              .having((e) => e.usage?.completion, '輸出', 42),
        ),
      );
    });

    test('running out of output is a runaway; a failed response is an '
        'error', () async {
      await expectLater(
        _client(
          _Stream([
            event({
              'type': 'response.output_text.delta',
              'output_index': 0,
              'delta': '{"a":',
            }),
            event({
              'type': 'response.incomplete',
              'response': {
                'incomplete_details': {'reason': 'max_output_tokens'},
              },
            }),
          ]),
          baseUrl: base,
        ).complete([const AiMessage.user('hi')]),
        throwsA(isA<AiRunaway>()),
      );
      await expectLater(
        _client(
          _Stream([
            event({
              'type': 'response.failed',
              'response': {
                'error': {'message': 'server_error'},
              },
            }),
          ]),
          baseUrl: base,
        ).complete([const AiMessage.user('hi')]),
        throwsA(
          isA<AiServiceException>().having(
            (e) => e.message,
            'message',
            contains('server_error'),
          ),
        ),
      );
    });
  });

  group('Claude messages', () {
    const base = 'https://api.anthropic.com/v1';
    const claudeKey = 'claude-test-key';

    AiChatClient claude(
      HttpClientAdapter adapter, {
      String model = 'claude-haiku-5-5',
      String effort = '',
    }) => _client(
      adapter,
      baseUrl: base,
      apiKey: claudeKey,
      model: model,
      effort: effort,
    );

    String event(Map<String, Object?> data) =>
        'event: ${data['type']}\ndata: ${jsonEncode(data)}\n\n';

    const thinkingBlock = {
      'type': 'thinking',
      'thinking': '先看首頁',
      'signature': 'sig-12',
    };
    const toolBlock = {
      'type': 'tool_use',
      'id': 'toolu_1',
      'name': 'fetch',
      'input': {'url': '/'},
    };

    List<String> streamed({String stop = 'tool_use', bool end = true}) => [
      event({
        'type': 'message_start',
        'message': {
          'usage': {
            'input_tokens': 10,
            'cache_read_input_tokens': 80,
            'cache_creation_input_tokens': 5,
            'output_tokens': 1,
          },
        },
      }),
      event({
        'type': 'content_block_start',
        'index': 0,
        'content_block': {'type': 'thinking', 'thinking': '', 'signature': ''},
      }),
      event({
        'type': 'content_block_delta',
        'index': 0,
        'delta': {'type': 'thinking_delta', 'thinking': '先看'},
      }),
      event({'type': 'ping'}),
      event({
        'type': 'content_block_delta',
        'index': 0,
        'delta': {'type': 'thinking_delta', 'thinking': '首頁'},
      }),
      event({
        'type': 'content_block_delta',
        'index': 0,
        'delta': {'type': 'signature_delta', 'signature': 'sig-'},
      }),
      event({
        'type': 'content_block_delta',
        'index': 0,
        'delta': {'type': 'signature_delta', 'signature': '12'},
      }),
      event({'type': 'content_block_stop', 'index': 0}),
      event({
        'type': 'content_block_start',
        'index': 1,
        'content_block': {'type': 'text', 'text': ''},
      }),
      event({
        'type': 'content_block_delta',
        'index': 1,
        'delta': {'type': 'text_delta', 'text': '看一下'},
      }),
      event({'type': 'content_block_stop', 'index': 1}),
      event({
        'type': 'content_block_start',
        'index': 2,
        'content_block': {
          'type': 'tool_use',
          'id': 'toolu_1',
          'name': 'fetch',
          'input': <String, Object?>{},
        },
      }),
      event({
        'type': 'content_block_delta',
        'index': 2,
        'delta': {'type': 'input_json_delta', 'partial_json': '{"url":'},
      }),
      event({
        'type': 'content_block_delta',
        'index': 2,
        'delta': {'type': 'input_json_delta', 'partial_json': '"/"}'},
      }),
      event({'type': 'content_block_stop', 'index': 2}),
      event({
        'type': 'message_delta',
        'delta': {'stop_reason': stop},
        'usage': {'output_tokens': 42},
      }),
      if (end) event({'type': 'message_stop'}),
    ];

    test('only Anthropic itself goes to messages', () {
      expect(AiChatClient.wireOf(base), AiWire.messages);
      expect(AiChatClient.endpoint(base), '$base/messages');
      expect(AiChatClient.endpoint('$base/messages/'), '$base/messages');
      expect(AiChatClient.wireOf('https://openrouter.ai/api/v1'), AiWire.chat);
    });

    test('a streamed reply: thinking with its signature, text, the call, the '
        'blocks to send back and the usage', () async {
      final service = _Stream(streamed());

      final reply = await claude(service)
          .complete([const AiMessage.user('hi')]);

      expect(reply.reasoning, '先看首頁');
      expect(reply.content, '看一下');
      expect(reply.toolCalls, [
        const AiToolCall(
          id: 'toolu_1',
          name: 'fetch',
          arguments: '{"url":"/"}',
        ),
      ]);
      expect(reply.responseItems, [
        thinkingBlock,
        {'type': 'text', 'text': '看一下'},
        toolBlock,
      ]);
      expect(reply.usage, (
        prompt: 95,
        cached: 80,
        completion: 42,
        reasoning: 0,
      ));
      final headers = service.request!.headers;
      expect(service.request!.uri.toString(), '$base/messages');
      expect(headers['x-api-key'], claudeKey);
      expect(headers['anthropic-version'], AiChatClient.anthropicVersion);
      expect(headers.containsKey('Authorization'), isFalse);
      expect(headers.containsKey('anthropic-beta'), isFalse);
    });

    test('the request: system on top, the blocks sent back as they came, tool '
        'results first in the next user turn, no thinking from other '
        'services', () async {
      final service = _Service(200, {
        'content': [
          {'type': 'text', 'text': 'ok'},
        ],
        'stop_reason': 'end_turn',
        'usage': {'input_tokens': 5, 'output_tokens': 1},
      });

      final reply = await claude(service, effort: 'low').complete(
        [
          const AiMessage.system('規則'),
          const AiMessage.user('書源'),
          const AiMessage(
            'assistant',
            '',
            toolCalls: [
              AiToolCall(
                id: 'toolu_1',
                name: 'fetch',
                arguments: '{"url":"/"}',
              ),
            ],
            reasoning: '先看首頁',
            responseItems: [thinkingBlock, toolBlock],
          ),
          const AiMessage.tool('toolu_1', '頁 1'),
          // 換服務前存下的：照話與呼叫組出來，別家的思考不送。
          const AiMessage.assistant(
            '再看',
            reasoning: '別家的思考',
            toolCalls: [AiToolCall(id: 'call_2', name: 'list', arguments: '')],
          ),
          const AiMessage.tool('call_2', ''),
          const AiMessage.user('剩 3 輪'),
        ],
        tools: [(name: 'list', description: '列出', parameters: const {})],
      );

      expect(reply.content, 'ok');
      final body = service.request!.data as Map<String, Object?>;
      expect(body['model'], 'claude-haiku-5-5');
      expect(body['system'], [
        {
          'type': 'text',
          'text': '規則',
          'cache_control': {'type': 'ephemeral'},
        },
      ]);
      expect(body['max_tokens'], AiChatClient.anthropicMaxTokens);
      expect(body['thinking'], {'type': 'adaptive', 'display': 'summarized'});
      expect(body['output_config'], {'effort': 'low'});
      expect(body['cache_control'], {'type': 'ephemeral'});
      expect(body.containsKey('temperature'), isFalse);
      expect(body.containsKey('fallbacks'), isFalse);
      expect(body['tools'], [
        {
          'name': 'list',
          'description': '列出',
          'input_schema': {'type': 'object', 'properties': <String, Object?>{}},
        },
      ]);
      expect(body['messages'], [
        {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': '書源'},
          ],
        },
        {
          'role': 'assistant',
          'content': [thinkingBlock, toolBlock],
        },
        {
          'role': 'user',
          'content': [
            {'type': 'tool_result', 'tool_use_id': 'toolu_1', 'content': '頁 1'},
          ],
        },
        {
          'role': 'assistant',
          'content': [
            {'type': 'text', 'text': '再看'},
            {
              'type': 'tool_use',
              'id': 'call_2',
              'name': 'list',
              'input': <String, Object?>{},
            },
          ],
        },
        {
          'role': 'user',
          'content': [
            {'type': 'tool_result', 'tool_use_id': 'call_2'},
            {'type': 'text', 'text': '剩 3 輪'},
          ],
        },
      ]);
    });

    test('only the models that take the server-side fallback ask for '
        'it', () async {
      for (final (model, takes) in [
        ('claude-fable-5', true),
        ('claude-fable-5-1', true),
        ('claude-fable-5-2', true),
        ('claude-mythos-5-1', true),
        ('claude-mythos-5-2', true),
        ('claude-opus-5', true),
        ('claude-opus-5-5', true),
        ('claude-opus-5-6', true),
        ('claude-sonnet-5-5', true),
        ('claude-sonnet-5-6', true),
        ('claude-haiku-5-5', false),
      ]) {
        final service = _Service(200, {
          'content': [
            {'type': 'text', 'text': 'ok'},
          ],
          'stop_reason': 'end_turn',
        });

        await claude(
          service,
          model: model,
        ).complete([const AiMessage.user('hi')]);

        final body = service.request!.data as Map<String, Object?>;
        expect(body['fallbacks'], takes ? 'default' : isNull, reason: model);
        expect(
          service.request!.headers['anthropic-beta'],
          takes ? 'server-side-fallback-2026-07-01' : isNull,
          reason: model,
        );
        expect(body.containsKey('output_config'), isFalse);
      }
    });

    test('blocks saved in a checkpoint go back unchanged', () {
      final reply = AiMessage(
        'assistant',
        '看一下',
        toolCalls: const [
          AiToolCall(id: 'toolu_1', name: 'fetch', arguments: '{"url":"/"}'),
        ],
        responseItems: const [thinkingBlock, toolBlock],
      );
      final restored = agentMessageFromJson(
        jsonDecode(jsonEncode(agentMessageToJson(reply))),
      );

      expect(
        AiChatClient.anthropicInput([const AiMessage.user('hi'), restored])
            .turns
            .last['content'],
        [thinkingBlock, toolBlock],
      );
    });

    test('a stream cut before message_stop is a dropped connection', () async {
      await expectLater(
        claude(_Stream(streamed(end: false)))
            .complete([const AiMessage.user('hi')]),
        throwsA(
          isA<AiServiceException>()
              .having((e) => e.message, 'message', 'AI 服務的連線中斷了')
              .having((e) => e.retryable, 'retryable', isTrue),
        ),
      );
    });

    test('工具參數完整但區塊沒收完，不接受整封結束或尾端斷線', () async {
      final open = streamed()
        ..removeWhere(
          (e) => e.contains('content_block_stop') && e.contains('"index":2'),
        );
      await expectLater(
        claude(_Stream(open, disconnect: _Disconnect.dio))
            .complete([const AiMessage.user('hi')]),
        throwsA(
          isA<AiServiceException>()
              .having((e) => e.retryable, '可重試', isFalse)
              .having((e) => e.usage?.completion, '已回報的輸出', 42),
        ),
      );
    });

    test('a refusal says so and is not retried', () async {
      await expectLater(
        claude(
          _Service(200, {
            'content': <Object?>[],
            'stop_reason': 'refusal',
            'stop_details': {'type': 'refusal', 'category': 'cyber'},
          }),
        ).complete([const AiMessage.user('hi')]),
        throwsA(
          isA<AiServiceException>()
              .having((e) => e.message, 'message', 'Claude 拒絕回答這個請求（cyber）')
              .having((e) => e.retryable, 'retryable', isFalse),
        ),
      );
    });

    // 備援模型接手後，前一個模型放棄的呼叫照樣執行的話，回的結果對不上
    // 任何呼叫，服務整段拒收。
    group('when a fallback model takes over', () {
      const kept = {'type': 'text', 'text': '看一下'};
      Map<String, Object?> call(String id) => {
        'type': 'tool_use',
        'id': id,
        'name': 'fetch',
        'input': {'url': '/$id'},
      };
      const handover = {
        'type': 'fallback',
        'to': {'model': 'claude-opus-5-5'},
        'trigger': {'type': 'refusal', 'category': 'cyber'},
      };
      final blocks = <Map<String, Object?>>[
        {'type': 'thinking', 'thinking': '', 'signature': 'first-signature'},
        kept,
        call('first'),
        {'type': 'text', 'text': ''},
        handover,
        {'type': 'redacted_thinking', 'data': 'second-data'},
        {'type': 'connector_text', 'connector_text': '接著'},
        call('second'),
        handover,
        {'type': 'thinking', 'thinking': '', 'signature': 'third-signature'},
        call('third'),
        call('fourth'),
      ];
      final streamed = [
        event({
          'type': 'message_start',
          'message': {
            'usage': {'input_tokens': 9},
          },
        }),
        for (final (i, block) in blocks.indexed) ...[
          event({
            'type': 'content_block_start',
            'index': i,
            'content_block': {
              ...block,
              if (block['type'] == 'tool_use') 'input': <String, Object?>{},
              if (block['type'] == 'text') 'text': '',
            },
          }),
          if (block case {'type': 'text', 'text': final String text}
              when text.isNotEmpty)
            event({
              'type': 'content_block_delta',
              'index': i,
              'delta': {'type': 'text_delta', 'text': text},
            }),
          if (block case {'type': 'tool_use', 'input': final Object input})
            event({
              'type': 'content_block_delta',
              'index': i,
              'delta': {
                'type': 'input_json_delta',
                'partial_json': jsonEncode(input),
              },
            }),
          event({'type': 'content_block_stop', 'index': i}),
        ],
        event({
          'type': 'message_delta',
          'delta': {'stop_reason': 'tool_use'},
        }),
        event({'type': 'message_stop'}),
      ];

      for (final (name, service) in [
        ('streamed', () => _Stream(streamed)),
        (
          'whole',
          () => _Service(200, {'content': blocks, 'stop_reason': 'tool_use'}),
        ),
      ]) {
        test('only the calls after the last handover run; the text and the '
            'handovers go back ($name)', () async {
          final reply = await claude(service())
              .complete([const AiMessage.user('hi')]);

          expect([for (final c in reply.toolCalls) c.id], ['third', 'fourth']);
          expect(reply.toolCalls.first.arguments, '{"url":"/third"}');
          expect(reply.content, '看一下');
          expect(
            AiChatClient.anthropicInput([
              const AiMessage.user('hi'),
              AiMessage.reply(reply),
            ]).turns.last['content'],
            [kept, handover, handover, ...blocks.sublist(9)],
          );
        });
      }

      test('被放棄的工具沒收完，只接最後一次接手的完整呼叫', () async {
        final open = [...streamed]
          ..removeWhere(
            (e) => e.contains('content_block_stop') && e.contains('"index":2'),
          );
        final reply = await claude(_Stream(open, disconnect: _Disconnect.dio))
            .complete([const AiMessage.user('hi')]);
        expect(reply.toolCalls.map((call) => call.id), ['third', 'fourth']);
      });

      test('a refusal from every model is still a refusal', () async {
        await expectLater(
          claude(
            _Service(200, {
              'content': blocks.sublist(0, 5),
              'stop_reason': 'refusal',
            }),
          ).complete([const AiMessage.user('hi')]),
          throwsA(
            isA<AiServiceException>()
                .having((e) => e.message, 'message', startsWith('Claude 拒絕回答'))
                .having((e) => e.retryable, 'retryable', isFalse),
          ),
        );
      });
    });

    test('hitting max_tokens is a runaway', () async {
      await expectLater(
        claude(_Stream(streamed(stop: 'max_tokens')))
            .complete([const AiMessage.user('hi')]),
        throwsA(isA<AiRunaway>()),
      );
    });

    test('an error event mid-stream is retried', () async {
      await expectLater(
        claude(
          _Stream([
            event({
              'type': 'error',
              'error': {'type': 'overloaded_error', 'message': 'Overloaded'},
            }),
          ]),
        ).complete([const AiMessage.user('hi')]),
        throwsA(
          isA<AiServiceException>()
              .having((e) => e.message, 'message', contains('Overloaded'))
              .having((e) => e.retryable, 'retryable', isTrue),
        ),
      );
    });

    const used = {
      'input_tokens': 20,
      'output_tokens': 3,
      'cache_read_input_tokens': 5,
      'iterations': [
        {
          'type': 'message',
          'input_tokens': 15,
          'output_tokens': 4,
          'cache_read_input_tokens': 2,
          'cache_creation_input_tokens': 1,
        },
        {
          'type': 'fallback_message',
          'input_tokens': 20,
          'output_tokens': 3,
          'cache_read_input_tokens': 5,
        },
      ],
    };
    const combined = (prompt: 43, cached: 7, completion: 7, reasoning: 0);
    test('服務回報輸出上限後才送備援明細，尾端斷線仍用最後明細', () async {
      final service = _Stream([
        ...streamed(stop: 'max_tokens', end: false),
        event({'type': 'message_delta', 'usage': used}),
      ], disconnect: _Disconnect.dio);
      await expectLater(
        claude(service).complete([const AiMessage.user('hi')]),
        throwsA(
          isA<AiRunaway>()
              .having((e) => e.estimated, '估算', isFalse)
              .having((e) => e.usage, '實報', combined),
        ),
      );
    });

    for (final stream in [true, false]) {
      test('備援只合計最後明細一次，包含快取讀寫（串流 $stream）', () async {
        final service = stream
            ? _Stream([
                ...streamed().takeWhile(
                  (line) => !line.contains('message_delta'),
                ),
                for (var i = 0; i < 2; i++)
                  event({
                    'type': 'message_delta',
                    'usage': used,
                    'delta': {'stop_reason': 'tool_use'},
                  }),
                event({'type': 'message_stop'}),
              ])
            : _Service(200, {
                'usage': used,
                'content': [
                  {'type': 'fallback'},
                  {'type': 'text', 'text': '好'},
                ],
                'stop_reason': 'end_turn',
              });
        final reply = await claude(service)
            .complete([const AiMessage.user('hi')]);
        expect(reply.usage, combined);
      });
    }

    test('備援後錯誤與明細同時到，串流與整份都保留用量', () async {
      const problem = {
        'type': 'error',
        'usage': used,
        'error': {'type': 'overloaded_error', 'message': 'busy'},
      };
      for (final service in [
        _Stream([event(problem)]),
        _Service(200, problem),
        _Service(529, problem),
      ]) {
        await expectLater(
          claude(service).complete([const AiMessage.user('hi')]),
          throwsA(
            isA<AiServiceException>().having((e) => e.usage, '用量', combined),
          ),
        );
      }
    });

    test('the usage reported before an error or a refusal is kept', () async {
      final start = event({
        'type': 'message_start',
        'message': {
          'usage': {
            'input_tokens': 17,
            'cache_read_input_tokens': 80,
            'output_tokens': 1,
          },
        },
      });
      for (final (name, end) in [
        (
          'error',
          [
            event({
              'type': 'error',
              'error': {'type': 'overloaded_error', 'message': 'busy'},
            }),
          ],
        ),
        (
          'refusal',
          [
            event({
              'type': 'message_delta',
              'delta': {'stop_reason': 'refusal'},
            }),
            event({'type': 'message_stop'}),
          ],
        ),
      ]) {
        await expectLater(
          claude(_Stream([start, ...end]))
              .complete([const AiMessage.user('hi')]),
          throwsA(
            isA<AiServiceException>().having((e) => e.usage, 'usage', (
              prompt: 97,
              cached: 80,
              completion: 1,
              reasoning: 0,
            )),
          ),
          reason: name,
        );
      }
    });

    test('the model menu asks Anthropic with its own key header', () async {
      final service = _Service(200, {
        'data': [
          {'id': 'claude-opus-5-5', 'type': 'model'},
          {'id': 'claude-haiku-5-5', 'type': 'model'},
        ],
        'has_more': false,
      });

      final models = await claude(service).listModels();

      expect(models, ['claude-opus-5-5', 'claude-haiku-5-5']);
      expect(service.request!.uri.toString(), '$base/models?limit=100');
      expect(service.request!.headers['x-api-key'], claudeKey);
      expect(service.request!.headers.containsKey('Authorization'), isFalse);
    });
  });
}

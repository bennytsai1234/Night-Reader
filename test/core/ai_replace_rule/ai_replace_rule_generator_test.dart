import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_repair/ai_chat_client.dart';
import 'package:night_reader/core/ai_replace_rule/ai_replace_rule_generator.dart';

class _FakeClient extends AiChatClient {
  _FakeClient(this.replies)
    : super((
        baseUrl: 'https://ai.example',
        apiKey: '',
        model: 'fake',
        effort: '',
      ));

  final List<AiReply> replies;
  final requests = <List<AiMessage>>[];
  final toolsSeen = <List<AiTool>>[];

  @override
  Future<AiReply> complete(
    List<AiMessage> messages, {
    List<AiTool> tools = const [],
    CancelToken? cancelToken,
    AiCallLimits? limits,
  }) async {
    requests.add(List.of(messages));
    toolsSeen.add(tools);
    return replies[requests.length - 1];
  }
}

AiReply _reply(List<Map<String, Object>> rules) => AiReply(
  content: '',
  reasoning: '先檢查選到的位置。',
  toolCalls: [
    AiToolCall(
      id: 'call_1',
      name: 'submit_replace_rules',
      arguments: jsonEncode({'rules': rules}),
    ),
  ],
);

Map<String, Object> _rule(
  String pattern, {
  bool regex = false,
  String replacement = '',
  String scope = 'source',
}) => {
  'name': '移除廣告',
  'pattern': pattern,
  'isRegex': regex,
  'replacement': replacement,
  'scope': scope,
};

AiReplaceRuleRequest _request(
  String chapter,
  String selection, {
  bool isLocal = false,
  int? start,
}) {
  final offset = start ?? chapter.indexOf(selection);
  return (
    chapter: chapter,
    selection: (start: offset, end: offset + selection.length),
    bookName: '雨天',
    sourceName: isLocal ? '本地書' : '小說站',
    scope: isLocal ? '雨天' : 'https://source.example',
    isLocal: isLocal,
    chineseConvertType: 0,
  );
}

void main() {
  test('一輪交回有效規則，回傳本章改動處數，送出遮蔽且截短的正文', () async {
    final chapter =
        '${'前' * 4000}\uE000secret-cookie廣告'
        '${'中' * 80}廣告${'後' * 4000}';
    const selection = '廣告';
    final request = _request(chapter, selection);
    final client = _FakeClient([
      _reply([_rule(selection)]),
    ]);
    final result = await AiReplaceRuleGenerator(
      client,
    ).generate(request, cancelToken: CancelToken(), secrets: {'secret-cookie'});

    expect(client.requests, hasLength(1));
    expect(client.toolsSeen.single.single.name, 'submit_replace_rules');
    final rawInput = client.requests.single.last.content;
    final input = jsonDecode(rawInput) as Map;
    expect(input['書名'], '雨天');
    expect(input['書源名稱'], '小說站');
    expect(input['選到的字'], selection);
    expect((input['選段前'] as String).length, lessThanOrEqualTo(3000));
    expect((input['選段後'] as String).length, 3000);
    expect(input['已截去章首'], isTrue);
    expect(input['已截去章尾'], isTrue);
    expect(rawInput, isNot(contains('secret-cookie')));
    expect(rawInput, isNot(contains('\uE000')));
    expect(rawInput, isNot(contains(request.scope)));

    expect(result.failures, isEmpty);
    final suggestion = result.suggestions.single;
    expect(suggestion.rule.scope, request.scope);
    expect(suggestion.rule.scopeTitle, isFalse);
    expect(suggestion.rule.scopeContent, isTrue);
    expect(suggestion.changedCount, 2);
    expect(suggestion.after, isNot(contains(selection)));
    expect(suggestion.warning, isNull);
  });

  test('正規表示式無效時帶回原因修一次，使用本地書名作為範圍', () async {
    final client = _FakeClient([
      _reply([_rule('(', regex: true, scope: 'book')]),
      _reply([_rule(r'廣告\d+', regex: true, scope: 'book')]),
    ]);
    final result = await AiReplaceRuleGenerator(client).generate(
      _request('雨聲落在巷口。門外亮起了燈。\n廣告123', '廣告123', isLocal: true),
      cancelToken: CancelToken(),
    );

    expect(client.requests, hasLength(2));
    expect(client.requests.last[2].reasoning, '先檢查選到的位置。');
    expect(client.requests.last[3].toolCallId, 'call_1');
    expect(client.requests.last[3].content, contains('正規表示式無效'));
    expect(result.failures, isEmpty);
    expect(result.suggestions.single.rule.scope, '雨天');
    expect(result.suggestions.single.after, '雨聲落在巷口。門外亮起了燈。\n');
  });

  test('只改到相同文字的另一處時，第二輪之後顯示失敗原因', () async {
    final reply = _reply([_rule(r'^廣告', regex: true)]);
    final client = _FakeClient([reply, reply]);
    const text = '廣告\n雨聲落在巷口。\n廣告';
    final result = await AiReplaceRuleGenerator(client).generate(
      _request(text, '廣告', start: text.lastIndexOf('廣告')),
      cancelToken: CancelToken(),
    );

    expect(client.requests, hasLength(2));
    expect(result.suggestions, isEmpty);
    expect(result.failures.single, contains('沒有改到選取的文字'));
  });

  test('清空本章的規則無法儲存，刪除超過三成的規則留下警告', () async {
    final reply = _reply([_rule(r'(?s)^.+$', regex: true), _rule('長段廣告')]);
    final client = _FakeClient([reply, reply]);
    final result = await AiReplaceRuleGenerator(client)
        .generate(_request('日落。長段廣告。', '長段廣告'), cancelToken: CancelToken());

    expect(client.requests, hasLength(2));
    expect(result.suggestions.first.warning, '會清空本章');
    expect(result.suggestions.first.canSave, isFalse);
    expect(result.suggestions.last.warning, contains('30%'));
    expect(result.suggestions.last.canSave, isTrue);
  });

  test('替換程式碼不能交給試跑，取消時不會呼叫服務', () async {
    final reply = _reply([_rule('廣告', regex: true, replacement: '@js:result')]);
    final client = _FakeClient([reply, reply]);
    final generator = AiReplaceRuleGenerator(client);
    final request = _request('雨聲落在巷口。廣告', '廣告');
    final result = await generator.generate(
      request,
      cancelToken: CancelToken(),
    );
    expect(result.suggestions, isEmpty);
    expect(result.failures.single, contains('一般文字或正則的群組引用'));

    final token = CancelToken()..cancel();
    await expectLater(
      generator.generate(request, cancelToken: token),
      throwsA(isA<DioException>()),
    );
    expect(client.requests, hasLength(2));
  });
}

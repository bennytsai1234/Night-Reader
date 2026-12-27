import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_repair/ai_chat_client.dart';
import 'package:night_reader/core/ai_repair/ai_repair_settings.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_classification.dart';
import 'package:night_reader/core/taxonomy/ai_book_status_inference.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeSettings extends AiRepairSettings {
  @override
  Future<AiService> service() async =>
      (baseUrl: 'https://ai.example/v1', apiKey: 'k', model: 'm', effort: '');
}

class _FakeClient extends AiChatClient {
  _FakeClient(super.service, this.reply, {this.onComplete});

  final String reply;
  final void Function(List<AiMessage> messages)? onComplete;
  int calls = 0;

  @override
  Future<AiReply> complete(
    List<AiMessage> messages, {
    List<AiTool> tools = const [],
    CancelToken? cancelToken,
    AiCallLimits? limits,
  }) async {
    calls++;
    onComplete?.call(messages);
    return AiReply(content: reply);
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('request only carries title, author, kind and latest chapter title', () {
    final book = Book(
      bookUrl: 'https://a.example/1',
      origin: 'https://src.example',
      name: '書名',
      author: '作者',
      kind: '玄幻',
      latestChapterTitle: '第10章',
      intro: '不該送出的簡介',
    );
    final json = AiBookStatusRequest.fromBook(book).toAiJson();
    expect(json.keys.toSet(), {
      'bookKey',
      'title',
      'author',
      'kind',
      'latestChapterTitle',
    });
    expect(json.values.join(' '), isNot(contains('不該送出')));
  });

  test('strict parser validates keys, status and pure JSON array', () {
    const allowed = {'https://a.example/1'};
    final parsed = parseAiBookStatusResponse(
      '[{"bookKey":"https://a.example/1","status":"completed"}]',
      allowedKeys: allowed,
    );
    expect(parsed, hasLength(1));
    expect(parsed!.single.status, ShelfStatus.completed);

    expect(parseAiBookStatusResponse('不是 JSON', allowedKeys: allowed), isNull);
    expect(
      parseAiBookStatusResponse(
        '[{"bookKey":"https://evil.example","status":"completed"}]',
        allowedKeys: allowed,
      ),
      isEmpty,
    );
    expect(
      parseAiBookStatusResponse(
        '[{"bookKey":"https://a.example/1","status":"maybe"}]',
        allowedKeys: allowed,
      ),
      isEmpty,
    );
    expect(
      parseAiBookStatusResponse(
        '[{"bookKey":"https://a.example/1","status":"ongoing"},'
        '{"bookKey":"https://a.example/1","status":"completed"}]',
        allowedKeys: allowed,
      ),
      hasLength(1),
    );
  });

  test('inference is off by default and sends nothing', () async {
    final client = _FakeClient((
      baseUrl: 'https://ai.example/v1',
      apiKey: 'k',
      model: 'm',
      effort: '',
    ), '[]');
    final inferencer = DefaultAiBookStatusInferencer(
      settings: _FakeSettings(),
      clientFactory: (_) => client,
    );
    final result = await inferencer.infer(
      books: [
        Book(
          bookUrl: 'https://a.example/1',
          origin: 'https://src.example',
          name: '書名',
        ),
      ],
    );
    expect(result, isEmpty);
    expect(client.calls, 0);
  });

  test('enabled inference parses validated status', () async {
    List<AiMessage>? sent;
    final client = _FakeClient(
      (baseUrl: 'https://ai.example/v1', apiKey: 'k', model: 'm', effort: ''),
      '[{"bookKey":"https://a.example/1","status":"ongoing"}]',
      onComplete: (messages) => sent = messages,
    );
    final inferencer = DefaultAiBookStatusInferencer(
      settings: _FakeSettings(),
      enabledCheck: () async => true,
      clientFactory: (_) => client,
    );
    final result = await inferencer.infer(
      books: [
        Book(
          bookUrl: 'https://a.example/1',
          origin: 'https://src.example',
          name: '書名',
          intro: '秘密簡介',
          kind: '玄幻',
          latestChapterTitle: '第10章',
        ),
      ],
    );
    expect(result.single.status, ShelfStatus.ongoing);
    expect(client.calls, 1);
    final promptText = sent!.map((message) => message.content).join(' ');
    expect(promptText, contains('latestChapterTitle'));
    expect(promptText, contains('第10章'));
    expect(promptText, isNot(contains('秘密簡介')));
    expect(promptText, isNot(contains('intro')));
  });
}

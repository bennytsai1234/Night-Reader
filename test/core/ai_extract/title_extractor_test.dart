import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_extract/title_extractor.dart';
import 'package:night_reader/core/ai_repair/ai_chat_client.dart';

void main() {
  group('submitTitlesTool', () {
    test('declares a titles array with title + confidence', () {
      expect(submitTitlesTool.name, 'submit_titles');
      final props = submitTitlesTool.parameters['properties'] as Map;
      expect(props.containsKey('titles'), isTrue);
    });
  });

  group('parseSubmitTitles', () {
    AiToolCall call(String args) =>
        AiToolCall(id: 'c1', name: 'submit_titles', arguments: args);

    test('reads titles with per-item confidence, skips "no"', () {
      final result = parseSubmitTitles(
        call(
          '{"titles":['
          '{"title":"诡秘之主","author":"乌贼","confidence":"certain"},'
          '{"title":"宿命之环","confidence":"likely"},'
          '{"title":"之后","confidence":"no"}'
          ']}',
        ),
      );
      expect(result.length, 2);
      expect(result.first.title, '诡秘之主');
      expect(result.first.author, '乌贼');
      expect(result.first.confidence, 'certain');
      expect(result.last.confidence, 'likely');
    });

    test('defaults missing confidence to certain and author to empty', () {
      final result = parseSubmitTitles(call('{"titles":[{"title":"三体"}]}'));
      expect(result.single.confidence, 'certain');
      expect(result.single.author, '');
    });

    test('malformed args yield empty, never throw', () {
      expect(parseSubmitTitles(call('not json')), isEmpty);
      expect(parseSubmitTitles(call('{}')), isEmpty);
    });
  });

  group('extractTitles', () {
    test(
      'builds a user message and returns parsed titles from the tool call',
      () async {
        List<AiMessage>? sent;
        Future<AiReply> ask(List<AiMessage> messages, _) async {
          sent = messages;
          return AiReply(
            content: '',
            toolCalls: [
              AiToolCall(
                id: 'c1',
                name: 'submit_titles',
                arguments:
                    '{"titles":[{"title":"诡秘之主","confidence":"certain"}]}',
              ),
            ],
          );
        }

        final titles = await extractTitles(text: '最近在看诡秘之主', ask: ask);
        expect(titles.length, 1);
        expect(titles.single.title, '诡秘之主');
        expect(sent!.last.role, 'user');
        expect(sent!.last.content, contains('最近在看诡秘之主'));
      },
    );

    test('segments text longer than 20000 chars and dedupes results', () async {
      final calls = <String>[];
      final part1 = '第一段推薦《詭秘之主》。${'a' * 15000}';
      final part2 = '第二段推薦《詭秘之主》與《宿命之環》。${'b' * 15000}';
      final titles = await extractTitles(
        text: '$part1\n\n$part2',
        ask: (messages, _) async {
          calls.add(messages.last.content);
          final isFirst = messages.last.content.contains('第一段');
          return AiReply(
            content: '',
            toolCalls: [
              AiToolCall(
                id: 'c1',
                name: 'submit_titles',
                arguments: isFirst
                    ? '{"titles":[{"title":"詭秘之主","confidence":"certain"}]}'
                    : '{"titles":[{"title":"詭秘之主","confidence":"certain"},{"title":"宿命之環","confidence":"certain"}]}',
              ),
            ],
          );
        },
      );
      expect(calls.length, 2);
      expect(titles.map((t) => t.title).toList(), ['詭秘之主', '宿命之環']);
    });

    test(
      'falls back to JSON content if model skips submit_titles tool',
      () async {
        final titles = await extractTitles(
          text: '推薦三體',
          ask: (_, _) async => const AiReply(
            content: '```json\n{"titles":[{"title":"三體","confidence":"certain"}]}\n```',
          ),
        );
        expect(titles.single.title, '三體');
      },
    );

    test(
      'throws AiServiceException when model replies plain text without tool',
      () async {
        await expectLater(
          () => extractTitles(
            text: '推薦三體',
            ask: (_, _) async => const AiReply(content: '抱歉，我無法辨識這張圖片'),
          ),
          throwsA(isA<AiServiceException>()),
        );
      },
    );

    test('rejects text exceeding maxExtractTextChars', () async {
      await expectLater(
        () => extractTitles(
          text: '書' * (maxExtractTextChars + 1),
          ask: (_, _) async => const AiReply(content: ''),
        ),
        throwsA(isA<AiServiceException>()),
      );
    });
  });
}

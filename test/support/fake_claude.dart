import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:night_reader/core/ai_repair/ai_chat_client.dart';
import 'package:night_reader/core/ai_repair/ai_repair_settings.dart';

/// 照官方規定收對話的假 Claude（`messages`，整份 JSON 回覆），不連網路。
///
/// 每則回覆前面加一段思考，簽章認它前面的每一個區塊；送回來時對不上就回
/// 400，請它丟掉（`block_binding`，要帶 beta 標頭）才收。工具呼叫沒有結果、
/// 結果沒有呼叫也回 400。[replies] 是每次收下對話之後依序回的區塊；一筆是
/// [ResponseBody] 時照原樣回，不檢查對話。
final class FakeClaude implements HttpClientAdapter {
  FakeClaude(this.replies);

  final List<Object> replies;

  /// 因為思考對不上而拒收之後，下一次先回這個。
  ResponseBody? afterMismatch;

  /// 收到的每一個請求，被拒的也算。
  final List<Map<String, Object?>> requests = [];
  final List<String> betas = [];
  final List<int> statuses = [];

  static const AiService service = (
    baseUrl: 'https://api.anthropic.com/v1',
    apiKey: 'fake-claude-key',
    model: 'claude-opus-5-5',
    effort: '',
  );

  AiChatClient client() =>
      AiChatClient(service, dio: Dio()..httpClientAdapter = this);

  /// 第 [index] 個請求的對話裡，每個區塊的種類。
  List<Object?> blockTypes(int index) => [
    for (final turn in requests[index]['messages']! as List<Object?>)
      for (final block in (turn! as Map)['content'] as List<Object?>)
        (block! as Map)['type'],
  ];

  /// 第 [index] 個請求有沒有請服務丟掉對不上的思考。
  bool drops(int index) =>
      betas[index]
          .split(',')
          .contains('thinking-binding-controls-2026-08-01') &&
      jsonEncode(requests[index]['thinking']).contains('drop_block');

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final body = jsonDecode(jsonEncode(options.data)) as Map<String, Object?>;
    requests.add(body);
    betas.add('${options.headers['anthropic-beta'] ?? ''}');
    if (replies.first case final ResponseBody raw) {
      replies.removeAt(0);
      statuses.add(raw.statusCode);
      return raw;
    }
    if (_problem(body, betas.last) case final problem?) {
      if (afterMismatch case final next?) {
        replies.insert(0, next);
        afterMismatch = null;
      }
      return _answer(400, {
        'type': 'error',
        'error': {'type': 'invalid_request_error', 'message': problem},
      });
    }
    final prefix = StringBuffer();
    _walk(body, prefix, (_, _) {});
    return _answer(200, {
      'type': 'message',
      'content': [
        {
          'type': 'thinking',
          'thinking': '想過',
          'signature': _signature('$prefix'),
        },
        ...replies.removeAt(0) as List<Map<String, Object?>>,
      ],
      'stop_reason': 'end_turn',
      'usage': {'input_tokens': 10, 'output_tokens': 2},
    });
  }

  ResponseBody _answer(int status, Object body) {
    statuses.add(status);
    return ResponseBody.fromString(
      jsonEncode(body),
      status,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  String? _problem(Map<String, Object?> body, String beta) {
    final binding = (body['thinking']! as Map)['block_binding'];
    if (binding != null &&
        !beta.contains('thinking-binding-controls-2026-08-01')) {
      return 'thinking.block_binding: Extra inputs are not permitted';
    }
    final calls = <Object?>{};
    final results = <Object?>{};
    String? mismatch;
    _walk(body, StringBuffer(), (block, before) {
      switch (block['type']) {
        case 'tool_use':
          calls.add(block['id']);
        case 'tool_result':
          results.add(block['tool_use_id']);
        case 'thinking' when block['signature'] != _signature(before):
          mismatch ??=
              'messages.1.content.0: Invalid `signature` in `thinking` block. '
              'The block is bound to a different conversation. Remove the '
              'block.';
      }
    });
    if (calls.length != results.length || !calls.containsAll(results)) {
      return 'tool_use ids and tool_result blocks do not match';
    }
    return binding == null ? mismatch : null;
  }

  /// 照順序走過思考以外的每一個區塊，記進 [prefix]；快取標記不算內容。
  static void _walk(
    Map<String, Object?> body,
    StringBuffer prefix,
    void Function(Map<dynamic, dynamic> block, String before) visit,
  ) {
    prefix
      ..write(switch (body['system']) {
        final List<Object?> blocks => [
          for (final block in blocks) (block! as Map)['text'],
        ].join('\n'),
        final system => '$system',
      })
      ..write(jsonEncode(body['tools']));
    for (final turn in body['messages']! as List<Object?>) {
      final message = turn! as Map;
      for (final block in message['content'] as List<Object?>) {
        if (block is! Map) continue;
        visit(block, '$prefix');
        if (block['type'] != 'thinking') {
          prefix.write('${message['role']}${jsonEncode(block)}');
        }
      }
    }
  }

  static String _signature(String prefix) =>
      'sig-${sha256.convert(utf8.encode(prefix))}';

  @override
  void close({bool force = false}) {}
}

/// 假 Claude 的一則回覆：叫一個工具。
List<Map<String, Object?>> claudeCall(
  String id,
  String name, [
  Map<String, Object?> input = const {},
]) => [
  {'type': 'tool_use', 'id': id, 'name': name, 'input': input},
];

/// 假 Claude 直接回一個錯。
ResponseBody claudeError(
  int status,
  String type,
  String message, {
  Map<String, Object?>? details,
  Map<String, List<String>> headers = const {},
}) => ResponseBody.fromString(
  jsonEncode({
    'type': 'error',
    'error': {'type': type, 'message': message, 'details': ?details},
  }),
  status,
  headers: {
    Headers.contentTypeHeader: [Headers.jsonContentType],
    ...headers,
  },
);

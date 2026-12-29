import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io' show HttpDate, HttpException, IOException;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show listEquals, visibleForTesting;
import 'package:uuid/uuid.dart';

import '../network/secret_text.dart';
import 'ai_repair_secrets.dart';
import 'ai_repair_settings.dart';

/// 對話裡的一句：`system`、`user`、`assistant` 說的話，或 `tool`（工具的
/// 結果，[toolCallId] 是它回應的那個呼叫）。AI 呼叫工具的那一句帶著
/// [toolCalls]，話可以是空的；AI 說的話帶著它的思考 [reasoning]，原樣放回
/// 對話（`agent-harness` 技能）：模型下一輪接著自己的推理，不用重想。
///
/// 服務另外附、規定要原樣送回的思考資料也帶著：[reasoningDetails] 是
/// OpenRouter 的 `reasoning_details`，[responseItems] 是 OpenAI `responses`
/// 那次回覆的全部輸出項目（含加密的思考），或 Claude 那次回覆的全部內容
/// 區塊（含帶簽章的思考）。
final class AiMessage {
  const AiMessage(
    this.role,
    this.content, {
    this.toolCalls = const [],
    this.toolCallId,
    this.reasoning = '',
    this.reasoningDetails = const [],
    this.responseItems = const [],
    this.dropsThinking = false,
  });

  const AiMessage.system(String content) : this('system', content);
  const AiMessage.user(String content) : this('user', content);
  const AiMessage.assistant(
    String content, {
    List<AiToolCall> toolCalls = const [],
    String reasoning = '',
  }) : this('assistant', content, toolCalls: toolCalls, reasoning: reasoning);
  const AiMessage.tool(String toolCallId, String content)
    : this('tool', content, toolCallId: toolCallId);

  /// AI 的一次回覆，連同服務要原樣送回的資料。
  AiMessage.reply(AiReply reply)
    : this(
        'assistant',
        reply.content,
        toolCalls: reply.toolCalls,
        reasoning: reply.reasoning,
        reasoningDetails: reply.reasoningDetails,
        responseItems: reply.responseItems,
        dropsThinking: reply.dropsThinking,
      );

  final String role;
  final String content;
  final List<AiToolCall> toolCalls;
  final String? toolCallId;
  final String reasoning;
  final List<Object?> reasoningDetails;
  final List<Object?> responseItems;

  /// 這段對話要請 Claude 丟掉對不上的思考。第一次遇到特定的拒收就記住，
  /// 就算重送沒有成功，重開後也仍然生效。
  final bool dropsThinking;

  AiMessage get droppingMismatchedThinking => AiMessage(
    role,
    content,
    toolCalls: toolCalls,
    toolCallId: toolCallId,
    reasoning: reasoning,
    reasoningDetails: reasoningDetails,
    responseItems: responseItems,
    dropsThinking: true,
  );

  /// 拿掉只有原本那個服務認得的資料（[reasoningDetails]、[responseItems]、
  /// 工具呼叫的 [AiToolCall.extra]）：對話換給另一個服務接著問時用，話、
  /// 思考文字與工具呼叫照留。
  AiMessage get withoutServiceData => AiMessage(
    role,
    content,
    toolCalls: [
      for (final call in toolCalls)
        AiToolCall(id: call.id, name: call.name, arguments: call.arguments),
    ],
    toolCallId: toolCallId,
    reasoning: reasoning,
  );

  /// 只遮文字和工具參數的值。名稱、編號、簽章或密文碰巧和登入值有
  /// 相同字樣也不能改，否則送回的工具與回執配不起來。
  AiMessage hiding(Set<String> secrets, {bool dropThinking = false}) {
    if (secrets.isEmpty && !dropThinking) return this;
    String hide(String text) => hideSecrets(text, secrets);
    Object? hideValues(Object? value) => switch (value) {
      final String text => hide(text),
      final List<Object?> list => [for (final item in list) hideValues(item)],
      final Map<String, Object?> map => map.map(
        (key, value) => MapEntry(key, hideValues(value)),
      ),
      _ => value,
    };

    // 參數的鍵不遮。原文沒改就保留連空白在內的原樣。
    String hideArguments(String raw) {
      if (raw.isEmpty || !raw.contains('\\') && hide(raw) == raw) return raw;
      try {
        final value = jsonDecode(raw);
        final safe = jsonEncode(hideValues(value));
        return jsonEncode(value) == safe ? raw : safe;
      } on FormatException {
        return hide(raw);
      }
    }

    Object? hideBlock(Object? item) {
      if (item is! Map<String, Object?>) return item;
      final safe = switch (item) {
        {'type': 'tool_use', 'input': final Object input} => {
          ...item,
          'input': hideValues(input),
        },
        {'type': 'function_call', 'arguments': final String raw} => {
          ...item,
          'arguments': hideArguments(raw),
        },
        {'type': 'message' || 'reasoning'} => {
          ...item,
          for (final key in ['content', 'summary'])
            if (item[key] case final List<Object?> parts)
              key: [for (final part in parts) hideBlock(part)],
        },
        {'text': final String text} => {...item, 'text': hide(text)},
        {'summary': final String text} => {...item, 'summary': hide(text)},
        {'connector_text': final String text} => {
          ...item,
          'connector_text': hide(text),
        },
        _ => item,
      };
      return identical(item, safe) || jsonEncode(safe) == jsonEncode(item)
          ? item
          : safe;
    }

    // 簽章認前面的每一個字。命中思考本身時從該段拿掉，改到別的內容時
    // 從下一段思考拿掉。隱藏思考不能讀，也不能改寫。
    final items = <Object?>[];
    for (final item in responseItems) {
      if (item case {'type': 'thinking' || 'redacted_thinking'}) {
        if (item case {'thinking': final String text} when hide(text) != text) {
          dropThinking = true;
        }
        if (!dropThinking) items.add(item);
      } else {
        final safe = hideBlock(item);
        if (!identical(safe, item)) dropThinking = true;
        items.add(safe);
      }
    }
    var thought = hide(reasoning);
    final details = <Object?>[];
    for (final detail in reasoningDetails) {
      final safe = hideBlock(detail);
      if (detail case {'signature': Object()} when !identical(safe, detail)) {
        // 不能改寫其他服務簽過的文字。命中的整段略過，留下遮蔽說明。
        if (!thought.contains(hiddenSecret)) thought = '$thought$hiddenSecret';
        continue;
      }
      details.add(safe);
    }
    final hidden = AiMessage(
      role,
      hide(content),
      toolCalls: [
        for (final call in toolCalls)
          AiToolCall(
            id: call.id,
            name: call.name,
            arguments: hideArguments(call.arguments),
            extra: call.extra,
          ),
      ],
      toolCallId: toolCallId,
      reasoning: thought,
      reasoningDetails: details,
      dropsThinking: dropsThinking,
      responseItems: items,
    );
    return hidden.content == content &&
            hidden.reasoning == reasoning &&
            listEquals(hidden.toolCalls, toolCalls) &&
            listEquals(details, reasoningDetails) &&
            listEquals(items, responseItems)
        ? this
        : hidden;
  }

  /// 送給服務的樣子（OpenAI 的 `chat/completions`）。思考放在
  /// `reasoning_content`（DeepSeek 的欄位，OpenRouter、OpenCode Go 也認）。
  /// [withReasoning] 是對話裡有一則帶過思考：AI 的每則回覆都帶這個欄位，空的
  /// 送空字串（DeepSeek 的思考模式每則都要，少了回 400）。
  Map<String, Object?> toJson({bool withReasoning = false}) => {
    'role': role,
    'content': toolCalls.isNotEmpty && content.isEmpty ? null : content,
    if (role == 'assistant' && (withReasoning || reasoning.isNotEmpty))
      'reasoning_content': reasoning,
    if (_detailsToSend case final details when details.isNotEmpty)
      'reasoning_details': details,
    if (toolCalls.isNotEmpty)
      'tool_calls': [
        for (final call in toolCalls)
          {
            ...call.extra,
            'id': call.id,
            'type': 'function',
            'function': {'name': call.name, 'arguments': call.arguments},
          },
      ],
    'tool_call_id': ?toolCallId,
  };

  /// 送回的 `reasoning_details`：Anthropic 與 Gemini 的思考文字沒有簽章的
  /// 不送（照 OpenRouter 官方的 AI SDK 套件：沒簽章的那家不收）。
  List<Object?> get _detailsToSend => [
    for (final detail in reasoningDetails)
      if (!(detail is Map &&
          detail['type'] == 'reasoning.text' &&
          detail['signature'] == null &&
          const {
            'anthropic-claude-v1',
            'google-gemini-v1',
          }.contains(detail['format'])))
        detail,
  ];
}

/// AI 呼叫的一個工具：[arguments] 是服務原樣給的參數 JSON 字串，[extra] 是
/// 服務在這個呼叫上多附的欄位（Gemini 的 `extra_content` 帶著思考簽章），
/// 送回時原樣附上：Gemini 3 以上少了簽章回 400。
final class AiToolCall {
  const AiToolCall({
    required this.id,
    required this.name,
    required this.arguments,
    this.extra = const {},
  });

  final String id;
  final String name;
  final String arguments;
  final Map<String, Object?> extra;

  @override
  bool operator ==(Object other) =>
      other is AiToolCall &&
      other.id == id &&
      other.name == name &&
      other.arguments == arguments &&
      jsonEncode(other.extra) == jsonEncode(extra);

  @override
  int get hashCode => Object.hash(id, name, arguments, jsonEncode(extra));

  @override
  String toString() => 'AiToolCall($id, $name, $arguments, $extra)';
}

/// 給 AI 用的工具：名稱、做什麼與參數（JSON Schema；沒有參數是空的）。
typedef AiTool = ({
  String name,
  String description,
  Map<String, Object?> parameters,
});

/// 送給服務的工具清單（OpenAI `chat/completions` 的 `tools`）。沒有參數的
/// 不送參數格式：OpenAI 的規格允許，沒列欄位的物件 Gemini 不收。
List<Map<String, Object?>> aiToolsJson(List<AiTool> tools) => [
  for (final tool in tools)
    {
      'type': 'function',
      'function': {
        'name': tool.name,
        'description': tool.description,
        if (tool.parameters.isNotEmpty) 'parameters': tool.parameters,
      },
    },
];

/// 一次回覆用了多少 token：送出的（其中 [cached] 打中服務的快取）、回覆的
/// （其中 [reasoning] 是思考）。服務沒回報的是 0。
typedef AiUsage = ({int prompt, int cached, int completion, int reasoning});

/// 一次回覆：[content] 是回的話，[toolCalls] 是呼叫的工具，[reasoning] 是
/// 服務送出的思考（沒有是空字串），[reasoningDetails] 與 [responseItems] 是
/// 服務要原樣送回的資料（[AiMessage]），[firstData] 是送出後多久收到第一段
/// 資料。
final class AiReply {
  const AiReply({
    required this.content,
    this.toolCalls = const [],
    this.reasoning = '',
    this.reasoningDetails = const [],
    this.responseItems = const [],
    this.usage,
    this.firstData = Duration.zero,
    this.dropsThinking = false,
  });

  final String content;
  final List<AiToolCall> toolCalls;
  final String reasoning;
  final List<Object?> reasoningDetails;
  final List<Object?> responseItems;
  final AiUsage? usage;
  final Duration firstData;

  /// [AiMessage.dropsThinking]。
  final bool dropsThinking;
}

/// 迴圈（`runAgent`）送來的這一輪對話。迴圈一輪只補送一次，思考對不上時也由
/// 它記住再補送，[AiChatClient] 不自己重送。
final class AiAgentMessages extends UnmodifiableListView<AiMessage> {
  AiAgentMessages(super.source);
}

/// AI 服務回了錯，或回的東西讀不懂；[message] 給使用者看。[retryable] 是
/// 一時的狀況（連線中斷、HTTP 408／429／5xx，不含額度用完），再送一次可能
/// 就好。[usage] 是出錯前服務回報的用量，沒回報過時是照字數的估計
/// （[_StreamReader.estimate]），[estimated] 是 true。
class AiServiceException implements Exception {
  const AiServiceException(
    this.message, {
    this.retryable = false,
    this.usage,
    this.estimated = true,
    this.retryAfter,
  });

  final String message;
  final bool retryable;
  final AiUsage? usage;
  final bool estimated;

  /// 服務說多久之後再送（`Retry-After`）；沒說是 null。
  final Duration? retryAfter;

  /// 同一段對話等多久再補送一次；null 是不補送。服務說的照它，要等太久的
  /// 不自動等。
  Duration? get resendWait {
    if (!retryable) return null;
    final wait = retryAfter ?? AiAgentKnobs.resendDelay;
    return wait > AiAgentKnobs.resendWaitLimit ? null : wait;
  }

  @override
  String toString() => message;
}

/// AI 服務好好回了，但內容是空的：模型偶爾會這樣，再問一次通常就好。
class AiEmptyReply extends AiServiceException {
  const AiEmptyReply({super.usage}) : super('AI 服務回了空的內容', estimated: false);
}

/// 已收到實報才停止，仍是取消，不是可以補送的連線錯誤。
final class AiCallCancelled extends DioException {
  AiCallCancelled(DioException cause, this.usage)
    : super(
        requestOptions: cause.requestOptions,
        type: DioExceptionType.cancel,
        message: '已停止',
        stackTrace: cause.stackTrace,
      );

  final AiUsage usage;
}

/// 卡住：[AiCallLimits.stall] 沒有任何資料，或到了總時限還沒有任何輸出。
/// 多半是服務端的事，同一段對話原封不動重送；已經等夠久了，馬上送。
class AiStalled extends AiServiceException {
  const AiStalled(super.message, {super.usage, super.estimated})
    : super(retryable: true);

  @override
  Duration get resendWait => Duration.zero;
}

/// 服務要求等很久（超過 [AiAgentKnobs.resendWaitLimit]），還沒到就不送：這次
/// 沒有問 AI。
class AiServiceHeld extends AiServiceException {
  const AiServiceHeld(super.message) : super(retryable: true, estimated: false);

  @override
  Duration? get resendWait => null;
}

/// 失控：碰到單次輸出上限、超過總時限還在輸出，或連續好幾句都是前面出現
/// 過的句子。出在對話本身，整件換新對話重跑。[tail] 是思考與回覆各自的最後
/// 一段（[_StreamReader.tail]）。
class AiRunaway extends AiServiceException {
  const AiRunaway(
    super.message, {
    required this.tail,
    super.usage,
    super.estimated,
  }) : super(retryable: true);

  final String tail;

  @override
  Duration? get resendWait => null;
}

/// Claude 拒收對話裡的思考：思考的簽章認它前面的每一個字，前面改過
/// （接著做時換了偏好、遮掉後來才認出的秘密）就對不上。同一段對話馬上重送
/// 時，[AiChatClient] 會請它丟掉對不上的思考。
class AiThinkingMismatch extends AiServiceException {
  const AiThinkingMismatch(super.message, {super.usage})
    : super(estimated: false);

  @override
  Duration get resendWait => Duration.zero;
}

/// 送給服務的格式：OpenAI 相容的 `chat/completions`、OpenAI 官方的
/// `responses`、Claude 原生的 `messages`（[AiChatClient.wireOf]）。
enum AiWire { chat, responses, messages }

/// 一次呼叫的界線（`agent-harness` 技能的迴圈旋鈕），預設值的依據寫在
/// [AiAgentKnobs]。
typedef AiCallLimits = ({
  Duration stall,
  Duration total,
  int maxOutputChars,
  int repeatedSentences,
});

/// 呼叫使用者自己的 OpenAI 相容服務（ADR 0054），串流接收：不串流時分不出
/// 是斷線還是還在生成。服務不理 `stream`、回整份 JSON 的也照收。不經過書源
/// 的網路設定（Cookie、書源的標頭、限流），送的只有對話。
///
/// 一般走 `chat/completions`；服務網址是 OpenAI 官方時走 `responses`、
/// Anthropic 官方時走 Claude 的 `messages`（[wireOf]）。
class AiChatClient {
  AiChatClient(this.service, {Dio? dio, this._conversationId})
    : _dio =
          dio ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 20),
              sendTimeout: const Duration(seconds: 60),
            ),
          );

  final AiService service;
  final Dio _dio;

  // 沒有提供對話識別時維持原本的行為。只有支援的端點會收到標籤。
  final String? _conversationId;
  late final String _opencodeSession =
      'ses_${_conversationId ?? const Uuid().v4()}';

  /// 這段對話要請 Claude 丟掉對不上的思考（[complete]）：服務不記得，每次
  /// 都要請。
  bool _dropsThinking = false;

  /// 這個服務網址用哪一種格式：OpenAI 官方走 `responses`；Anthropic 官方走
  /// Claude 原生的 `messages`（它的 OpenAI 相容層官方定位是測試用，不交回
  /// 思考、不打快取）；其他都是 `chat/completions`。
  static AiWire wireOf(String baseUrl) =>
      switch (Uri.tryParse(_base(baseUrl))?.host) {
        'api.openai.com' => AiWire.responses,
        'api.anthropic.com' => AiWire.messages,
        _ => AiWire.chat,
      };

  /// 服務網址去掉結尾的 `/` 與使用者多填的 `/chat/completions`、
  /// `/responses`、`/messages`。
  static String _base(String baseUrl) {
    var url = baseUrl.trim();
    while (url.endsWith('/')) {
      url = url.substring(0, url.length - 1);
    }
    for (final tail in const ['/chat/completions', '/responses', '/messages']) {
      if (url.endsWith(tail)) return url.substring(0, url.length - tail.length);
    }
    return url;
  }

  /// 送出的網址：服務網址後面接 `/chat/completions`（OpenAI 官方接
  /// `/responses`、Anthropic 官方接 `/messages`）；使用者已經填到這一段的
  /// 不重複接。
  static String endpoint(String baseUrl) =>
      '${_base(baseUrl)}/${switch (wireOf(baseUrl)) {
        AiWire.chat => 'chat/completions',
        AiWire.responses => 'responses',
        AiWire.messages => 'messages',
      }}';

  /// Claude 的 API 版本（`anthropic-version` 標頭）。
  static const String anthropicVersion = '2026-10-21';

  /// 送給服務的金鑰標頭：Anthropic 官方用 `x-api-key` 加 API 版本，其他用
  /// `Authorization: Bearer`。沒有金鑰（本機服務）不送。
  Map<String, String> _keyHeaders(AiWire wire) => switch (wire) {
    AiWire.messages => {
      if (service.apiKey.isNotEmpty) 'x-api-key': service.apiKey,
      'anthropic-version': anthropicVersion,
    },
    _ => {
      if (service.apiKey.isNotEmpty)
        'Authorization': 'Bearer ${service.apiKey}',
    },
  };

  /// 服務列出的模型（OpenAI 相容的 `GET 服務網址/models`），照服務給的順序；
  /// AI 服務頁的模型選單用。不用金鑰也列得出的服務（OpenCode Go）照樣送
  /// 金鑰，各家都認。Anthropic 一頁預設只給 20 個，要一頁 100 個。
  Future<List<String>> listModels() async {
    final wire = wireOf(service.baseUrl);
    final uri = Uri.tryParse(
      '${_base(service.baseUrl)}/models'
      '${wire == AiWire.messages ? '?limit=100' : ''}',
    );
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      throw const AiServiceException('服務網址不對');
    }
    final Response<dynamic> response;
    try {
      response = await _dio.getUri<dynamic>(
        uri,
        options: Options(
          receiveTimeout: const Duration(seconds: 15),
          headers: {
            ..._keyHeaders(wire),
            'User-Agent': 'NightReader-AIRepair/1.0',
          },
        ),
      );
    } on DioException catch (error) {
      final status = error.response?.statusCode;
      throw AiServiceException(
        status == null ? '連不上服務：${error.type.name}' : '服務回了 $status',
      );
    }
    var data = response.data;
    if (data is String) {
      try {
        data = jsonDecode(data);
      } on FormatException {
        throw const AiServiceException('服務回的模型清單讀不懂');
      }
    }
    final list = data is Map ? data['data'] : null;
    if (list is! List) throw const AiServiceException('服務回的模型清單讀不懂');
    return [
      for (final item in list)
        if (item is Map && item['id'] is String) item['id'] as String,
    ];
  }

  /// 不串流的回應最多收多少位元組：書源 JSON 加說明遠小於這個；再多就是
  /// 服務出了狀況，收下來只會佔滿記憶體。
  static const int maxResponseBytes = 2 * 1024 * 1024;

  /// 送出 [messages]，傳回 AI 回的話、呼叫的工具與思考。給了 [tools] 時帶上
  /// 工具清單，要不要呼叫由模型決定（不送 `tool_choice`，ADR 0054）：模型照
  /// 它訓練時的方式呼叫工具，服務解析好再交給我們。[limits] 沒給時用
  /// [AiAgentKnobs.call]。
  ///
  /// 不送 `temperature`（用模型預設）與 `max_tokens`（OpenAI 的新模型只認
  /// `max_completion_tokens`，送錯會被拒）：輸出上限在這裡數收到的字。
  /// Claude 規定要送 `max_tokens`，只對它送（[anthropicMaxTokens]）。
  ///
  /// 一時的錯這裡不重送，由迴圈補送一次（[AiServiceException.resendWait]）。
  /// Claude 說對話裡的思考對不上（[AiThinkingMismatch]）時，請它丟掉對不上的
  /// 再送一次，這段對話之後都這樣送（[AiMessage.dropsThinking]）；迴圈送來的
  /// （[AiAgentMessages]）由迴圈送這一次。
  Future<AiReply> complete(
    List<AiMessage> messages, {
    List<AiTool> tools = const [],
    CancelToken? cancelToken,
    AiCallLimits? limits,
  }) async {
    _dropsThinking =
        _dropsThinking || messages.any((message) => message.dropsThinking);
    if (_dropsThinking) return _send(messages, tools, cancelToken, limits);
    try {
      return await _send(messages, tools, cancelToken, limits);
    } on AiThinkingMismatch {
      _dropsThinking = true;
      if (messages is AiAgentMessages) rethrow;
      return _send(messages, tools, cancelToken, limits);
    }
  }

  Future<AiReply> _send(
    List<AiMessage> messages,
    List<AiTool> tools,
    CancelToken? cancelToken,
    AiCallLimits? limits,
  ) async {
    if (cancelToken?.cancelError case final cancelled?) throw cancelled;
    final bounds = limits ?? AiAgentKnobs.call;
    final guard = CancelToken();
    unawaited(
      cancelToken?.whenCancel.then((_) {
        if (!guard.isCancelled) guard.cancel('已停止');
      }),
    );
    final uri = Uri.tryParse(endpoint(service.baseUrl));
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      throw const AiServiceException('服務網址不對，要以 https:// 開頭');
    }
    final wire = wireOf(service.baseUrl);
    final watch = Stopwatch()..start();
    final reader = _StreamReader(
      bounds,
      wire: wire,
      apiKey: service.apiKey,
      promptChars: messages.fold(
        0,
        (sum, m) =>
            sum +
            m.content.length +
            m.reasoning.length +
            m.toolCalls.fold(0, (n, call) => n + call.arguments.length),
      ),
    );
    Timer? stall;
    Timer? total;
    AiServiceException? stopped;
    void stop(AiServiceException reason) {
      stopped ??= reason;
      if (!guard.isCancelled) guard.cancel(reason.message);
    }

    void armStall() {
      stall?.cancel();
      stall = Timer(bounds.stall, () {
        stop(
          AiStalled(
            'AI 服務 ${bounds.stall.inSeconds} 秒沒有送任何資料',
            usage: reader.estimate,
            estimated: reader.estimated,
          ),
        );
      });
    }

    total = Timer(bounds.total, () {
      stop(
        reader.hasOutput
            ? AiRunaway(
                'AI 回覆超過 ${bounds.total.inSeconds} 秒還在輸出',
                tail: reader.tail,
                usage: reader.estimate,
                estimated: reader.estimated,
              )
            : AiStalled(
                'AI 服務 ${bounds.total.inSeconds} 秒都沒有回覆',
                usage: reader.estimate,
                estimated: reader.estimated,
              ),
      );
    });
    armStall();
    try {
      final Response<ResponseBody> response;
      try {
        response = await _dio.postUri<ResponseBody>(
          uri,
          data: switch (wire) {
            AiWire.chat => _chatBody(messages, tools),
            AiWire.responses => _responsesBody(messages, tools),
            AiWire.messages => _messagesBody(messages, tools),
          },
          options: Options(
            headers: {
              ..._keyHeaders(wire),
              if (wire == AiWire.messages)
                if (_anthropicBetas case final betas when betas.isNotEmpty)
                  'anthropic-beta': betas.join(','),
              // OpenCode Go 必須帶 session；一般額度也能用來維持路由與快取。
              // 僅對 OpenCode 官方推理端點送出，不影響其他相容服務。
              if (uri.host == 'opencode.ai' &&
                  uri.path.startsWith('/inference/')) ...{
                'x-opencode-session': _opencodeSession,
                'User-Agent': 'NightReader-AIRepair/1.0',
              },
            },
            contentType: Headers.jsonContentType,
            responseType: ResponseType.stream,
            validateStatus: (_) => true,
          ),
          cancelToken: guard,
        );
      } on DioException catch (error) {
        if (stopped case final reason?) throw reason;
        if (CancelToken.isCancel(error)) rethrow;
        throw AiServiceException(switch (error.type) {
          DioExceptionType.connectionTimeout ||
          DioExceptionType.sendTimeout ||
          DioExceptionType.receiveTimeout => 'AI 服務太久沒回應',
          _ => '連不上 AI 服務（${uri.host}）',
        }, retryable: error.type != DioExceptionType.badCertificate);
      }
      final status = response.statusCode ?? 0;
      final body = response.data!;
      final type = response.headers.value(Headers.contentTypeHeader) ?? '';
      final badStatus = status < 200 || status >= 300;
      final streamed = !badStatus && type.contains('event-stream');
      Duration? firstData;
      final bytes = <int>[];
      final decoder = utf8.decoder.startChunkedConversion(reader);
      DioExceptionType? disconnect;
      try {
        await for (final chunk in body.stream) {
          firstData ??= watch.elapsed;
          armStall();
          if (!streamed) {
            bytes.addAll(chunk);
            if (bytes.length > maxResponseBytes) {
              throw const AiServiceException('AI 回的內容太長');
            }
          } else {
            decoder.add(chunk);
            if (reader.runaway case final reason?) throw reason;
            if (reader.done) break;
          }
        }
        decoder.close();
      } on FormatException {
        reader.malformed();
      } on IOException {
        // 連線套件也可能原樣轉交系統的斷線錯誤。和提早關閉一樣，
        // 讓下面先處理停止、已收到的結尾和服務錯誤。
        disconnect = DioExceptionType.connectionError;
      } on DioException catch (error) {
        if (stopped == null && CancelToken.isCancel(error)) rethrow;
        disconnect = error.type;
      }
      if (stopped case final reason?
          when reader.problem == null && !reader.ended) {
        throw reason;
      }
      final data = streamed ? null : _json(bytes);
      if (badStatus) {
        reader.readUsage(data);
      } else if (!streamed && (disconnect == null || data != null)) {
        // 非串流的尾端斷線時，讀得懂的用量、錯誤與輸出上限仍有效。
        reader.whole(data);
      }
      if (cancelToken?.cancelError case final cancelled?) throw cancelled;
      final canRetry = disconnect != DioExceptionType.badCertificate;
      if (badStatus) {
        var failure = _failure(status, data, service.apiKey);
        if (disconnect == null && wire == AiWire.messages && status == 400) {
          // 官方說這個錯只能認這句話，其他的字會改。
          if (data case {'error': {'message': final String message}}
              when message.contains(
                'The block is bound to a different conversation',
              )) {
            throw AiThinkingMismatch(failure, usage: reader.usage);
          }
        }
        final retryable = canRetry && _retryable(data, status: status);
        final retryAfter = retryable
            ? _retryAfter(response.headers['retry-after']?.firstOrNull)
            : null;
        if (retryAfter != null && retryAfter > AiAgentKnobs.resendWaitLimit) {
          failure =
              '$failure（服務要求約 ${(retryAfter.inSeconds / 60).ceil()} 分鐘後再試）';
        }
        throw AiServiceException(
          failure,
          retryable: retryable,
          retryAfter: retryAfter,
          usage: reader.usage,
          estimated: false,
        );
      }
      if (reader.pendingServiceLimit) throw reader.serviceLimitError;
      if (reader.problem case final problem?) {
        throw AiServiceException(
          _withoutKey(problem.message, service.apiKey),
          retryable: problem.retryable,
          usage: reader.estimate,
          estimated: reader.estimated,
        );
      }
      if (reader.runaway case final reason?) throw reason;
      // 串流能用正式結尾確認收完。整份回覆要等傳輸成功，才可交出工具。
      if (!reader.ended || !streamed && disconnect != null) {
        throw AiServiceException(
          'AI 服務的連線中斷了',
          retryable: canRetry,
          usage: reader.estimate,
          estimated: reader.estimated,
        );
      }
      if (reader.hasIncompleteCall) {
        throw AiServiceException(
          'AI 服務的工具呼叫沒有收完整',
          usage: reader.estimate,
          estimated: reader.estimated,
        );
      }
      final content = reader.content.toString();
      final toolCalls = reader.toolCalls;
      if (content.trim().isEmpty && toolCalls.isEmpty) {
        throw AiEmptyReply(usage: reader.usage);
      }
      return AiReply(
        content: content,
        toolCalls: toolCalls,
        reasoning: reader.reasoning.toString(),
        reasoningDetails: reader.reasoningDetails,
        responseItems: reader.responseItems,
        usage: reader.usage,
        firstData: firstData ?? watch.elapsed,
        dropsThinking: _dropsThinking,
      );
    } on DioException catch (error) {
      if (CancelToken.isCancel(error) && stopped == null) {
        if (reader.usage case final reported?) {
          throw AiCallCancelled(error, reported);
        }
        rethrow;
      }
      if (stopped case final reason?) throw reason;
      throw AiServiceException('連不上 AI 服務（${uri.host}）', retryable: true);
    } finally {
      stall?.cancel();
      total.cancel();
      if (reader.done && !guard.isCancelled) guard.cancel('已收完');
    }
  }

  /// `chat/completions` 的請求。
  Map<String, Object?> _chatBody(List<AiMessage> messages, List<AiTool> tools) {
    final withReasoning = messages.any(
      (m) => m.role == 'assistant' && m.reasoning.isNotEmpty,
    );
    return {
      'model': service.model,
      if (_conversationId != null &&
          Uri.tryParse(service.baseUrl)?.host == 'openrouter.ai')
        'session_id': _conversationId,
      'messages': [
        for (final message in messages)
          message.toJson(withReasoning: withReasoning),
      ],
      if (tools.isNotEmpty) 'tools': aiToolsJson(tools),
      'stream': true,
      // 串流時用量只在要了才給（OpenAI、DeepSeek）；修復頁的 AI 用量靠它。
      'stream_options': {'include_usage': true},
      if (service.effort.isNotEmpty) 'reasoning_effort': service.effort,
    };
  }

  /// OpenAI `responses` 的請求：不存在 OpenAI 那邊（`store: false`），每輪送
  /// 整段對話；思考加密交回、原樣送回。工具不用嚴格模式：嚴格模式要每個
  /// 物件都列出全部欄位、全部必填，夜讀的參數多半可以不給。
  Map<String, Object?> _responsesBody(
    List<AiMessage> messages,
    List<AiTool> tools,
  ) => {
    'model': service.model,
    'input': responsesInput(messages),
    'prompt_cache_key': ?_conversationId,
    if (tools.isNotEmpty)
      'tools': [
        for (final tool in tools)
          {
            'type': 'function',
            'name': tool.name,
            'description': tool.description,
            'parameters': tool.parameters.isEmpty
                ? const {'type': 'object', 'properties': <String, Object?>{}}
                : tool.parameters,
            'strict': false,
          },
      ],
    'stream': true,
    'store': false,
    'include': ['reasoning.encrypted_content'],
    if (service.effort.isNotEmpty) 'reasoning': {'effort': service.effort},
  };

  /// Claude 一次回覆的輸出上限（`max_tokens`，含思考）：Claude 規定要送；
  /// 取串流時建議的值，夠寬，失控照樣由 [AiCallLimits.maxOutputChars] 數字
  /// 攔下。
  static const int anthropicMaxTokens = 64000;

  /// 接受官方「拒答時改用備援模型」（`fallbacks: "default"`）的模型。其他
  /// 模型送了會被拒，不送；拒答時照 [_StreamReader.problem] 回報。
  static const Set<String> anthropicFallbackModels = {
    'claude-fable-5',
    'claude-fable-5-1',
    'claude-fable-5-2',
    'claude-mythos-5-1',
    'claude-mythos-5-2',
    'claude-opus-5',
    'claude-opus-5-5',
    'claude-opus-5-6',
    'claude-sonnet-5-5',
    'claude-sonnet-5-6',
  };

  List<String> get _anthropicBetas => [
    if (anthropicFallbackModels.contains(service.model))
      'server-side-fallback-2026-07-01',
    if (_dropsThinking) 'thinking-binding-controls-2026-08-01',
  ];

  /// Claude `messages` 的請求：每輪送整段對話；思考開摘要（不開的話長思考
  /// 一個字都不出，會被當成卡住整段重送），帶簽章的思考區塊原樣送回；整段
  /// 對話打快取，多輪的開頭不重算。思考程度送 `output_config.effort`。
  Map<String, Object?> _messagesBody(
    List<AiMessage> messages,
    List<AiTool> tools,
  ) {
    final (:system, :turns) = anthropicInput(messages);
    return {
      'model': service.model,
      'max_tokens': anthropicMaxTokens,
      // 提示與工具清單每件都一樣，另外標一個快取點：整段對話的那一個只在
      // 同一串對話裡找得到。
      if (system.isNotEmpty)
        'system': [
          {
            'type': 'text',
            'text': system,
            'cache_control': const {'type': 'ephemeral'},
          },
        ],
      'messages': turns,
      if (tools.isNotEmpty)
        'tools': [
          for (final tool in tools)
            {
              'name': tool.name,
              'description': tool.description,
              'input_schema': tool.parameters.isEmpty
                  ? const {'type': 'object', 'properties': <String, Object?>{}}
                  : tool.parameters,
            },
        ],
      'thinking': {
        'type': 'adaptive',
        'display': 'summarized',
        if (_dropsThinking)
          'block_binding': const {'prefix_mismatch_behavior': 'drop_block'},
      },
      if (service.effort.isNotEmpty)
        'output_config': {'effort': service.effort},
      'cache_control': const {'type': 'ephemeral'},
      if (anthropicFallbackModels.contains(service.model))
        'fallbacks': 'default',
      'stream': true,
    };
  }

  /// 對話換成 Claude 的 `system` 與 `messages`：開頭的系統訊息放 `system`；
  /// AI 的回覆有原本的內容區塊就照樣送回（帶簽章的思考在裡面），沒有的照話與
  /// 工具呼叫組出來（別家的思考文字沒有 Claude 的簽章，不送）；工具結果與
  /// 接著的使用者訊息合成一則（Claude 規定工具結果放在下一則使用者訊息、
  /// 排在最前面）；空的話不送（Claude 不收空的文字區塊）。
  static ({String system, List<Map<String, Object?>> turns}) anthropicInput(
    List<AiMessage> messages,
  ) {
    final system = <String>[];
    final turns = <Map<String, Object?>>[];
    void add(String role, List<Object?> blocks) {
      if (blocks.isEmpty) return;
      final last = turns.lastOrNull;
      if (last != null && last['role'] == role) {
        (last['content']! as List<Object?>).addAll(blocks);
      } else {
        turns.add({
          'role': role,
          'content': [...blocks],
        });
      }
    }

    Map<String, Object?> text(String value) => {'type': 'text', 'text': value};
    for (final message in messages) {
      switch (message.role) {
        case 'system' when turns.isEmpty:
          if (message.content.isNotEmpty) system.add(message.content);
        case 'assistant' when message.responseItems.isNotEmpty:
          add('assistant', [
            for (final item in message.responseItems)
              if (item is Map<String, Object?>) item,
          ]);
        case 'assistant':
          add('assistant', [
            if (message.content.isNotEmpty) text(message.content),
            for (final call in message.toolCalls)
              {
                'type': 'tool_use',
                'id': call.id,
                'name': call.name,
                'input': _toolInput(call.arguments),
              },
          ]);
        case 'tool':
          add('user', [
            {
              'type': 'tool_result',
              'tool_use_id': message.toolCallId,
              if (message.content.isNotEmpty) 'content': message.content,
            },
          ]);
        default:
          if (message.content.isNotEmpty) add('user', [text(message.content)]);
      }
    }
    return (system: system.join('\n\n'), turns: turns);
  }

  /// 工具呼叫的參數字串換成物件：Claude 的 `tool_use` 收物件。讀不懂或不是
  /// 物件的當空物件（只在把別家服務的對話換給 Claude 時走到）。
  static Map<String, Object?> _toolInput(String arguments) {
    try {
      if (jsonDecode(arguments) case final Map<String, Object?> input) {
        return input;
      }
    } on FormatException {
      // 當空物件。
    }
    return const {};
  }

  /// 對話換成 `responses` 的輸入項目：AI 的回覆有原本的輸出項目就照樣送回
  /// （順序不動，加密的思考也在裡面），沒有的照話與工具呼叫組出來。
  static List<Map<String, Object?>> responsesInput(List<AiMessage> messages) =>
      [
        for (final message in messages)
          ...switch (message.role) {
            'assistant' when message.responseItems.isNotEmpty => [
              for (final item in message.responseItems)
                if (item is Map<String, Object?>) item,
            ],
            'assistant' => [
              if (message.content.isNotEmpty)
                {'role': 'assistant', 'content': message.content},
              for (final call in message.toolCalls)
                {
                  'type': 'function_call',
                  'call_id': call.id,
                  'name': call.name,
                  'arguments': call.arguments,
                },
            ],
            'tool' => [
              {
                'type': 'function_call_output',
                'call_id': message.toolCallId,
                'output': message.content,
              },
            ],
            final role => [
              {'role': role, 'content': message.content},
            ],
          },
      ];

  static Object? _json(List<int> bytes) {
    try {
      return jsonDecode(utf8.decode(bytes));
    } on FormatException {
      return null;
    }
  }

  /// Claude 的用量：`input_tokens` 不含快取讀到與寫入的部分，加回去才是
  /// 送出的全部（同其他服務的 prompt）。有備援明細時，最外層只表示最後
  /// 一次。這裡合計各次實際用量，和服務是否計費分開。
  static AiUsage anthropicUsageOf(Map<dynamic, dynamic> usage) {
    final iterations = usage['iterations'];
    final attempts = iterations is List && iterations.isNotEmpty
        ? iterations.whereType<Map>()
        : [usage];
    int read(String key) => attempts.fold<int>(
      0,
      (total, attempt) =>
          total +
          switch (attempt[key]) {
            final num value => value.toInt(),
            _ => 0,
          },
    );
    final cached = read('cache_read_input_tokens');
    return (
      prompt:
          read('input_tokens') + cached + read('cache_creation_input_tokens'),
      cached: cached,
      completion: read('output_tokens'),
      reasoning: 0,
    );
  }

  /// 回應裡的用量；沒有的欄位當 0。`chat/completions` 與 `responses` 的
  /// 欄位名不同，兩種都認。
  static AiUsage usageOf(Object? data) {
    int read(Object? value) => value is num ? value.toInt() : 0;
    Object? inner(Object? map, String key) => map is Map ? map[key] : null;
    final usage = switch (data) {
      {'usage': final Map<String, dynamic> usage} => usage,
      _ => const <String, dynamic>{},
    };
    return (
      prompt: read(usage['prompt_tokens'] ?? usage['input_tokens']),
      cached: read(
        usage['prompt_cache_hit_tokens'] ??
            inner(usage['prompt_tokens_details'], 'cached_tokens') ??
            inner(usage['input_tokens_details'], 'cached_tokens'),
      ),
      completion: read(usage['completion_tokens'] ?? usage['output_tokens']),
      reasoning: read(
        inner(usage['completion_tokens_details'], 'reasoning_tokens') ??
            inner(usage['output_tokens_details'], 'reasoning_tokens'),
      ),
    );
  }

  /// `Retry-After`：幾秒之後，或一個時刻（過了就是現在）。讀不懂當沒說。
  static Duration? _retryAfter(String? header) {
    final text = header?.trim() ?? '';
    if (RegExp(r'^\d+$').hasMatch(text)) {
      const most = 365 * 24 * 60 * 60;
      return Duration(seconds: int.tryParse(text)?.clamp(0, most) ?? most);
    }
    try {
      final left = HttpDate.parse(text).difference(DateTime.now());
      return left.isNegative ? Duration.zero : left;
    } on HttpException {
      return null;
    } on FormatException {
      return null;
    }
  }

  /// 服務的錯誤訊息有時把收到的金鑰原樣回顯（「Incorrect API key provided:
  /// sk-…」）：錯誤離開這裡之前換掉，畫面、紀錄與結果都看不到。
  static String _withoutKey(String text, String key) {
    if (key.isEmpty) return text;
    final hidden = hideSecrets(text, {key});
    if (!hidden.contains('%')) return hidden;
    // 只統一網址跳脫碼的大小寫，金鑰本身仍要逐字相同。空格可能是 + 或 %20。
    final normalized = hidden.replaceAllMapped(
      RegExp(r'%[0-9a-fA-F]{2}'),
      (match) => match[0]!.toUpperCase(),
    );
    final safe = normalized
        .replaceAll(Uri.encodeQueryComponent(key), aiRepairRedacted)
        .replaceAll(Uri.encodeComponent(key), aiRepairRedacted);
    return safe == normalized ? hidden : safe;
  }

  /// 只認服務明示的暫時性錯誤，不從錯誤文字猜。額度與認證錯誤優先。
  static bool _retryable(Object? data, {int? status}) {
    bool temporary(int? value) =>
        value == 408 ||
        value == 429 ||
        value != null && value >= 500 && value < 600;
    final failure = data is Map ? data['error'] ?? data : data;
    if (failure is! Map) return temporary(status);
    final codes = [
      for (final key in ['code', 'type', 'status'])
        if (failure[key] case final Object code) '$code',
    ];
    if (failure['details'] case {
      'error_code': 'enforced_spend_limit_reached',
    }) {
      return false;
    }
    if (codes.any(
      const {
        'insufficient_quota',
        'authentication_error',
        'invalid_api_key',
        'permission_error',
        '401',
        '402',
        '403',
      }.contains,
    )) {
      return false;
    }
    if (status != null) return temporary(status);
    return codes.any(
      (code) =>
          temporary(int.tryParse(code)) ||
          const {
            'overloaded_error',
            'api_error',
            'timeout_error',
            'rate_limit_error',
            'server_error',
            'rate_limit_exceeded',
          }.contains(code),
    );
  }

  static String _failure(int status, Object? data, String key) {
    final detail = switch (data) {
      {'error': {'message': final String message}} => message,
      {'error': final String message} => message,
      {'message': final String message} => message,
      _ => null,
    };
    final reason = switch (status) {
      401 || 403 => '金鑰不對或沒有權限',
      404 => '服務網址或模型名稱不對',
      402 => '額度用完',
      429 => '請求太頻繁或額度用完',
      _ => 'AI 服務出錯（$status）',
    };
    if (detail == null || detail.trim().isEmpty) return reason;
    // 先換掉金鑰再截短：截掉一半的金鑰認不出來。
    final short = _withoutKey(
      detail,
      key,
    ).trim().replaceAll(RegExp(r'\s+'), ' ');
    return '$reason：${short.length > 120 ? '${short.substring(0, 120)}…' : short}';
  }
}

/// 一律照做的迴圈機制用的數值（`agent-harness` 技能的旋鈕）。修復紀錄的開頭
/// 寫下實際生效的值。
abstract final class AiAgentKnobs {
  /// 一次呼叫：
  /// - 60 秒沒有任何資料（思考片段也算）就是卡住：技能的預設。
  /// - 總時限 300 秒：技能的預設；2026-11-10 對 12 個網站實跑時
  ///   最長的一輪不到 2 分鐘（當時的接收逾時是 4 分鐘，沒有碰到過）。
  /// - 輸出上限 10 萬字：技能的預設是 24,576 token，這裡數收到的字（不送
  ///   `max_tokens`）。中文約一字一 token、英文約四字母一 token，取英文那
  ///   一頭，寧可寬：正常輸出撞到上限會被當成失控重跑到失敗。一個書源的
  ///   改動加說明不到 1 萬字。
  /// - 連續 30 句都是前面出現過的句子是失控：技能的預設。
  ///
  /// 2026-11-12 量過（10 份完整紀錄、218 個正常回合）：
  /// 正常回合最長輸出 15,595 字、最久 52 秒、第一段資料最慢 7.9 秒、最長連續
  /// 重複 10 句；兩次失控都是一直重複同一串標記，撞到 30 句。四個值都比正常
  /// 的最大值寬，不調。
  static const AiCallLimits call = (
    stall: Duration(seconds: 60),
    total: Duration(seconds: 300),
    maxOutputChars: 100000,
    repeatedSentences: 30,
  );

  /// 一件最多幾輪（技能的預設；之後照紀錄裡實際用到的輪數調）。
  static const int maxRounds = 36;

  /// 剩這麼多輪時，結果後面附上「剩 N 輪」。
  static const int warnRoundsLeft = 5;

  /// 一件含第一次最多跑幾次。技能的預設是 3；使用者 2026-11-12 看了實跑
  /// （一個書源第 1 次 36 輪沒結果，再跑兩次多半一樣白燒）要先只跑一次，
  /// 等一次跑得通再談。
  static const int attempts = 1;

  /// 一輪問到一時的錯（卡住、斷線、太頻繁、服務忙）時補送一次，還是不行才
  /// 停。服務沒說多久再送時等 [resendDelay]；說要等超過 [resendWaitLimit]
  /// 的不自動等，交給使用者決定何時繼續。
  static Duration get resendDelay => debugResendDelay ?? _resendDelay;
  static const Duration _resendDelay = Duration(seconds: 3);
  static const Duration resendWaitLimit = Duration(seconds: 60);

  /// 測試不真的等。
  @visibleForTesting
  static Duration? debugResendDelay;

  /// 判未收斂的門檻（技能的預設）：連續幾輪沒有呼叫工具、連續幾次工具呼叫讀不懂、
  /// 同樣的指令與參數第幾次、交出連續被退幾次就整件重跑。
  static const int noCommandLimit = 3;
  static const int badCommandLimit = 3;
  static const int sameCallLimit = 4;
  static const int rejectionLimit = 5;

  /// 寫進紀錄開頭的一行。
  static String get summary =>
      '卡住 ${call.stall.inSeconds} 秒、單次總時限 ${call.total.inSeconds} 秒、'
      '輸出上限 ${call.maxOutputChars} 字、重複 ${call.repeatedSentences} 句算失控、'
      '每件最多 $maxRounds 輪、剩 $warnRoundsLeft 輪起提醒、含第一次跑 $attempts 次、'
      '未收斂：沒有呼叫工具連續 $noCommandLimit 輪、呼叫讀不懂連續 $badCommandLimit 次、'
      '同樣參數第 $sameCallLimit 次、交出連續被退 $rejectionLimit 次、'
      '一時的錯每輪補送一次、思考原樣放回對話';
}

/// 接收中的一個工具呼叫：編號與名稱用換的（服務每段都重送時不會接成
/// `fetchfetch`），參數用接的，同 OpenAI 官方套件。
final class _Call {
  String id = '';
  String name = '';
  final StringBuffer arguments = StringBuffer();
  final Map<String, Object?> extra = {};
}

/// 相容服務可能只給結束原因。等後面的用量或結尾標記，連線關閉也可收尾。
enum _StreamEnd { reading, finishReason, done }

/// 讀 `text/event-stream`：每行 `data: {...}`，`[DONE]` 結束。邊讀邊數輸出
/// 的字與重複的句子，本機判定失控（[runaway]）就立刻停掉連線。
/// [wire] 是 `responses` 與 Claude `messages` 時讀它們的事件（每筆資料帶
/// `type`），否則是 `chat/completions` 的片段。
final class _StreamReader implements Sink<String> {
  _StreamReader(
    this.limits, {
    required this.wire,
    required this.apiKey,
    required this.promptChars,
  });

  final AiCallLimits limits;
  final AiWire wire;
  final String apiKey;

  /// 送出的對話共幾字，估用量用（[estimate]）。
  final int promptChars;
  final StringBuffer content = StringBuffer();
  final StringBuffer reasoning = StringBuffer();

  /// 工具呼叫照收到的順序；[_byIndex] 是服務標的第幾個（`chat/completions`
  /// 的 `index`、`responses` 的 `output_index`、Claude 內容區塊的 `index`）。
  final List<_Call> _calls = [];
  final Map<int, _Call> _byIndex = {};

  /// OpenRouter 的 `reasoning_details`，照它的官方套件接起來。
  final List<Map<String, Object?>> reasoningDetails = [];

  /// `responses` 的輸出項目，照 `output_index`；Claude 的內容區塊，照
  /// `index`。
  final Map<int, Map<String, Object?>> _items = {};
  AiUsage? usage;
  ({String message, bool retryable})? problem;

  void _reject(String message, {bool retryable = false}) {
    if (problem == null || problem!.retryable && !retryable) {
      problem = (message: message, retryable: retryable);
    }
  }

  void malformed() => _reject('AI 服務回的內容讀不懂');

  void _failed(Object failure) {
    final message = switch (failure) {
      {'message': final String text} || final String text => text,
      _ => '',
    };
    _reject(
      message.isEmpty ? 'AI 服務出錯' : 'AI 服務出錯：$message',
      retryable: AiChatClient._retryable(failure),
    );
  }

  /// Claude 的用量分在開始與結束兩個事件裡，接起來。
  final Map<dynamic, dynamic> _anthropicUsage = {};
  AiRunaway? runaway;

  /// 服務報上限時這輪就失敗。還沒收到結尾的串流只收尾和用量，
  /// 等到收完、逾時或斷線才決定是否要估算。
  bool pendingServiceLimit = false;

  void _serviceLimit() {
    if (done) {
      runaway ??= serviceLimitError;
    } else {
      pendingServiceLimit = true;
    }
  }

  AiRunaway get serviceLimitError => AiRunaway(
    'AI 回覆碰到服務的單次輸出上限',
    tail: tail,
    usage: estimate,
    estimated: estimated,
  );

  String _pending = '';
  String _sentence = '';
  final Set<String> _seen = {};
  int _repeats = 0;

  /// 已知結束原因或收到結尾標記。`responses` 是結束事件（完成、沒
  /// 完成或失敗），Claude 是 `message_stop`，`chat/completions` 是結束原因
  /// （`finish_reason`）或 `[DONE]`：相容服務有的只給其中一個。
  _StreamEnd _end = _StreamEnd.reading;
  bool get ended => pendingServiceLimit || _end != _StreamEnd.reading;
  bool get done => _end == _StreamEnd.done;

  /// 以最後要送回的區塊核對呼叫。備援模型已放棄的工具不在這裡。
  bool get hasIncompleteCall =>
      _calls.any(
        (call) =>
            call.name.trim().isEmpty || wire != AiWire.chat && call.id.isEmpty,
      ) ||
      _byIndex.keys.any(
        (i) => switch (wire) {
          AiWire.chat => false,
          AiWire.messages => _items[i]?['input'] is! Map,
          AiWire.responses => _items[i]?['arguments'] is! String,
        },
      );

  bool get hasOutput =>
      content.isNotEmpty || reasoning.isNotEmpty || _calls.isNotEmpty;

  /// 呼叫的工具，照收到的順序。服務沒給編號的（Gemini 曾經給空的）補一個：
  /// 工具結果要照編號接回去。
  List<AiToolCall> get toolCalls => [
    for (final call in _calls)
      AiToolCall(
        id: call.id.isNotEmpty
            ? call.id
            : (call.id = 'call_${const Uuid().v4()}'),
        name: call.name,
        arguments: call.arguments.toString(),
        extra: Map.unmodifiable(call.extra),
      ),
  ];

  List<Object?> get responseItems => [
    for (final index in _items.keys.toList()..sort()) _items[index],
  ];

  int get _argumentChars =>
      _calls.fold(0, (sum, call) => sum + call.arguments.length);

  /// 思考、回覆與工具呼叫各自的最後 1,000 字，分開標出來：看得出失控出在
  /// 哪一段。
  String get tail {
    String last(String text) {
      final safe = AiChatClient._withoutKey(text, apiKey);
      return safe.length <= 1000 ? safe : safe.substring(safe.length - 1000);
    }

    final calls = [for (final call in _calls) '${call.name} ${call.arguments}']
        .join('\n');
    return [
      if (reasoning.isNotEmpty) '思考的最後一段：\n${last('$reasoning')}',
      if (content.isNotEmpty) '回覆的最後一段：\n${last('$content')}',
      if (calls.isNotEmpty) '工具呼叫的最後一段：\n${last(calls)}',
    ].join('\n\n');
  }

  /// 還沒回完就斷了時的用量：服務回報過的照用；沒有輸出時是 null（多半還沒
  /// 開始計費）；其他照字數估，打中快取算 0。
  ///
  /// 每 token 算 2.5 字，寧可估多：2026-11-12 實跑
  /// 一個書源第 1 輪送出 23,786 字是 9,180 token（2.6
  /// 字），思考加回覆 2,776 字是 738 token（3.8 字）。
  AiUsage? get estimate {
    if (usage case final reported?) return reported;
    if (!hasOutput) return null;
    int tokens(int chars) => (chars / _charsPerToken).ceil();
    return (
      prompt: tokens(promptChars),
      cached: 0,
      completion: tokens(content.length + reasoning.length + _argumentChars),
      reasoning: tokens(reasoning.length),
    );
  }

  bool get estimated => usage == null && hasOutput;

  static const double _charsPerToken = 2.5;

  @override
  void add(String data) {
    final text = _pending + data;
    final lines = text.split('\n');
    _pending = lines.removeLast();
    for (final line in lines) {
      _line(line.trimRight());
    }
  }

  @override
  void close() {
    if (_pending.isNotEmpty) _line(_pending.trimRight());
    _pending = '';
  }

  void _line(String line) {
    if (done || !line.startsWith('data:')) return;
    final payload = line.substring(5).trim();
    if (payload == '[DONE]') {
      if (wire == AiWire.chat) _end = _StreamEnd.done;
      return;
    }
    if (payload.isEmpty) return;
    final Object? json;
    try {
      json = jsonDecode(payload);
    } on FormatException {
      return malformed();
    }
    if (json is! Map) return malformed();
    readUsage(json);
    if (wire == AiWire.messages && json['type'] == 'message_stop') {
      _end = _StreamEnd.done;
      return;
    }
    if (pendingServiceLimit) return;
    switch (wire) {
      case AiWire.chat:
        _chunk(json);
      case AiWire.responses:
        _event(json);
      case AiWire.messages:
        _claudeEvent(json);
    }
  }

  /// 整份 JSON 的回應（服務不理 `stream`）。
  void whole(Object? json) {
    if (json is! Map) return malformed();
    readUsage(json);
    _end = _StreamEnd.done;
    if (wire == AiWire.responses) {
      _completed(json, whole: true);
      return;
    }
    if (wire == AiWire.messages) {
      _claudeWhole(json);
      return;
    }
    _chunk(json);
  }

  /// 每段先取用量，再判斷錯誤。服務多次回報的是同一次請求的累計數。
  void readUsage(Object? data) {
    if (data case {'usage': final Map used} when used.isNotEmpty) {
      if (wire == AiWire.messages) {
        for (final MapEntry(:key, :value) in used.entries) {
          if (value != null) _anthropicUsage[key] = value;
        }
        usage = AiChatClient.anthropicUsageOf(_anthropicUsage);
      } else {
        usage = AiChatClient.usageOf(data);
      }
    }
  }

  // ---- chat/completions ----

  void _chunk(Map<dynamic, dynamic> json) {
    if (json['error'] case final Object failure) {
      return _failed(failure);
    }
    final choices = json['choices'];
    if (choices == null && json['usage'] is Map) return;
    if (choices is! List) return malformed();
    if (choices.isEmpty) return;
    if (choices.first is! Map) return malformed();
    final choice = choices.first as Map;
    final delta = choice['delta'] ?? choice['message'];
    if (delta is! Map && choice['finish_reason'] == null) return malformed();
    if (delta is Map) {
      // 結束原因後還可以有用量，不能再接新的內容或工具。
      if (_end == _StreamEnd.finishReason && delta.isNotEmpty) {
        return malformed();
      }
      if (delta['refusal'] case final String refusal when refusal.isNotEmpty) {
        _reject('AI 服務拒絕回答這個請求');
      }
      // DeepSeek 的 reasoning_content、OpenRouter 的 reasoning。
      final thought = delta['reasoning_content'] ?? delta['reasoning'];
      if (thought is String && thought.isNotEmpty) _out(reasoning, thought);
      if (delta['reasoning_details'] case final List<Object?> details) {
        for (final detail in details) {
          if (detail is Map) _detail(detail);
        }
      }
      final said = delta['content'];
      if (said is String && said.isNotEmpty) _out(content, said);
      final calls = delta['tool_calls'];
      if (calls != null && calls is! List) return malformed();
      if (calls is List) {
        for (final call in calls) {
          if (call is! Map) return malformed();
          _callPiece(call);
        }
      }
    }
    switch (choice['finish_reason']) {
      case null:
        break;
      case 'stop' || 'tool_calls' || 'function_call':
        if (!done) _end = _StreamEnd.finishReason;
      case 'length':
        _serviceLimit();
      case 'content_filter':
        _reject('AI 服務擋下了這次回覆');
      default:
        _reject('AI 回覆沒有正常結束');
    }
  }

  /// 一段工具呼叫。有 `index` 的照它（同一個位置來了另一個編號就是新的
  /// 呼叫）；沒有的（Gemini 曾經不給）看編號，新
  /// 編號是新的呼叫；編號也沒有時，帶名稱的是新的呼叫（後續的片段只帶參數），
  /// 其他接在最後一個後面。參數只數字數（輸出上限），不數重複的句子。
  void _callPiece(Map<dynamic, dynamic> call) {
    final index = call['index'];
    if (index != null && index is! int ||
        call['function'] != null && call['function'] is! Map) {
      return malformed();
    }
    final id = call['id'] is String ? call['id'] as String : '';
    final function = call['function'] is Map ? call['function'] as Map : null;
    if (function?['arguments'] != null && function?['arguments'] is! String) {
      return malformed();
    }
    final name = function?['name'] is String ? function!['name'] as String : '';
    final into = switch (index) {
      // 同一個位置換了編號是新的呼叫：有的服務每個呼叫都標 0。
      final int index
          when id.isEmpty ||
              _byIndex[index] == null ||
              _byIndex[index]!.id.isEmpty ||
              _byIndex[index]!.id == id =>
        _byIndex.putIfAbsent(index, _newCall),
      final int index => _byIndex[index] = _newCall(),
      _ when id.isNotEmpty =>
        _calls.where((c) => c.id == id).firstOrNull ?? _newCall(),
      _
          when name.isNotEmpty &&
              (_calls.isEmpty || _calls.last.name.isNotEmpty) =>
        _newCall(),
      _ => _calls.lastOrNull ?? _newCall(),
    };
    if (id.isNotEmpty) into.id = id;
    if (name.isNotEmpty) into.name = name;
    if (function?['arguments'] case final String arguments) {
      into.arguments.write(arguments);
    }
    for (final MapEntry(:key, :value) in call.entries) {
      if (key is String &&
          !const {'index', 'id', 'type', 'function'}.contains(key)) {
        into.extra[key] = value;
      }
    }
    _checkLength();
  }

  _Call _newCall() {
    final call = _Call();
    _calls.add(call);
    return call;
  }

  /// OpenRouter 的一段 `reasoning_details`：照它官方 AI SDK 套件的接法，不看
  /// `index`，看種類：思考文字接在最後一個還沒簽章的思考文字後面，簽章與格式
  /// 補上；摘要接在最後一個摘要後面；加密的各自一筆。
  void _detail(Map<dynamic, dynamic> piece) {
    final detail = {
      for (final MapEntry(:key, :value) in piece.entries)
        if (key is String) key: value,
    };
    final last = reasoningDetails.lastOrNull;
    switch (detail['type']) {
      case 'reasoning.text'
          when last != null &&
              last['type'] == 'reasoning.text' &&
              last['signature'] == null:
        last['text'] = '${last['text'] ?? ''}${detail['text'] ?? ''}';
        for (final key in const ['signature', 'format', 'id']) {
          if (detail[key] != null) last[key] ??= detail[key];
        }
      case 'reasoning.summary'
          when last != null && last['type'] == 'reasoning.summary':
        last['summary'] = '${last['summary'] ?? ''}${detail['summary'] ?? ''}';
      default:
        reasoningDetails.add(detail);
    }
  }

  // ---- responses ----

  /// `responses` 的一個串流事件。
  void _event(Map<dynamic, dynamic> json) {
    final position = json['output_index'] is int
        ? json['output_index'] as int
        : 0;
    switch (json['type']) {
      case 'response.output_text.delta':
        if (json['delta'] case final String delta) _out(content, delta);
      case 'response.refusal.delta' || 'response.refusal.done':
        _reject('AI 服務拒絕回答這個請求');
      case 'response.reasoning_summary_text.delta' ||
          'response.reasoning_text.delta':
        if (json['delta'] case final String delta) _out(reasoning, delta);
      case 'response.output_item.added':
        if (json['item'] case final Map<dynamic, dynamic> item
            when item['type'] == 'function_call') {
          _responseCall(position, item);
        }
      case 'response.function_call_arguments.delta':
        if (json['delta'] case final String delta) {
          _byIndex.putIfAbsent(position, _newCall).arguments.write(delta);
          _checkLength();
        } else {
          malformed();
        }
      case 'response.output_item.done':
        if (json['item'] case final Map<dynamic, dynamic> item) {
          _item(position, item);
        }
      case 'response.completed' || 'response.incomplete' || 'response.failed':
        if (json['response'] case final Map<dynamic, dynamic> response) {
          _completed(response, whole: false);
          if (json['type'] != 'response.completed' &&
              problem == null &&
              runaway == null) {
            _reject('AI 回覆沒有完成');
          }
        } else {
          malformed();
        }
      case 'error':
        _failed(json['error'] ?? json);
    }
  }

  /// 一個工具呼叫開始了（或整份回應裡的一個）：`call_id` 是工具結果要接回
  /// 的編號。
  _Call _responseCall(int position, Map<dynamic, dynamic> item) {
    final call = _byIndex.putIfAbsent(position, _newCall);
    if (item['call_id'] case final String id when id.isNotEmpty) call.id = id;
    if (item['name'] case final String name when name.isNotEmpty) {
      call.name = name;
    }
    return call;
  }

  /// 一個完整的輸出項目：原樣留著送回（加密的思考以這裡的為準，開始時的
  /// 可能不完整）；工具呼叫的參數以這裡的為準。[whole] 是整份回應：話與
  /// 思考沒有串流片段，從項目裡讀。
  void _item(int position, Map<dynamic, dynamic> item, {bool whole = false}) {
    _items[position] = {
      for (final MapEntry(:key, :value) in item.entries)
        if (key is String) key: value,
    };
    switch (item['type']) {
      case 'function_call':
        if (item['status'] != null && item['status'] != 'completed') {
          return malformed();
        }
        final call = _responseCall(position, item);
        if (item['arguments'] case final String arguments) {
          call.arguments
            ..clear()
            ..write(arguments);
          _checkLength();
        }
      case 'message':
        for (final part
            in item['content'] is List ? item['content'] as List : const []) {
          if (part case {'type': 'refusal'}) {
            _reject('AI 服務拒絕回答這個請求');
          }
          if (part case {'type': 'output_text', 'text': final String text}
              when whole) {
            _out(content, text);
          }
        }
      case 'reasoning' when whole:
        for (final part
            in item['summary'] is List ? item['summary'] as List : const []) {
          if (part case {'text': final String text}) _out(reasoning, text);
        }
    }
  }

  /// 回應結束（或整份回應）：用量、沒完成的原因、錯誤。帶著的輸出項目
  /// 是完整的一份，以它為準（串流時蓋過一路收到的項目）。
  void _completed(Map<dynamic, dynamic> response, {required bool whole}) {
    _end = _StreamEnd.done;
    if (!whole) readUsage(response);
    if (response['output'] case final List output when output.isNotEmpty) {
      _calls.clear();
      _byIndex.clear();
      _items.clear();
      for (final (position, item) in output.indexed) {
        if (item is! Map) return malformed();
        _item(position, item, whole: whole);
      }
    } else if (response['output'] != null && _calls.isNotEmpty) {
      malformed();
    }
    if (response['error'] case final Object failure) {
      _failed(failure);
    }
    if (response['incomplete_details'] case {'reason': final reason}) {
      if (reason == 'max_output_tokens') {
        _serviceLimit();
      } else {
        _reject('AI 回覆沒有完成（$reason）');
      }
    } else if (response['status'] != null &&
        response['status'] != 'completed' &&
        problem == null) {
      _reject('AI 回覆沒有完成');
    }
  }

  // ---- Claude messages ----

  /// Claude 的一個串流事件。
  void _claudeEvent(Map<dynamic, dynamic> json) {
    final index = json['index'] is int ? json['index'] as int : 0;
    switch (json['type']) {
      case 'message_start':
        readUsage(json['message']);
      case 'content_block_start':
        if (json['content_block'] case final Map<dynamic, dynamic> block) {
          if (_items.containsKey(index)) return malformed();
          _claudeBlock(index, block, whole: false);
        } else {
          malformed();
        }
      case 'content_block_delta':
        final block = _items[index];
        if (block == null) return malformed();
        switch (json['delta']) {
          case {'type': 'text_delta', 'text': final String text}:
            block['text'] = '${block['text'] ?? ''}$text';
            _out(content, text);
          case {'type': 'thinking_delta', 'thinking': final String text}:
            block['thinking'] = '${block['thinking'] ?? ''}$text';
            _out(reasoning, text);
          case {'type': 'signature_delta', 'signature': final String text}:
            block['signature'] = '${block['signature'] ?? ''}$text';
          case {'type': 'input_json_delta', 'partial_json': final String text}:
            if (block['type'] != 'tool_use') return;
            final call = _byIndex[index];
            if (call == null || block.containsKey('input')) return malformed();
            call.arguments.write(text);
            _checkLength();
          case {'type': 'input_json_delta'}:
            malformed();
        }
      case 'content_block_stop':
        // 工具呼叫的參數接完了：送回的區塊帶物件。
        if (_items[index] case final block? when block['type'] == 'tool_use') {
          if (json['incomplete'] == true) return;
          final call = _byIndex[index];
          final arguments = call?.arguments.toString() ?? '';
          block['input'] = AiChatClient._toolInput(
            arguments.isEmpty ? '{}' : arguments,
          );
        }
      case 'message_delta':
        if (json['delta'] case final Map<dynamic, dynamic> delta) {
          _claudeStop(delta);
        }
      case 'error':
        _failed(json['error'] ?? json);
    }
  }

  /// 一個內容區塊開始了（或整份回應裡的一個）：原樣留著送回；工具呼叫記下
  /// 編號與名稱，參數串流時用接的、整份回應時從 `input` 讀。[whole] 是整份
  /// 回應：話與思考沒有串流片段，從區塊裡讀。
  void _claudeBlock(
    int index,
    Map<dynamic, dynamic> block, {
    required bool whole,
  }) {
    final copy = _items[index] = {
      for (final MapEntry(:key, :value) in block.entries)
        if (key is String) key: value,
    };
    switch (copy['type']) {
      case 'tool_use':
        final call = _byIndex.putIfAbsent(index, _newCall);
        if (copy['id'] case final String id) call.id = id;
        if (copy['name'] case final String name) call.name = name;
        if (whole) {
          call.arguments.write(jsonEncode(copy['input'] ?? const {}));
          _checkLength();
        } else {
          // 串流時開始的 `input` 是空的，參數接在後面的片段。
          // 到 content_block_stop 才補回；即使參數湊巧能解析也不能提前執行。
          copy.remove('input');
        }
      case 'fallback':
        _handOver(index);
      case 'text' when whole:
        if (copy['text'] case final String text) _out(content, text);
      case 'thinking' when whole:
        if (copy['thinking'] case final String text) _out(reasoning, text);
    }
  }

  /// 前一個模型拒答，備援模型從 [index] 這個 `fallback` 區塊接手（可能接手
  /// 好幾次）：前面放棄的工具呼叫不執行、也不回結果，它與思考都不送回；說過
  /// 的話與接手的位置照留（官方的規定）。
  void _handOver(int index) {
    for (final before in _items.keys.where((i) => i < index).toList()) {
      switch (_items[before]) {
        case {
          'type':
              'tool_use' ||
              'thinking' ||
              'redacted_thinking' ||
              'connector_text',
        }:
        case {'type': 'text', 'text': ''}:
          _items.remove(before);
          _calls.remove(_byIndex.remove(before));
      }
    }
  }

  /// 整份 JSON 的 Claude 回應。
  void _claudeWhole(Map<dynamic, dynamic> json) {
    if (json['error'] case final Object failure) {
      return _failed(failure);
    }
    if (json['content'] case final List blocks) {
      for (final (index, block) in blocks.indexed) {
        if (block is! Map) return malformed();
        _claudeBlock(index, block, whole: true);
      }
    }
    _claudeStop(json);
  }

  /// 回覆為什麼停：碰到輸出上限是失控，拒答另外記，其他沒正常結束的是錯誤。
  void _claudeStop(Map<dynamic, dynamic> json) {
    switch (json['stop_reason']) {
      case null || 'end_turn' || 'tool_use' || 'stop_sequence':
        break;
      case 'max_tokens':
        _serviceLimit();
      case 'refusal':
        final category = switch (json['stop_details']) {
          {'category': final String category} => '（$category）',
          _ => '',
        };
        _reject('Claude 拒絕回答這個請求$category');
      case final reason:
        _reject('AI 回覆沒有完成（$reason）');
    }
  }

  // ---- 共用 ----

  void _checkLength() {
    if (content.length + reasoning.length + _argumentChars >
        limits.maxOutputChars) {
      runaway ??= AiRunaway(
        'AI 回覆超過 ${limits.maxOutputChars} 字',
        tail: tail,
        usage: estimate,
        estimated: estimated,
      );
    }
  }

  void _out(StringBuffer into, String text) {
    into.write(text);
    _checkLength();
    if (runaway != null) return;
    for (final char in text.split('')) {
      if (_ends.contains(char)) {
        _endSentence();
      } else {
        _sentence += char;
      }
    }
  }

  void _endSentence() {
    final sentence = _sentence.trim();
    _sentence = '';
    // 太短的（「好。」「}」）正常也一直出現，不算。
    if (sentence.length < 8) return;
    if (_seen.add(sentence)) {
      _repeats = 0;
      return;
    }
    if (++_repeats >= limits.repeatedSentences) {
      runaway ??= AiRunaway(
        'AI 連續 ${limits.repeatedSentences} 句都是前面說過的',
        tail: tail,
        usage: estimate,
        estimated: estimated,
      );
    }
  }

  static const Set<String> _ends = {'。', '！', '？', '\n', '.', '!', '?'};
}

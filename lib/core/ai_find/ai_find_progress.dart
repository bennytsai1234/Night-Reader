import 'dart:convert';

import '../ai_repair/agent_loop.dart';
import '../ai_repair/ai_chat_client.dart';
import 'ai_find_privacy.dart';

/// 一份找書的進度：寫進檔案的文字，與同樣內容、已經拆好的樣子。暫停後改成
/// 顯示用的、按繼續接著做時直接用拆好的，不必把整份文字再解析一次。
class AiFindProgress {
  AiFindProgress._(this._parts, this.data, this.loop, [this.encoder]);

  /// 讀檔案裡的 [text]；不是一份進度時丟 [FormatException]。
  factory AiFindProgress.parse(String text) => switch (jsonDecode(text)) {
    final Map<String, Object?> data => AiFindProgress._(
      [text],
      data,
      switch (data['loop']) {
        final Map<String, Object?> loop => AgentCheckpoint.fromJson(loop),
        _ => throw const FormatException('找書的存檔少了 loop'),
      },
    ),
    _ => throw const FormatException('不是這一版存的找書'),
  };

  /// 依序接起來就是整份文字：長的對話每次都用同一段，要寫檔時才接。
  final List<String> _parts;
  late final String text = _parts.join();

  /// 迴圈狀態（[loop]）以外的各欄；只讀。
  final Map<String, Object?> data;
  final AgentCheckpoint loop;

  /// 編出這一份的那個：接著做的那一次沿用，舊對話不必重編。從檔案讀回的沒有。
  final AiFindProgressEncoder? encoder;
}

/// 把一次找書每一輪開頭的樣子編成 [AiFindProgress]。
///
/// 對話一輪比一輪長，前面的幾句卻不會再變，查過的書也多半和上一輪一樣：遮過、
/// 編好的文字留著，下一次只處理新的那幾句與變過的書。登入值的清單變了就整份
/// 重來。編出來的和整份一次遮、一次編的一字不差。
class AiFindProgressEncoder {
  AiFindPrivacy _privacy = AiFindPrivacy(const {});
  Map<AiMessage, _EncodedMessage> _messages = Map.identity();
  Map<String, String> _results = {};
  Map<Object?, _EncodedBook> _books = Map.identity();
  ({Map<String, Object?> source, Map<String, Object?> data, _Encoded text})?
  _agent;

  /// [loop] 是迴圈狀態，[agent] 是工具狀態，[head] 是其餘各欄；三份都不改。
  /// 要遮的登入值是 [secrets]。同一份 [agent] 再存一次（補用量）不重編。
  AiFindProgress encode({
    required Map<String, Object?> head,
    required AgentCheckpoint loop,
    required Map<String, Object?> agent,
    required Set<String> secrets,
  }) {
    _hide(secrets);
    var tools = _agent;
    if (tools == null || !identical(tools.source, agent)) {
      _agent = tools = _encodeAgent(agent);
    }
    final data = _privacy.head(head);
    final messages = _encodeMessages(loop.messages);
    final lastResult = _privacy.keyed(loop.lastResult);
    final maskedLoop = AgentCheckpoint(
      attempt: loop.attempt,
      round: loop.round,
      messages: [for (final message in messages) message.masked],
      noCommand: loop.noCommand,
      badCommand: loop.badCommand,
      rejections: loop.rejections,
      calls: _privacy.keyed(loop.calls),
      lastResult: lastResult,
      stats: {...loop.stats},
    );
    final parts = <String>[];
    _write(parts, {
      ...data,
      'loop': {
        ...maskedLoop.toJson(),
        'messages': _Encoded(
          _joined([for (final message in messages) message.text]),
        ),
        'lastResult': _encodeResults(lastResult),
      },
      'agent': tools.text,
    });
    return AiFindProgress._(
      parts,
      {...data, 'agent': tools.data},
      maskedLoop,
      this,
    );
  }

  /// 前面有一句遮到東西，後面 Claude 的思考就要拿掉（[hideSecretsInMessages]），
  /// 所以沿用時也要看這一點有沒有變。
  List<_EncodedMessage> _encodeMessages(List<AiMessage> messages) {
    final kept = Map<AiMessage, _EncodedMessage>.identity();
    final result = <_EncodedMessage>[];
    var changed = false;
    for (final message in messages) {
      var encoded = _messages[message];
      if (encoded == null || encoded.dropThinking != changed) {
        final masked = _privacy.message(message, dropThinking: changed);
        encoded = (
          dropThinking: changed,
          masked: masked,
          text: jsonEncode(agentMessageToJson(masked)),
        );
      }
      kept[message] = encoded;
      // 接著做時讀回來的是遮過的這一句。
      kept[encoded.masked] ??= (
        dropThinking: false,
        masked: encoded.masked,
        text: encoded.text,
      );
      result.add(encoded);
      if (!identical(encoded.masked, message)) changed = true;
    }
    _messages = kept;
    return result;
  }

  /// 書照給的那一份認：同一份就是沒變。
  ({Map<String, Object?> source, Map<String, Object?> data, _Encoded text})
  _encodeAgent(Map<String, Object?> agent) {
    final data = _privacy.agent(agent);
    final kept = Map<Object?, _EncodedBook>.identity();
    final books = <_EncodedBook>[];
    if (data['books'] case final List<Object?> list) {
      for (final item in list.whereType<Map<String, Object?>>()) {
        final encoded = _books[item] ?? _encodeBook(item);
        // 接著做時讀回來的是遮過的這一份。
        kept[item] = kept[encoded.masked] = encoded;
        books.add(encoded);
      }
    }
    _books = kept;
    final parts = <String>[];
    _write(parts, {
      ...data,
      if (data.containsKey('books'))
        'books': _Encoded(_joined([for (final book in books) book.text])),
    });
    return (
      source: agent,
      data: {
        ...data,
        if (data.containsKey('books'))
          'books': [for (final book in books) book.masked],
      },
      text: _Encoded(parts),
    );
  }

  static List<String> _joined(List<String> items) => [
    '[',
    for (final (i, item) in items.indexed) ...[if (i > 0) ',', item],
    ']',
  ];

  /// 先編好 [item] 這一本，之後 [encode] 直接用。
  void prepare(Map<String, Object?> item, Set<String> secrets) {
    _hide(secrets);
    _books[item] ??= _encodeBook(item);
  }

  void _hide(Set<String> secrets) {
    if (_privacy.hides(secrets)) return;
    _privacy = AiFindPrivacy({...secrets});
    _messages = Map.identity();
    _results = {};
    _books = Map.identity();
    _agent = null;
  }

  _EncodedBook _encodeBook(Map<String, Object?> item) {
    final masked = _privacy.candidate(item);
    return (masked: masked, text: jsonEncode(masked));
  }

  Map<String, Object?> _encodeResults(Map<String, String> results) {
    final kept = <String, String>{};
    final encoded = <String, Object?>{
      for (final MapEntry(:key, :value) in results.entries)
        key: _Encoded([kept[value] = _results[value] ?? jsonEncode(value)]),
    };
    _results = kept;
    return encoded;
  }

  /// 同 [jsonEncode]，碰到 [_Encoded] 時接上編好的。
  static void _write(List<String> out, Object? value) {
    switch (value) {
      case _Encoded(:final parts):
        out.addAll(parts);
      case final Map<String, Object?> map when map.isNotEmpty:
        var before = '{';
        for (final MapEntry(:key, :value) in map.entries) {
          out.add('$before${jsonEncode(key)}:');
          _write(out, value);
          before = ',';
        }
        out.add('}');
      case _:
        out.add(jsonEncode(value));
    }
  }
}

typedef _EncodedBook = ({Map<String, Object?> masked, String text});
typedef _EncodedMessage = ({bool dropThinking, AiMessage masked, String text});

/// 已經編好的一段 JSON，照原樣接進去。
class _Encoded {
  const _Encoded(this.parts);
  final List<String> parts;
}

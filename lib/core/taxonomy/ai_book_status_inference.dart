import 'dart:convert';

import '../ai_repair/ai_chat_client.dart';
import '../ai_repair/ai_repair_settings.dart';
import '../models/book/book.dart';
import '../models/book/book_classification.dart';
import 'book_classification_settings.dart';

/// AI 批次推測連載狀態時送出的最少欄位：只送書名、作者、kind 與最新章節
/// 標題，不送簡介、正文或其他書本資料。
class AiBookStatusRequest {
  const AiBookStatusRequest({
    required this.bookKey,
    required this.title,
    this.author = '',
    this.kind = '',
    this.latestChapterTitle = '',
  });

  factory AiBookStatusRequest.fromBook(Book book) => AiBookStatusRequest(
    bookKey: book.bookKey,
    title: book.name,
    author: book.author,
    kind: book.kind ?? '',
    latestChapterTitle: book.latestChapterTitle ?? '',
  );

  final String bookKey;
  final String title;
  final String author;
  final String kind;
  final String latestChapterTitle;

  Map<String, Object?> toAiJson() => {
    'bookKey': bookKey,
    'title': title,
    if (author.trim().isNotEmpty) 'author': author.trim(),
    if (kind.trim().isNotEmpty) 'kind': kind.trim(),
    if (latestChapterTitle.trim().isNotEmpty)
      'latestChapterTitle': latestChapterTitle.trim(),
  };
}

class AiBookStatusEntry {
  const AiBookStatusEntry({required this.bookKey, required this.status});

  final String bookKey;
  final ShelfStatus status;
}

class AiBookStatusPrompt {
  const AiBookStatusPrompt({required this.messages, required this.allowedKeys});

  final List<AiMessage> messages;
  final Set<String> allowedKeys;

  static const int maxBooks = 20;

  factory AiBookStatusPrompt.build(List<AiBookStatusRequest> books) {
    final picked = books.take(maxBooks).toList(growable: false);
    final allowedKeys = picked.map((book) => book.bookKey).toSet();
    final system = AiMessage.system(
      '你是夜讀的連載狀態判斷器。根據書名、作者、書源分類與最新章節標題，'
      '判斷每本書是連載中（ongoing）、已完結（completed）或休刊中（hiatus）。'
      '判斷不了就不要輸出那一本，不要猜。'
      '只回嚴格 JSON 陣列，不要 markdown、不要解說：'
      '[{"bookKey":"...","status":"completed"}]',
    );
    final user = AiMessage.user(
      jsonEncode({
        'books': [for (final book in picked) book.toAiJson()],
      }),
    );
    return AiBookStatusPrompt(
      messages: [system, user],
      allowedKeys: allowedKeys,
    );
  }
}

/// 嚴格解析 AI 回覆：必須是純 JSON 陣列（只允許前後空白），逐筆驗證
/// bookKey 與 status；不合法的整筆丟掉，完全不是 JSON 或不是陣列回 null。
List<AiBookStatusEntry>? parseAiBookStatusResponse(
  String content, {
  required Set<String> allowedKeys,
}) {
  final trimmed = content.trim();
  if (trimmed.isEmpty) return null;
  Object? decoded;
  try {
    decoded = jsonDecode(trimmed);
  } on Object {
    return null;
  }
  if (decoded is! List) return null;
  final out = <AiBookStatusEntry>[];
  final seen = <String>{};
  for (final raw in decoded) {
    if (raw is! Map) continue;
    final rawKey = raw['bookKey'];
    if (rawKey is! String) continue;
    final bookKey = rawKey.trim();
    if (!allowedKeys.contains(bookKey) || !seen.add(bookKey)) continue;
    final rawStatus = raw['status'];
    if (rawStatus is! String) continue;
    final status = switch (rawStatus.trim().toLowerCase()) {
      'completed' ||
      'complete' ||
      'finished' ||
      '已完結' ||
      '已完结' ||
      '完結' ||
      '完结' => ShelfStatus.completed,
      'ongoing' ||
      'serializing' ||
      'serial' ||
      '連載中' ||
      '连载中' ||
      '連載' ||
      '连载' ||
      '更新中' => ShelfStatus.ongoing,
      'hiatus' || 'paused' || '休刊中' || '暫停' || '暂停' => ShelfStatus.hiatus,
      _ => null,
    };
    if (status == null) continue;
    out.add(AiBookStatusEntry(bookKey: bookKey, status: status));
  }
  return out;
}

/// 書架 AI 狀態推測：關閉時（預設）不呼叫、不送任何資料。
class DefaultAiBookStatusInferencer {
  DefaultAiBookStatusInferencer({
    AiRepairSettings? settings,
    AiChatClient Function(AiService service)? clientFactory,
    this.enabledCheck,
    this.timeout = const Duration(seconds: 20),
  }) : _settings = settings ?? AiRepairSettings(),
       _clientFactory = clientFactory ?? AiChatClient.new;

  final AiRepairSettings _settings;
  final AiChatClient Function(AiService service) _clientFactory;
  final Future<bool> Function()? enabledCheck;
  final Duration timeout;

  Future<bool> get enabled async {
    final check = enabledCheck;
    if (check != null) return check();
    try {
      return await BookClassificationSettings().aiClassificationEnabled();
    } catch (_) {
      return false;
    }
  }

  Future<List<AiBookStatusEntry>> infer({required List<Book> books}) async {
    final requests = [
      for (final book in books) AiBookStatusRequest.fromBook(book),
    ];
    return inferRequests(requests);
  }

  Future<List<AiBookStatusEntry>> inferRequests(
    List<AiBookStatusRequest> requests,
  ) async {
    if (requests.isEmpty) return const [];
    if (!await enabled) return const [];
    AiService? service;
    try {
      service = await _settings.service();
    } catch (_) {
      return const [];
    }
    if (service == null) return const [];
    final prompt = AiBookStatusPrompt.build(requests);
    if (prompt.allowedKeys.isEmpty) return const [];
    final client = _clientFactory(service);
    final reply = await client
        .complete(
          prompt.messages,
          limits: (
            stall: const Duration(seconds: 15),
            total: timeout,
            maxOutputChars: 4000,
            repeatedSentences: 20,
          ),
        )
        .timeout(timeout + const Duration(seconds: 2));
    return parseAiBookStatusResponse(
          reply.content,
          allowedKeys: prompt.allowedKeys,
        ) ??
        const [];
  }
}

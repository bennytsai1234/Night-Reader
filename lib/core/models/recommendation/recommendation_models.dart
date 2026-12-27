import '../source/book_source_logic.dart';
import 'reading_status.dart';

/// 閱讀狀態列（資料庫列轉成的領域物件）。
class ReadingStatusRecord {
  const ReadingStatusRecord({
    required this.recordName,
    this.bookUrl,
    this.status,
    required this.updatedAt,
    this.lastChapterPromptedAt,
  });

  final String recordName;
  final String? bookUrl;
  final BookReadingStatus? status;
  final int updatedAt;
  final int? lastChapterPromptedAt;

  Map<String, dynamic> toJson() => {
    'recordName': recordName,
    if (bookUrl != null) 'bookUrl': bookUrl,
    'status': status?.name,
    'updatedAt': updatedAt,
    if (lastChapterPromptedAt != null)
      'lastChapterPromptedAt': lastChapterPromptedAt,
  };

  factory ReadingStatusRecord.fromJson(Map<String, dynamic> json) {
    final rawStatus = json['status'];
    final prompted = json['lastChapterPromptedAt'];
    return ReadingStatusRecord(
      recordName: json['recordName']?.toString() ?? '',
      bookUrl: json['bookUrl']?.toString(),
      status: rawStatus is String
          ? BookReadingStatus.values
                .where((value) => value.name == rawStatus)
                .firstOrNull
          : null,
      updatedAt: _intOf(json['updatedAt']),
      lastChapterPromptedAt: prompted == null ? null : _intOf(prompted),
    );
  }
}

/// 推薦回饋列。
class RecommendationFeedbackRecord {
  const RecommendationFeedbackRecord({
    required this.recordName,
    this.bookUrl,
    required this.bookName,
    this.author,
    this.kind,
    required this.action,
    required this.createdAt,
  });

  final String recordName;
  final String? bookUrl;
  final String bookName;
  final String? author;
  final String? kind;
  final RecommendationFeedbackAction action;
  final int createdAt;

  Map<String, dynamic> toJson() => {
    'recordName': recordName,
    if (bookUrl != null) 'bookUrl': bookUrl,
    'bookName': bookName,
    if (author != null) 'author': author,
    if (kind != null) 'kind': kind,
    'action': action.name,
    'createdAt': createdAt,
  };

  factory RecommendationFeedbackRecord.fromJson(Map<String, dynamic> json) {
    final rawAction = json['action'];
    final action = rawAction is String
        ? RecommendationFeedbackAction.values
              .where((value) => value.name == rawAction)
              .firstOrNull
        : null;
    if (action == null) {
      throw FormatException(
        'Unknown recommendation feedback action: $rawAction',
      );
    }
    return RecommendationFeedbackRecord(
      recordName: json['recordName']?.toString() ?? '',
      bookUrl: json['bookUrl']?.toString(),
      bookName: json['bookName']?.toString() ?? '',
      author: json['author']?.toString(),
      kind: json['kind']?.toString(),
      action: action,
      createdAt: _intOf(json['createdAt']),
    );
  }
}

int _intOf(Object? value) => switch (value) {
  int value => value,
  num value => value.toInt(),
  String value => int.tryParse(value.trim()) ?? 0,
  _ => 0,
};

/// 推薦卡的一筆書源。
class RecommendationOrigin {
  const RecommendationOrigin({required this.url, this.name});

  final String url;
  final String? name;

  Map<String, dynamic> toJson() => {'url': url, 'name': name};

  factory RecommendationOrigin.fromJson(Map<String, dynamic> json) =>
      RecommendationOrigin(
        url: json['url']?.toString() ?? '',
        name: json['name']?.toString(),
      );
}

/// 推薦理由裡的一條訊號。
class RecommendationSignal {
  const RecommendationSignal({
    required this.type,
    required this.value,
    this.sourceBook,
    this.detail,
  });

  /// `finished`、`author`、`category`、`keyword`、`like`、`multiSource`、`ai`…
  final String type;
  final String value;
  final String? sourceBook;
  final String? detail;

  Map<String, dynamic> toJson() => {
    'type': type,
    'value': value,
    if (sourceBook != null) 'sourceBook': sourceBook,
    if (detail != null) 'detail': detail,
  };

  factory RecommendationSignal.fromJson(Map<String, dynamic> json) =>
      RecommendationSignal(
        type: json['type']?.toString() ?? '',
        value: json['value']?.toString() ?? '',
        sourceBook: json['sourceBook']?.toString(),
        detail: json['detail']?.toString(),
      );
}

/// 快取起來的推薦結果卡。
class RecommendationItem {
  const RecommendationItem({
    required this.bookKey,
    required this.title,
    this.author,
    this.kind,
    required this.bookType,
    this.coverUrl,
    this.intro,
    this.wordCount,
    required this.bookUrl,
    required this.origin,
    this.originName,
    required this.origins,
    required this.score,
    required this.reason,
    required this.signals,
    required this.provenance,
    required this.rank,
  });

  final String bookKey;
  final String title;
  final String? author;
  final String? kind;
  final int bookType;
  final String? coverUrl;
  final String? intro;
  final String? wordCount;
  final String bookUrl;
  final String origin;
  final String? originName;
  final List<RecommendationOrigin> origins;
  final double score;
  final String reason;
  final List<RecommendationSignal> signals;
  final RecommendationProvenance provenance;
  final int rank;

  List<String> get sourceLabels => [
    for (final origin in origins)
      (origin.name?.trim().isNotEmpty ?? false)
          ? origin.name!.trim()
          : origin.url,
  ];

  String get recordName =>
      BookSourceKind.ofBookType(bookType).recordName(title);
}

/// 一次推薦的產生紀錄。
class RecommendationRun {
  const RecommendationRun({
    required this.id,
    required this.createdAt,
    required this.expiresAt,
    required this.profileHash,
    required this.profileJson,
    required this.seedsJson,
    required this.aiRerankEnabled,
    this.aiModel,
    this.aiError,
  });

  final String id;
  final DateTime createdAt;
  final DateTime expiresAt;
  final String profileHash;
  final String profileJson;
  final String seedsJson;
  final bool aiRerankEnabled;
  final String? aiModel;
  final String? aiError;
}

/// 要寫進資料庫的一筆推薦卡。
class RecommendationItemDraft {
  const RecommendationItemDraft({
    required this.bookKey,
    required this.title,
    this.author,
    this.kind,
    required this.bookType,
    this.coverUrl,
    this.intro,
    this.wordCount,
    required this.bookUrl,
    required this.origin,
    this.originName,
    required this.origins,
    required this.score,
    required this.reason,
    required this.signals,
    required this.provenance,
    required this.rank,
  });

  final String bookKey;
  final String title;
  final String? author;
  final String? kind;
  final int bookType;
  final String? coverUrl;
  final String? intro;
  final String? wordCount;
  final String bookUrl;
  final String origin;
  final String? originName;
  final List<RecommendationOrigin> origins;
  final double score;
  final String reason;
  final List<RecommendationSignal> signals;
  final RecommendationProvenance provenance;
  final int rank;
}

/// 一次載入的快取（最新一次產生紀錄與它的卡）。
class RecommendationCache {
  const RecommendationCache({required this.run, required this.items});

  final RecommendationRun run;
  final List<RecommendationItem> items;
}

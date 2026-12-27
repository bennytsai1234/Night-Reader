import '../models/book/book.dart';
import '../models/book/book_classification.dart';
import 'book_taxonomy.dart';

/// 用書源已有的資料（最新章節標題、kind、customTag、分類標籤、variable）
/// 與書名/簡介推測連載狀態；推不出來回 [ShelfStatus.unknown]。
///
/// 優先順序：使用者鎖定 > 已存的明確狀態（PC/同步/手動）> 書源詳情欄位
/// （variable、kind、tags）> 最新章節標題關鍵字 > 書名/簡介關鍵字。
class BookStatusInference {
  BookStatusInference._();

  static const List<String> completedKeywords = [
    '大結局',
    '大结局',
    '最終章',
    '最终章',
    '最終話',
    '最终话',
    '最終回',
    '最终回',
    '終章',
    '终章',
    '後記',
    '后记',
    '尾聲',
    '尾声',
    '全書完',
    '全书完',
    '全書終',
    '全书终',
    '已完本',
    '完本',
    '已完結',
    '已完结',
    '完結',
    '完结',
    '全本',
    'completed',
    'complete',
    'finished',
  ];

  static const List<String> ongoingKeywords = [
    '未完結',
    '未完结',
    '未完本',
    '未完待續',
    '未完待续',
    '連載中',
    '连载中',
    '連載',
    '连载',
    '更新中',
    '更新至',
    '更新到',
    'ongoing',
    'serializing',
    'in progress',
    'updating',
  ];

  /// variable 裡可能是連載狀態的鍵名（不分大小寫、含中文）。
  static const List<String> _statusVariableKeyHints = [
    'status',
    'state',
    'serial',
    'progress',
    '連載',
    '连载',
    '狀態',
    '状态',
    '完結',
    '完结',
    '進度',
    '进度',
  ];

  static bool _isNegatedOngoing(String text, Iterable<String> ongoing) {
    for (final keyword in ongoing) {
      final normalized = _normalize(keyword);
      if (normalized.contains('未') && text.contains(normalized)) return true;
    }
    return false;
  }

  static ShelfStatus statusOf(
    Book book, {
    List<String> tags = const [],
    BookTaxonomy? taxonomy,
  }) {
    if (book.shelfStatusLocked) return ShelfStatus.parse(book.shelfStatus);
    final stored = ShelfStatus.parse(book.shelfStatus);
    if (stored != ShelfStatus.unknown) return stored;
    return infer(book, tags: tags, taxonomy: taxonomy);
  }

  /// 不看已存的 shelfStatus，只照書的現有欄位與關鍵字推測。
  /// 背景補全剛抓到新欄位時用這個重算，使用者鎖定與明確狀態仍由
  /// [statusOf] 擋在前面。
  static ShelfStatus infer(
    Book book, {
    List<String> tags = const [],
    BookTaxonomy? taxonomy,
    bool includeBlurb = true,
  }) {
    final completed = <String>{
      ...completedKeywords,
      ...?taxonomy?.statusKeywords['completed'],
    };
    final ongoing = <String>{
      ...ongoingKeywords,
      ...?taxonomy?.statusKeywords['serializing'],
    };

    // 書源詳情/目錄的 variable 可能有明確狀態欄位。
    final fromVariable = _fromVariable(book.variableMap, completed, ongoing);
    if (fromVariable != null) return fromVariable;

    // 書源詳情/分類欄位：kind、customTag、分類標籤。
    final metadata = [
      book.kind ?? '',
      book.customTag ?? '',
      ...tags,
    ].where((value) => value.trim().isNotEmpty).join(' ');
    final fromMetadata = _detect(metadata, completed, ongoing);
    if (fromMetadata != null) return fromMetadata;

    // 最新章節標題（目錄最後一章）關鍵字。
    final latest = book.latestChapterTitle?.trim() ?? '';
    final fromLatest = _detect(latest, completed, ongoing);
    if (fromLatest != null) return fromLatest;

    if (!includeBlurb) return ShelfStatus.unknown;

    // 最後才看書名與簡介，避免「完結之後」這類字樣亂猜；否定「未完結」
    // 仍先判連載。
    final blurb = [
      book.name,
      book.getShownIntro(),
    ].where((value) => value.trim().isNotEmpty).join(' ');
    return _detect(_stripNegatedCompletedPhrases(blurb), completed, ongoing) ??
        ShelfStatus.unknown;
  }

  /// 書名／簡介常出現「完結之後」這種說法，不當成這本書已完結。
  static String _stripNegatedCompletedPhrases(String value) =>
      value.replaceAll(RegExp(r'(?:完結|完结|完本|大結局|大结局)\s*(?:之後|之后|以後|以后)'), ' ');

  static ShelfStatus? _fromVariable(
    Map<String, String> variable,
    Iterable<String> completed,
    Iterable<String> ongoing,
  ) {
    if (variable.isEmpty) return null;
    // 先看鍵名像狀態的欄位。
    for (final MapEntry(:key, :value) in variable.entries) {
      if (value.trim().isEmpty) continue;
      final normalizedKey = _normalize(key);
      if (!_statusVariableKeyHints.any(
        (hint) => normalizedKey.contains(_normalize(hint)),
      )) {
        continue;
      }
      final detected = _detect(value, completed, ongoing);
      if (detected != null) return detected;
    }
    // 鍵名看不懂時，值本身就是明確狀態詞也采用（例如 source 自訂鍵）。
    for (final value in variable.values) {
      if (value.trim().isEmpty) continue;
      final detected = _detect(value, completed, ongoing);
      if (detected != null) return detected;
    }
    return null;
  }

  static ShelfStatus? _detect(
    String raw,
    Iterable<String> completed,
    Iterable<String> ongoing,
  ) {
    if (raw.trim().isEmpty) return null;
    final text = _normalize(raw);
    if (_isNegatedOngoing(text, ongoing)) return ShelfStatus.ongoing;
    for (final keyword in completed) {
      if (text.contains(_normalize(keyword))) return ShelfStatus.completed;
    }
    for (final keyword in ongoing) {
      if (text.contains(_normalize(keyword))) return ShelfStatus.ongoing;
    }
    return null;
  }

  static String _normalize(String value) =>
      value.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
}

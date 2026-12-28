import 'package:night_reader/core/models/json_read.dart';
import 'package:night_reader/core/models/reading/text_ranges.dart';

/// 一章裡看過、聽過的地方（讀過的地圖，ADR 0105）。
///
/// 位置是閱讀器排出來那份正文的第幾個字，和書籤的 `charOffset` 同一套。
/// 正文換過就另存一筆（[textId]）：對得上的段落接過去，對不上的留在舊的那筆，
/// 換回原本的正文時還在。
class ChapterTrace {
  const ChapterTrace({
    required this.bookName,
    required this.bookAuthor,
    required this.chapterUrl,
    required this.textId,
    required this.chapterTitle,
    required this.chapterIndex,
    required this.textLength,
    this.seen = TextRanges.empty,
    this.heard = TextRanges.empty,
    this.before = TextRanges.empty,
    this.paragraphs = '',
    this.updatedAt = 0,
  });

  final String bookName;
  final String bookAuthor;
  final String chapterUrl;

  /// 哪一份正文（`TextFingerprint.id`）。
  final String textId;

  /// 書源給的章名（沒轉過繁簡），換源後靠它找同一章。
  final String chapterTitle;
  final int chapterIndex;
  final int textLength;

  /// 這一遍自己看過的。
  final TextRanges seen;

  /// 朗讀念過、還沒自己看過的。
  final TextRanges heard;

  /// 按「重刷」之前的每一遍看過的，併成一層。
  final TextRanges before;

  /// 每一段的指紋（`TextFingerprint.encode`）。畫地圖用不到，只有要接到另
  /// 一份正文時才讀。
  final String paragraphs;

  /// 最後一次照這份正文讀這一章的時間；同一章有好幾筆時，最新的那筆是現在
  /// 的正文。
  final int updatedAt;

  bool get isEmpty => seen.isEmpty && heard.isEmpty && before.isEmpty;

  /// 兩份記同一份正文的紀錄合成一筆，讀過的都留著；自己看過的不再算聽過。
  ChapterTrace merge(ChapterTrace other) {
    final newer = other.updatedAt > updatedAt ? other : this;
    final allSeen = seen.union(other.seen);
    return ChapterTrace(
      bookName: bookName,
      bookAuthor: bookAuthor,
      chapterUrl: chapterUrl,
      textId: textId,
      chapterTitle: newer.chapterTitle,
      chapterIndex: newer.chapterIndex,
      textLength: newer.textLength,
      seen: allSeen,
      heard: heard.union(other.heard).minus(allSeen),
      before: before.union(other.before),
      paragraphs: newer.paragraphs,
      updatedAt: newer.updatedAt,
    );
  }

  /// 重刷：這一遍看過的併進「以前看過」，聽過的照舊。
  ChapterTrace startOver() =>
      copyWith(seen: TextRanges.empty, before: before.union(seen));

  ChapterTrace copyWith({
    String? bookName,
    String? bookAuthor,
    TextRanges? seen,
    TextRanges? heard,
    TextRanges? before,
    int? updatedAt,
  }) => ChapterTrace(
    bookName: bookName ?? this.bookName,
    bookAuthor: bookAuthor ?? this.bookAuthor,
    chapterUrl: chapterUrl,
    textId: textId,
    chapterTitle: chapterTitle,
    chapterIndex: chapterIndex,
    textLength: textLength,
    seen: seen ?? this.seen,
    heard: heard ?? this.heard,
    before: before ?? this.before,
    paragraphs: paragraphs,
    updatedAt: updatedAt ?? this.updatedAt,
  );

  /// 備份檔裡的一筆。
  Map<String, dynamic> toJson() => {
    'bookName': bookName,
    'bookAuthor': bookAuthor,
    'chapterUrl': chapterUrl,
    'textId': textId,
    'chapterTitle': chapterTitle,
    'chapterIndex': chapterIndex,
    'textLength': textLength,
    if (seen.isNotEmpty) 'seen': seen.encode(),
    if (heard.isNotEmpty) 'heard': heard.encode(),
    if (before.isNotEmpty) 'before': before.encode(),
    'paragraphs': paragraphs,
    'updatedAt': updatedAt,
  };

  /// 缺了認得出是哪一章的欄位時是 null。
  static ChapterTrace? fromJson(Map<String, dynamic> json) {
    String text(String key) => json[key] is String ? json[key] as String : '';
    int number(String key) => readJsonInt(json[key], fallback: 0);
    if (text('bookName').isEmpty ||
        text('textId').isEmpty ||
        number('textLength') <= 0) {
      return null;
    }
    return ChapterTrace(
      bookName: text('bookName'),
      bookAuthor: text('bookAuthor'),
      chapterUrl: text('chapterUrl'),
      textId: text('textId'),
      chapterTitle: text('chapterTitle'),
      chapterIndex: number('chapterIndex'),
      textLength: number('textLength'),
      seen: TextRanges.decode(text('seen')),
      heard: TextRanges.decode(text('heard')),
      before: TextRanges.decode(text('before')),
      paragraphs: text('paragraphs'),
      updatedAt: number('updatedAt'),
    );
  }
}

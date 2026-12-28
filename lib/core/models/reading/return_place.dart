/// 原處：讀者跳走之前在讀的地方（讀過的地圖，ADR 0105）。一本書一筆，跟著
/// 書名加作者，只留在這台手機。
class ReturnPlace {
  const ReturnPlace({
    required this.bookName,
    required this.bookAuthor,
    required this.chapterUrl,
    required this.chapterTitle,
    required this.chapterIndex,
    required this.charOffset,
    this.anchor,
    this.readMillis = 0,
  });

  final String bookName;
  final String bookAuthor;
  final String chapterUrl;

  /// 書源給的章名（沒轉過繁簡），換源後靠它找同一章。
  final String chapterTitle;
  final int chapterIndex;

  /// 章內第幾個字；正文變了照 [anchor] 找回同一句。
  final int charOffset;

  /// 那個字的 `ReaderLocation` JSON，同書籤。
  final String? anchor;

  /// 最近一次跳走之後，讀者在新的地方自己讀了多久。
  final int readMillis;

  ReturnPlace copyWith({
    String? bookName,
    String? bookAuthor,
    int? readMillis,
  }) => ReturnPlace(
    bookName: bookName ?? this.bookName,
    bookAuthor: bookAuthor ?? this.bookAuthor,
    chapterUrl: chapterUrl,
    chapterTitle: chapterTitle,
    chapterIndex: chapterIndex,
    charOffset: charOffset,
    anchor: anchor,
    readMillis: readMillis ?? this.readMillis,
  );
}

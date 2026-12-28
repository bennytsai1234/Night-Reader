import '../../constant/book_type.dart';
import '../../constant/source_type.dart';

/// 書源屬於哪一類：只看書源的類型（`bookSourceType`）。類型寫 0 但帶漫畫、
/// 有聲、影視字樣的，匯入與升級時已把類型改掉（`classifySourceTypeByMarkers`）；
/// 校驗再照抓到的正文改（ADR 0051）。聚合源照作者寫的類型，書各自是哪一類
/// 由書源的規則決定（ADR 0056）。
enum BookSourceKind {
  /// 類型 0，文字書源，閱讀器讀。
  novel,

  /// 類型 2，圖片書源。
  comic,

  /// 類型 1，音訊書源。
  audio,

  /// 夜讀不支援：類型 3（文件）、4（影視）與其他值。匯入時停用、書源管理
  /// 可以清理。
  unsupported;

  /// 給使用者看的類別名稱，例如「漫畫源」。
  String get sourceLabel => switch (this) {
    BookSourceKind.novel => '小說源',
    BookSourceKind.comic => '漫畫源',
    BookSourceKind.audio => '有聲源',
    BookSourceKind.unsupported => '影視、文件源',
  };

  /// 書記在 `type` 的值（[ofBookType] 的反面）：照書源的類型，小說 0、
  /// 有聲 1、漫畫 2。
  int get bookType => switch (this) {
    BookSourceKind.novel => SourceType.book,
    BookSourceKind.comic => SourceType.image,
    BookSourceKind.audio => SourceType.audio,
    BookSourceKind.unsupported => SourceType.file,
  };

  /// 一本書是哪一類，從它的 `type` 看（ADR 0053）。夜讀的書記書源類型
  /// （[bookType]）；從 Legado 備份還原的書記 Legado 的位元（[BookType]，
  /// 文字 8 起跳），兩種都認。認不出來的算小說，交給文字閱讀器。
  static BookSourceKind ofBookType(int type) {
    if (type >= BookType.text) {
      if ((type & BookType.image) != 0) return BookSourceKind.comic;
      if ((type & BookType.audio) != 0) return BookSourceKind.audio;
      return BookSourceKind.novel;
    }
    return switch (type) {
      SourceType.image => BookSourceKind.comic,
      SourceType.audio => BookSourceKind.audio,
      _ => BookSourceKind.novel,
    };
  }

  /// 認書的鍵（同步、閱讀統計、書籤、標註、搜尋合卡）加在書名前面的前綴：
  /// 書名、作者相同的小說、漫畫、有聲是三本不同的書。小說沒有前綴，沿用
  /// 原本的鍵，已存、已同步的資料不用搬（ADR 0053）。
  String get keyPrefix => switch (this) {
    BookSourceKind.comic => 'comic:',
    BookSourceKind.audio => 'audio:',
    BookSourceKind.novel || BookSourceKind.unsupported => '',
  };

  /// 記錄裡的書名（閱讀統計、書籤、標註的 `bookName`）：[keyPrefix] 加書名。
  String recordName(String name) => '$keyPrefix$name';

  /// [recordName] 的反面：記錄裡的書名拆回類別與真正的書名。
  static ({BookSourceKind kind, String name}) splitRecordName(String value) {
    for (final kind in const [BookSourceKind.comic, BookSourceKind.audio]) {
      if (value.startsWith(kind.keyPrefix)) {
        return (kind: kind, name: value.substring(kind.keyPrefix.length));
      }
    }
    return (kind: BookSourceKind.novel, name: value);
  }
}

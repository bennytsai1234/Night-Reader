import 'package:night_reader/core/local_book/txt_parser.dart' show TxtParser;

/// 同步檔與同步本地書原檔一次讀進記憶體的上限（#693）。
///
/// 量測樣本：
/// - 同步的一類資料檔：5000 本書的書架 4.9 MiB、5 萬筆書籤 33.7 MiB、
///   3 萬筆標註 38.6 MiB、3000 個書源 16.7 MiB、5000 本本地書的小紀錄
///   10.7 MiB。最大的是標註，約 38.6 MiB。
/// - 同步本地書的原檔：3000 萬字 TXT 是 UTF-8 81.3 MiB、200 章加 20 張
///   1 MiB 圖的 EPUB 是 20.1 MiB、一話 200 頁的 CBZ 是 58.6 MiB。TXT 最大，
///   用 [TxtParser.defaultMaxFileBytes] 當上限。
///
/// 上限取比量到的最大值再留一段（資料檔約 1.7 倍、原檔依格式 1.6～6 倍），
/// 沒有照最大值的十倍：JSON 解開、TXT 解碼在記憶體裡還要再多好幾倍，十倍
/// 的檔會先在讀取時用光記憶體，擋不到原本要擋的事。
abstract final class SyncLimits {
  /// 一種同步資料（`progress.json`、`bookmarks.json`……）的上限。
  static const int maxDataFileBytes = 64 * 1024 * 1024;

  /// 同步本地書原檔的上限。TXT 上傳前先 gzip，壓縮後最多比原檔多一點點
  /// （deflate 的擴充上限約 0.03%），所以讀回來時留 1 MiB 給它；解開後的
  /// 大小另外照 [TxtParser.maxFileBytes] 擋（`unpackLocalBookOriginal`）。
  static int get maxOriginalFileBytes =>
      TxtParser.maxFileBytes + 1 * 1024 * 1024;

  static String get dataFileTooLargeMessage =>
      '同步空間裡的資料太大（超過 ${maxDataFileBytes ~/ (1024 * 1024)} MiB），'
      '這次沒有同步這一類';

  /// 兩台各自沒超限、合併後才超過時的原因。
  static String mergedTooLargeMessage(int limit) =>
      '這台與同步空間合起來的資料太大（超過 ${limit ~/ (1024 * 1024)} MiB），'
      '這次沒有同步這一類';

  static String get originalFileTooLargeMessage =>
      '這本的原檔太大（超過 ${TxtParser.maxFileBytes ~/ (1024 * 1024)} MiB），'
      '這次沒有下載';

  static String get uploadTooLargeMessage =>
      '這本的原檔太大（超過 ${TxtParser.maxFileBytes ~/ (1024 * 1024)} MiB），'
      '這次沒有上傳';

  static String get decompressedTooLargeMessage =>
      '下載的原檔解開後太大（超過 ${TxtParser.maxFileBytes ~/ (1024 * 1024)} MiB），'
      '這次沒有下載';
}

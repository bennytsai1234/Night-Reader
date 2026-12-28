import 'package:night_reader/core/local_book/local_book_service.dart'
    show LocalBookService;
import 'package:night_reader/core/local_book/txt_parser.dart' show TxtParser;

import 'sync_store.dart';

/// 同步檔一次讀進記憶體、同步本地書原檔傳一份的上限（#693）。
///
/// 量測樣本：
/// - 同步的一類資料檔：5000 本書的書架 4.9 MiB、5 萬筆書籤 33.7 MiB、
///   3 萬筆標註 38.6 MiB、3000 個書源 16.7 MiB、5000 本本地書的小紀錄
///   10.7 MiB。最大的是標註，約 38.6 MiB。
/// - 同步本地書的原檔：3000 萬字 TXT 是 UTF-8 81.3 MiB、200 章加 20 張
///   1 MiB 圖的 EPUB 是 20.1 MiB、一話 200 頁的 CBZ 是 58.6 MiB。原檔照
///   格式各用本地書的上限（[originalBytesOf]）。
///
/// 資料檔的上限取比量到的最大值再留一段（約 1.7 倍），沒有照最大值的十倍：
/// JSON 解開在記憶體裡還要再多好幾倍，十倍的檔會先在讀取時用光記憶體，擋
/// 不到原本要擋的事。
abstract final class SyncLimits {
  /// 一種同步資料（`progress.json`、`bookmarks.json`……）的上限。
  static const int maxDataFileBytes = 64 * 1024 * 1024;

  /// 一個 UTF-16 單位轉成 UTF-8 最多三個位元組。接近上限才逐字算；
  /// 不為了知道超限，先建出一份比上限大幾倍的位元組陣列。
  static void checkDataFile(String content, int limit) {
    if (content.length * 3 <= limit) return;
    if (content.length <= limit) {
      var bytes = 0;
      for (final rune in content.runes) {
        bytes += switch (rune) {
          <= 0x7f => 1,
          <= 0x7ff => 2,
          <= 0xffff => 3,
          _ => 4,
        };
        if (bytes > limit) break;
      }
      if (bytes <= limit) return;
    }
    throw SyncStoreException.file(mergedTooLargeMessage(limit));
  }

  /// 同步本地書一個原檔的上限，[ext] 是 `txt`、`epub` 或本地漫畫的一話：
  /// TXT 照 [TxtParser.maxFileBytes]（上傳、下載都邊讀邊傳，不整個讀進
  /// 記憶體），其他照 [LocalBookService.maxWholeFileBytes]（打開 EPUB、
  /// 漫畫的一話時仍整個讀進來）。
  static int originalBytesOf(String ext) => ext == 'txt'
      ? TxtParser.maxFileBytes
      : LocalBookService.maxWholeFileBytes;

  /// 下載時收的上限：比 [originalBytesOf] 多 1 MiB。TXT 上傳前先 gzip，壓縮
  /// 後最多比原檔多一點點（deflate 的擴充上限約 0.03%）；解開後的大小另外
  /// 照 [originalBytesOf] 擋（`unpackLocalBookOriginal`）。
  static int downloadBytesOf(String ext) =>
      originalBytesOf(ext) + 1 * 1024 * 1024;

  static String get dataFileTooLargeMessage =>
      '同步空間裡的資料太大（超過 ${maxDataFileBytes ~/ (1024 * 1024)} MiB），'
      '這次沒有同步這一類';

  /// 兩台各自沒超限、合併後才超過時的原因。
  static String mergedTooLargeMessage(int limit) =>
      '這台與同步空間合起來的資料太大（超過 '
      '${limit < 1 << 20 ? "$limit 位元組" : "${_mib(limit)} MiB"}），'
      '這次沒有同步這一類';

  static String originalFileTooLargeMessage(int limit) =>
      '這本的原檔太大（超過 ${_mib(limit)} MiB），這次沒有下載';

  static String uploadTooLargeMessage(int limit) =>
      '這本的原檔太大（超過 ${_mib(limit)} MiB），這次沒有上傳';

  static String decompressedTooLargeMessage(int limit) =>
      '下載的原檔解開後太大（超過 ${_mib(limit)} MiB），這次沒有下載';

  static int _mib(int bytes) => bytes ~/ (1024 * 1024);
}

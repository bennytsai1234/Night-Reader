import 'package:night_reader/core/ai_extract/auto_match.dart';
import 'package:night_reader/core/ai_extract/title_normalizer.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source.dart';

/// 逐本搜尋的結果（ADR 0095）：[match] 是自動加入那一本（最佳完全匹配）；
/// [all] 是這一本書在書源上搜到的所有結果，給結果頁讓讀者自己挑。
typedef OneBookFindResult = ({
  String title,
  SearchBook? match,
  List<SearchBook> all,
});

/// 以圖／文字搜書的搜尋服務（ADR 0095）：把一本書的書名送到目前類別的書源，
/// 聚合同名結果，用 [pickBestAutoMatch] 挑最佳完全匹配。不寫搜尋歷史、不寫快取。
///
/// 書源搜尋與寫入都注入回調：App 裡接 `BookSourceService.searchBooks` 與
/// `BookDao`；測試注入假實作。這樣核心判定（加得準）可獨立驗證。
class ImageFindService {
  ImageFindService({
    required this.sourceSearch,
    this.shelfKeys = const {},
    this.kind = BookSourceKind.novel,
  });

  /// 對單一書源搜尋；回傳原始結果。App 裡是 `BookSourceService.searchBooks`。
  final Future<List<SearchBook>> Function(BookSource source, String key)
  sourceSearch;

  /// 書架既有書的 [autoShelfKey]，用來跳過已在書架的書。
  final Set<String> shelfKeys;
  final BookSourceKind kind;

  /// 搜一本書：依序問每個書源（最多 [parallel] 本同時是上層的事；這裡一本一源順序
  /// 問，第一個源搜到完全匹配就停，其餘源略過，省請求）。單一源失敗不影響其他源。
  Future<OneBookFindResult> searchOne(
    ExtractedTitle title, {
    required List<BookSource> sources,
  }) async {
    final all = <SearchBook>[];
    for (final source in sources) {
      if (BookSourceKind.ofBookType(source.bookSourceType) != kind) continue;
      try {
        final found = await sourceSearch(source, title.title);
        all.addAll(found);
      } catch (error) {
        // 單一書源失敗照下一源，不中斷這一批（與既有搜尋一致）。
        AppLog.w('ImageFindService: 搜尋 ${source.bookSourceName} 失敗：$error');
      }
      final match = pickBestAutoMatch(title, all, shelfKeys, kind: kind);
      if (match != null) {
        return (title: title.title, match: match, all: all);
      }
    }
    return (
      title: title.title,
      match: pickBestAutoMatch(title, all, shelfKeys, kind: kind),
      all: all,
    );
  }
}

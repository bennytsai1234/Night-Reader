import 'dart:async';

import 'package:dio/dio.dart';
import 'package:night_reader/core/ai_extract/auto_match.dart';
import 'package:night_reader/core/ai_extract/image_find_batch_search.dart';
import 'package:night_reader/core/ai_extract/title_normalizer.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source.dart';

/// 逐本搜尋的結果（ADR 0095）：[match] 是自動加入那一本（最佳完全匹配）；
/// [all] 是這一本書在書源上搜到的所有結果，給結果頁讓讀者自己挑。
typedef OneBookFindResult = ({
  String title,
  SearchBook? match,
  List<SearchBook> all,
});

/// 以圖／文字搜書的單本搜尋介面（ADR 0095）。App 的批次頁直接使用
/// [ImageFindBatchSearch] 以取得逐本事件與取消；這裡保留給單本重搜或
/// 外部呼叫，內部同樣走批次調度器的時間限制與並發（ADR 0099）。
///
/// 書源搜尋與寫入都注入回調：App 裡接 `BookSourceService.searchBooks` 與
/// `BookDao`；測試注入假實作。這樣核心判定（加得準）可獨立驗證。
class ImageFindService {
  ImageFindService({
    required this.sourceSearch,
    this.shelfKeys = const {},
    this.kind = BookSourceKind.novel,
    this.config = const ImageFindBatchConfig(),
  });

  /// 對單一書源搜尋；回傳原始結果。App 裡是 `BookSourceService.searchBooks`。
  final Future<List<SearchBook>> Function(BookSource source, String key)
  sourceSearch;

  /// 書架既有書的 [autoShelfKey]，用來跳過已在書架的書。
  final Set<String> shelfKeys;
  final BookSourceKind kind;
  final ImageFindBatchConfig config;

  /// 搜一本書：交給批次調度器，照快源優先、8 秒硬預算、單源逾時與命中即停
  /// 執行；單一源失敗不影響其他源。
  Future<OneBookFindResult> searchOne(
    ExtractedTitle title, {
    required List<BookSource> sources,
    CancelToken? cancelToken,
  }) async {
    final engine = ImageFindBatchSearch(
      sources: sources,
      shelfKeys: shelfKeys,
      kind: kind,
      config: config,
      sourceSearch: (source, key, {cancelToken}) {
        if (cancelToken?.isCancelled ?? false) {
          throw cancelToken!.cancelError!;
        }
        return sourceSearch(source, key);
      },
    );
    final session = engine.startRun([title], onBookDone: (_) {});
    if (cancelToken != null) {
      unawaited(cancelToken.whenCancel.then((_) => session.cancel()));
    }
    final results = await session.done;
    if (results.isEmpty) {
      return (title: title.title, match: null, all: const <SearchBook>[]);
    }
    final found = results.first;
    return (
      title: title.title,
      match: found.outcome.match,
      all: found.outcome.candidates,
    );
  }
}

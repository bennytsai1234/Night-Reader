import 'package:night_reader/core/ai_extract/title_normalizer.dart';
import 'package:night_reader/core/ai_extract/title_relevance.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source_logic.dart';

/// 書架去重鍵（ADR 0095 第 5 條）：正規化後同書名＋同作者視為同一本。
String autoShelfKey(SearchBook book) =>
    '${canonicalTitleKey(book.name)}|${normalizeTitle(book.author ?? '')}';

/// 從一批搜尋結果裡挑「最佳完全匹配」自動加入書架（ADR 0095 四條規則）。
/// 任一條不成立就回 null，留給讀者在結果頁自己挑。
///
/// - [candidates] 是已經在「目前選的類別」裡搜到的結果；[kind] 再擋一次混類。
/// - [shelfKeys] 是書架既有書的 [autoShelfKey]，命中的跳過（第 5 條）。
/// - 識別到作者時要對得上（第 2 條）；沒識別到作者時，只有同書名同類且
///   **只有一個作者**才自動加（同書名兩個以上不同作者視為不同書）。
/// - 同一本多書源時只挑一個代表來源（[SearchBook.aggregate]，第 4 條）。
SearchBook? pickBestAutoMatch(
  ExtractedTitle wanted,
  List<SearchBook> candidates,
  Set<String> shelfKeys, {
  BookSourceKind kind = BookSourceKind.novel,
}) {
  final sameKind = candidates.where((book) => book.bookKind == kind).toList();
  final author = normalizeTitle(wanted.author);

  final matched = <SearchBook>[];
  for (final book in sameKind) {
    // 只有完全匹配才自動加入；近似匹配留在結果頁的「需確認」候選。
    if (!isExactTitleMatch(wanted.title, book.name)) continue;
    if (shelfKeys.contains(autoShelfKey(book))) continue;
    if (author.isNotEmpty) {
      // 識別到作者：結果作者正規化後要相等。
      if (normalizeTitle(book.author ?? '') != author) continue;
    }
    matched.add(book);
  }
  if (matched.isEmpty) return null;

  if (author.isEmpty) {
    // 沒識別到作者：只有唯一代表（不同作者算不同書）才自動加。
    final authors = {
      for (final book in matched) normalizeTitle(book.author ?? ''),
    };
    if (authors.length > 1) return null;
  }

  // 書名、作者、類別都對上；從同一本的多個書源挑一個代表（最新章節→最快→
  // 書源順序），給它的 variable 打上不自動下載的標記由呼叫端處理。
  return SearchBook.aggregate(matched);
}

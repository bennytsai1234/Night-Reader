import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/engine/analyze_rule.dart';
import 'package:night_reader/core/models/book/book_help.dart';
import 'package:night_reader/core/utils/java_regexp.dart';
import 'package:night_reader/core/engine/web_book/book_info_parser.dart';
import 'package:night_reader/core/source/source_progress.dart';
import 'package:night_reader/core/utils/string_utils.dart';
import 'package:night_reader/core/utils/html_formatter.dart';

import 'book_list_entry.dart';

class BookListParser {
  static Future<List<SearchBook>> parse({
    required BookSource source,
    required String body,
    required String baseUrl,
    required bool isSearch,
    String? variable,
    String? requestUrl,
    bool Function(String name, String author)? filter,
    bool Function(int size)? shouldBreak,
  }) => _parse(
    source: source,
    body: body,
    baseUrl: baseUrl,
    isSearch: isSearch,
    variable: variable,
    requestUrl: requestUrl ?? baseUrl,
    filter: filter,
    shouldBreak: shouldBreak,
  );

  static Future<List<SearchBook>> _parse({
    required BookSource source,
    required String body,
    required String baseUrl,
    required bool isSearch,
    required String? variable,
    required String requestUrl,
    bool Function(String name, String author)? filter,
    bool Function(int size)? shouldBreak,
  }) async {
    // 1. 搜尋網址就是詳情頁（bookUrlPattern）：照 Legado BookList.kt 只照
    // 詳情頁解析，結果或錯誤就是這次的搜尋結果，不回頭當書單解析（詳情頁
    // 的規則壞了要報出來，不是變成「沒有書」）。
    if (isSearch && _isDetailPage(source.bookUrlPattern, baseUrl)) {
      reportSourceProgress(const SourceDebugNote('≡連結為詳情頁'));
      final searchBook = await _getInfoItem(
        source: source,
        body: body,
        baseUrl: baseUrl,
        bookUrl: requestUrl,
        variable: variable,
        filter: filter,
      );
      return [?searchBook];
    }

    final rule = AnalyzeRule(source: source).setContent(body, baseUrl: baseUrl);
    try {
      final dynamic listRule = isSearch
          ? source.ruleSearch
          : _resolveExploreRule(source);
      if (listRule == null) return [];

      String ruleList = listRule.bookList ?? '';
      var isReverse = false;
      if (ruleList.startsWith('-')) {
        isReverse = true;
        ruleList = ruleList.substring(1);
      }
      if (ruleList.startsWith('+')) {
        ruleList = ruleList.substring(1);
      }

      final elements = rule.getElements(ruleList);

      // 2. 如果列表為空且未配置 bookUrlPattern，嘗試按詳情頁解析 (對標 Android 邏輯)
      if (elements.isEmpty &&
          (source.bookUrlPattern == null || source.bookUrlPattern!.isEmpty)) {
        // 照 Legado 寫出來：詳情頁的規則接著出錯時，看得出是照詳情頁解析
        // 了一頁搜尋結果（曾有書源的搜尋回空白，除錯只報詳情頁
        // 的 JS 解析失敗）。
        reportSourceProgress(const SourceDebugNote('└列表為空,按詳情頁解析'));
        final searchBook = await _getInfoItem(
          source: source,
          body: body,
          baseUrl: baseUrl,
          bookUrl: requestUrl,
          variable: variable,
          filter: filter,
        );
        return [?searchBook];
      }

      final books = <BookListEntry>[];
      final nameRule = listRule.name ?? '';
      final bookUrlRule = listRule.bookUrl ?? '';
      final authorRule = listRule.author ?? '';
      final kindRule = listRule.kind ?? '';
      final coverUrlRule = listRule.coverUrl ?? '';
      final introRule = listRule.intro ?? '';
      final latestChapterRule = listRule.lastChapter ?? '';
      final wordCountRule = listRule.wordCount ?? '';
      // 以 (name, author, bookUrl) 作為去重鍵，對標 Android LinkedHashSet<SearchBook>
      final seen = <(String, String, String)>{};

      for (final element in elements) {
        // 建立空的 SearchBook 作為 ruleData，以便儲存解析過程中產生的變數 (@put)
        final searchBook = BookListEntry(
          reversedList: isReverse,
          origin: source.bookSourceUrl,
          originName: source.bookSourceName,
          originOrder: source.customOrder,
          type: source.bookSourceType,
          variable: variable,
        );

        final itemRule = AnalyzeRule(
          ruleData: searchBook,
          source: source,
        ).setContent(element, baseUrl: baseUrl)..jsEngineOwner = rule;

        try {
          final name = BookHelp.formatBookName(_readString(itemRule, nameRule));
          if (name.isEmpty) continue;

          searchBook.name = name;
          searchBook.author = BookHelp.formatBookAuthor(
            _safeString(() => _readString(itemRule, authorRule)),
          );
          if (filter != null && !filter(name, searchBook.author ?? '')) {
            continue;
          }
          searchBook.kind = _safeStringList(
            () => _readStringList(itemRule, kindRule),
          ).join(',');
          searchBook.coverUrl = BookInfoParser.coverUrlFrom(
            _safeString(() => _readString(itemRule, coverUrlRule)),
            baseUrl,
          );
          searchBook.intro = HtmlFormatter.format(
            _safeString(() => _readString(itemRule, introRule)),
          );
          searchBook.latestChapterTitle = _safeString(
            () => _readString(itemRule, latestChapterRule),
          );
          searchBook.wordCount = StringUtils.wordCountFormat(
            _safeString(() => _readString(itemRule, wordCountRule)),
          );

          var bookUrl = _readString(itemRule, bookUrlRule, isUrl: true);
          // 空 bookUrl fallback 為 baseUrl (對標 Android BookList 邏輯)
          if (bookUrl.isEmpty) bookUrl = baseUrl;
          searchBook.bookUrl = bookUrl;
          // 清單抓到的書網址就是這一頁時，這一頁也是它的詳情頁（同 Legado
          // BookList.kt:134）：留給打開書時解析，不再連網。`href="#"` 補成的
          // 網址也還是這一頁，重新請求會漏掉表單送出的內容。
          searchBook.missingLink = bookUrl == baseUrl || bookUrl == '$baseUrl#';
          if (searchBook.missingLink) searchBook.infoHtml = body;

          // 去重：同一個 (name, author, bookUrl) 只保留首次出現
          final dedupKey = (name, searchBook.author ?? '', bookUrl);
          if (!seen.add(dedupKey)) continue;

          books.add(searchBook);
          if (shouldBreak?.call(books.length) == true) {
            break;
          }
        } finally {
          itemRule.dispose();
        }
      }

      BookListEntry.classify(source, baseUrl, books);
      return List<SearchBook>.of(isReverse ? books.reversed : books);
    } finally {
      rule.dispose();
    }
  }

  /// Legado `baseUrl.matches(it.toRegex())`：整個網址都符合才算詳情頁。
  /// 寫錯的正規表示式當成不是詳情頁：Java 認得、夜讀的轉換認不得的寫法不
  /// 讓整個搜尋失敗。
  static bool _isDetailPage(String? pattern, String baseUrl) {
    if (pattern == null || pattern.isEmpty) return false;
    try {
      return javaRegExp(pattern, wholeInput: true).hasMatch(baseUrl);
    } on FormatException {
      return false;
    }
  }

  /// 照詳情頁解析這一頁；書名作者不符 [filter]（精準搜尋、換源）或沒有書名
  /// 時是 null（Legado `getInfoItem`）。[bookUrl] 是這本書的網址（見
  /// `WebBook._requestUrl`），[baseUrl] 是回應的網址、補相對網址用。
  static Future<SearchBook?> _getInfoItem({
    required BookSource source,
    required String body,
    required String baseUrl,
    required String bookUrl,
    required String? variable,
    required bool Function(String name, String author)? filter,
  }) async {
    var book = Book(
      bookUrl: bookUrl,
      variable: variable,
      origin: source.bookSourceUrl,
      originName: source.bookSourceName,
      originOrder: source.customOrder,
      type: source.bookSourceType,
    );

    book = await BookInfoParser.parse(
      source: source,
      book: book,
      body: body,
      baseUrl: baseUrl,
    );

    if (filter?.call(book.name, book.author) == false) return null;
    if (book.name.isNotEmpty) {
      // 這一頁就是這本書的詳情頁：留在搜尋結果上，打開這本書時直接解析，
      // 不再連網（同 Legado BookList.kt 的 `searchBook.infoHtml = body`）。
      // 搜尋網址和書的網址不一定拿得到同一頁（POST、轉址）。
      book.infoHtml = body;
      return book.toSearchBook();
    }
    return null;
  }

  static String _safeString(String Function() reader) {
    try {
      return reader();
    } catch (_) {
      return '';
    }
  }

  static List<String> _safeStringList(List<String> Function() reader) {
    try {
      return reader();
    } catch (_) {
      return const <String>[];
    }
  }

  static String _readString(
    AnalyzeRule rule,
    String ruleText, {
    bool isUrl = false,
  }) {
    if (ruleText.isEmpty) return '';
    return rule.getString(ruleText, isUrl: isUrl);
  }

  static List<String> _readStringList(AnalyzeRule rule, String ruleText) {
    if (ruleText.isEmpty) return const <String>[];
    return rule.getStringList(ruleText);
  }

  /// 發現頁用搜尋規則解析：發現沒有自己的書單規則時（[_resolveExploreRule]）。
  static bool exploreUsesSearchRule(BookSource source) =>
      source.ruleSearch != null &&
      identical(_resolveExploreRule(source), source.ruleSearch);

  /// 發現頁用的書單規則：發現有自己的書單規則就用它，沒有時用搜尋規則（同
  /// Legado `BookList.analyzeBookList`）。自己的規則抓不到書時照實是空的。
  static dynamic _resolveExploreRule(BookSource source) {
    final exploreRule = source.ruleExplore;
    final exploreBookList = exploreRule?.bookList?.trim() ?? '';
    if (exploreBookList.isNotEmpty) {
      return exploreRule;
    }
    return source.ruleSearch ?? exploreRule;
  }
}

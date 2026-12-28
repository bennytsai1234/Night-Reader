import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/engine/analyze_url.dart';
import 'package:night_reader/core/engine/analyze_rule.dart';
import 'package:night_reader/core/engine/js/legacy_js_syntax.dart';
import 'package:night_reader/core/engine/rule_data_fields.dart';
import 'package:night_reader/core/engine/web_book/book_list_parser.dart';
import 'package:night_reader/core/engine/web_book/book_info_parser.dart';
import 'package:night_reader/core/engine/web_book/chapter_list_parser.dart';
import 'package:night_reader/core/engine/web_book/login_wall.dart';
import 'package:night_reader/core/engine/web_book/web_book_pages.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/models/source/rule_data.dart';
import 'package:night_reader/core/network/response_limits.dart';
import 'package:night_reader/core/network/str_response.dart';
import 'package:night_reader/core/utils/network_utils.dart';

/// WebBook - 書源抓取業務調度 (對標 Android model/webBook/WebBook.kt)
///
/// 抓取與解析在呼叫它的 isolate 執行，平常是書源 isolate（`SourceIsolate`，
/// ADR 0028；呼叫端經過 `BookSourceService`）。規則的 JS 會經由 `java.*` 用到
/// 網路、資料庫與 Cookie。
class WebBook {
  WebBook._();

  // 3000 章的合成目錄（#717）留十倍以上，照其他會展開很多項目的檔案
  // （ADR 0094）取五萬項。規則一直給新網址，卻連續多頁都是舊章，也要停。
  static const int _maxTocEntries = 50000;
  static const int _maxRepeatedPages = 10;

  /// 搜尋書籍 (對標 searchBookAwait)
  static Future<List<SearchBook>> searchBookAwait(
    BookSource source,
    String key, {
    int? page = 1,
    bool Function(String name, String author)? filter,
    bool Function(int size)? shouldBreak,
    CancelToken? cancelToken,
  }) async {
    final searchUrl = source.searchUrl;
    if (searchUrl == null || searchUrl.isEmpty) {
      throw SourceException('搜尋 URL 不能為空', sourceUrl: source.bookSourceUrl);
    }

    // 網址的 JS 用 java.put 存的變數，搜到的每本書都帶著（同 Legado）。
    final ruleData = RuleData();
    final analyzeUrl = AnalyzeUrl(
      searchUrl,
      source: source,
      key: key,
      page: page,
      ruleData: ruleData,
    );

    var res = await analyzeUrl.getStrResponse(cancelToken: cancelToken);
    res = runLoginCheckJs(analyzeUrl, res);
    _checkRedirect(source, res);

    final results = await BookListParser.parse(
      source: source,
      body: res.body,
      baseUrl: res.url,
      isSearch: true,
      variable: ruleData.variableJson,
      requestUrl: _requestUrl(analyzeUrl, res),
      filter: filter,
      shouldBreak: shouldBreak,
    );
    return results;
  }

  /// 探索書籍 (對標 exploreBookAwait)
  static Future<List<SearchBook>> exploreBookAwait(
    BookSource source,
    String url, {
    int? page = 1,
    CancelToken? cancelToken,
  }) async {
    final ruleData = RuleData();
    final analyzeUrl = AnalyzeUrl(
      url,
      source: source,
      page: page,
      ruleData: ruleData,
    );
    var res = await analyzeUrl.getStrResponse(cancelToken: cancelToken);
    res = runLoginCheckJs(analyzeUrl, res);
    _checkRedirect(source, res);

    final results = await BookListParser.parse(
      source: source,
      body: res.body,
      baseUrl: res.url,
      isSearch: false,
      variable: ruleData.variableJson,
      requestUrl: _requestUrl(analyzeUrl, res),
    );
    return results;
  }

  /// 這一頁直接是一本書的詳情時，書的網址（同 Legado `BookList.getInfoItem`）：
  /// 轉址過就是轉址後的網址，沒有就是請求的網址，含網址選項（POST、
  /// 標頭），之後打開這本書才照原樣請求。
  static String _requestUrl(AnalyzeUrl analyzeUrl, StrResponse res) =>
      res.isRedirect
      ? res.url
      : NetworkUtils.getAbsoluteURL(analyzeUrl.url, analyzeUrl.ruleUrl);

  /// 獲取書籍資訊 (對標 getBookInfoAwait)
  static Future<Book> getBookInfoAwait(
    BookSource source,
    Book book, {
    CancelToken? cancelToken,
  }) async {
    if (book.infoHtml != null && book.infoHtml!.isNotEmpty) {
      final parsed = await BookInfoParser.parse(
        source: source,
        book: book,
        body: book.infoHtml!,
        baseUrl: book.bookUrl,
      );
      parsed.infoHtml = book.infoHtml;
      if (parsed.tocUrl.isEmpty || parsed.tocUrl == parsed.bookUrl) {
        parsed.tocHtml = book.infoHtml;
      }
      return parsed;
    }

    final analyzeUrl = AnalyzeUrl(book.bookUrl, source: source, ruleData: book);
    var res = await analyzeUrl.getStrResponse(cancelToken: cancelToken);
    res = runLoginCheckJs(analyzeUrl, res);
    _checkRedirect(source, res);

    final parsed = await BookInfoParser.parse(
      source: source,
      book: book,
      body: res.body,
      baseUrl: book.bookUrl,
      redirectUrl: res.url,
    );
    parsed.infoHtml = res.body;
    if (parsed.tocUrl.isEmpty || parsed.tocUrl == parsed.bookUrl) {
      parsed.tocHtml = res.body;
    }
    return parsed;
  }

  /// 獲取目錄列表 (對標 getChapterListAwait / BookChapterList.analyzeChapterList)
  /// 支援 nextTocUrl 多頁目錄自動翻頁、isReverse、去重、formatJs、並發抓取
  ///
  /// 並發抓取的目錄分頁預設略過抓不到的頁，先給出能讀的部分；[requireComplete]
  /// 時任一頁失敗就整個失敗，給要拿結果整份替換已存目錄的呼叫端用。
  static Future<List<BookChapter>> getChapterListAwait(
    BookSource source,
    Book book, {
    int? chapterLimit,
    int? pageConcurrency,
    CancelToken? cancelToken,
    bool requireComplete = false,
  }) async {
    final budget = WebBookPages(
      '目錄',
      pageConcurrency: pageConcurrency,
      cancelToken: cancelToken,
    );
    final rule = AnalyzeRule(source: source, ruleData: book);
    try {
      // 預整理 JS 呼叫了 java.refreshTocUrl()：重讀書籍詳情，目錄從新的
      // 目錄網址抓（同 Legado）。剛讀過詳情的書帶著詳情頁，直接重新解析。
      // 結果寫回同一本書：呼叫端照這本書抄回規則改過的欄位與變數。
      if (rule.preUpdateToc()) {
        final refreshed = await getBookInfoAwait(
          source,
          book,
          cancelToken: cancelToken,
        );
        for (final field in bookRuleFields.values) {
          field.write(book, field.read(refreshed));
        }
        book
          ..infoHtml = refreshed.infoHtml
          ..tocHtml = refreshed.tocHtml;
      }

      final chapters = <String, BookChapter>{};
      final size = budget.textBudget();
      var entries = 0;
      var isReverse = false;
      bool needMore() => chapterLimit == null || entries < chapterLimit;

      // 校驗只抽前幾章的 chapterLimit 可以提早成功。安全上限則必須整份失敗，
      // 包括後來會去重的項目，不能等單頁的所有章節都展開才檢查。
      void countChapter(BookChapter chapter) {
        if (++entries > _maxTocEntries) {
          throw ResourceLimitException('目錄超過 $_maxTocEntries 個項目，已停止載入');
        }
        _chargeChapter(size, chapter);
      }

      Future<List<String>> appendPage(
        String url,
        StrResponse response, {
        bool first = false,
        bool readNextUrls = true,
      }) async {
        budget.checkCancelled();
        budget.includePage(response);
        budget.redirectedTo(response.url);
        final result = await ChapterListParser.parse(
          source: source,
          book: book,
          body: response.body,
          baseUrl: url,
          redirectUrl: response.url,
          maxChapters: chapterLimit == null ? null : chapterLimit - entries,
          onChapter: countChapter,
          readNextUrls: readNextUrls,
        );
        if (first) {
          // 首頁可以只有分頁索引。
          LoginWall.checkToc(
            response,
            empty: result.chapters.isEmpty && result.nextUrls.isEmpty,
          );
          isReverse = result.isReverse;
        } else if (requireComplete && result.chapters.isEmpty) {
          LoginWall.checkToc(response, empty: true);
          throw TocEmptyException('目錄分頁沒有章節');
        }

        for (final chapter in result.chapters) {
          // 同 Legado 先依書源方向反轉再按網址去重。正序要保留最後一筆
          // 及其位置，倒序保留第一筆。同名不同網址的章節都留下來。
          if (!isReverse) chapters.remove(chapter.url);
          chapters.putIfAbsent(chapter.url, () => chapter);
        }
        return result.nextUrls;
      }

      Future<StrResponse> fetch(String url, {bool first = false}) =>
          _loadTocResponse(
            source: source,
            book: book,
            url: url,
            first: first,
            budget: budget.responses,
            cancelToken: cancelToken,
          );

      final initialUrl = book.tocUrl.isNotEmpty ? book.tocUrl : book.bookUrl;
      budget.reserve(initialUrl);
      final nextUrls = await appendPage(
        initialUrl,
        await fetch(initialUrl, first: true),
        first: true,
      );

      if (nextUrls.length > 1 && needMore()) {
        // 首頁已列出所有分頁。一次只收一批，照原順序解析完才抓下一批，
        // 不替所有網址同時建立工作，也不把所有網頁保留到最後。
        final urls = nextUrls.where(budget.reserve).toList();
        for (
          var start = 0;
          start < urls.length && needMore();
          start += budget.concurrency
        ) {
          budget.checkCancelled();
          final end = math.min(start + budget.concurrency, urls.length);
          final responses = await budget.waitForBatch([
            for (var i = start; i < end; i++)
              _parallelTocPage(urls[i], fetch, allowPartial: !requireComplete),
          ]);
          for (final (offset, response) in responses.indexed) {
            if (!needMore()) break;
            if (response == null) continue;
            await appendPage(
              urls[start + offset],
              response,
              readNextUrls: false,
            );
          }
        }
      } else {
        var url = nextUrls.firstOrNull;
        var repeated = 0;
        while (url != null && needMore() && budget.reserve(url)) {
          budget.checkCancelled();
          if (repeated >= _maxRepeatedPages) {
            throw ResourceLimitException(
              '目錄連續 $_maxRepeatedPages 頁沒有新章節，已停止載入',
            );
          }
          final before = chapters.length;
          url = (await appendPage(url, await fetch(url))).firstOrNull;
          repeated = chapters.length == before ? repeated + 1 : 0;
        }
      }

      budget.checkCancelled();
      final reverseToc = book.readConfig?.reverseToc ?? false;
      final ordered = chapters.values.toList();
      final deduped = isReverse != reverseToc
          ? ordered.reversed.toList()
          : ordered;
      for (var i = 0; i < deduped.length; i++) {
        deduped[i].index = i;
      }

      _formatTitles(source, book, deduped, budget);

      // 從既有的 DB 資料回填 wordCount (對標 Android BookChapterList.getWordCount)
      await _fillWordCount(deduped, book);

      budget.checkCancelled();
      return deduped;
    } finally {
      rule.dispose();
    }
  }

  /// 目錄的 `formatJs`，同 Legado `BookChapterList.analyzeChapterList`：目錄
  /// 排成最後的順序、編好號之後逐章跑，`index` 從 1 起、`title` 是原章名、
  /// `chapter` 是這一章，`gInt` 是整份目錄共用、從 0 起的計數。傳回值不是
  /// 空的就是新的章名；某一章出錯時那一章留著原章名。
  ///
  /// `index`、`gInt` 宣告成包住書源程式的區域變數，再用 `eval` 跑書源的程式：
  /// 規則 JS 結束時會清掉新增的全域變數，`gInt` 照這樣一章一章傳下去。
  static void _formatTitles(
    BookSource source,
    Book book,
    List<BookChapter> chapters,
    WebBookPages budget,
  ) {
    final formatJs = source.ruleToc?.formatJs;
    if (formatJs == null || formatJs.trim().isEmpty) return;
    final formatted = budget.textBudget();
    final code = jsonEncode(LegacyJsSyntax.normalize(formatJs));
    final rule = AnalyzeRule(source: source, ruleData: book);
    try {
      Object? gInt = 0;
      for (var i = 0; i < chapters.length; i++) {
        final chapter = chapters[i];
        try {
          // `page` 是夜讀原本給的序號（Legado 沒有這個變數），照舊給。
          rule
            ..setChapter(chapter)
            ..page = i + 1;
          final out = rule.evalJS(
            'var index = ${i + 1}; var gInt = ${jsonEncode(gInt)};'
            ' var __lrTitle = eval($code);'
            ' JSON.stringify([__lrTitle == null ? null : String(__lrTitle), gInt])',
            chapter.title,
          );
          final [title, counter] = jsonDecode('$out') as List;
          gInt = counter;
          if (title is String && title.isNotEmpty) {
            chapters[i] = chapter.copyWith(title: title);
          }
        } on AppException catch (error, stackTrace) {
          if (WebBookPages.isOverLimit(error)) rethrow;
          AppLog.e(
            '目錄 formatJs 規則失敗，保留原標題',
            error: error,
            stackTrace: stackTrace,
          );
        } on TimeoutException catch (error, stackTrace) {
          AppLog.e(
            '目錄 formatJs 執行逾時，保留原標題',
            error: error,
            stackTrace: stackTrace,
          );
        }
        // 改名規則可能把很短的章名展開成長文，超限不當成一般的改名失敗。
        _chargeChapter(formatted, chapters[i]);
      }
    } finally {
      rule.dispose();
    }
  }

  /// 重定向檢查 (對標 Android WebBook.checkRedirect)
  static void _checkRedirect(BookSource source, StrResponse res) {
    if (res.isRedirect) {
      AppLog.d('WebBook: 偵測到重定向 → ${res.url}');
    }
  }

  /// 閱讀時允許略過暫時連不上的分頁。超限和取消一律往外傳，
  /// 不能把截斷的目錄當成成功。
  static Future<StrResponse?> _parallelTocPage(
    String url,
    Future<StrResponse> Function(String) fetch, {
    required bool allowPartial,
  }) async {
    try {
      return await fetch(url);
    } on Exception catch (error, stackTrace) {
      final canSkip = switch (error) {
        DioException() => !CancelToken.isCancel(error),
        AppException() || TimeoutException() => true,
        _ => false,
      };
      if (!allowPartial || !canSkip || WebBookPages.isOverLimit(error)) {
        rethrow;
      }
      AppLog.e('WebBook: 並發目錄抓取失敗 $url', error: error, stackTrace: stackTrace);
      return null;
    }
  }

  static Future<StrResponse> _loadTocResponse({
    required BookSource source,
    required Book book,
    required String url,
    required bool first,
    required ResponseBudget budget,
    CancelToken? cancelToken,
  }) async {
    if (first) {
      final cachedBody = (book.tocHtml != null && book.tocHtml!.isNotEmpty)
          ? book.tocHtml
          : url == book.bookUrl
          ? book.infoHtml
          : null;
      if (cachedBody != null && cachedBody.isNotEmpty) {
        return StrResponse(
          url: url,
          body: cachedBody,
          headers: const <String, List<String>>{},
          raw: Response(
            requestOptions: StrResponse.requestFor(url),
            data: cachedBody,
          ),
        );
      }
    }
    final analyzeUrl = AnalyzeUrl(url, source: source, ruleData: book);
    var res = await analyzeUrl.getStrResponse(
      cancelToken: cancelToken,
      budget: budget,
    );
    res = runLoginCheckJs(analyzeUrl, res);
    _checkRedirect(source, res);
    return res;
  }

  // 書籍與目錄頁網址在同一頁共用，分頁網址由 WebBookPages 計量。
  static void _chargeChapter(ResponseBudget size, BookChapter chapter) {
    size.chargeText(chapter.title);
    size.chargeText(chapter.url);
    if (chapter.tag case final tag?) size.chargeText(tag);
    if (chapter.variable case final variable?) size.chargeText(variable);
    if (chapter.resourceUrl case final resource?) size.chargeText(resource);
    if (chapter.content case final content?) size.chargeText(content);
  }

  /// 以檔名為鍵，從 DAO 讀回既有章節的 wordCount
  /// (對標 Android BookChapterList.getWordCount)
  static Future<void> _fillWordCount(List<BookChapter> list, Book book) async {
    try {
      final dao = getIt<ChapterDao>();
      final wordCountMap = await dao.wordCountsByBook(book.bookUrl);
      if (wordCountMap.isEmpty) return;
      for (var i = 0; i < list.length; i++) {
        final wc = wordCountMap[list[i].getFileName()];
        if (wc != null && list[i].wordCount == null) {
          list[i] = list[i].copyWith(wordCount: wc);
        }
      }
    } catch (e) {
      AppLog.e('WebBook: 回填 wordCount 失敗: $e');
    }
  }
}

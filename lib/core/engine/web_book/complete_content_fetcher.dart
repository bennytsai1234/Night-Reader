import 'dart:collection';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/engine/analyze_url.dart';
import 'package:night_reader/core/engine/web_book/content_parser.dart';
import 'package:night_reader/core/engine/web_book/login_wall.dart';
import 'package:night_reader/core/engine/web_book/web_book_pages.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/source/source_interaction.dart';

/// 正文完整性優先的抓取器。
///
/// 所有 nextContentUrl 都必須完整走完才回傳成功；多個下一頁會以有限併發抓取，
/// 任一頁失敗即讓整章失敗，避免把半章寫入快取。
final class CompleteContentFetcher {
  CompleteContentFetcher._();

  static Future<String> fetch(
    BookSource source,
    Book book,
    BookChapter chapter, {
    String? nextChapterUrl,
    int? pageConcurrency,
    CancelToken? cancelToken,
  }) async {
    // 同 Legado `WebBook.getContentAwait`：正文規則空白時正文就是章節網址
    // （有聲書的章節網址本身是音訊），不抓。文字書照舊沒有正文：Legado 把
    // 網址顯示出來但不存，夜讀存成正文的話，下載會把整本記成下載好了。
    if ((source.ruleContent?.content ?? '').trim().isEmpty) {
      return book.bookKind == BookSourceKind.novel ? '' : chapter.url;
    }
    final stopAt = (nextChapterUrl == null || nextChapterUrl.isEmpty)
        ? await _storedNextChapterUrl(book, chapter)
        : nextChapterUrl;
    final budget = WebBookPages(
      '正文',
      pageConcurrency: pageConcurrency,
      cancelToken: cancelToken,
    )..reserve(chapter.url);
    final contentSize = budget.textBudget();
    final contentParts = StringBuffer();
    final pendingUrls = ListQueue<String>()..add(chapter.url);
    String? firstRedirectUrl;
    String? title;

    while (pendingUrls.isNotEmpty) {
      budget.checkCancelled();
      final batchSize = math.min(budget.concurrency, pendingUrls.length);
      final batchUrls = <String>[
        for (var i = 0; i < batchSize; i++) pendingUrls.removeFirst(),
      ];
      final pages = await budget.waitForBatch(
        batchUrls.map((url) async {
          final page = await _fetchPage(
            source,
            book,
            chapter,
            url,
            budget: budget,
            nextChapterUrl: stopAt,
          );
          // 規則展開的文字可能比網頁大。每頁完成就計量，不等整批到齊才擋。
          if (page.content.isNotEmpty) {
            if (contentSize.received > 0) contentSize.charge(1); // 頁與頁之間的換行
            contentSize.chargeText(page.content);
          }
          return page;
        }),
      );

      for (final page in pages) {
        if (page.content.isNotEmpty) {
          if (contentParts.isNotEmpty) contentParts.writeln();
          contentParts.write(page.content);
        }
        // 同 Legado `BookContent`：第一頁轉址後的網址也算抓過，後面的頁連回
        // 它時不再抓一次（不然正文整段重複）。
        if (firstRedirectUrl == null) budget.redirectedTo(page.baseUrl);
        firstRedirectUrl ??= page.baseUrl;
        title ??= page.title;
        for (final nextUrl in page.nextUrls) {
          if (budget.reserve(nextUrl)) pendingUrls.add(nextUrl);
        }
      }
    }

    final joined = contentParts.toString();
    final content = await ContentParser.finalizeContent(
      source: source,
      book: book,
      chapter: chapter,
      contentStr: joined,
      // 同 Legado BookContent 尾段：baseUrl 是章節網址、redirectUrl 是第一頁
      // 轉址後的網址，不是最後一頁的。
      baseUrl: chapter.url,
      redirectUrl: firstRedirectUrl,
    );
    budget.checkCancelled();
    if (!identical(content, joined)) budget.textBudget().chargeText(content);
    LoginWall.checkContent(null, content);
    // 正文規則從第一頁取到的章名（Legado `BookContent`）：整章抓完、沒被
    // 登入牆擋住才換，失敗時目錄不存進登入提示這類字。呼叫端照規則改過的
    // 章節欄位存回目錄。
    if (title != null) chapter.title = title;
    return content;
  }

  /// 沒給下一章網址時（書架自動下載、漫畫、有聲書），同 Legado `BookContent`
  /// 查這本書存著的目錄：下一章，沒有就第一章。「下一頁」規則抓到下一章的
  /// 連結時靠它停在本章，不把後面整本接進來。不在書架上的書沒有存目錄。
  static Future<String?> _storedNextChapterUrl(
    Book book,
    BookChapter chapter,
  ) async {
    if (!getIt.isRegistered<ChapterDao>()) return null;
    final chapters = getIt<ChapterDao>();
    try {
      return (await chapters.getChapter(
            book.bookUrl,
            chapter.index + 1,
          ))?.url ??
          (await chapters.getChapter(book.bookUrl, 0))?.url;
    } on Object catch (error) {
      // 停點只是多一道擋：讀不到目錄就照沒有停點抓，不讓這一章因此失敗。
      AppLog.w('正文：讀不到存著的目錄當停點：$error');
      return null;
    }
  }

  /// 抓一頁正文。這一頁的書源程式要使用者驗證而被擋下、這一頁因此失敗或
  /// 是空的，整章照「需要在網頁上驗證」失敗（ADR 0038），和登入牆一樣不存
  /// 半章。
  static Future<_FetchedContentPage> _fetchPage(
    BookSource source,
    Book book,
    BookChapter chapter,
    String url, {
    required WebBookPages budget,
    String? nextChapterUrl,
  }) => SourceInteraction.watchVerification(
    () => _fetchPageContent(
      source,
      book,
      chapter,
      url,
      budget: budget,
      nextChapterUrl: nextChapterUrl,
    ),
    gotNothing: (page) => page.content.trim().isEmpty,
    cancelToken: budget.cancelToken,
  );

  static Future<_FetchedContentPage> _fetchPageContent(
    BookSource source,
    Book book,
    BookChapter chapter,
    String url, {
    required WebBookPages budget,
    String? nextChapterUrl,
  }) async {
    // 同 Legado `WebBook.getContentAwait`：章節網址那一頁照正文規則的
    // `webJs`、`sourceRegex` 抓（網址開了 webView 才用得到），請求帶著這一章
    // （網址裡的規則讀得到章名、存進這一章），也從它取章名（`title`，見
    // [fetch]）；下一頁照一般的請求抓。
    final firstPage = url == chapter.url;
    // 同 Legado：章節網址就是書的網址、目錄頁還在手上（詳情頁就是目錄頁時
    // 存著的那一頁）就直接解析，不再抓一次，也不跑 webJs 與登入檢查。
    final storedPage = book.tocHtml;
    if (firstPage &&
        url == book.bookUrl &&
        storedPage != null &&
        storedPage.isNotEmpty) {
      budget.responses.chargeText(storedPage);
      final result = await ContentParser.parse(
        source: source,
        book: book,
        chapter: chapter,
        body: storedPage,
        baseUrl: url,
        redirectUrl: url,
        nextChapterUrl: nextChapterUrl,
        readTitle: true,
      );
      LoginWall.checkContent(null, result.content);
      return _FetchedContentPage(
        content: result.content,
        nextUrls: result.nextUrls,
        baseUrl: url,
        title: result.title,
      );
    }
    final contentRule = source.ruleContent;
    final analyzeUrl = AnalyzeUrl(
      url,
      source: source,
      ruleData: book,
      chapter: firstPage ? chapter : null,
    );
    var response = await analyzeUrl.getStrResponse(
      cancelToken: budget.cancelToken,
      budget: budget.responses,
      jsStr: firstPage ? contentRule?.webJs : null,
      sourceRegex: firstPage ? contentRule?.sourceRegex : null,
    );
    response = runLoginCheckJs(analyzeUrl, response);
    budget.includePage(response);

    final result = await ContentParser.parse(
      source: source,
      book: book,
      chapter: chapter,
      body: response.body,
      baseUrl: url,
      redirectUrl: response.url,
      nextChapterUrl: nextChapterUrl,
      readTitle: firstPage,
    );
    // 任何一頁被登入牆擋住，整章失敗，不存半章。
    LoginWall.checkContent(response, result.content);
    return _FetchedContentPage(
      content: result.content,
      nextUrls: result.nextUrls,
      baseUrl: response.url,
      title: result.title,
    );
  }
}

class _FetchedContentPage {
  const _FetchedContentPage({
    required this.content,
    required this.nextUrls,
    required this.baseUrl,
    this.title,
  });

  final String content;
  final List<String> nextUrls;
  final String baseUrl;
  final String? title;
}

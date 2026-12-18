import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/book/reader_chapter_content.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/storage/book_illustration_storage.dart';
import 'package:night_reader/core/source/book_source_service.dart';
import 'package:night_reader/core/local_book/local_book_service.dart';
import 'package:night_reader/core/network/response_limits.dart';
import 'package:night_reader/core/storage/reader_chapter_content_store.dart';

class ChapterContentPreparationResult {
  const ChapterContentPreparationResult({
    required this.content,
    required this.status,
    this.failureMessage,
    this.failureCause,
  });

  final String content;
  final ReaderChapterContentStatus status;
  final String? failureMessage;

  /// 失敗時接到的錯誤（正文是空的時候是 [ContentEmptyException]）：
  /// [failureMessage] 是閱讀器用的固定說法，下載照錯誤種類另外說明
  /// （`DownloadFailure`）。
  final Object? failureCause;

  bool get isReady => status == ReaderChapterContentStatus.ready;
  bool get isFailed => status == ReaderChapterContentStatus.failed;

  factory ChapterContentPreparationResult.ready(String content) {
    return ChapterContentPreparationResult(
      content: content,
      status: ReaderChapterContentStatus.ready,
    );
  }

  factory ChapterContentPreparationResult.failed(
    String message, {
    Object? cause,
  }) {
    return ChapterContentPreparationResult(
      content: message,
      status: ReaderChapterContentStatus.failed,
      failureMessage: message,
      failureCause: cause,
    );
  }
}

class ChapterContentPreparationPipeline {
  ChapterContentPreparationPipeline({
    required this.book,
    required this.contentStore,
    required this.sourceDao,
    required this.service,
    this.getSource,
    this.setSource,
    this.resolveNextChapterUrl,
    this.shouldStore,
    this.retryDelay = _defaultRetryDelay,
  });

  final Book book;
  final ReaderChapterContentStore? contentStore;
  final BookSourceDao sourceDao;
  final BookSourceService service;
  final BookSource? Function()? getSource;
  final void Function(BookSource source)? setSource;
  final String? Function(int chapterIndex)? resolveNextChapterUrl;

  /// 這份正文還要不要存：閱讀器換目錄時（改編碼）先退役，退役之後才做完的
  /// 讀章不再寫回舊正文。null 是照常存。
  final bool Function()? shouldStore;
  final Duration Function(int attempt) retryDelay;

  final Map<String, Future<ChapterContentPreparationResult>> _inFlight =
      <String, Future<ChapterContentPreparationResult>>{};

  static Duration _defaultRetryDelay(int attempt) {
    return Duration(milliseconds: 500 * (1 << attempt));
  }

  Future<ChapterContentPreparationResult> prepare({
    required int chapterIndex,
    required BookChapter chapter,
    BookSource? sourceOverride,
    bool forceRefresh = false,
    bool saveChapterMetadata = true,
    int maxAttempts = 1,
    CancelToken? cancelToken,
  }) async {
    final store = contentStore;
    if (!forceRefresh && store != null) {
      final entry = await store.getContentEntry(book: book, chapter: chapter);
      if (entry != null && entry.hasDisplayContent && !entry.isFailed) {
        await fetchStoredIllustrations(
          entry.content!,
          sourceOverride: sourceOverride,
          cancelToken: cancelToken,
        );
        return ChapterContentPreparationResult.ready(entry.content!);
      }
    }

    final key = ReaderChapterContentStore.inFlightKeyFor(
      book: book,
      chapter: chapter,
      chapterIndex: chapterIndex,
      sourceOverride: sourceOverride,
      forceRefresh: forceRefresh,
      saveChapterMetadata: saveChapterMetadata,
      maxAttempts: maxAttempts,
    );
    final existing = _inFlight[key];
    if (existing != null) return existing;

    final fetch = _fetchAndStore(
      chapterIndex: chapterIndex,
      chapter: chapter,
      sourceOverride: sourceOverride,
      replaceStored: forceRefresh,
      saveChapterMetadata: saveChapterMetadata,
      maxAttempts: maxAttempts,
      cancelToken: cancelToken,
    );
    _inFlight[key] = fetch;
    return fetch.whenComplete(() {
      if (identical(_inFlight[key], fetch)) {
        _inFlight.remove(key);
      }
    });
  }

  /// 已存的網路書正文 [content] 裡還沒試過的插圖抓下來，例如還原備份後
  /// （插圖不在備份裡）圖檔不在、標記還在時（ADR 0050）。確定抓不到的不再
  /// 抓，要重新取得這一章才再試。回傳是不是每張都抓到或確定抓不到；書源
  /// 不在、連不上時為 false，給這本書留「還沒抓圖」的記號，書架自動下載
  /// 照重試規則再補。
  ///
  /// 匯入書架檔帶回的正文是別人寫的：插圖網址的主機和書源不同時不帶書源的
  /// Cookie 與登入標頭，同一個網站照舊帶（ADR 0086）。
  Future<bool> fetchStoredIllustrations(
    String content, {
    BookSource? sourceOverride,
    CancelToken? cancelToken,
  }) async {
    if (book.isLocal || !content.contains('<img')) return true;
    final dir = await BookIllustrationStorage.dirFor(book);
    if ((await BookIllustrationStorage.untriedSources(dir, content)).isEmpty) {
      return true;
    }
    final fromSource = await BookIllustrationStorage.isFromSource(book);
    final source =
        sourceOverride ??
        getSource?.call() ??
        await sourceDao.getByUrl(book.origin);
    var complete = false;
    if (source != null) {
      try {
        complete =
            await service.fetchIllustrations(
              source,
              book,
              content,
              dir: dir,
              retryMissing: false,
              externalContent: !fromSource,
              cancelToken: cancelToken,
            ) ==
            0;
      } on DioException catch (error) {
        if (error.type == DioExceptionType.cancel) rethrow;
      } on Exception catch (error) {
        AppLog.w('補抓插圖失敗 ${book.bookUrl}: $error');
      }
    }
    if (!complete) {
      await BookIllustrationStorage.markUnfetched(book, fromSource: fromSource);
    }
    return complete;
  }

  /// [content] 裡的插圖都抓到或確定抓不到了（本地書一律是）。
  Future<bool> illustrationsSettled(String content) async {
    if (book.isLocal || !content.contains('<img')) return true;
    final dir = await BookIllustrationStorage.dirFor(book);
    return (await BookIllustrationStorage.untriedSources(dir, content)).isEmpty;
  }

  void reset() {
    _inFlight.clear();
  }

  /// [replaceStored]：使用者明確要重抓（[prepare] 的 forceRefresh），抓到
  /// 就換掉存著的正文；否則是自動補抓，抓的期間這一章已經存好正文（例如
  /// 使用者借來的，ADR 0080）就不蓋。
  Future<ChapterContentPreparationResult> _fetchAndStore({
    required int chapterIndex,
    required BookChapter chapter,
    required BookSource? sourceOverride,
    required bool replaceStored,
    required bool saveChapterMetadata,
    required int maxAttempts,
    required CancelToken? cancelToken,
  }) async {
    final attempts = maxAttempts < 1 ? 1 : maxAttempts;
    for (var attempt = 0; attempt < attempts; attempt++) {
      final result = await _fetchOnce(
        chapterIndex: chapterIndex,
        chapter: chapter,
        sourceOverride: sourceOverride,
        cancelToken: cancelToken,
      );
      // 規則 JS 可能把取消接住、當成抓不到：取消了就什麼都不寫。
      if (cancelToken?.cancelError case final cancelled?) throw cancelled;
      if (result.isReady || attempt == attempts - 1) {
        await _storeResult(
          chapter: chapter,
          result: result,
          replaceStored: replaceStored,
          saveChapterMetadata: saveChapterMetadata,
        );
        return await _keptResult(chapter, result, replaceStored);
      }
      // 等下一次重試期間取消了就不再試，什麼都不寫。
      await Future.any<Object?>([
        Future<void>.delayed(retryDelay(attempt)),
        ?cancelToken?.whenCancel,
      ]);
      if (cancelToken?.cancelError case final cancelled?) throw cancelled;
    }

    final result = ChapterContentPreparationResult.failed('加載正文失敗');
    await _storeResult(
      chapter: chapter,
      result: result,
      replaceStored: replaceStored,
      saveChapterMetadata: saveChapterMetadata,
    );
    return await _keptResult(chapter, result, replaceStored);
  }

  /// 自動補抓交出的是最後存著的那一份：抓的期間這一章已經存好正文（使用者
  /// 借來或重新取得的，ADR 0080）時，晚到的這份沒存進去，抓失敗也一樣，
  /// 交出存著的，下載、閱讀器與插圖才照同一份算。
  Future<ChapterContentPreparationResult> _keptResult(
    BookChapter chapter,
    ChapterContentPreparationResult fetched,
    bool replaceStored,
  ) async {
    final store = contentStore;
    if (replaceStored || store == null || book.isLocal) return fetched;
    final entry = await store.getContentEntry(book: book, chapter: chapter);
    if (entry == null ||
        !entry.hasDisplayContent ||
        entry.isFailed ||
        entry.content == fetched.content) {
      return fetched;
    }
    return ChapterContentPreparationResult.ready(entry.content!);
  }

  Future<ChapterContentPreparationResult> _fetchOnce({
    required int chapterIndex,
    required BookChapter chapter,
    required BookSource? sourceOverride,
    required CancelToken? cancelToken,
  }) async {
    try {
      if (book.isLocal) {
        final raw = await LocalBookService().getContent(book, chapter);
        if (raw.trim().isNotEmpty) {
          return ChapterContentPreparationResult.ready(raw);
        }
        return ChapterContentPreparationResult.failed('章節內容為空 (可能解析規則有誤)');
      }

      // 目錄給卷名的假網址（卷名＋序號，`ChapterListParser`）的分卷標題
      // 沒有正文，不向書源抓，那一章只有卷名；同 Legado
      // `WebBook.getContentAwait`（正文是目錄的更新時間欄，通常是空的）。
      if (chapter.isVolume && chapter.url.startsWith(chapter.title)) {
        return ChapterContentPreparationResult.ready(chapter.tag ?? '');
      }

      var source = sourceOverride ?? getSource?.call();
      source ??= await sourceDao.getByUrl(book.origin);
      if (source != null) {
        setSource?.call(source);
      }
      if (source == null) {
        return ChapterContentPreparationResult.failed('加載章節失敗: 找不到書源');
      }

      final nextChapterUrl = resolveNextChapterUrl?.call(chapterIndex);
      final resolvedSource = source;
      final raw = await service.getContent(
        resolvedSource,
        book,
        chapter,
        nextChapterUrl: nextChapterUrl,
        cancelToken: cancelToken,
      );
      if (raw.trim().isEmpty) {
        // 有連結的卷首也可能只有卷名。缺少正文規則時根本沒有發出
        // 請求，仍應報錯。空卷首可以閱讀，但不存成已下載的正文。
        if (chapter.isVolume &&
            chapter.url.isNotEmpty &&
            !chapter.isLocked &&
            book.bookKind == BookSourceKind.novel &&
            (resolvedSource.ruleContent?.content ?? '').trim().isNotEmpty) {
          return ChapterContentPreparationResult.ready('');
        }
        const message = '章節內容為空 (可能解析規則有誤)';
        return ChapterContentPreparationResult.failed(
          message,
          cause: ContentEmptyException(message),
        );
      }
      // 插圖抓完（或確定抓不到）這章才算好，抓不到的不畫（ADR 0050）。
      // 連不上的圖留記號，書架自動下載之後再補（[fetchStoredIllustrations]）。
      if (raw.contains('<img')) {
        final pending = await service.fetchIllustrations(
          resolvedSource,
          book,
          raw,
          dir: await BookIllustrationStorage.dirFor(book),
          cancelToken: cancelToken,
        );
        if (pending > 0) await BookIllustrationStorage.markUnfetched(book);
      }
      return ChapterContentPreparationResult.ready(raw);
    } on DioException catch (error) {
      if (error.type == DioExceptionType.cancel) rethrow;
      return ChapterContentPreparationResult.failed(
        _networkFailureMessage(error),
        cause: error,
      );
    } on FileSystemException catch (error) {
      return ChapterContentPreparationResult.failed(
        '讀取本地書籍失敗: ${error.message}',
        cause: error,
      );
    } on LocalBookContentException catch (error) {
      return ChapterContentPreparationResult.failed(
        error.message,
        cause: error,
      );
    } on LockedChapterException catch (error) {
      // 不是載入出錯：閱讀器在它前面停住、照這句說明（ADR 0057）。
      return ChapterContentPreparationResult.failed(
        error.message,
        cause: error,
      );
    } on AppException catch (error) {
      return ChapterContentPreparationResult.failed(
        '加載章節失敗: ${error.message}',
        cause: error,
      );
    } on TimeoutException catch (error) {
      // 規則等網站等過時限（RuleJsStageTimeoutException）：網站太慢，和
      // 連線逾時一樣算這一章抓不到。
      return ChapterContentPreparationResult.failed(
        '加載章節失敗: 連線逾時',
        cause: error,
      );
    }
  }

  static String _networkFailureMessage(DioException error) {
    // 回應太大是夜讀自己的上限，不是網站或連線的問題（#693）。
    if (responseLimitOf(error) case final limit?) {
      return '加載章節失敗: ${limit.message}';
    }
    final code = error.response?.statusCode;
    if (code != null) return '加載章節失敗: 伺服器回應 $code';
    return switch (error.type) {
      DioExceptionType.connectionTimeout ||
      DioExceptionType.receiveTimeout ||
      DioExceptionType.sendTimeout => '加載章節失敗: 連線逾時',
      DioExceptionType.connectionError => '加載章節失敗: 網路連線失敗',
      _ => '加載章節失敗: 網路錯誤',
    };
  }

  Future<void> _storeResult({
    required BookChapter chapter,
    required ChapterContentPreparationResult result,
    required bool replaceStored,
    required bool saveChapterMetadata,
  }) async {
    final store = contentStore;
    // 付費還沒買的章節照樣回傳顯示，由 store 決定不存。
    if (store == null || result.content.trim().isEmpty) return;
    if (shouldStore?.call() == false) return;
    if (result.isReady) {
      await store.saveRawContent(
        book: book,
        chapter: chapter,
        content: result.content,
        saveChapterMetadata: saveChapterMetadata,
        replaceStored: replaceStored,
      );
      return;
    }
    await store.saveFailure(
      book: book,
      chapter: chapter,
      message: result.failureMessage ?? result.content,
      saveChapterMetadata: saveChapterMetadata,
    );
  }
}

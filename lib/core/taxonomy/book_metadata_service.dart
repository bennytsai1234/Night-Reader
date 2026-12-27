import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import '../database/dao/book_classification_dao.dart';
import '../database/dao/book_dao.dart';
import '../database/dao/book_source_dao.dart';
import '../di/injection.dart';
import '../diagnostics/app_log_service.dart';
import '../engine/web_book/cover_meta_fallback.dart';
import '../local_book/local_book_service.dart';
import '../local_book/txt_parser.dart';
import '../models/book/book.dart';
import '../models/book/book_classification.dart';
import '../models/source/book_source.dart';
import '../source/book_source_service.dart';
import '../storage/book_cover_storage_service.dart';
import '../utils/string_utils.dart';
import '../utils/word_count.dart';
import 'ai_book_classification.dart';
import 'ai_book_status_inference.dart';
import 'book_classification_settings.dart';
import 'book_classifier.dart';
import 'book_status_inference.dart';
import 'book_taxonomy.dart';

/// 背景補全的結果：有寫回任何欄位或分類就回 true，呼叫端據此重讀書架。
typedef EnrichmentResult = ({
  bool changed,
  int metadataFetched,
  int coversFetched,
  int statusesInferred,
  int classified,
  int aiClassified,
  int aiStatusesInferred,
  int attempted,
});

typedef EnrichmentProgress = void Function(int done, int total);

class CoverRefreshResult {
  const CoverRefreshResult({
    required this.success,
    required this.message,
    this.coverUrl,
    this.coverLocalPath,
  });

  final bool success;
  final String message;
  final String? coverUrl;
  final String? coverLocalPath;
}

/// 本地/書源書的書架元資料補全、規則分類、AI 分類與手動覆寫。
///
/// 書架開啟時由 provider 呼叫 [enrichShelfBooks]：限量、限制並行、每本有
/// 逾時，並用 `metadataEnrichedAt` 做冷卻快取；網路補全在背景跑，不阻塞
/// 首屏。任何一步失敗只記 log，不影響書架。
class BookMetadataService {
  BookMetadataService({
    BookClassificationDao? classificationDao,
    BookDao? bookDao,
    BookSourceDao? sourceDao,
    BookSourceService? sourceService,
    Future<BookTaxonomy> Function()? taxonomyLoader,
    this.aiClassifier,
    DefaultAiBookStatusInferencer? aiStatusInferencer,
    BookCoverStorageService? coverStorage,
    BookClassificationSettings? settings,
    DateTime Function()? clock,
    this.retryAttempts = 3,
    this.retryDelay = const Duration(milliseconds: 150),
    this.tocTimeout = const Duration(seconds: 12),
  }) : _classificationDaoOverride = classificationDao,
       _bookDaoOverride = bookDao,
       _sourceDaoOverride = sourceDao,
       _sourceService = sourceService ?? BookSourceService(),
       _taxonomyLoader = taxonomyLoader ?? BookTaxonomy.load,
       _settings = settings ?? BookClassificationSettings(),
       _coverStorage = coverStorage ?? BookCoverStorageService(),
       _aiStatusInferencer =
           aiStatusInferencer ?? DefaultAiBookStatusInferencer(),
       _clock = clock ?? DateTime.now;

  final BookClassificationDao? _classificationDaoOverride;
  final BookDao? _bookDaoOverride;
  final BookSourceDao? _sourceDaoOverride;
  final BookSourceService _sourceService;
  final Future<BookTaxonomy> Function() _taxonomyLoader;
  final DefaultAiBookClassifier? aiClassifier;
  final DefaultAiBookStatusInferencer _aiStatusInferencer;
  final BookCoverStorageService _coverStorage;
  final BookClassificationSettings _settings;
  final DateTime Function() _clock;
  final int retryAttempts;
  final Duration retryDelay;
  final Duration tocTimeout;

  /// 背景補全的冷卻時間：同一本書七天內不重複打書源。
  static const Duration metadataTtl = Duration(days: 7);
  static const int defaultEnrichLimit = 6;
  static const int defaultConcurrency = 2;
  static const Duration defaultFetchTimeout = Duration(seconds: 8);
  static const int maxLocalCountBytes = 40 * 1024 * 1024;

  BookClassificationDao? get _classificationDao {
    if (_classificationDaoOverride != null) return _classificationDaoOverride;
    return getIt.isRegistered<BookClassificationDao>()
        ? getIt<BookClassificationDao>()
        : null;
  }

  BookDao? get _bookDao {
    if (_bookDaoOverride != null) return _bookDaoOverride;
    return getIt.isRegistered<BookDao>() ? getIt<BookDao>() : null;
  }

  BookSourceDao? get _sourceDao {
    if (_sourceDaoOverride != null) return _sourceDaoOverride;
    return getIt.isRegistered<BookSourceDao>() ? getIt<BookSourceDao>() : null;
  }

  BookTaxonomy? _taxonomyValue;

  /// 快取已解碼的分類表值，不跨 zone 共用未完成的 Future（測試的假時鐘
  /// 各家不同，共用的 Future 會讓下一個測試等不到）。
  Future<BookTaxonomy> taxonomy() async {
    final cached = _taxonomyValue;
    if (cached != null) return cached;
    try {
      return _taxonomyValue = await _taxonomyLoader();
    } catch (error) {
      AppLog.w('載入書籍分類表失敗，分類停用：$error');
      return _taxonomyValue = BookTaxonomy.empty();
    }
  }

  Future<Map<String, BookClassification>> loadClassifications() async {
    final dao = _classificationDao;
    if (dao == null) return const {};
    try {
      return {for (final item in await dao.getAll()) item.bookKey: item};
    } catch (error) {
      AppLog.w('讀取書籍分類失敗：$error');
      return const {};
    }
  }

  Future<BookClassification?> getClassification(Book book) async {
    final dao = _classificationDao;
    if (dao == null) return null;
    try {
      return await dao.getByKey(book.bookKey);
    } catch (error) {
      AppLog.w('讀取書籍分類失敗：$error');
      return null;
    }
  }

  /// 規則/元資料分類並存檔。回傳存檔後的分類（被既有鎖定或更高優先
  /// 來源擋下時回傳既有資料）。
  Future<BookClassification?> classifyAndSave(
    Book book, {
    List<String> subjects = const [],
    String? fileName,
    bool force = false,
  }) async {
    final taxonomy = await this.taxonomy();
    if (taxonomy.categories.isEmpty) return getClassification(book);
    final result = classifyBookByRules(
      book: book,
      taxonomy: taxonomy,
      metadataSubjects: subjects,
      fileName: fileName,
    );
    if (result.isEmpty) return getClassification(book);
    final dao = _classificationDao;
    if (dao == null) return null;
    try {
      final existing = await dao.getByKey(book.bookKey);
      final incomingVersion = taxonomy.version;
      final sameVersion = existing?.taxonomyVersion == incomingVersion;
      if (!force && existing != null && sameVersion) {
        if (!classificationAcceptsAutomaticWrite(
          existing,
          incoming: result.source,
        )) {
          return existing;
        }
      }
      if (!classificationAcceptsAutomaticWrite(
        existing,
        incoming: result.source,
      )) {
        return existing;
      }
      final saved = BookClassification(
        bookKey: book.bookKey,
        categoryId: result.categoryId,
        tags: result.tags,
        source: result.source,
        confidence: result.confidence,
        locked: false,
        taxonomyVersion: taxonomy.version,
        updatedAt: _clock().millisecondsSinceEpoch,
      );
      await dao.upsert(saved);
      return saved;
    } catch (error) {
      AppLog.w('儲存規則分類失敗：$error');
      return null;
    }
  }

  /// 本地書匯入完成、拿到指紋後呼叫：分類並補上字數。
  Future<void> classifyLocalBook(
    Book book, {
    List<String> subjects = const [],
  }) async {
    await classifyAndSave(book, subjects: subjects);
  }

  /// 使用者手動改分類（詳情頁）：來源記 user 並鎖定，自動/AI/PC 都不覆蓋。
  Future<BookClassification?> saveUserClassification(
    Book book, {
    String? categoryId,
    List<String> tags = const [],
    bool locked = true,
  }) async {
    final dao = _classificationDao;
    if (dao == null) return null;
    final taxonomy = await this.taxonomy();
    final saved = BookClassification(
      bookKey: book.bookKey,
      categoryId: categoryId,
      tags: List.unmodifiable(tags),
      source: ClassificationSource.user,
      confidence: null,
      locked: locked,
      taxonomyVersion: taxonomy.version,
      updatedAt: _clock().millisecondsSinceEpoch,
    );
    try {
      await dao.upsert(saved);
      return saved;
    } catch (error) {
      AppLog.w('儲存使用者分類失敗：$error');
      return null;
    }
  }

  /// PC 上傳／未來服務寫入的分類：source=pc，優先於 rule/ai，但不覆蓋
  /// 使用者鎖定；沒有鎖定時可寫入。
  Future<BookClassification?> savePcClassification({
    required String bookKey,
    String? categoryId,
    List<String> tags = const [],
    double? confidence,
    int? taxonomyVersion,
  }) async {
    final dao = _classificationDao;
    if (dao == null) return null;
    try {
      final existing = await dao.getByKey(bookKey);
      if (existing != null &&
          (existing.locked || existing.source == ClassificationSource.user)) {
        return existing;
      }
      final saved = BookClassification(
        bookKey: bookKey,
        categoryId: categoryId,
        tags: List.unmodifiable(tags),
        source: ClassificationSource.pc,
        confidence: confidence,
        locked: false,
        taxonomyVersion: taxonomyVersion ?? (await taxonomy()).version,
        updatedAt: _clock().millisecondsSinceEpoch,
      );
      await dao.upsert(saved);
      return saved;
    } catch (error) {
      AppLog.w('儲存 PC 分類失敗：$error');
      return null;
    }
  }

  /// 使用者手動改連載狀態；預設鎖定，不再被自動補全覆蓋。
  Future<bool> setShelfStatus(
    Book book,
    ShelfStatus status, {
    bool locked = true,
  }) async {
    final dao = _bookDao;
    if (dao == null) return false;
    try {
      await dao.updateShelfMetadata(
        book.bookUrl,
        shelfStatus: status.wireValue,
        shelfStatusLocked: locked,
      );
      return true;
    } catch (error) {
      AppLog.w('設定連載狀態失敗：$error');
      return false;
    }
  }

  /// 批次設定連載狀態並鎖定，一次更新全部選取的書。
  Future<Set<String>> setShelfStatusForBooks(
    Iterable<Book> books,
    ShelfStatus status, {
    bool locked = true,
  }) async {
    final urls = {for (final book in books) book.bookUrl};
    if (urls.isEmpty) return <String>{};
    final dao = _bookDao;
    if (dao == null) return <String>{};
    try {
      return await dao.setShelfStatusForBooks(
        urls,
        shelfStatus: status.wireValue,
        shelfStatusLocked: locked,
      );
    } catch (error) {
      AppLog.w('批次設定連載狀態失敗：$error');
      return <String>{};
    }
  }

  /// 批次設定分類並鎖定；既有的標籤保留，不覆蓋成空清單。
  Future<Map<String, BookClassification>> setCategoryForBooks(
    Iterable<Book> books,
    String? categoryId,
  ) async {
    final unique = <String, Book>{for (final book in books) book.bookKey: book};
    if (unique.isEmpty) return const {};
    final dao = _classificationDao;
    if (dao == null) return const {};
    try {
      final taxonomy = await this.taxonomy();
      final trimmed = categoryId?.trim();
      final normalized = trimmed == null || trimmed.isEmpty
          ? null
          : (taxonomy.categoryById(trimmed)?.path ?? trimmed);
      final existing = {
        for (final item in await dao.getAll()) item.bookKey: item,
      };
      final now = _clock().millisecondsSinceEpoch;
      final saved = <String, BookClassification>{};
      final writes = <BookClassification>[];
      for (final book in unique.values) {
        final current = existing[book.bookKey];
        final classification = BookClassification(
          bookKey: book.bookKey,
          categoryId: normalized,
          tags: List.unmodifiable(current?.tags ?? const []),
          source: ClassificationSource.user,
          locked: true,
          taxonomyVersion: taxonomy.version,
          updatedAt: now,
        );
        writes.add(classification);
        saved[book.bookKey] = classification;
      }
      await dao.upsertAll(writes);
      return saved;
    } catch (error) {
      AppLog.w('批次設定分類失敗：$error');
      return const {};
    }
  }

  /// 背景補全書架：補封面、連載狀態、字數與簡介、分類；限量、限並行，
  /// 每本有逾時與重試，並用 `metadataEnrichedAt` 做冷卻快取。
  Future<EnrichmentResult> enrichShelfBooks(
    List<Book> books, {
    int limit = defaultEnrichLimit,
    int concurrency = defaultConcurrency,
    Duration fetchTimeout = defaultFetchTimeout,
    bool allowAi = true,
    bool ignoreRecentCache = false,
    Future<bool> Function()? networkAllowed,
    EnrichmentProgress? onProgress,
  }) async {
    if (books.isEmpty || limit <= 0) {
      return (
        changed: false,
        metadataFetched: 0,
        coversFetched: 0,
        statusesInferred: 0,
        classified: 0,
        aiClassified: 0,
        aiStatusesInferred: 0,
        attempted: 0,
      );
    }
    var allowNetwork = true;
    if (networkAllowed != null) {
      try {
        allowNetwork = await networkAllowed();
      } catch (_) {
        allowNetwork = true;
      }
    }
    final taxonomy = await this.taxonomy();
    final dao = _classificationDao;
    Map<String, BookClassification> existing = const {};
    if (dao != null) {
      try {
        existing = {for (final c in await dao.getAll()) c.bookKey: c};
      } catch (error) {
        AppLog.w('讀取全部分類失敗：$error');
      }
    }
    final now = _clock().millisecondsSinceEpoch;
    final queue = <Book>[];
    for (final book in books) {
      final classification = existing[book.bookKey];
      final needsClassification =
          taxonomy.categories.isNotEmpty &&
          !(classification?.locked ?? false) &&
          (classification == null ||
              classification.taxonomyVersion != taxonomy.version);
      final statusNow = BookStatusInference.statusOf(
        book,
        tags: classification?.tags ?? const [],
        taxonomy: taxonomy,
      );
      final sourceStatusNow = BookStatusInference.infer(
        book,
        tags: classification?.tags ?? const [],
        taxonomy: taxonomy,
        includeBlurb: false,
      );
      final storedUnknown =
          ShelfStatus.parse(book.shelfStatus) == ShelfStatus.unknown;
      final needsStatus =
          !book.shelfStatusLocked &&
          storedUnknown &&
          sourceStatusNow == ShelfStatus.unknown;
      final needsStatusPersist =
          !book.shelfStatusLocked &&
          storedUnknown &&
          statusNow != ShelfStatus.unknown;
      final recent = _isRecent(book, now, ignoreRecentCache);
      final needsLocalWork =
          book.isLocal &&
          !recent &&
          ((book.effectiveWordCount ?? 0) <= 0 || needsStatus);
      final hasCustom = await _hasCustomCover(book);
      final hasLocal = await _hasUsableLocalCover(book);
      final coverNeeded = !book.isLocal && !hasCustom && !hasLocal;
      final hasCoverUrl = (book.coverUrl ?? '').trim().isNotEmpty;
      final needsCoverDownload =
          allowNetwork && !recent && coverNeeded && hasCoverUrl;
      final needsNetworkDetail =
          allowNetwork &&
          !book.isLocal &&
          !recent &&
          ((book.effectiveWordCount ?? 0) <= 0 ||
              ((book.intro ?? '').trim().isEmpty &&
                  (book.customIntro ?? '').trim().isEmpty) ||
              needsStatus ||
              (coverNeeded && !hasCoverUrl));
      if (!needsClassification &&
          !needsLocalWork &&
          !needsStatusPersist &&
          !needsCoverDownload &&
          !needsNetworkDetail) {
        continue;
      }
      queue.add(book);
      if (queue.length >= limit) break;
    }

    var changed = false;
    var fetched = 0;
    var covers = 0;
    var statuses = 0;
    var classified = 0;
    var attempted = 0;
    final updatedBooks = <String, Book>{};
    var cursor = 0;
    var done = 0;

    Future<void> work() async {
      while (true) {
        final index = cursor++;
        if (index >= queue.length) return;
        final book = queue[index];
        try {
          final result = await _enrichOne(
            book,
            taxonomy: taxonomy,
            existing: existing[book.bookKey],
            fetchTimeout: fetchTimeout,
            ignoreRecentCache: ignoreRecentCache,
            allowNetwork: allowNetwork,
            onMetadataChanged: () => changed = true,
            onFetched: () => fetched++,
            onCoverFetched: () => covers++,
            onStatusInferred: () => statuses++,
            onClassified: () => classified++,
            updatedBooks: updatedBooks,
          );
          if (result) changed = true;
        } catch (error) {
          AppLog.w('背景補全《${book.name}》失敗：$error');
        } finally {
          attempted++;
          done++;
          onProgress?.call(done, queue.length);
        }
      }
    }

    if (queue.isNotEmpty) {
      onProgress?.call(0, queue.length);
      await Future.wait([
        for (var i = 0; i < concurrency.clamp(1, queue.length); i++) work(),
      ]);
    }

    var aiClassified = 0;
    var aiStatuses = 0;
    if (allowAi && allowNetwork) {
      try {
        final aiResult = await _classifyWithAi(
          books: [for (final book in books) updatedBooks[book.bookUrl] ?? book],
          taxonomy: taxonomy,
          existing: existing,
        );
        aiClassified = aiResult;
        if (aiClassified > 0) changed = true;
      } catch (error) {
        AppLog.w('AI 分類失敗：$error');
      }
      try {
        aiStatuses = await _inferStatusesWithAi(
          books: [for (final book in books) updatedBooks[book.bookUrl] ?? book],
          taxonomy: taxonomy,
          existing: existing,
        );
        if (aiStatuses > 0) changed = true;
      } catch (error) {
        AppLog.w('AI 狀態推斷失敗：$error');
      }
    }

    return (
      changed: changed,
      metadataFetched: fetched,
      coversFetched: covers,
      statusesInferred: statuses,
      classified: classified,
      aiClassified: aiClassified,
      aiStatusesInferred: aiStatuses,
      attempted: attempted,
    );
  }

  bool _isRecent(Book book, int now, bool ignoreRecentCache) =>
      !ignoreRecentCache &&
      book.metadataEnrichedAt != null &&
      now - book.metadataEnrichedAt! <= metadataTtl.inMilliseconds;

  Future<bool> _hasCustomCover(Book book) async {
    if ((book.customCoverUrl ?? '').trim().isNotEmpty) return true;
    final path = (book.customCoverLocalPath ?? '').trim();
    return path.isNotEmpty && await File(path).exists();
  }

  Future<bool> _hasUsableLocalCover(Book book) async {
    for (final raw in [book.customCoverLocalPath, book.coverLocalPath]) {
      final path = raw?.trim() ?? '';
      if (path.isNotEmpty && await File(path).exists()) return true;
    }
    return false;
  }

  Future<T> _withRetry<T>(String label, Future<T> Function() action) async {
    Object? lastError;
    StackTrace? lastStack;
    final attempts = retryAttempts < 1 ? 1 : retryAttempts;
    for (var attempt = 1; attempt <= attempts; attempt++) {
      try {
        return await action();
      } catch (error, stack) {
        lastError = error;
        lastStack = stack;
        if (attempt >= attempts) break;
        final delay = retryDelay * (1 << (attempt - 1));
        AppLog.w('$label 第 $attempt 次失敗，${delay.inMilliseconds}ms 後重試：$error');
        if (delay > Duration.zero) await Future<void>.delayed(delay);
      }
    }
    Error.throwWithStackTrace(lastError!, lastStack!);
  }

  Future<bool> _enrichOne(
    Book book, {
    required BookTaxonomy taxonomy,
    required BookClassification? existing,
    required Duration fetchTimeout,
    required bool ignoreRecentCache,
    required bool allowNetwork,
    required void Function() onMetadataChanged,
    required void Function() onFetched,
    required void Function() onCoverFetched,
    required void Function() onStatusInferred,
    required void Function() onClassified,
    required Map<String, Book> updatedBooks,
  }) async {
    var changed = false;
    var current = book;
    BookSource? source;
    var detailFailed = false;
    final dao = _bookDao;
    final nowMs = _clock().millisecondsSinceEpoch;
    final recentlyAttempted = _isRecent(book, nowMs, ignoreRecentCache);

    if (book.isLocal) {
      if (!recentlyAttempted) {
        if ((current.effectiveWordCount ?? 0) <= 0) {
          final counted = await _countLocalWords(current);
          if (counted != null && counted > 0) {
            await dao?.updateShelfMetadata(
              current.bookUrl,
              wordCountInt: counted,
              wordCount: WordCount.format(counted),
            );
            current = current.copyWith(
              wordCountInt: counted,
              wordCount: WordCount.format(counted),
            );
            onMetadataChanged();
            changed = true;
          }
        }
        final enrichedAt = _clock().millisecondsSinceEpoch;
        await dao?.updateShelfMetadata(
          current.bookUrl,
          metadataEnrichedAt: enrichedAt,
        );
        current = current.copyWith(metadataEnrichedAt: enrichedAt);
        updatedBooks[current.bookUrl] = current;
      }
    } else {
      final sourceDao = _sourceDao;
      if (sourceDao != null) {
        try {
          source = await sourceDao.getByUrl(book.origin);
        } catch (error) {
          AppLog.w('讀取《${book.name}》書源失敗：$error');
        }
      }
      final hasCustom = await _hasCustomCover(current);
      final hasLocalCover = await _hasUsableLocalCover(current);
      final coverMissing = !hasCustom && !hasLocalCover;
      final coverUrlBefore = (current.coverUrl ?? '').trim();
      final needsStatus =
          !current.shelfStatusLocked &&
          ShelfStatus.parse(current.shelfStatus) == ShelfStatus.unknown;
      final needsDetail =
          allowNetwork &&
          !recentlyAttempted &&
          source != null &&
          source.enabled &&
          ((current.effectiveWordCount ?? 0) <= 0 ||
              ((current.intro ?? '').trim().isEmpty &&
                  (current.customIntro ?? '').trim().isEmpty) ||
              needsStatus ||
              (coverMissing && coverUrlBefore.isEmpty));
      if (needsDetail) {
        try {
          final fetchedBook = await _withRetry(
            '讀取書源詳情《${book.name}》',
            () => _sourceService
                .getBookInfo(source!, current.copyWith())
                .timeout(fetchTimeout),
          );
          onFetched();
          var fetchedCover = (fetchedBook.coverUrl ?? '').trim();
          if (fetchedCover.isEmpty) {
            fetchedCover =
                extractCoverUrlFromHtml(fetchedBook.infoHtml, book.bookUrl) ??
                '';
          }
          final fetchedIntro = (fetchedBook.intro ?? '').trim();
          final newIntro =
              (current.intro ?? '').trim().isEmpty &&
                  (current.customIntro ?? '').trim().isEmpty &&
                  fetchedIntro.isNotEmpty
              ? fetchedBook.intro
              : null;
          final newKind =
              (current.kind ?? '').trim().isEmpty &&
                  (fetchedBook.kind ?? '').trim().isNotEmpty
              ? fetchedBook.kind
              : null;
          final beforeWordCount = current.effectiveWordCount ?? 0;
          final fetchedWordCount = StringUtils.wordCountValue(
            fetchedBook.wordCount,
            fetchedBook.kind,
          );
          final wordCountInt =
              beforeWordCount <= 0 && (fetchedWordCount ?? 0) > 0
              ? fetchedWordCount
              : null;
          final wordCountText = wordCountInt == null
              ? null
              : (fetchedBook.wordCount ?? WordCount.format(wordCountInt));
          final fetchedLatest = (fetchedBook.latestChapterTitle ?? '').trim();
          final newLatest =
              fetchedLatest.isNotEmpty &&
                  fetchedLatest != (current.latestChapterTitle ?? '').trim() &&
                  ((current.latestChapterTitle ?? '').trim().isEmpty ||
                      needsStatus)
              ? fetchedBook.latestChapterTitle
              : null;
          final newCoverUrl =
              fetchedCover.isNotEmpty &&
                  fetchedCover != (current.coverUrl ?? '').trim() &&
                  (coverUrlBefore.isEmpty || coverMissing)
              ? fetchedCover
              : null;
          final fetchedVariable = fetchedBook.variable;
          final newVariable =
              (fetchedVariable ?? '').trim().isNotEmpty &&
                  fetchedVariable != current.variable
              ? fetchedVariable
              : null;
          final newTocUrl =
              current.tocUrl.trim().isEmpty &&
                  fetchedBook.tocUrl.trim().isNotEmpty
              ? fetchedBook.tocUrl
              : null;
          final enrichedAt = _clock().millisecondsSinceEpoch;
          await dao?.updateShelfMetadata(
            book.bookUrl,
            intro: newIntro,
            kind: newKind,
            wordCountInt: wordCountInt,
            wordCount: wordCountText,
            coverUrl: newCoverUrl,
            latestChapterTitle: newLatest,
            variable: newVariable,
            tocUrl: newTocUrl,
            metadataEnrichedAt: enrichedAt,
          );
          current = current.copyWith(
            intro: newIntro,
            kind: newKind,
            wordCountInt: wordCountInt,
            wordCount: wordCountText,
            coverUrl: newCoverUrl,
            latestChapterTitle: newLatest,
            variable: newVariable,
            tocUrl: newTocUrl,
            metadataEnrichedAt: enrichedAt,
          );
          updatedBooks[current.bookUrl] = current;
          if (newIntro != null ||
              newKind != null ||
              wordCountInt != null ||
              newLatest != null ||
              newCoverUrl != null ||
              newVariable != null ||
              newTocUrl != null) {
            onMetadataChanged();
            changed = true;
          }
        } catch (error) {
          detailFailed = true;
          AppLog.w('補全《${book.name}》書源元資料失敗：$error');
          final failedAt = _clock().millisecondsSinceEpoch;
          try {
            await dao?.updateShelfMetadata(
              book.bookUrl,
              metadataEnrichedAt: failedAt,
            );
          } catch (_) {}
          current = current.copyWith(metadataEnrichedAt: failedAt);
          updatedBooks[current.bookUrl] = current;
        }
      }

      if (allowNetwork &&
          !recentlyAttempted &&
          !detailFailed &&
          source != null &&
          source.enabled &&
          !current.shelfStatusLocked &&
          ShelfStatus.parse(current.shelfStatus) == ShelfStatus.unknown &&
          current.tocUrl.trim().isNotEmpty) {
        try {
          final chapters = await _withRetry(
            '讀取書源目錄《${book.name}》',
            () => _sourceService
                .getChapterList(source!, current.copyWith())
                .timeout(tocTimeout),
          );
          if (chapters.isNotEmpty) {
            var last = chapters.last;
            for (final chapter in chapters.reversed) {
              if (!chapter.isVolume) {
                last = chapter;
                break;
              }
            }
            final title = last.title.trim();
            if (title.isNotEmpty &&
                title != (current.latestChapterTitle ?? '').trim()) {
              final enrichedAt = _clock().millisecondsSinceEpoch;
              await dao?.updateShelfMetadata(
                book.bookUrl,
                latestChapterTitle: title,
                metadataEnrichedAt: enrichedAt,
              );
              current = current.copyWith(
                latestChapterTitle: title,
                metadataEnrichedAt: enrichedAt,
              );
              updatedBooks[current.bookUrl] = current;
              onMetadataChanged();
              changed = true;
            }
          }
        } catch (error) {
          AppLog.w('補全《${book.name}》目錄失敗：$error');
        }
      }

      final coverUrlNow = (current.coverUrl ?? '').trim();
      if (allowNetwork &&
          !recentlyAttempted &&
          coverUrlNow.isNotEmpty &&
          !await _hasCustomCover(current) &&
          !await _hasUsableLocalCover(current)) {
        try {
          final temp = current.copyWith();
          await _withRetry('下載封面《${current.name}》', () async {
            temp.coverLocalPath = null;
            await _coverStorage
                .ensureBookCoverStored(temp)
                .timeout(fetchTimeout);
            if ((temp.coverLocalPath ?? '').trim().isEmpty) {
              throw StateError('封面沒有存到本地檔案');
            }
          });
          current = current.copyWith(coverLocalPath: temp.coverLocalPath);
          // 舊的自訂封面檔不見了才走到這裡；清掉壞路徑，別蓋住新存好的封面。
          current.customCoverLocalPath = null;
          await dao?.saveStoredCover(current);
          onCoverFetched();
          onMetadataChanged();
          changed = true;
          updatedBooks[current.bookUrl] = current;
        } catch (error) {
          AppLog.w('封面補全失敗《${current.name}》：$error');
        }
      }
    }

    var finalClassification = existing;
    if (taxonomy.categories.isNotEmpty) {
      final currentExisting = await getClassification(current);
      final needsClassification =
          currentExisting == null ||
          currentExisting.taxonomyVersion != taxonomy.version;
      if (needsClassification && !(currentExisting?.locked ?? false)) {
        final before = currentExisting;
        final saved = await classifyAndSave(
          current,
          fileName: current.isLocal ? _localFileName(current) : null,
        );
        finalClassification = saved ?? currentExisting;
        if (saved != null && _classificationChanged(before, saved)) {
          onClassified();
          changed = true;
        }
      } else {
        finalClassification = currentExisting ?? existing;
      }
    }

    if (!current.shelfStatusLocked &&
        ShelfStatus.parse(current.shelfStatus) == ShelfStatus.unknown) {
      final inferred = BookStatusInference.infer(
        current,
        tags: finalClassification?.tags ?? const [],
        taxonomy: taxonomy,
      );
      if (inferred != ShelfStatus.unknown) {
        try {
          if (dao != null &&
              !await dao.updateShelfStatusIfUnlocked(
                current.bookUrl,
                inferred.wireValue,
              )) {
            current = current.copyWith(shelfStatusLocked: true);
            updatedBooks[current.bookUrl] = current;
            return changed;
          }
          current = current.copyWith(shelfStatus: inferred.wireValue);
          updatedBooks[current.bookUrl] = current;
          onStatusInferred();
          onMetadataChanged();
          changed = true;
        } catch (error) {
          AppLog.w('儲存《${current.name}》連載狀態失敗：$error');
        }
      }
    }
    return changed;
  }

  /// 手動從書源重新取得封面並存到本地；失敗回原因，不動自訂封面設定。
  Future<CoverRefreshResult> refreshCover(Book book) async {
    if (book.isLocal) {
      return const CoverRefreshResult(success: false, message: '本地書沒有書源封面');
    }
    final sourceDao = _sourceDao;
    if (sourceDao == null) {
      return const CoverRefreshResult(success: false, message: '找不到書源設定');
    }
    BookSource? source;
    try {
      source = await sourceDao.getByUrl(book.origin);
    } catch (error) {
      AppLog.w('讀取書源失敗：$error');
    }
    if (source == null) {
      return const CoverRefreshResult(success: false, message: '找不到這本書的書源');
    }
    if (!source.enabled) {
      return const CoverRefreshResult(success: false, message: '書源已停用');
    }
    Book fetched;
    try {
      fetched = await _withRetry(
        '刷新封面《${book.name}》',
        () => _sourceService
            .getBookInfo(source!, book.copyWith())
            .timeout(defaultFetchTimeout),
      );
    } catch (error) {
      AppLog.w('刷新封面《${book.name}》讀取書源失敗：$error');
      return CoverRefreshResult(success: false, message: '讀取書源封面失敗：$error');
    }
    var coverUrl = (fetched.coverUrl ?? '').trim();
    if (coverUrl.isEmpty) {
      coverUrl = extractCoverUrlFromHtml(fetched.infoHtml, book.bookUrl) ?? '';
    }
    if (coverUrl.isEmpty) {
      return const CoverRefreshResult(success: false, message: '書源沒有提供封面');
    }
    try {
      await _bookDao?.updateShelfMetadata(book.bookUrl, coverUrl: coverUrl);
    } catch (error) {
      AppLog.w('儲存封面網址失敗：$error');
    }
    final next = book.copyWith(coverUrl: coverUrl);
    try {
      await _withRetry('下載封面《${book.name}》', () async {
        next.coverLocalPath = null;
        await _coverStorage
            .ensureBookCoverStored(next)
            .timeout(defaultFetchTimeout);
        if ((next.coverLocalPath ?? '').trim().isEmpty) {
          throw StateError('封面沒有存到本地檔案');
        }
      });
    } catch (error) {
      AppLog.w('刷新封面《${book.name}》下載失敗：$error');
      return CoverRefreshResult(
        success: false,
        message: '封面網址已更新，但下載失敗：$error',
        coverUrl: coverUrl,
      );
    }
    try {
      await _bookDao?.saveStoredCover(next);
    } catch (error) {
      AppLog.w('儲存封面檔失敗：$error');
    }
    return CoverRefreshResult(
      success: true,
      message: '封面已更新',
      coverUrl: coverUrl,
      coverLocalPath: next.coverLocalPath,
    );
  }

  Future<int> _inferStatusesWithAi({
    required List<Book> books,
    required BookTaxonomy taxonomy,
    required Map<String, BookClassification> existing,
  }) async {
    if (books.isEmpty || !await _aiStatusInferencer.enabled) return 0;
    SharedPreferences? prefs;
    try {
      prefs = await SharedPreferences.getInstance();
    } catch (_) {
      prefs = null;
    }
    String payloadHash(Book book) => jsonEncode([
      book.name,
      book.author,
      book.kind ?? '',
      book.latestChapterTitle ?? '',
    ]);
    String cacheKey(Book book) => 'shelf.aiStatus.${book.bookKey}';
    final candidates = <Book>[];
    for (final book in books) {
      if (book.shelfStatusLocked) continue;
      if (ShelfStatus.parse(book.shelfStatus) != ShelfStatus.unknown) continue;
      final inferred = BookStatusInference.statusOf(
        book,
        tags: existing[book.bookKey]?.tags ?? const [],
        taxonomy: taxonomy,
      );
      if (inferred != ShelfStatus.unknown) continue;
      try {
        if (prefs?.getString(cacheKey(book)) == payloadHash(book)) continue;
      } catch (_) {}
      candidates.add(book);
      if (candidates.length >= AiBookClassificationPrompt.maxBooks) break;
    }
    if (candidates.isEmpty) return 0;
    final entries = await _aiStatusInferencer.infer(books: candidates);
    if (entries.isEmpty) return 0;
    final byKey = <String, Book>{
      for (final book in candidates) book.bookKey: book,
    };
    var count = 0;
    final dao = _bookDao;
    for (final entry in entries) {
      final book = byKey[entry.bookKey];
      if (book == null || book.shelfStatusLocked) continue;
      try {
        if (dao != null &&
            !await dao.updateShelfStatusIfUnlocked(
              book.bookUrl,
              entry.status.wireValue,
            )) {
          continue;
        }
        try {
          await prefs?.setString(cacheKey(book), payloadHash(book));
        } catch (_) {}
        count++;
      } catch (error) {
        AppLog.w('儲存《${book.name}》AI 狀態失敗：$error');
      }
    }
    if (count > 0) {
      for (final book in candidates) {
        try {
          await prefs?.setString(cacheKey(book), payloadHash(book));
        } catch (_) {}
      }
    }
    return count;
  }

  Future<int> _classifyWithAi({
    required List<Book> books,
    required BookTaxonomy taxonomy,
    required Map<String, BookClassification> existing,
  }) async {
    final classifier =
        aiClassifier ??
        DefaultAiBookClassifier(
          classificationSettings: _AiClassificationSwitch(_settings),
        );
    if (!await classifier.enabled) return 0;
    SharedPreferences? prefs;
    try {
      prefs = await SharedPreferences.getInstance();
    } catch (_) {
      prefs = null;
    }
    String attemptKey(String bookKey) =>
        'shelf.aiChecked.$bookKey.${taxonomy.version}';
    final candidates = <Book>[];
    for (final book in books) {
      final classification = existing[book.bookKey];
      if (classification != null &&
          (classification.locked ||
              classification.source == ClassificationSource.user)) {
        continue;
      }
      if (classification != null &&
          classification.source == ClassificationSource.ai &&
          classification.taxonomyVersion == taxonomy.version) {
        continue;
      }
      if (classification != null &&
          classification.confidence != null &&
          classification.confidence! >= 0.75 &&
          classification.source != ClassificationSource.ai) {
        continue;
      }
      if (prefs?.getBool(attemptKey(book.bookKey)) == true) continue;
      candidates.add(book);
      if (candidates.length >= AiBookClassificationPrompt.maxBooks) break;
    }
    if (candidates.isEmpty) return 0;
    final requests = [
      for (final book in candidates)
        AiBookClassificationRequest(
          bookKey: book.bookKey,
          name: book.name,
          author: book.author,
          intro: (book.customIntro ?? '').trim().isNotEmpty
              ? book.customIntro!.trim()
              : (book.intro ?? '').trim(),
          kind: book.kind ?? '',
          fileName: book.isLocal ? _localFileName(book) : '',
        ),
    ];
    // 按「書目 + 分類表版本」記下已問過 AI，失敗或空結果也不在每次書架
    // 載入重送；分類表版本更新後才會再問。
    List<AiBookClassificationEntry> entries;
    try {
      entries = await classifier.classify(books: requests, taxonomy: taxonomy);
    } finally {
      if (prefs != null) {
        for (final book in candidates) {
          try {
            await prefs.setBool(attemptKey(book.bookKey), true);
          } catch (_) {}
        }
      }
    }
    if (entries.isEmpty) return 0;
    final dao = _classificationDao;
    if (dao == null) return 0;
    var savedCount = 0;
    for (final entry in entries) {
      final book = candidates
          .where((b) => b.bookKey == entry.bookKey)
          .firstOrNull;
      if (book == null) continue;
      final current = await dao.getByKey(book.bookKey);
      if (!classificationAcceptsAutomaticWrite(
        current,
        incoming: ClassificationSource.ai,
      )) {
        continue;
      }
      if (entry.categoryId == null && entry.tags.isEmpty) continue;
      await dao.upsert(
        BookClassification(
          bookKey: book.bookKey,
          categoryId: entry.categoryId,
          tags: entry.tags,
          source: ClassificationSource.ai,
          confidence: entry.confidence,
          locked: false,
          taxonomyVersion: taxonomy.version,
          updatedAt: _clock().millisecondsSinceEpoch,
        ),
      );
      savedCount++;
    }
    return savedCount;
  }

  Future<int?> _countLocalWords(Book book) async {
    final path = LocalBookService.filePathOf(book);
    final ext = p.extension(path).toLowerCase();
    try {
      if (ext == '.epub') {
        final textPath = await LocalBookService.epubTextPath(book);
        final file = File(textPath);
        if (!await file.exists()) return null;
        return await Isolate.run(() async {
          final text = await File(textPath).readAsString();
          return WordCount.count(text);
        });
      }
      if (ext == '.txt') {
        final file = File(path);
        if (!await file.exists()) return null;
        final length = await file.length();
        if (length > maxLocalCountBytes) return null;
        return await Isolate.run(() async {
          final result = await TxtParser(
            File(path),
            maxBytes: maxLocalCountBytes,
          ).splitChapters();
          return result.wordCount;
        });
      }
    } catch (error) {
      AppLog.w('計算本地書字數失敗：$error');
    }
    return null;
  }

  static bool _classificationChanged(
    BookClassification? before,
    BookClassification after,
  ) {
    if (before == null) return true;
    if (before.categoryId != after.categoryId) return true;
    if (before.tags.length != after.tags.length) return true;
    for (var i = 0; i < before.tags.length; i++) {
      if (before.tags[i] != after.tags[i]) return true;
    }
    return before.source != after.source ||
        before.confidence != after.confidence ||
        before.locked != after.locked;
  }

  static String _localFileName(Book book) {
    final path = LocalBookService.filePathOf(book);
    return p.basename(path);
  }
}

class _AiClassificationSwitch implements BookClassificationSettingsLike {
  const _AiClassificationSwitch(this._settings);

  final BookClassificationSettings _settings;

  @override
  Future<bool> enabled() => _settings.aiClassificationEnabled();
}

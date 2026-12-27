import 'dart:async';

import 'package:dio/dio.dart';
import 'package:night_reader/core/content_quality/book_title_validator.dart';
import 'package:night_reader/core/content_quality/content_quality.dart';
import 'package:night_reader/core/content_quality/content_quality_detector.dart';
import 'package:night_reader/core/content_quality/reader_error_diagnoser.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source/book_source_service.dart';
import 'package:night_reader/core/source/chapter_content_kind.dart';
import 'package:night_reader/core/source_switch/same_book.dart';
import 'package:night_reader/core/source_switch/source_quality.dart';

enum PreflightFailureKind {
  none,
  invalidTitle,
  sourceMissing,
  sourceDisabled,
  detailFailed,
  tocFailed,
  tocEmpty,
  chapterFailed,
  contentEmpty,
  contentUnusable,
  garbled,
  antiTheft,
  loginRequired,
  paywall,
  wrongBook,
  network,
  allSourcesFailed,
}

class PreflightAttempt {
  const PreflightAttempt({
    required this.sourceUrl,
    required this.sourceName,
    required this.ok,
    required this.failure,
    required this.reason,
    required this.elapsedMs,
    this.changedSource = false,
  });

  final String sourceUrl;
  final String sourceName;
  final bool ok;
  final PreflightFailureKind failure;
  final String reason;
  final int elapsedMs;
  final bool changedSource;

  Map<String, Object?> toJson() => {
    'sourceUrl': sourceUrl,
    'sourceName': sourceName,
    'ok': ok,
    'failure': failure.name,
    'reason': reason,
    'elapsedMs': elapsedMs,
    'changedSource': changedSource,
  };
}

class PreflightResult {
  const PreflightResult({
    required this.ok,
    required this.book,
    this.source,
    this.chapters = const <BookChapter>[],
    this.firstChapter,
    this.assessment,
    this.failure = PreflightFailureKind.none,
    this.reason,
    this.attempts = const <PreflightAttempt>[],
    this.candidate,
    this.changedSource = false,
  });

  final bool ok;
  final Book book;
  final BookSource? source;
  final List<BookChapter> chapters;
  final BookChapter? firstChapter;
  final ContentQualityAssessment? assessment;
  final PreflightFailureKind failure;
  final String? reason;
  final List<PreflightAttempt> attempts;

  /// 自動換到的替代書源搜尋結果（[changedSource] 為 true 時有值）。
  final SearchBook? candidate;
  final bool changedSource;

  bool get canOverride => !ok;

  String get displayReason {
    if (ok) return '檢查通過';
    final base = reason?.trim();
    if (base != null && base.isNotEmpty) return base;
    return failure.defaultReason;
  }

  PreflightResult asAlternative(SearchBook candidate) => PreflightResult(
    ok: ok,
    book: book,
    source: source,
    chapters: chapters,
    firstChapter: firstChapter,
    assessment: assessment,
    failure: failure,
    reason: reason,
    attempts: attempts,
    candidate: candidate,
    changedSource: ok,
  );
}

extension PreflightFailureText on PreflightFailureKind {
  String get defaultReason => switch (this) {
    PreflightFailureKind.none => '檢查通過',
    PreflightFailureKind.invalidTitle => '書名或作者無效，無法加入書架',
    PreflightFailureKind.sourceMissing => '找不到這本書原本的書源',
    PreflightFailureKind.sourceDisabled => '這本書的書源已停用',
    PreflightFailureKind.detailFailed => '無法取得書籍詳情',
    PreflightFailureKind.tocFailed => '無法取得章節目錄',
    PreflightFailureKind.tocEmpty => '書源沒有章節目錄',
    PreflightFailureKind.chapterFailed => '無法取得第一章內容',
    PreflightFailureKind.contentEmpty => '第一章正文是空的',
    PreflightFailureKind.contentUnusable => '第一章正文無法閱讀',
    PreflightFailureKind.garbled => '第一章正文疑似亂碼',
    PreflightFailureKind.antiTheft => '第一章正文疑似防盜內容',
    PreflightFailureKind.loginRequired => '書源需要登入才能看正文',
    PreflightFailureKind.paywall => '第一章是付費或訂閱章節',
    PreflightFailureKind.wrongBook => '書源回傳的正文疑似不是這本書',
    PreflightFailureKind.network => '網路連線失敗',
    PreflightFailureKind.allSourcesFailed => '目前書源與替代書源都無法閱讀這本書',
  };
}

/// 加入書架前的實際檢查：書名／作者修復、書籍詳情、目錄至少一章、第一章
/// 正文可用，失敗時依書源品質分數找下一個健康的書源。
class _Candidate {
  const _Candidate(this.source, this.book, this.score);
  final BookSource source;
  final SearchBook book;
  final double score;
}

class BookPreflightService {
  BookPreflightService({
    BookSourceService? service,
    this.enabledSources,
    this.sourceByUrl,
    ContentQualityDetector? detector,
    SourceQualityTracker? qualityTracker,
    BookTitleValidator? titleValidator,
    this.maxAlternativeSources = 5,
    this.allowAggregates = false,
  }) : _service = service ?? BookSourceService(),
       _detector = detector ?? const ContentQualityDetector(),
       _quality = qualityTracker ?? SourceQualityTracker(),
       _titleValidator = titleValidator ?? const BookTitleValidator();

  final BookSourceService _service;
  final Future<List<BookSource>> Function()? enabledSources;
  final Future<BookSource?> Function(String origin)? sourceByUrl;
  final ContentQualityDetector _detector;
  final SourceQualityTracker _quality;
  final BookTitleValidator _titleValidator;
  final int maxAlternativeSources;
  final bool allowAggregates;

  Future<BookSource?> _findSource(String origin) async {
    final lookup = sourceByUrl;
    if (lookup != null) return lookup(origin);
    if (!getIt.isRegistered<BookSourceDao>()) return null;
    return getIt<BookSourceDao>().getByUrl(origin);
  }

  Future<List<BookSource>> _loadEnabledSources() async {
    final sourceLoader = enabledSources;
    if (sourceLoader != null) return sourceLoader();
    if (!getIt.isRegistered<BookSourceDao>()) return const [];
    return getIt<BookSourceDao>().getEnabled();
  }

  /// 只檢查一組指定的書源與書，不搜尋替代書源；給書架稽核與測試用。
  Future<PreflightResult> checkSource(
    BookSource source,
    Book book, {
    CancelToken? cancelToken,
    bool allowDetailFailure = false,
    List<BookChapter> cachedChapters = const <BookChapter>[],
  }) async {
    final stopwatch = Stopwatch()..start();

    if (!source.enabled) {
      final reason = PreflightFailureKind.sourceDisabled.defaultReason;
      return PreflightResult(
        ok: false,
        book: book,
        source: source,
        failure: PreflightFailureKind.sourceDisabled,
        reason: reason,
        attempts: [
          PreflightAttempt(
            sourceUrl: source.bookSourceUrl,
            sourceName: source.bookSourceName,
            ok: false,
            failure: PreflightFailureKind.sourceDisabled,
            reason: reason,
            elapsedMs: stopwatch.elapsedMilliseconds,
          ),
        ],
      );
    }

    final originalTitle = _titleValidator.validate(book.name);
    final initialFailure = originalTitle.isValid
        ? null
        : PreflightResult(
            ok: false,
            book: book.copyWith(name: originalTitle.repaired),
            source: source,
            failure: PreflightFailureKind.invalidTitle,
            reason: '書名無效：${originalTitle.reason}',
          );
    if (originalTitle.blockingIssues.contains(BookTitleIssue.empty)) {
      await _quality.recordFailure(
        source.bookSourceUrl,
        reason: originalTitle.reason,
        elapsedMs: stopwatch.elapsedMilliseconds,
      );
      return _withAttempt(
        initialFailure!,
        source,
        PreflightFailureKind.invalidTitle,
        initialFailure.reason!,
        stopwatch,
      );
    }

    Book detailBook;
    try {
      detailBook = await _service.getBookInfo(
        source,
        book.copyWith(name: originalTitle.repaired),
        cancelToken: cancelToken,
      );
    } catch (error) {
      final failure = _failureFromError(error);
      final canUseCachedDetail = allowDetailFailure && originalTitle.isValid;
      if (!canUseCachedDetail) {
        final reason = failure == PreflightFailureKind.network
            ? '取得書籍詳情時${PreflightFailureKind.network.defaultReason}'
            : currentTitleInvalid(originalTitle)
            ? '書名無效，且${PreflightFailureKind.detailFailed.defaultReason}'
            : PreflightFailureKind.detailFailed.defaultReason;
        await _quality.recordFailure(
          source.bookSourceUrl,
          reason: reason,
          elapsedMs: stopwatch.elapsedMilliseconds,
        );
        return _withAttempt(
          PreflightResult(
            ok: false,
            book: book.copyWith(name: originalTitle.repaired),
            source: source,
            failure: currentTitleInvalid(originalTitle)
                ? PreflightFailureKind.invalidTitle
                : failure,
            reason: '$reason${_errorSuffix(error)}',
          ),
          source,
          failure,
          reason,
          stopwatch,
        );
      }
      // 詳情抓不到但書名有效、手上已有目錄時，先沿用快取詳情，繼續檢查正文。
      detailBook = book.copyWith(name: originalTitle.repaired);
    }

    final detailTitle = _titleValidator.validate(detailBook.name);
    if (!detailTitle.isValid && !originalTitle.isValid) {
      final reason =
          '書名無效：${originalTitle.reason}；書籍詳情也無法修正（${detailTitle.reason}）';
      await _quality.recordFailure(
        source.bookSourceUrl,
        reason: reason,
        elapsedMs: stopwatch.elapsedMilliseconds,
      );
      return _withAttempt(
        PreflightResult(
          ok: false,
          book: book.copyWith(name: originalTitle.repaired),
          source: source,
          failure: PreflightFailureKind.invalidTitle,
          reason: reason,
        ),
        source,
        PreflightFailureKind.invalidTitle,
        reason,
        stopwatch,
      );
    }

    final resolvedName = !originalTitle.isValid
        ? detailTitle.repaired
        : originalTitle.repaired;
    final resolvedAuthor = _resolveAuthor(book.author, detailBook.author);
    final mergedBook = book.copyWith(
      name: resolvedName,
      author: resolvedAuthor,
      origin: source.bookSourceUrl,
      originName: source.bookSourceName,
      coverUrl: _pickNonEmpty(detailBook.coverUrl, book.coverUrl),
      intro: _pickNonEmpty(detailBook.intro, book.intro),
      wordCount: _pickNonEmpty(detailBook.wordCount, book.wordCount),
      wordCountInt: detailBook.wordCountInt ?? book.wordCountInt,
      latestChapterTitle: _pickNonEmpty(
        detailBook.latestChapterTitle,
        book.latestChapterTitle,
      ),
      tocUrl: _pickNonEmpty(detailBook.tocUrl, book.tocUrl),
    );

    List<BookChapter> chapters;
    try {
      chapters = await _service.getChapterList(
        source,
        mergedBook,
        cancelToken: cancelToken,
      );
      if (chapters.isEmpty && cachedChapters.isNotEmpty) {
        chapters = cachedChapters;
      }
    } catch (error) {
      if (cachedChapters.isNotEmpty) {
        chapters = cachedChapters;
      } else {
        final failure = _failureFromError(error);
        final reason = failure == PreflightFailureKind.loginRequired
            ? PreflightFailureKind.loginRequired.defaultReason
            : '${PreflightFailureKind.tocFailed.defaultReason}${_errorSuffix(error)}';
        await _quality.recordFailure(
          source.bookSourceUrl,
          reason: reason,
          elapsedMs: stopwatch.elapsedMilliseconds,
        );
        return _withAttempt(
          PreflightResult(
            ok: false,
            book: mergedBook,
            source: source,
            failure: failure == PreflightFailureKind.loginRequired
                ? PreflightFailureKind.loginRequired
                : PreflightFailureKind.tocFailed,
            reason: reason,
          ),
          source,
          failure,
          reason,
          stopwatch,
        );
      }
    }

    if (chapters.isEmpty) {
      const reason = '書源沒有章節目錄';
      await _quality.recordFailure(
        source.bookSourceUrl,
        reason: reason,
        elapsedMs: stopwatch.elapsedMilliseconds,
      );
      return _withAttempt(
        PreflightResult(
          ok: false,
          book: mergedBook,
          source: source,
          failure: PreflightFailureKind.tocEmpty,
          reason: reason,
        ),
        source,
        PreflightFailureKind.tocEmpty,
        reason,
        stopwatch,
      );
    }

    final readable = chapters.where((c) => !c.isSkippedWhenReading).toList();
    if (readable.isEmpty) {
      const reason = '目錄章節都是分卷或付費章節，無法閱讀第一章';
      await _quality.recordFailure(
        source.bookSourceUrl,
        reason: reason,
        elapsedMs: stopwatch.elapsedMilliseconds,
      );
      return _withAttempt(
        PreflightResult(
          ok: false,
          book: mergedBook,
          source: source,
          chapters: chapters,
          failure: PreflightFailureKind.paywall,
          reason: reason,
        ),
        source,
        PreflightFailureKind.paywall,
        reason,
        stopwatch,
      );
    }

    final firstChapter = readable.first;
    final bookWithTotals = mergedBook.copyWith(
      totalChapterNum: chapters.length,
      latestChapterTitle: _pickNonEmpty(
        chapters.last.title,
        mergedBook.latestChapterTitle,
      ),
      durChapterTitle: _pickNonEmpty(
        mergedBook.durChapterTitle,
        firstChapter.title,
      ),
    );

    String content;
    try {
      content = await _service.getContent(
        source,
        bookWithTotals,
        firstChapter,
        cancelToken: cancelToken,
      );
    } catch (error) {
      final failure = _failureFromError(error);
      final reason = '${_preflightFailureLabel(failure)}${_errorSuffix(error)}';
      await _quality.recordFailure(
        source.bookSourceUrl,
        reason: reason,
        elapsedMs: stopwatch.elapsedMilliseconds,
      );
      return _withAttempt(
        PreflightResult(
          ok: false,
          book: bookWithTotals,
          source: source,
          chapters: chapters,
          firstChapter: firstChapter,
          failure: _chapterFailure(failure),
          reason: reason,
        ),
        source,
        failure,
        reason,
        stopwatch,
      );
    }

    final assessment = _detector.detect(
      content,
      chapterTitle: firstChapter.title,
      chapterLooksLocked: firstChapter.isLocked,
    );
    final unusableFailure = _assessContent(
      content,
      assessment,
      bookKind: bookWithTotals.bookKind,
    );
    if (unusableFailure != null) {
      final reason = _contentFailureReason(unusableFailure, assessment);
      await _quality.recordFailure(
        source.bookSourceUrl,
        reason: reason,
        elapsedMs: stopwatch.elapsedMilliseconds,
      );
      return _withAttempt(
        PreflightResult(
          ok: false,
          book: bookWithTotals,
          source: source,
          chapters: chapters,
          firstChapter: firstChapter,
          assessment: assessment,
          failure: unusableFailure,
          reason: reason,
        ),
        source,
        unusableFailure,
        reason,
        stopwatch,
      );
    }

    await _quality.recordSuccess(
      source.bookSourceUrl,
      elapsedMs: stopwatch.elapsedMilliseconds,
    );
    return _withAttempt(
      PreflightResult(
        ok: true,
        book: bookWithTotals,
        source: source,
        chapters: chapters,
        firstChapter: firstChapter,
        assessment: assessment,
      ),
      source,
      PreflightFailureKind.none,
      '檢查通過',
      stopwatch,
    );
  }

  bool currentTitleInvalid(BookTitleValidation validation) =>
      !validation.isValid;

  /// 加入書架前的完整流程；[candidates] 可以是搜尋頁合併後的每個書源搜尋結果，
  /// 沒給時會用啟用中的書源重新搜尋，排除原本失敗的書源。
  Future<PreflightResult> prepare(
    Book book, {
    BookSource? currentSource,
    List<SearchBook>? candidates,
    bool allowFallback = true,
    bool allowDetailFailure = false,
    List<BookChapter> cachedChapters = const <BookChapter>[],
    CancelToken? cancelToken,
  }) async {
    if (book.isLocal) {
      final validation = _titleValidator.validate(book.name);
      if (!validation.isValid) {
        return PreflightResult(
          ok: false,
          book: book.copyWith(name: validation.repaired),
          failure: PreflightFailureKind.invalidTitle,
          reason: '書名無效：${validation.reason}',
        );
      }
      return PreflightResult(
        ok: true,
        book: book.copyWith(name: validation.repaired),
      );
    }

    final source = currentSource ?? await _findSource(book.origin);
    if (source == null) {
      final validation = _titleValidator.validate(book.name);
      if (!validation.isValid) {
        return PreflightResult(
          ok: false,
          book: book.copyWith(name: validation.repaired),
          failure: PreflightFailureKind.invalidTitle,
          reason: '書名無效：${validation.reason}',
        );
      }
      if (cachedChapters.isNotEmpty) {
        return PreflightResult(
          ok: true,
          book: book.copyWith(name: validation.repaired),
          chapters: cachedChapters,
          firstChapter: cachedChapters.first,
        );
      }
      return PreflightResult(
        ok: false,
        book: book.copyWith(name: validation.repaired),
        failure: PreflightFailureKind.sourceMissing,
        reason: PreflightFailureKind.sourceMissing.defaultReason,
      );
    }

    final first = await checkSource(
      source,
      book,
      cancelToken: cancelToken,
      allowDetailFailure: allowDetailFailure,
      cachedChapters: cachedChapters,
    );
    if (first.ok || !allowFallback) return first;

    final alternatives = await _alternativeCandidates(
      book,
      excludedSourceUrl: source.bookSourceUrl,
      provided: candidates,
      cancelToken: cancelToken,
    );
    if (alternatives.isEmpty) {
      return PreflightResult(
        ok: false,
        book: first.book,
        source: source,
        chapters: first.chapters,
        firstChapter: first.firstChapter,
        assessment: first.assessment,
        failure: first.failure,
        reason: '${first.displayReason}；找不到其他可用的書源',
        attempts: first.attempts,
      );
    }

    final attempts = <PreflightAttempt>[...first.attempts];
    PreflightFailureKind lastFailure = first.failure;
    for (final candidate in alternatives) {
      final altSource = candidate.source;
      final altBook = _bookFromCandidate(book, candidate.book, altSource);
      final result = await checkSource(
        altSource,
        altBook,
        cancelToken: cancelToken,
      );
      attempts.addAll(result.attempts);
      if (result.ok) {
        return PreflightResult(
          ok: true,
          book: result.book,
          source: altSource,
          chapters: result.chapters,
          firstChapter: result.firstChapter,
          assessment: result.assessment,
          attempts: attempts,
          candidate: candidate.book,
          changedSource: true,
        );
      }
      lastFailure = result.failure;
    }

    return PreflightResult(
      ok: false,
      book: first.book,
      source: source,
      chapters: first.chapters,
      firstChapter: first.firstChapter,
      assessment: first.assessment,
      failure: PreflightFailureKind.allSourcesFailed,
      reason:
          '${first.displayReason}；已嘗試 ${alternatives.length} 個替代書源都無法閱讀'
          '（最後原因：${lastFailure.defaultReason}）',
      attempts: attempts,
    );
  }

  /// 只找替代書源，不先檢查目前書源；閱讀器自動換源用。
  Future<PreflightResult> findAlternative(
    Book book, {
    List<SearchBook>? candidates,
    CancelToken? cancelToken,
  }) async {
    if (book.isLocal) {
      return PreflightResult(
        ok: false,
        book: book,
        failure: PreflightFailureKind.sourceMissing,
        reason: '本地書沒有替代書源',
      );
    }
    final alternatives = await _alternativeCandidates(
      book,
      excludedSourceUrl: book.origin,
      provided: candidates,
      cancelToken: cancelToken,
    );
    final attempts = <PreflightAttempt>[];
    PreflightFailureKind lastFailure = PreflightFailureKind.sourceMissing;
    for (final candidate in alternatives) {
      final altBook = _bookFromCandidate(
        book,
        candidate.book,
        candidate.source,
      );
      final result = await checkSource(
        candidate.source,
        altBook,
        cancelToken: cancelToken,
      );
      attempts.addAll(result.attempts);
      if (result.ok) {
        return PreflightResult(
          ok: true,
          book: result.book,
          source: candidate.source,
          chapters: result.chapters,
          firstChapter: result.firstChapter,
          assessment: result.assessment,
          attempts: attempts,
          candidate: candidate.book,
          changedSource: true,
        );
      }
      lastFailure = result.failure;
    }
    return PreflightResult(
      ok: false,
      book: book,
      failure: PreflightFailureKind.allSourcesFailed,
      reason: '找不到可用的替代書源（最後原因：${lastFailure.defaultReason}）',
      attempts: attempts,
    );
  }

  Future<List<_Candidate>> _alternativeCandidates(
    Book book, {
    required String excludedSourceUrl,
    List<SearchBook>? provided,
    CancelToken? cancelToken,
  }) async {
    final sources = await _loadEnabledSources();
    final byUrl = {for (final source in sources) source.bookSourceUrl: source};
    final stats = await _quality.snapshot();
    final seen = <String>{excludedSourceUrl};
    final result = <_Candidate>[];

    void add(BookSource source, SearchBook candidate) {
      if (!seen.add(source.bookSourceUrl)) return;
      if (!source.isSearchableFor(
        book.bookKind,
        includeAggregates: allowAggregates,
      )) {
        return;
      }
      final record = stats[source.bookSourceUrl];
      result.add(
        _Candidate(
          source,
          candidate,
          _quality.scoreOf(
            record,
            weight: source.weight,
            respondTime: source.respondTime,
          ),
        ),
      );
    }

    if (provided != null) {
      for (final item in provided) {
        final source = byUrl[item.origin] ?? await _findSource(item.origin);
        if (source != null) add(source, item);
      }
    }

    if (result.isEmpty && provided == null) {
      final key = book.name.trim();
      final checkAuthor = book.author.trim().isNotEmpty;
      for (final source in sources) {
        if (seen.contains(source.bookSourceUrl)) continue;
        if (!source.isSearchableFor(
          book.bookKind,
          includeAggregates: allowAggregates,
        )) {
          continue;
        }
        if (!source.enabled) continue;
        try {
          final matches = await _service.searchBooks(
            source,
            key,
            cancelToken: cancelToken,
            filter: changeSourceFilter(
              book.name,
              book.author,
              checkAuthor: checkAuthor,
            ),
          );
          for (final match in matches) {
            if (isChangeSourceMatch(
              match.name,
              match.author,
              book.name,
              book.author,
              checkAuthor: checkAuthor,
            )) {
              add(source, match);
              break;
            }
          }
        } catch (_) {
          // 搜尋失敗不影響其他書源，也不需要加入前的硬失敗。
        }
      }
    }

    result.sort((a, b) => b.score.compareTo(a.score));
    return result.take(maxAlternativeSources).toList(growable: false);
  }

  Book _bookFromCandidate(
    Book original,
    SearchBook candidate,
    BookSource source,
  ) {
    return original.copyWith(
      bookUrl: candidate.bookUrl,
      tocUrl: candidate.tocUrl ?? candidate.bookUrl,
      origin: source.bookSourceUrl,
      originName: source.bookSourceName,
      name: candidate.name,
      author: candidate.author,
      coverUrl: candidate.coverUrl ?? original.coverUrl,
      intro: candidate.intro ?? original.intro,
      latestChapterTitle:
          candidate.latestChapterTitle ?? original.latestChapterTitle,
    );
  }

  PreflightResult _withAttempt(
    PreflightResult result,
    BookSource source,
    PreflightFailureKind failure,
    String reason,
    Stopwatch stopwatch,
  ) {
    final attempt = PreflightAttempt(
      sourceUrl: source.bookSourceUrl,
      sourceName: source.bookSourceName,
      ok: result.ok,
      failure: failure,
      reason: reason,
      elapsedMs: stopwatch.elapsedMilliseconds,
    );
    return PreflightResult(
      ok: result.ok,
      book: result.book,
      source: result.source,
      chapters: result.chapters,
      firstChapter: result.firstChapter,
      assessment: result.assessment,
      failure: result.failure,
      reason: result.reason,
      attempts: [...result.attempts, attempt],
      candidate: result.candidate,
      changedSource: result.changedSource,
    );
  }

  String _resolveAuthor(String existing, String? detailAuthor) {
    final current = _cleanAuthor(existing);
    final fromDetail = _cleanAuthor(detailAuthor);
    if (current.isEmpty ||
        current == '未知' ||
        current == '作者' ||
        current == '作者未知' ||
        _titleValidator.validate(current).isValid == false) {
      if (fromDetail.isNotEmpty) return fromDetail;
    }
    return current.isNotEmpty ? current : fromDetail;
  }

  String _cleanAuthor(String? raw) {
    if (raw == null) return '';
    var text = raw
        .trim()
        .replaceFirst(RegExp(r'^\s*(?:作者|作\s*者)\s*[:：]\s*'), '')
        .replaceAll(RegExp(r'[:：]+$'), '')
        .trim();
    if (text.isEmpty) return '';
    final validation = _titleValidator.validate(text);
    if (validation.blockingIssues.isEmpty && validation.repaired.isNotEmpty) {
      text = validation.repaired;
    }
    return text;
  }

  String? _pickNonEmpty(String? first, String? second) {
    final a = first?.trim();
    if (a != null && a.isNotEmpty) return a;
    final b = second?.trim();
    return b == null || b.isEmpty ? null : b;
  }

  PreflightFailureKind _failureFromError(Object error) {
    final diagnosis = const ReaderErrorDiagnoser().diagnose(error);
    return switch (diagnosis.cause) {
      ReaderErrorCause.sourceDown => PreflightFailureKind.detailFailed,
      ReaderErrorCause.network => PreflightFailureKind.network,
      ReaderErrorCause.emptyContent => PreflightFailureKind.contentEmpty,
      ReaderErrorCause.loginRequired => PreflightFailureKind.loginRequired,
      ReaderErrorCause.antiTheft => PreflightFailureKind.antiTheft,
      ReaderErrorCause.paywall => PreflightFailureKind.paywall,
      ReaderErrorCause.chapterMissing => PreflightFailureKind.chapterFailed,
      ReaderErrorCause.unknown => PreflightFailureKind.detailFailed,
    };
  }

  PreflightFailureKind _chapterFailure(PreflightFailureKind failure) {
    return switch (failure) {
      PreflightFailureKind.loginRequired => PreflightFailureKind.loginRequired,
      PreflightFailureKind.paywall => PreflightFailureKind.paywall,
      PreflightFailureKind.antiTheft => PreflightFailureKind.antiTheft,
      PreflightFailureKind.network => PreflightFailureKind.network,
      PreflightFailureKind.detailFailed => PreflightFailureKind.chapterFailed,
      _ => PreflightFailureKind.chapterFailed,
    };
  }

  String _preflightFailureLabel(PreflightFailureKind failure) {
    return switch (failure) {
      PreflightFailureKind.loginRequired =>
        PreflightFailureKind.loginRequired.defaultReason,
      PreflightFailureKind.paywall =>
        PreflightFailureKind.paywall.defaultReason,
      PreflightFailureKind.antiTheft =>
        PreflightFailureKind.antiTheft.defaultReason,
      PreflightFailureKind.network =>
        PreflightFailureKind.network.defaultReason,
      _ => PreflightFailureKind.chapterFailed.defaultReason,
    };
  }

  PreflightFailureKind? _assessContent(
    String content,
    ContentQualityAssessment assessment, {
    required BookSourceKind bookKind,
  }) {
    final usable = chapterContentUsable(bookKind, content);
    if (!usable) {
      if (assessment.kind == ContentQualityKind.empty) {
        return PreflightFailureKind.contentEmpty;
      }
      if (assessment.kind == ContentQualityKind.paywall) {
        return PreflightFailureKind.paywall;
      }
      if (assessment.kind == ContentQualityKind.loginRequired) {
        return PreflightFailureKind.loginRequired;
      }
      if (assessment.kind == ContentQualityKind.garbled) {
        return PreflightFailureKind.garbled;
      }
      if (assessment.kind == ContentQualityKind.antiTheft) {
        return PreflightFailureKind.antiTheft;
      }
      return PreflightFailureKind.contentUnusable;
    }

    final kind = assessment.kind;
    if (kind == ContentQualityKind.empty) {
      return PreflightFailureKind.contentEmpty;
    }
    if (kind == ContentQualityKind.paywall) {
      return PreflightFailureKind.paywall;
    }
    if (kind == ContentQualityKind.loginRequired) {
      return PreflightFailureKind.loginRequired;
    }
    if (kind.isWrongBookLike &&
        assessment.confidence != ContentQualityConfidence.low) {
      return PreflightFailureKind.wrongBook;
    }
    if ((kind == ContentQualityKind.garbled ||
            kind == ContentQualityKind.antiTheft) &&
        assessment.confidence == ContentQualityConfidence.high &&
        assessment.flags.any(
          (flag) => flag != ContentQualityFlag.lowCjkRatio,
        )) {
      return kind == ContentQualityKind.garbled
          ? PreflightFailureKind.garbled
          : PreflightFailureKind.antiTheft;
    }
    return null;
  }

  String _contentFailureReason(
    PreflightFailureKind failure,
    ContentQualityAssessment assessment,
  ) {
    final detail = assessment.reasons.isEmpty
        ? ''
        : '（${assessment.reasons.first}）';
    return '${failure.defaultReason}$detail';
  }

  String _errorSuffix(Object error) {
    final text = error.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
    if (text.isEmpty) return '';
    final short = text.length > 80 ? text.substring(0, 80) : text;
    return '：$short';
  }
}

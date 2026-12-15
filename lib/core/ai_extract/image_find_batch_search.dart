import 'dart:async';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:night_reader/core/ai_extract/auto_match.dart';
import 'package:night_reader/core/ai_extract/find_state.dart';
import 'package:night_reader/core/ai_extract/title_normalizer.dart';
import 'package:night_reader/core/ai_extract/title_relevance.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/engine/js/rule_js_budget.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source_switch/same_book.dart';

/// 對單一書源以一種書名寫法搜尋；App 裡接 `BookSourceService.searchBooks`，
/// 要把 [cancelToken] 傳進去，取消時書源 isolate 的工作才會真的停下。
typedef ImageFindSourceSearch = Future<List<SearchBook>> Function(
  BookSource source,
  String key, {
  CancelToken? cancelToken,
});

/// 以圖／文字搜書批次調度的時間與並發參數。
///
/// 預設值照 2026-12-15 方案：全局 24 並發、每本書 8 秒硬預算、單源 1.5–4 秒
/// 自適應逾時、第 1 波 40 個快源（3 秒、4 秒小預算）、第 2 波 160 個源、
/// 批次路徑 JS／規則階段最多 4 秒；手動徹底搜 40 秒、單源 4 秒。
class ImageFindBatchConfig {
  const ImageFindBatchConfig({
    this.maxConcurrentSources = 24,
    this.perBookBudget = const Duration(seconds: 8),
    this.wave1SourceCount = 40,
    this.wave2SourceCount = 160,
    this.wave1Budget = const Duration(seconds: 4),
    this.wave1SourceTimeout = const Duration(seconds: 3),
    this.minSourceTimeout = const Duration(milliseconds: 1500),
    this.maxSourceTimeout = const Duration(seconds: 4),
    this.unmeasuredSourceTimeout = const Duration(seconds: 4),
    this.unmeasuredRespondTimeMs = 180000,
    this.stageLimit = const Duration(seconds: 4),
    this.exhaustiveSourceTimeout = const Duration(seconds: 4),
    this.exhaustiveBudget = const Duration(seconds: 40),
    this.circuitBreakerFailures = 2,
  });

  /// 整批共用同時幾個書源請求（一本書 × 一個書源算一件）。
  final int maxConcurrentSources;

  /// 每本書從開始調度計時（含排隊等待）最多等多久。
  final Duration perBookBudget;

  /// 第 1 波幾個最快書源。
  final int wave1SourceCount;

  /// 第 2 波接著幾個書源。
  final int wave2SourceCount;

  /// 第 1 波的小預算；到點取消第 1 波在途任務，換第 2 波的書源。
  final Duration wave1Budget;

  /// 第 1 波單源逾時上限（覆蓋自適應結果）。
  final Duration wave1SourceTimeout;

  /// 已量過速度的書源：`respondTime × 2` 夾在最小與最大之間。
  final Duration minSourceTimeout;
  final Duration maxSourceTimeout;

  /// 還沒量過（或 0、預設 180000）的書源單源逾時。
  final Duration unmeasuredSourceTimeout;
  final int unmeasuredRespondTimeMs;

  /// 批量路徑傳給 [RuleJsBudget.limitStage] 的上限。
  final Duration stageLimit;

  /// 手動「徹底搜」單源固定逾時與整本總預算。
  final Duration exhaustiveSourceTimeout;
  final Duration exhaustiveBudget;

  /// 同一個書源連續失敗或逾時幾次後，本批不再嘗試它。
  final int circuitBreakerFailures;
}

class ImageFindBatchProgress {
  const ImageFindBatchProgress({
    required this.activeSources,
    required this.completedBooks,
    required this.totalBooks,
  });

  /// 目前全引擎在途的書源數（不超過 [ImageFindBatchConfig.maxConcurrentSources]）。
  final int activeSources;

  /// 這場搜尋已完成（定案）的書數。
  final int completedBooks;

  /// 這場搜尋總書數（正規化書名去重後）。
  final int totalBooks;
}

/// 一本書（含正規化後同名的重複書）的搜尋結果。
class ImageFindBookResult {
  const ImageFindBookResult({
    required this.book,
    this.duplicateTitles = const [],
    required this.outcome,
    required this.searchedSources,
    required this.remainingSources,
    this.timedOut = false,
    this.cancelled = false,
    this.exhaustive = false,
  });

  /// 正規化書名相同的書共用這份結果；這是第一本。
  final ExtractedTitle book;

  /// 與 [book] 正規化書名相同的其他書（照輸入順序）。
  final List<ExtractedTitle> duplicateTitles;

  final FindSearchOutcome outcome;

  /// 這本書已經嘗試過的書源數（含逾時、失敗與被波次預算取消的）。
  final int searchedSources;

  /// 還沒嘗試、可以留給手動「徹底搜」的書源數。
  final int remainingSources;

  /// 是否是 8 秒（或徹底搜 40 秒）預算到點收尾。
  final bool timedOut;

  /// 是否是使用者取消（徹底搜停止時會用已回結果收尾）。
  final bool cancelled;

  /// 是否是手動「徹底搜」的結果。
  final bool exhaustive;

  /// 這份結果涵蓋的所有原始書名（[book] 加 [duplicateTitles]）。
  List<ExtractedTitle> get titles => [book, ...duplicateTitles];
}

/// 批次搜尋的一場執行；可以單獨取消，不影響同一個引擎的其他場次。
class ImageFindBatchSession {
  ImageFindBatchSession._(
    this._engine,
    this._books,
    this.exhaustive,
    this._onBookDone,
    this._onProgress,
  );

  final ImageFindBatchSearch _engine;
  final List<_BookState> _books;
  final bool exhaustive;
  final void Function(ImageFindBookResult result) _onBookDone;
  final void Function(ImageFindBatchProgress progress)? _onProgress;
  final Completer<List<ImageFindBookResult>> _done =
      Completer<List<ImageFindBookResult>>();
  final List<ImageFindBookResult> _results = [];
  final Set<String> _measuredUrls = {};
  final Map<String, int> _sourceFailures = {};
  final Set<String> _brokenSources = {};
  bool _cancelled = false;
  bool _finished = false;
  int _lastActive = -1;
  int _lastCompleted = -1;

  /// 完成時回傳這場所有已定案的結果（取消的主批次只含已完成的书）。
  Future<List<ImageFindBookResult>> get done => _done.future;

  bool get isCancelled => _cancelled;
  bool get isFinished => _finished;

  /// 取消這一場：取消所有在途請求和計時器；之後不會再發新請求。
  void cancel() => _engine._cancelSession(this);

  void _emitProgress() {
    final progress = ImageFindBatchProgress(
      activeSources: _engine._activeTasks,
      completedBooks: _results.length,
      totalBooks: _books.length,
    );
    if (progress.activeSources == _lastActive &&
        progress.completedBooks == _lastCompleted) {
      return;
    }
    _lastActive = progress.activeSources;
    _lastCompleted = progress.completedBooks;
    _onProgress?.call(progress);
  }
}

/// 以圖／文字搜書的批次搜尋引擎（ADR 0099）。
///
/// 任務粒度是「一本書 × 一個書源」，多本書共用同一個全局並發池；同一個書源
/// 同時最多一個請求。每本書有硬預算、每個書源有自適應硬逾時並透過
/// [CancelToken] 真正取消；書名正規化去重、重複書共用結果；書源照
/// `respondTime` 排序，量到的時間寫回平滑後的回應時間。
class ImageFindBatchSearch {
  ImageFindBatchSearch({
    required List<BookSource> sources,
    required this.sourceSearch,
    this.shelfKeys = const {},
    this.kind = BookSourceKind.novel,
    this.config = const ImageFindBatchConfig(),
    DateTime Function()? now,
    this.onRespondTimes,
  }) : _sources = List<BookSource>.unmodifiable(sources),
       _now = now ?? DateTime.now;

  final List<BookSource> _sources;
  final ImageFindSourceSearch sourceSearch;
  final Set<String> shelfKeys;
  final BookSourceKind kind;
  final ImageFindBatchConfig config;
  final DateTime Function() _now;

  /// 搜尋量到（平滑後）的回應時間；由呼叫端寫回書源資料庫。
  final void Function(Map<String, int> respondTimes)? onRespondTimes;

  final Map<String, int> _measuredRespondTimes = {};
  final Map<String, _BookHistory> _history = {};
  final List<ImageFindBatchSession> _sessions = [];
  final Map<String, _SourceTask> _busySources = {};
  int _activeTasks = 0;
  int _bookCursor = 0;
  bool _pumping = false;
  bool _pumpAgain = false;

  /// 這個引擎量到並平滑過的回應時間（鍵是書源網址）。
  Map<String, int> get respondTimes => Map.unmodifiable(_measuredRespondTimes);

  /// 書源照回應時間由快到慢排，未量過（0 或預設 180000）的排後面，
  /// 一樣快時照使用者排序（`customOrder`）。
  static List<BookSource> sortFastestFirst(
    List<BookSource> sources, {
    Map<String, int>? measured,
    int unmeasuredRespondTime = 180000,
  }) {
    final indexed = sources.indexed.toList();
    int speed(BookSource source) {
      final time = measured?[source.bookSourceUrl] ?? source.respondTime;
      return time <= 0 || time >= unmeasuredRespondTime
          ? unmeasuredRespondTime
          : time;
    }

    indexed.sort((a, b) {
      final bySpeed = speed(a.$2).compareTo(speed(b.$2));
      if (bySpeed != 0) return bySpeed;
      final byOrder = a.$2.customOrder.compareTo(b.$2.customOrder);
      if (byOrder != 0) return byOrder;
      return a.$1.compareTo(b.$1);
    });
    return [for (final entry in indexed) entry.$2];
  }

  /// 這個書源的單源硬逾時：快速源用 `respondTime × 2` 夾在 1.5–4 秒，
  /// 未量過的用 4 秒；[cap] 是第 1 波的 3 秒上限，[adaptive] 為 false 時是
  /// 手動徹底搜的固定 4 秒。
  Duration sourceTimeoutFor(
    BookSource source, {
    Duration? cap,
    bool adaptive = true,
  }) {
    final Duration base;
    if (!adaptive) {
      base = config.exhaustiveSourceTimeout;
    } else {
      final raw =
          _measuredRespondTimes[source.bookSourceUrl] ?? source.respondTime;
      if (raw <= 0 || raw >= config.unmeasuredRespondTimeMs) {
        base = config.unmeasuredSourceTimeout;
      } else {
        final doubled = Duration(milliseconds: raw * 2);
        base = doubled < config.minSourceTimeout
            ? config.minSourceTimeout
            : (doubled > config.maxSourceTimeout
                  ? config.maxSourceTimeout
                  : doubled);
      }
    }
    if (cap != null && base > cap) return cap;
    return base;
  }

  /// 開始搜一批書；先包好的 [startRun] 適合主要批次。
  ImageFindBatchSession startRun(
    List<ExtractedTitle> books, {
    required void Function(ImageFindBookResult result) onBookDone,
    void Function(ImageFindBatchProgress progress)? onProgress,
  }) => _startSession(
    books,
    exhaustive: false,
    onBookDone: onBookDone,
    onProgress: onProgress,
  );

  /// 對指定書名手動「徹底搜」：只跑這本書在引擎紀錄裡還沒試過的書源。
  ImageFindBatchSession startExhaustive(
    ExtractedTitle book, {
    void Function(ImageFindBookResult result)? onBookDone,
    void Function(ImageFindBatchProgress progress)? onProgress,
  }) => _startSession(
    [book],
    exhaustive: true,
    onBookDone: onBookDone ?? (_) {},
    onProgress: onProgress,
  );

  List<BookSource> _orderedSources() {
    final eligible = [
      for (final source in _sources)
        if (BookSourceKind.ofBookType(source.bookSourceType) == kind) source,
    ];
    return sortFastestFirst(
      eligible,
      measured: _measuredRespondTimes,
      unmeasuredRespondTime: config.unmeasuredRespondTimeMs,
    );
  }

  ImageFindBatchSession _startSession(
    List<ExtractedTitle> books, {
    required bool exhaustive,
    required void Function(ImageFindBookResult result) onBookDone,
    void Function(ImageFindBatchProgress progress)? onProgress,
  }) {
    final ordered = _orderedSources();
    final states = <_BookState>[];
    if (exhaustive) {
      final title = books.single;
      final key = normalizeTitle(title.title);
      final previous = _history[key];
      final attempted = <String>{...?previous?.attempted};
      final all = <SearchBook>[...?previous?.all];
      final searched = previous?.searchedSources ?? 0;
      final pending = [
        for (final source in ordered)
          if (!attempted.contains(source.bookSourceUrl)) source,
      ];
      states.add(
        _BookState(
          key: key,
          book: title,
          duplicates: const [],
          orderedSources: ordered,
          attempted: attempted,
          all: all,
          searchedSources: searched,
          pending: pending,
          wave: 2,
          wave2Sources: const [],
          exhaustive: true,
        ),
      );
    } else {
      final groups = <String, List<ExtractedTitle>>{};
      for (final item in books) {
        groups.putIfAbsent(normalizeTitle(item.title), () => []).add(item);
      }
      final wave1Count = math.min(config.wave1SourceCount, ordered.length);
      final wave2End = math.min(
        wave1Count + config.wave2SourceCount,
        ordered.length,
      );
      final wave1 = ordered.sublist(0, wave1Count);
      final wave2 = ordered.sublist(wave1Count, wave2End);
      for (final group in groups.entries) {
        states.add(
          _BookState(
            key: group.key,
            book: group.value.first,
            duplicates: group.value.skip(1).toList(),
            orderedSources: ordered,
            attempted: {},
            all: [],
            searchedSources: 0,
            pending: [...wave1],
            wave: 1,
            wave2Sources: wave2,
            exhaustive: false,
          ),
        );
      }
    }

    final session = ImageFindBatchSession._(
      this,
      states,
      exhaustive,
      onBookDone,
      onProgress,
    );
    for (final book in states) {
      book.session = session;
    }
    _sessions.add(session);
    if (states.isEmpty) {
      scheduleMicrotask(() {
        if (!session._finished) _finishSession(session);
      });
      return session;
    }
    for (final book in states) {
      final budget = book.exhaustive
          ? config.exhaustiveBudget
          : config.perBookBudget;
      book.deadlineTimer = Timer(budget, () => _onBookDeadline(book));
      if (!book.exhaustive && ordered.isNotEmpty) {
        book.waveTimer = Timer(config.wave1Budget, () => _onWaveDeadline(book));
      }
    }
    scheduleMicrotask(() {
      if (session._cancelled || session._finished) return;
      _pump();
      _notifyProgress();
    });
    return session;
  }

  void _notifyProgress() {
    for (final session in List<ImageFindBatchSession>.of(_sessions)) {
      session._emitProgress();
    }
  }

  List<_BookState> _activeBooks() {
    final result = <_BookState>[];
    for (final session in _sessions) {
      if (session._cancelled || session._finished) continue;
      for (final book in session._books) {
        if (!book.finalised) result.add(book);
      }
    }
    return result;
  }

  void _pump() {
    if (_pumping) {
      _pumpAgain = true;
      return;
    }
    _pumping = true;
    try {
      do {
        _pumpAgain = false;
        var launchedAny = true;
        while (launchedAny && _activeTasks < config.maxConcurrentSources) {
          launchedAny = false;
          final books = _activeBooks();
          if (books.isEmpty) break;
          final start = _bookCursor % books.length;
          for (
            var offset = 0;
            offset < books.length && _activeTasks < config.maxConcurrentSources;
            offset++
          ) {
            final book = books[(start + offset) % books.length];
            if (book.finalised || (book.session?._cancelled ?? true)) continue;
            final session = book.session!;
            book.pending.removeWhere(
              (source) => session._brokenSources.contains(source.bookSourceUrl),
            );
            if (!_maybeAdvance(book)) continue;
            if (_tryStartTask(book)) {
              launchedAny = true;
              _bookCursor = (start + offset + 1) % books.length;
              break;
            }
          }
          if (_activeTasks >= config.maxConcurrentSources) break;
        }
      } while (_pumpAgain);
    } finally {
      _pumping = false;
    }
  }

  /// 第 1 波待送的都送完、在途也回來時進第 2 波；第 2 波或徹底搜沒有
  /// 待送與在途時收尾。回傳這本書是否還能繼續發任務。
  bool _maybeAdvance(_BookState book) {
    if (book.finalised) return false;
    final session = book.session!;
    book.pending.removeWhere(
      (source) => session._brokenSources.contains(source.bookSourceUrl),
    );
    if (book.exhaustive || book.wave == 2) {
      if (book.pending.isEmpty && book.running.isEmpty) {
        _finalizeBook(book);
        return false;
      }
      return true;
    }
    if (book.pending.isEmpty && book.running.isEmpty) {
      _enterWave2(book);
      return !book.finalised;
    }
    return true;
  }

  bool _tryStartTask(_BookState book) {
    final session = book.session!;
    book.pending.removeWhere(
      (source) => session._brokenSources.contains(source.bookSourceUrl),
    );
    for (var i = 0; i < book.pending.length; i++) {
      final source = book.pending[i];
      if (_busySources.containsKey(source.bookSourceUrl)) continue;
      book.pending.removeAt(i);
      final Duration timeout;
      if (book.exhaustive) {
        timeout = sourceTimeoutFor(source, adaptive: false);
      } else if (book.wave == 1) {
        timeout = sourceTimeoutFor(source, cap: config.wave1SourceTimeout);
      } else {
        timeout = sourceTimeoutFor(source);
      }
      final task = _SourceTask(
        session: session,
        book: book,
        source: source,
        wave: book.wave,
        startedAt: _now(),
        timeout: timeout,
      );
      book.attempted.add(source.bookSourceUrl);
      book.searchedSources++;
      book.running.add(task);
      _busySources[source.bookSourceUrl] = task;
      _activeTasks++;
      task.timer = Timer(timeout, () => _onTaskTimeout(task));
      unawaited(_invokeSource(task));
      return true;
    }
    return false;
  }

  Future<void> _invokeSource(_SourceTask task) async {
    final variants = searchKeyVariants(task.book.book.title);
    final collected = <SearchBook>[];
    Object? firstError;
    var anySuccess = false;
    try {
      for (final variant in variants) {
        if (task.finished || task.cancelToken.isCancelled) return;
        final stage = task.timeout < config.stageLimit
            ? task.timeout
            : config.stageLimit;
        try {
          final books = await RuleJsBudget.limitStage(
            stage,
            () => sourceSearch(
              task.source,
              variant,
              cancelToken: task.cancelToken,
            ),
          );
          if (task.finished || task.cancelToken.isCancelled) return;
          anySuccess = true;
          collected.addAll(books);
          // 原文寫法有結果就先用，不再多打一次另一種寫法；空結果才試
          // 繁簡轉換後的寫法（保留搜尋頁的繁簡搜尋能力）。
          if (books.isNotEmpty) break;
        } catch (error) {
          if (task.finished || task.cancelToken.isCancelled) return;
          firstError ??= error;
        }
      }
      if (task.finished || task.cancelToken.isCancelled) return;
      if (anySuccess) {
        _completeTask(task, books: collected);
      } else {
        _completeTask(task, error: firstError ?? StateError('搜尋失敗'));
      }
    } catch (error) {
      if (!task.finished) _completeTask(task, error: error);
    }
  }

  void _onTaskTimeout(_SourceTask task) {
    if (task.finished) return;
    _completeTask(task, error: TimeoutException('書源搜尋逾時'));
  }

  void _completeTask(
    _SourceTask task, {
    List<SearchBook>? books,
    Object? error,
  }) {
    if (task.finished) return;
    task.finished = true;
    task.timer?.cancel();
    if (error is TimeoutException && !task.cancelToken.isCancelled) {
      task.cancelToken.cancel('書源搜尋逾時');
    }
    _releaseResources(task);
    final book = task.book;
    final session = task.session;
    final elapsed = _now().difference(task.startedAt);
    final elapsedMs = math.max(1, elapsed.inMilliseconds);
    final measuredMs = error is TimeoutException
        ? math.max(elapsedMs, task.timeout.inMilliseconds)
        : elapsedMs;
    final previous =
        _measuredRespondTimes[task.source.bookSourceUrl] ??
        task.source.respondTime;
    final smoothed = previous <= 0 || previous >= config.unmeasuredRespondTimeMs
        ? measuredMs
        : (previous + measuredMs) ~/ 2;
    _measuredRespondTimes[task.source.bookSourceUrl] = smoothed;
    task.source.respondTime = smoothed;
    session._measuredUrls.add(task.source.bookSourceUrl);

    if (error == null) {
      session._sourceFailures[task.source.bookSourceUrl] = 0;
      // 統一相關性判定：完全無關的站內結果直接丟棄，不算找到也不進候選。
      final relevant = [
        for (final found in books ?? const <SearchBook>[])
          if (titleRelevanceOf(book.book.title, found.name) !=
              TitleRelevance.unrelated)
            found,
      ];
      for (final found in relevant) {
        found.respondTime = elapsedMs;
      }
      book.all.addAll(relevant);
      if (!book.finalised) {
        final match = pickBestAutoMatch(
          book.book,
          book.all,
          shelfKeys,
          kind: kind,
        );
        if (match != null) _finalizeBook(book, match: match);
      }
    } else {
      AppLog.w(
        'ImageFindBatchSearch: 搜尋 ${task.source.bookSourceName} 失敗：$error',
      );
      final failures =
          (session._sourceFailures[task.source.bookSourceUrl] ?? 0) + 1;
      session._sourceFailures[task.source.bookSourceUrl] = failures;
      if (failures >= config.circuitBreakerFailures) {
        session._brokenSources.add(task.source.bookSourceUrl);
      }
    }
    if (!book.finalised) _afterTaskFinished(book);
    _notifyProgress();
    _pump();
  }

  void _afterTaskFinished(_BookState book) {
    if (book.finalised) return;
    final session = book.session!;
    book.pending.removeWhere(
      (source) => session._brokenSources.contains(source.bookSourceUrl),
    );
    if (book.exhaustive || book.wave == 2) {
      if (book.pending.isEmpty && book.running.isEmpty) {
        _finalizeBook(book);
      }
      return;
    }
    if (book.wave == 1 &&
        book.pending.isEmpty &&
        book.running.where((task) => task.wave == 1).isEmpty) {
      _enterWave2(book);
    }
  }

  void _enterWave2(_BookState book) {
    if (book.finalised || book.exhaustive || book.wave != 1) return;
    book.waveTimer?.cancel();
    final session = book.session!;
    for (final task in List<_SourceTask>.of(book.running)) {
      if (task.wave == 1) _cancelTask(task);
    }
    book.pending = [
      for (final source in book.wave2Sources)
        if (!book.attempted.contains(source.bookSourceUrl)) source,
    ];
    book.wave = 2;
    book.pending.removeWhere(
      (source) => session._brokenSources.contains(source.bookSourceUrl),
    );
    if (book.pending.isEmpty && book.running.isEmpty) {
      _finalizeBook(book);
    }
  }

  void _onWaveDeadline(_BookState book) {
    if (book.finalised || book.exhaustive) return;
    if (book.session?._cancelled ?? true) return;
    if (book.wave != 1) return;
    _enterWave2(book);
    _notifyProgress();
    _pump();
  }

  void _onBookDeadline(_BookState book) {
    if (book.finalised) return;
    if (book.session?._cancelled ?? true) return;
    book.timedOut = true;
    _finalizeBook(book, timedOut: true);
    _notifyProgress();
    _pump();
  }

  void _cancelTask(_SourceTask task) {
    if (task.finished) return;
    task.finished = true;
    task.timer?.cancel();
    if (!task.cancelToken.isCancelled) task.cancelToken.cancel('已取消');
    _releaseResources(task);
  }

  void _releaseResources(_SourceTask task) {
    if (task.released) return;
    task.released = true;
    task.timer?.cancel();
    if (identical(_busySources[task.source.bookSourceUrl], task)) {
      _busySources.remove(task.source.bookSourceUrl);
    }
    task.book.running.remove(task);
    if (_activeTasks > 0) _activeTasks--;
  }

  void _finalizeBook(
    _BookState book, {
    SearchBook? match,
    bool timedOut = false,
    bool cancelled = false,
  }) {
    if (book.finalised) return;
    book.finalised = true;
    final session = book.session!;
    book.deadlineTimer?.cancel();
    book.waveTimer?.cancel();
    for (final task in List<_SourceTask>.of(book.running)) {
      _cancelTask(task);
    }
    book.running.clear();
    book.pending.clear();
    final resolvedMatch =
        match ?? pickBestAutoMatch(book.book, book.all, shelfKeys, kind: kind);
    final outcome = FindSearchOutcome(
      match: resolvedMatch,
      candidates: List<SearchBook>.of(book.all),
    );
    final remaining = book.orderedSources
        .where((source) => !book.attempted.contains(source.bookSourceUrl))
        .length;
    final result = ImageFindBookResult(
      book: book.book,
      duplicateTitles: List<ExtractedTitle>.unmodifiable(book.duplicates),
      outcome: outcome,
      searchedSources: book.searchedSources,
      remainingSources: remaining,
      timedOut: timedOut || book.timedOut,
      cancelled: cancelled || book.cancelled,
      exhaustive: book.exhaustive,
    );
    _history[book.key] = _BookHistory(
      attempted: {...book.attempted},
      all: [...book.all],
      searchedSources: book.searchedSources,
    );
    session._results.add(result);
    session._onBookDone(result);
    if (session._books.every((item) => item.finalised)) {
      _finishSession(session);
    }
    _notifyProgress();
    _pump();
  }

  void _cancelSession(ImageFindBatchSession session) {
    if (session._cancelled || session._finished) return;
    session._cancelled = true;
    if (session.exhaustive) {
      for (final book in List<_BookState>.of(session._books)) {
        if (book.finalised) continue;
        book.cancelled = true;
        _finalizeBook(book, cancelled: true);
      }
    } else {
      for (final book in session._books) {
        if (book.finalised) continue;
        book.finalised = true;
        book.cancelled = true;
        book.deadlineTimer?.cancel();
        book.waveTimer?.cancel();
        for (final task in List<_SourceTask>.of(book.running)) {
          _cancelTask(task);
        }
        book.running.clear();
        book.pending.clear();
      }
      _finishSession(session);
    }
    _notifyProgress();
    _pump();
  }

  void _finishSession(ImageFindBatchSession session) {
    if (session._finished) return;
    session._finished = true;
    _sessions.remove(session);
    for (final book in session._books) {
      book.deadlineTimer?.cancel();
      book.waveTimer?.cancel();
      for (final task in List<_SourceTask>.of(book.running)) {
        _cancelTask(task);
      }
    }
    if (session._measuredUrls.isNotEmpty) {
      onRespondTimes?.call({
        for (final url in session._measuredUrls)
          url: ?_measuredRespondTimes[url],
      });
    }
    if (!session._done.isCompleted) {
      session._done.complete(
        List<ImageFindBookResult>.unmodifiable(session._results),
      );
    }
    _pump();
  }
}

class _SourceTask {
  _SourceTask({
    required this.session,
    required this.book,
    required this.source,
    required this.wave,
    required this.startedAt,
    required this.timeout,
  });

  final ImageFindBatchSession session;
  final _BookState book;
  final BookSource source;
  final int wave;
  final DateTime startedAt;
  final Duration timeout;
  final CancelToken cancelToken = CancelToken();
  Timer? timer;
  bool finished = false;
  bool released = false;
}

class _BookState {
  _BookState({
    required this.key,
    required this.book,
    required this.duplicates,
    required this.orderedSources,
    required this.attempted,
    required this.all,
    required this.searchedSources,
    required this.pending,
    required this.wave,
    required this.wave2Sources,
    required this.exhaustive,
  });

  final String key;
  final ExtractedTitle book;
  final List<ExtractedTitle> duplicates;
  final List<BookSource> orderedSources;
  final Set<String> attempted;
  final List<SearchBook> all;
  int searchedSources;
  List<BookSource> pending;
  int wave;
  final List<BookSource> wave2Sources;
  final bool exhaustive;
  ImageFindBatchSession? session;
  final List<_SourceTask> running = [];
  Timer? deadlineTimer;
  Timer? waveTimer;
  bool finalised = false;
  bool timedOut = false;
  bool cancelled = false;
}

class _BookHistory {
  const _BookHistory({
    required this.attempted,
    required this.all,
    required this.searchedSources,
  });

  final Set<String> attempted;
  final List<SearchBook> all;
  final int searchedSources;
}

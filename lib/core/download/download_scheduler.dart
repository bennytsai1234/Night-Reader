import 'dart:async';
import 'dart:math' as math;

import 'package:dio/dio.dart';

import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'download_base.dart';

import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/download_task.dart';
import 'package:night_reader/core/storage/reader_chapter_content_store.dart';

/// DownloadService 的調度與任務管理邏輯擴展
mixin DownloadScheduler on DownloadBase {
  final Set<String> _addingTaskUrls = <String>{};

  /// 暫停全部時等到繼續；這本書退役或這一輪被停下（[cancelToken]，例如
  /// 讀者從佇列刪掉它）時不再等，回傳 false。
  Future<bool> waitUntilTaskRunnable(
    String bookUrl, {
    required CancelToken cancelToken,
  }) async {
    final retireSignal = retirementSignal(bookUrl);
    if (isTaskRetiring(bookUrl) || cancelToken.isCancelled) return false;

    if (isPaused) {
      pauseCompleter ??= Completer<void>();
      await Future.any<void>(<Future<void>>[
        pauseCompleter!.future,
        retireSignal,
        cancelToken.whenCancel,
      ]);
    }
    return !isTaskRetiring(bookUrl) && !cancelToken.isCancelled;
  }

  /// 暫停全部／繼續全部；記在偏好設定，重開 App 照樣停著（[restorePausedAll]）。
  void togglePause() {
    _setPausedAll(!isPaused);
    update();
    unawaited(_savePausedAll(isPaused));
    // 暫停中排程不開新任務、沒有在跑的就收掉（[startDownloads]），繼續時
    // 叫它起來。
    if (!isPaused && tasks.any((t) => t.isWaiting)) unawaited(startDownloads());
  }

  /// 開 App 讀回上次的「暫停全部」，在任務開跑之前呼叫。
  Future<void> restorePausedAll() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(PreferKey.downloadsPausedAll) ?? false) {
        _setPausedAll(true);
      }
    } catch (error) {
      AppLog.w('讀不到「暫停全部」的紀錄，照常下載: $error');
    }
  }

  void _setPausedAll(bool paused) {
    isPaused = paused;
    if (!paused) {
      pauseCompleter?.complete();
      pauseCompleter = null;
    } else {
      pauseCompleter ??= Completer<void>();
    }
  }

  Future<void> _savePausedAll(bool paused) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(PreferKey.downloadsPausedAll, paused);
    } catch (error) {
      AppLog.w('「暫停全部」沒有記下來，重開 App 會照常下載: $error');
    }
  }

  /// 使用者明確要下載的章節。[chapters] 是範圍裡的章節（已下載的也算），
  /// 決定排隊時顯示的總數，開跑時照當下的目錄重算；[from]／[to] 是範圍的
  /// 起訖章節，不給表示從第一章／到目錄最後一章，整本與「缺少的」兩端都
  /// 不給。回傳這次要求怎麼處理的（[DownloadRequestOutcome]），呼叫端照它
  /// 告訴讀者。
  Future<DownloadRequestOutcome> addDownloadTask(
    Book book,
    List<BookChapter> chapters, {
    BookChapter? from,
    BookChapter? to,
  }) async {
    if (chapters.isEmpty) return DownloadRequestOutcome.dropped;
    return _admitDownloadTask(
      bookUrl: book.bookUrl,
      bookName: book.name,
      totalCount: chapters.where(chapterIsDownloadable).length,
      fromUrl: from?.url,
      toUrl: to?.url,
      intent: _DownloadTaskAdmissionIntent.userRequested,
    );
  }

  /// 這本書的任務正在跑（或按了暫停、那一輪還在收尾）時使用者要下載的
  /// 範圍：這一輪要下載的章節開跑時就定了，等這輪結束再排（同書架自動
  /// 下載的 `_keepAfterRun`，ADR 0008）。
  final Map<String, List<_DownloadRequest>> _requestsAfterRun =
      <String, List<_DownloadRequest>>{};

  @override
  void onTaskFinished(DownloadTask task) {
    super.onTaskFinished(task);
    final requests = _requestsAfterRun.remove(task.bookUrl);
    if (requests == null) return;
    // 這輪結束前讀者從佇列刪掉、移出書架或換源的，不再排回去。
    if (!tasks.any((t) => t.bookUrl == task.bookUrl)) return;
    unawaited(() async {
      for (final request in requests) {
        await _admitDownloadTask(
          bookUrl: task.bookUrl,
          bookName: request.bookName,
          totalCount: request.totalCount,
          fromUrl: request.fromUrl,
          toUrl: request.toUrl,
          intent: _DownloadTaskAdmissionIntent.userRequested,
        );
      }
    }());
  }

  /// 書架自動下載（ADR 0008）加入的整本任務：不會把使用者暫停的任務排
  /// 回去；失敗的任務要不要再試由呼叫端依重試規則決定。[totalCount] 是目前
  /// 目錄裡要下載的章數，0 表示這本書還沒有目錄（例如匯入時沒附），任務
  /// 開跑時先抓目錄。
  ///
  /// Returns true only when a new waiting task was actually admitted.
  Future<bool> queueShelfDownload({
    required String bookUrl,
    required String bookName,
    required int totalCount,
  }) async {
    final outcome = await _admitDownloadTask(
      bookUrl: bookUrl,
      bookName: bookName,
      totalCount: totalCount,
      intent: _DownloadTaskAdmissionIntent.shelfAuto,
    );
    return outcome == DownloadRequestOutcome.queued;
  }

  /// 同一本書同時只有一個任務：書架自動下載碰到這本書已經在排隊或在跑就
  /// 不排（由呼叫端照 ADR 0008 等這輪結束）。使用者要的範圍不丟：已經在
  /// 排隊的任務放寬範圍把它包進去，在跑的等這輪結束再排。
  Future<DownloadRequestOutcome> _admitDownloadTask({
    required String bookUrl,
    required String bookName,
    required int totalCount,
    String? fromUrl,
    String? toUrl,
    required _DownloadTaskAdmissionIntent intent,
  }) async {
    const dropped = DownloadRequestOutcome.dropped;
    final userRequested = intent == _DownloadTaskAdmissionIntent.userRequested;
    if (isTaskRetiring(bookUrl)) return dropped;
    // 讀者剛從佇列刪掉這本、那一輪還在收尾：等它收完再排，這次要求才不會
    // 被當成「已經在下載」丟掉。
    if (activeTaskUrls.contains(bookUrl) &&
        !tasks.any((t) => t.bookUrl == bookUrl)) {
      await waitForTaskIdle(bookUrl);
      if (isTaskRetiring(bookUrl)) return dropped;
    }
    if (!_addingTaskUrls.add(bookUrl)) return dropped;
    beginTaskActivity(bookUrl);
    try {
      DownloadRequestOutcome remember() {
        final request = (
          bookName: bookName,
          totalCount: totalCount,
          fromUrl: fromUrl,
          toUrl: toUrl,
        );
        _requestsAfterRun.putIfAbsent(bookUrl, () => []).add(request);
        return DownloadRequestOutcome.afterCurrentRun;
      }

      if (activeTaskUrls.contains(bookUrl)) {
        return userRequested ? remember() : dropped;
      }

      var existingIndex = tasks.indexWhere((t) => t.bookUrl == bookUrl);
      if (existingIndex != -1) {
        final existing = tasks[existingIndex];
        if (existing.isWaiting || existing.isDownloading) {
          if (!userRequested) return dropped;
          final widened = await _widened(existing, fromUrl, toUrl);
          // 讀目錄的這段時間排程可能已經讓它開跑：照在跑的處理。
          if (activeTaskUrls.contains(bookUrl)) return remember();
          final index = tasks.indexOf(existing);
          if (index == -1 || isTaskRetiring(bookUrl)) return dropped;
          if (widened.from != existing.startChapterUrl ||
              widened.to != existing.endChapterUrl) {
            final task = DownloadTask(
              bookUrl: bookUrl,
              bookName: existing.bookName,
              startChapterUrl: widened.from,
              endChapterUrl: widened.to,
              totalCount: widened.totalCount ?? existing.totalCount,
              status: existing.status,
              lastUpdateTime: DateTime.now().millisecondsSinceEpoch,
              sortOrder: existing.sortOrder,
            );
            // 先換掉佇列裡的那一筆再寫資料庫：中間排程開跑的就是新範圍。
            tasks[index] = task;
            update();
            await downloadDao.upsert(task);
          }
          return DownloadRequestOutcome.merged;
        }
        if (!userRequested && existing.isPaused) return dropped;
      }

      // 重新加入的任務保留原本的位置；新任務排在佇列最後。
      final sortOrder = existingIndex != -1
          ? tasks[existingIndex].sortOrder
          : tasks.fold<int>(-1, (m, t) => t.sortOrder > m ? t.sortOrder : m) +
                1;
      final task = DownloadTask(
        bookUrl: bookUrl,
        bookName: bookName,
        startChapterUrl: fromUrl,
        endChapterUrl: toUrl,
        totalCount: totalCount,
        status: DownloadTask.statusWaiting,
        lastUpdateTime: DateTime.now().millisecondsSinceEpoch,
        sortOrder: sortOrder,
      );
      await downloadDao.upsert(task);
      await rememberKind(bookUrl);

      existingIndex = tasks.indexWhere((t) => t.bookUrl == bookUrl);
      if (existingIndex != -1) {
        tasks[existingIndex] = task;
      } else {
        tasks.add(task);
      }
      update();
      if (!isTaskRetiring(bookUrl) && !isDownloading) {
        unawaited(startDownloads());
      }
      return DownloadRequestOutcome.queued;
    } finally {
      _addingTaskUrls.remove(bookUrl);
      completeTaskActivity(bookUrl);
    }
  }

  /// 排隊中的任務 [existing] 和這次要的範圍（[fromUrl]／[toUrl]，null 是
  /// 從第一章／到最後一章）合起來的範圍：照這台存著的目錄取兩段的頭尾，
  /// 一段的那一端沒有界限時合起來也沒有。[totalCount] 是合起來要下載的章
  /// 數，開跑時照當下的目錄再算一次；目錄裡找不到的那一端（排隊後書源刪了
  /// 那章，任務本來就會失敗）不算，只照另一段。這台沒有目錄時比不出先後，
  /// 照這次要的範圍，有一段沒有界限的那一端放開。
  Future<({String? from, String? to, int? totalCount})> _widened(
    DownloadTask existing,
    String? fromUrl,
    String? toUrl,
  ) async {
    final chapters = await chapterDao.getByBook(existing.bookUrl);
    if (chapters.isEmpty) {
      return (
        from: existing.startChapterUrl == null ? null : fromUrl,
        to: existing.endChapterUrl == null ? null : toUrl,
        totalCount: null,
      );
    }
    final last = chapters.length - 1;
    int? at(String? url, int open) {
      if (url == null) return open;
      final index = chapters.indexWhere((c) => c.url == url);
      return index < 0 ? null : index;
    }

    // 一段的頭尾（反轉目錄後起點可能在終點後面，照 [chaptersInDownloadScope]
    // 取兩者之間）與兩端有沒有界限；目錄裡找不到時是 null。
    ({int low, int high, bool openStart, bool openEnd})? span(
      String? from,
      String? to,
    ) {
      final start = at(from, 0);
      final end = at(to, last);
      if (start == null || end == null) return null;
      return (
        low: math.min(start, end),
        high: math.max(start, end),
        openStart: from == null,
        openEnd: to == null,
      );
    }

    final spans = [
      ?span(existing.startChapterUrl, existing.endChapterUrl),
      ?span(fromUrl, toUrl),
    ];
    if (spans.isEmpty) {
      return (from: fromUrl, to: toUrl, totalCount: null);
    }
    final low = spans.map((s) => s.low).reduce(math.min);
    final high = spans.map((s) => s.high).reduce(math.max);
    final openStart = spans.any((s) => s.openStart);
    final openEnd = spans.any((s) => s.openEnd);
    var count = 0;
    for (var i = low; i <= high; i++) {
      if (chapterIsDownloadable(chapters[i])) count++;
    }
    return (
      from: openStart ? null : chapters[low].url,
      to: openEnd ? null : chapters[high].url,
      totalCount: count,
    );
  }

  Future<void> startDownloads() async {
    if (isScheduling || isDownloading) {
      return;
    }
    isScheduling = true;
    try {
      isDownloading = true;
      update();
      while (tasks.any((t) => t.isWaiting || t.isDownloading)) {
        final activeTasks = tasks
            .where((t) => t.isDownloading || activeTaskUrls.contains(t.bookUrl))
            .toList();
        // 暫停全部時不開新任務：還沒開跑的任務連目錄都不抓（開跑後抓目錄
        // 在 [processTask] 裡、逐章才看暫停）；跑著的會停在下一章之前。
        if (isPaused) {
          if (activeTasks.isEmpty) break;
        } else if (activeTasks.length < maxConcurrent) {
          final nextTask = tasks.cast<DownloadTask?>().firstWhere((t) {
            if (t == null || !t.isWaiting) return false;
            return !activeTaskUrls.contains(t.bookUrl) &&
                !isTaskRetiring(t.bookUrl);
          }, orElse: () => null);
          if (nextTask != null) {
            unawaited(processTask(nextTask));
          } else if (activeTasks.isEmpty) {
            break;
          }
        }
        await Future.delayed(const Duration(seconds: 1));
      }
      isDownloading = false;
      update();
    } finally {
      isScheduling = false;
    }
  }
}

enum _DownloadTaskAdmissionIntent { userRequested, shelfAuto }

/// 使用者要下載的範圍怎麼處理了（[DownloadScheduler.addDownloadTask]）。
enum DownloadRequestOutcome {
  /// 排進佇列：新的任務，或取代這本書已經停下（完成、失敗、暫停）的任務。
  queued,

  /// 這本書已經有排隊中的任務：放寬它的範圍，把這次要的章節包進去。
  merged,

  /// 這本書的任務正在跑（或按了暫停、那一輪還在收尾）：這輪結束後再排。
  afterCurrentRun,

  /// 沒排：這本書正在移出書架或換源，或同一本書的另一個要求正在排。
  dropped,
}

/// 等這輪結束再排的使用者要求（[DownloadScheduler.addDownloadTask]）。
typedef _DownloadRequest = ({
  String bookName,
  int totalCount,
  String? fromUrl,
  String? toUrl,
});

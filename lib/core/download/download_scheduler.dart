import 'dart:async';

import 'package:dio/dio.dart';

import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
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

  /// 每本書被讀者從佇列刪掉幾次。排進佇列要等查缺章與寫資料庫，開始前記下
  /// 次數、放上清單前再比：多了就是等的時候被刪掉，這次不排。
  final Map<String, int> _removals = <String, int>{};

  int removalsOf(String bookUrl) => _removals[bookUrl] ?? 0;

  void noteRemoval(String bookUrl) =>
      _removals[bookUrl] = removalsOf(bookUrl) + 1;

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

  /// 這本書已經有排隊中或在跑的任務（或按了暫停、那一輪還在收尾）時使用者
  /// 要下載的範圍：那一輪要下載的章節開跑時就定了，等它結束再排（同書架自動
  /// 下載的 `_keepAfterRun`，ADR 0008）。
  /// 要求跟著這一筆任務。暫停後繼續仍是同一筆，刪掉重加則是新的。
  final _requestsAfterRun = Expando<List<_DownloadRequest>>();

  @override
  void onTaskFinished(DownloadTask task) {
    super.onTaskFinished(task);
    final requests = _requestsAfterRun[task];
    if (requests == null) return;
    // 讀者按了暫停的：照讀者的意思停著，等繼續後這輪真的結束再排。換源、移出
    // 停下的也一樣：沒換成時同一筆任務會重新開一輪。
    if (task.isPaused || isTaskRetiring(task.bookUrl)) return;
    _requestsAfterRun[task] = null;
    // 這輪結束前讀者從佇列刪掉、移出書架或換源的，不再排回去。
    if (!tasks.contains(task)) return;
    unawaited(() async {
      try {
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
      } catch (error) {
        AppLog.e('這輪下載結束後排使用者選的範圍失敗: $error');
      }
    }());
  }

  /// 書架自動下載（ADR 0008）加入的整本任務：不會把使用者暫停的任務排
  /// 回去；失敗的任務要不要再試由呼叫端依重試規則決定。[totalCount] 是目前
  /// 目錄裡要下載的章數，0 表示這本書還沒有目錄（例如匯入時沒附），任務
  /// 開跑時先抓目錄。
  ///
  /// [removals] 是決定要排之前的 [removalsOf]：之後被讀者從佇列刪掉就不排。
  ///
  /// 確實排入新任務才回傳 true。
  Future<bool> queueShelfDownload({
    required BookRevision revision,
    required int removals,
    required String bookName,
    required int totalCount,
  }) async {
    final outcome = await _admitDownloadTask(
      bookUrl: revision.url,
      bookName: bookName,
      totalCount: totalCount,
      intent: _DownloadTaskAdmissionIntent.shelfAuto,
      revision: revision,
      removals: removals,
    );
    return outcome == DownloadRequestOutcome.queued;
  }

  /// 同一本書同時只有一個任務：書架自動下載碰到這本書已經在排隊或在跑就
  /// 不排（由呼叫端照 ADR 0008 等這輪結束）。使用者要的範圍不丟：這本書
  /// 已經有排隊中或在跑的任務時記下來，等那一輪結束再排（不和那一輪的範圍
  /// 合併：兩段中間沒要的章節不該跟著下載）。
  Future<DownloadRequestOutcome> _admitDownloadTask({
    required String bookUrl,
    required String bookName,
    required int totalCount,
    String? fromUrl,
    String? toUrl,
    required _DownloadTaskAdmissionIntent intent,
    BookRevision? revision,
    int? removals,
  }) async {
    removals ??= removalsOf(bookUrl);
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
      DownloadRequestOutcome remember(DownloadTask owner) {
        final request = (
          bookName: bookName,
          totalCount: totalCount,
          fromUrl: fromUrl,
          toUrl: toUrl,
        );
        // 起訖一樣的已經記著：再排一次也是同樣的章節，只記一次。
        final requests = _requestsAfterRun[owner] ??= [];
        if (!requests.any(
          (kept) => kept.fromUrl == fromUrl && kept.toUrl == toUrl,
        )) {
          requests.add(request);
        }
        return DownloadRequestOutcome.afterCurrentRun;
      }

      var existingIndex = tasks.indexWhere((t) => t.bookUrl == bookUrl);
      if (existingIndex != -1) {
        final existing = tasks[existingIndex];
        if (existing.isWaiting ||
            existing.isDownloading ||
            activeTaskUrls.contains(bookUrl)) {
          return userRequested ? remember(existing) : dropped;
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
      if (revision != null) {
        final added = await bookDao.writeIfCurrent(revision, () async {
          final stored = await bookDao.getByUrl(bookUrl);
          if (stored == null ||
              !stored.isInBookshelf ||
              isTaskRetiring(bookUrl) ||
              removalsOf(bookUrl) != removals) {
            return false;
          }
          await downloadDao.upsert(task);
          return true;
        });
        if (added != true) return dropped;
      } else {
        if (removalsOf(bookUrl) != removals) return dropped;
        await downloadDao.upsert(task);
      }
      await rememberKind(bookUrl);
      // 寫進資料庫之後才刪的，那一列已由刪除清掉，這裡不放回清單。
      if (removalsOf(bookUrl) != removals) return dropped;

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

  Future<void> startDownloads() async {
    if (isScheduling || isDownloading) {
      return;
    }
    isScheduling = true;
    try {
      isDownloading = true;
      update();
      while (tasks.any((t) => t.isWaiting || t.isDownloading)) {
        // 只算真的在跑的：換源、移出停下的還是「下載中」，不佔名額。
        final activeTasks = tasks
            .where((t) => activeTaskUrls.contains(t.bookUrl))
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

  /// 這本書已經有排隊中或在跑的任務（或按了暫停、那一輪還在收尾）：那一輪
  /// 結束後再排。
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

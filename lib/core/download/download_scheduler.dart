import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals, mergeSort;
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/network/device_network.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'download_base.dart';
import 'download_failure.dart';

import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/download_task.dart';
import 'package:night_reader/core/storage/reader_chapter_content_store.dart';

/// DownloadService 的調度與任務管理邏輯擴展
mixin DownloadScheduler on DownloadBase {
  /// 每本書被讀者從佇列刪掉幾次。排進佇列要等查缺章與寫資料庫，開始前記下
  /// 次數、放上清單前再比：多了就是等的時候被刪掉，這次不排。
  final Map<String, int> _removals = <String, int>{};

  int removalsOf(String bookUrl) => _removals[bookUrl] ?? 0;

  void noteRemoval(String bookUrl) =>
      _removals[bookUrl] = removalsOf(bookUrl) + 1;

  /// 同一本書的操作依按下順序寫回。換源、還原與移出也等這些寫入結束，
  /// 但上一個操作失敗不會讓後面的操作一起失敗。
  final Map<String, Completer<void>> _changes = {};

  Future<T> changeTask<T>(String bookUrl, Future<T> Function() change) async {
    final previous = _changes[bookUrl];
    final done = Completer<void>();
    _changes[bookUrl] = done;
    beginTaskActivity(bookUrl);
    try {
      if (previous != null) await previous.future;
      return await change();
    } finally {
      if (_changes[bookUrl] == done) _changes.remove(bookUrl);
      _stopWatchingIfIdle();
      completeTaskActivity(bookUrl);
      done.complete();
    }
  }

  Completer<void>? _arranging;

  /// 改變佇列先後的寫入一個接一個做，每一個都照上一個寫完後的清單算；上一個
  /// 失敗不影響後面的。同時要排隊等同一本書時先拿 [changeTask] 再拿這個。
  Future<T> _changeOrder<T>(Future<T> Function() change) async {
    final previous = _arranging;
    final done = _arranging = Completer<void>();
    try {
      if (previous != null) await previous.future;
      return await change();
    } finally {
      if (_arranging == done) _arranging = null;
      done.complete();
    }
  }

  /// 照 [arrange] 換佇列的先後，存好才換：重開 App 後照使用者排的先後下載，
  /// 存不進去時清單照舊、錯誤交給呼叫端。寫的途中新增的留在後面，刪掉的不
  /// 放回來。
  Future<void> arrangeTasks(
    List<DownloadTask> Function(List<DownloadTask> tasks) arrange,
  ) => _changeOrder(() async {
    final order = [
      for (final task in arrange([...tasks])) task.bookUrl,
    ];
    if (listEquals(order, [for (final task in tasks) task.bookUrl])) return;
    await downloadDao.saveOrder(order);
    _showOrder(order);
    update();
  });

  /// 把 [task] 放進佇列第 [index] 格，連同整份先後一起存好才放。
  Future<void> insertTask(DownloadTask task, int index) =>
      _changeOrder(() async {
        final order = [for (final other in tasks) other.bookUrl];
        order.insert(math.min(index, order.length), task.bookUrl);
        await downloadDao.transaction(() async {
          await downloadDao.upsert(task);
          await downloadDao.saveOrder(order);
        });
        tasks.add(task);
        _showOrder(order);
      });

  /// 清單換成剛存好的 [order]；不在裡面的是寫的途中加入的，留在後面。
  void _showOrder(List<String> order) {
    final places = {for (final (index, url) in order.indexed) url: index};
    for (final task in tasks) {
      task.sortOrder = places[task.bookUrl] ?? task.sortOrder;
    }
    int placeOf(DownloadTask task) => places[task.bookUrl] ?? order.length;
    mergeSort(tasks, compare: (a, b) => placeOf(a).compareTo(placeOf(b)));
  }

  /// 暫停全部、斷線或換源中止的一輪，保留原本的範圍等下一輪再比對。
  Future<void> requeueStoppedRun(DownloadTask task) async {
    task.status = DownloadTask.statusWaiting;
    try {
      await saveProgress(task, status: task.status);
    } catch (error) {
      // 磁碟上仍是下載中，重開時也會恢復成排隊。
      AppLog.w('下載停下時無法記下排隊狀態: $error');
    }
  }

  /// 這一輪剛下載完，另一段還在排的任務，不能當成完成紀錄清掉。
  bool canClearCompleted(DownloadTask task) =>
      task.isCompleted &&
      !task.hasFailures &&
      !activeTaskUrls.contains(task.bookUrl) &&
      !_changes.containsKey(task.bookUrl) &&
      !isTaskRetiring(task.bookUrl) &&
      task.pendingRanges.isEmpty;

  /// 暫停全部／繼續全部；馬上停住或繼續，存好才完成（[savePausedAll]），重開
  /// App 照樣停著（[restorePausedAll]）。
  Future<void> togglePause() {
    isPaused = !isPaused;
    _wakeScheduler();
    update();
    // 暫停中排程不開新任務、沒有在跑的就收掉（[startDownloads]），繼續時
    // 叫它起來。
    if (!isPaused) unawaited(startDownloads());
    return savePausedAll();
  }

  /// 開 App 讀回上次的「暫停全部」，在任務開跑之前呼叫。
  Future<void> restorePausedAll() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(PreferKey.downloadsPausedAll) ?? false) {
        isPaused = true;
      }
    } catch (error) {
      AppLog.w('讀不到「暫停全部」的紀錄，照常下載: $error');
    }
  }

  Completer<void>? _savingPause;

  /// 暫停全部時正在下載、進度還沒存好的任務。
  final Set<DownloadTask> _unsavedAtPause = {};

  /// 存「暫停全部」的設定，暫停時連同停下的任務當下的進度，都存好才完成；
  /// 還沒回來的章節不等。快速切換時照順序存。有一份寫不進去就交給呼叫端，
  /// 其他的照寫，下載照樣停著。重試再呼叫一次：只補存當下的設定與還沒存好
  /// 的進度，不切換開關。
  Future<void> savePausedAll() async {
    final paused = isPaused;
    if (paused) {
      _unsavedAtPause.addAll(tasks.where((task) => task.isDownloading));
    } else {
      // 繼續下載之後，進度由各自的那一輪存。
      _unsavedAtPause.clear();
    }
    final previous = _savingPause;
    final done = _savingPause = Completer<void>();
    try {
      if (previous != null) await previous.future;
      await Future.wait([
        _savePauseSetting(paused),
        for (final task in [..._unsavedAtPause]) _saveStopped(task),
      ]);
    } finally {
      if (_savingPause == done) _savingPause = null;
      done.complete();
    }
  }

  Future<void> _savePauseSetting(bool paused) async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setBool(PreferKey.downloadsPausedAll, paused)) {
      throw StateError('重開後可能回到原設定');
    }
  }

  /// 和這本書的其他操作排同一條隊；輪到時已經刪掉、換成另一筆，或正在換源、
  /// 移出、還原的不寫。
  Future<void> _saveStopped(DownloadTask task) =>
      changeTask(task.bookUrl, () async {
        if (tasks.contains(task) && !isTaskRetiring(task.bookUrl)) {
          // 補存之前，最後一章可能已回來，收尾失敗的任務重開後仍要能重試。
          await saveProgress(task, status: task.status);
        }
        _unsavedAtPause.remove(task);
      });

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

  @override
  void onTaskFinished(DownloadTask task) {
    if (isPaused || _waitingForNetwork || !tasks.any((t) => t.isWaiting)) {
      _wakeScheduler();
    }
    // 暫停、斷線或換源時等這輪真的結束再排。刪除還在寫入的，等結果
    // 確定後再看原任務還在不在，以免追加的範圍或書架補下載把它排回來。
    if (!(task.isCompleted || task.isFailed) || isTaskRetiring(task.bookUrl)) {
      return;
    }
    final change = _changes[task.bookUrl];
    if (change != null) {
      unawaited(change.future.then((_) => onTaskFinished(task)));
      return;
    }
    if (!tasks.contains(task)) return;
    if (task.canAdvance) {
      unawaited(_advance(task));
    } else {
      queueAfterRun(task);
    }
  }

  /// 一次只交接到下一段。刪除、暫停與追加也經過 [changeTask]，不會
  /// 在交接寫到一半時換成另一筆。資料庫裡永遠有交接前或交接後的完整清單。
  Future<void> _advance(DownloadTask previous) async {
    final url = previous.bookUrl;
    final removals = removalsOf(url);
    try {
      final changed = await changeTask(url, () async {
        if (removalsOf(url) != removals ||
            isTaskRetiring(url) ||
            !tasks.contains(previous) ||
            !previous.canAdvance) {
          return false;
        }
        final next = await downloadDao.advance(previous);
        final index = tasks.indexOf(previous);
        if (index < 0) return false;
        next.sortOrder = previous.sortOrder;
        tasks[index] = next;
        update();
        return true;
      });
      if (changed && removalsOf(url) == removals) {
        queueAfterRun(previous);
        unawaited(startDownloads());
      }
    } catch (error, stack) {
      AppLog.e('接續下載範圍失敗', error: error, stackTrace: stack);
      if (tasks.contains(previous)) {
        previous.status = DownloadTask.statusFailed;
        previous.setFailure(
          reason: '無法接續',
          message: '下一段下載範圍未能排入。請確認手機可用空間後重試。',
        );
        update();
      }
    }
  }

  /// 讀者選的範圍已經排好，再看書架有沒有要補下載的章節。
  void queueAfterRun(DownloadTask task) {}

  /// 書架自動下載（ADR 0008）加入的整本任務：不會把使用者暫停的任務排
  /// 回去；失敗的任務要不要再試由呼叫端依重試規則決定。[totalCount] 是目前
  /// 目錄裡要下載的章數，0 表示這本書還沒有目錄（例如匯入時沒附），任務
  /// 開跑時先抓目錄。
  ///
  /// [removals] 是決定要排之前的 [removalsOf]：之後被讀者從佇列刪掉就不排。
  /// 這本書已經有不能換掉的任務時交給 [onKept]，那一筆這時還沒結束。
  ///
  /// 確實排入新任務才回傳 true。
  Future<bool> queueShelfDownload({
    required BookRevision revision,
    required int removals,
    required String bookName,
    required int totalCount,
    void Function(DownloadTask kept)? onKept,
  }) async {
    final outcome = await _admitDownloadTask(
      bookUrl: revision.url,
      bookName: bookName,
      totalCount: totalCount,
      intent: _DownloadTaskAdmissionIntent.shelfAuto,
      revision: revision,
      removals: removals,
      onKept: onKept,
    );
    return outcome == DownloadRequestOutcome.queued;
  }

  /// 同一本書同時只有一個任務：書架自動下載碰到這本書已經在排隊或在跑就
  /// 不排（由呼叫端照 ADR 0008 等這輪結束）。使用者要的範圍不丟：這本書
  /// 已經有排隊中或在跑的任務時記下來，等那一輪結束再排（不和那一輪的範圍
  /// 合併：兩段中間沒要的章節不該跟著下載）。
  ///
  /// 看任務、寫入到換上清單都在 [changeTask] 裡，這本書的重試、暫停與刪除排
  /// 在前後，不會換掉剛開跑的那一筆。
  Future<DownloadRequestOutcome> _admitDownloadTask({
    required String bookUrl,
    required String bookName,
    required int totalCount,
    String? fromUrl,
    String? toUrl,
    required _DownloadTaskAdmissionIntent intent,
    BookRevision? revision,
    int? removals,
    void Function(DownloadTask kept)? onKept,
  }) async {
    final expected = removals ?? removalsOf(bookUrl);
    const dropped = DownloadRequestOutcome.dropped;
    final userRequested = intent == _DownloadTaskAdmissionIntent.userRequested;
    bool mayAdmit() =>
        !isTaskRetiring(bookUrl) && removalsOf(bookUrl) == expected;
    DownloadTask? current() =>
        tasks.where((task) => task.bookUrl == bookUrl).firstOrNull;

    Future<DownloadRequestOutcome> remember(DownloadTask owner) async {
      final request = (totalCount: totalCount, fromUrl: fromUrl, toUrl: toUrl);
      if (!(owner.startChapterUrl == fromUrl && owner.endChapterUrl == toUrl) &&
          !owner.pendingRanges.any(
            (kept) => kept.fromUrl == fromUrl && kept.toUrl == toUrl,
          )) {
        if (!await downloadDao.appendRange(owner, request)) return dropped;
        owner.pendingRanges.add(request);
      }
      if (owner.isPaused) return DownloadRequestOutcome.afterResume;
      if (owner.endedWithFailures) return DownloadRequestOutcome.afterRetry;
      return DownloadRequestOutcome.afterCurrentRun;
    }

    Future<bool> replace() => _changeOrder(() async {
      // 重新加入的任務保留原本的位置；新任務排在佇列最後。
      final task = DownloadTask(
        bookUrl: bookUrl,
        bookName: bookName,
        startChapterUrl: fromUrl,
        endChapterUrl: toUrl,
        totalCount: totalCount,
        status: DownloadTask.statusWaiting,
        lastUpdateTime: DateTime.now().millisecondsSinceEpoch,
        sortOrder:
            current()?.sortOrder ??
            tasks.fold<int>(-1, (m, t) => math.max(m, t.sortOrder)) + 1,
      );
      if (revision != null) {
        final written = await bookDao.writeIfCurrent(revision, () async {
          final stored = await bookDao.getByUrl(bookUrl);
          if (stored == null || !stored.isInBookshelf || !mayAdmit()) {
            return false;
          }
          await downloadDao.upsert(task);
          return true;
        });
        if (written != true) return false;
      } else {
        if (!mayAdmit()) return false;
        await downloadDao.upsert(task);
      }
      await rememberKind(bookUrl);
      // 寫進資料庫之後才刪的，那一列由排在後面的刪除清掉，這裡不放回清單。
      if (removalsOf(bookUrl) != expected) return false;
      final index = tasks.indexWhere((t) => t.bookUrl == bookUrl);
      if (index == -1) {
        tasks.add(task);
      } else {
        tasks[index] = task;
      }
      return true;
    });

    while (mayAdmit()) {
      final outcome = await changeTask(bookUrl, () async {
        if (!mayAdmit()) return dropped;
        final existing = current();
        final running = activeTaskUrls.contains(bookUrl);
        // 讀者剛從佇列刪掉這本、那一輪還在收尾：放開這本，等它收完再排。
        if (existing == null && running) return null;
        if (existing != null &&
            (running ||
                existing.isWaiting ||
                existing.isDownloading ||
                existing.isPaused ||
                (userRequested &&
                    existing.endedWithFailures &&
                    !DownloadFailure.isBookRemoved(existing.lastErrorReason)) ||
                existing.pendingRanges.isNotEmpty)) {
          if (userRequested) return await remember(existing);
          onKept?.call(existing);
          return dropped;
        }
        return await replace() ? DownloadRequestOutcome.queued : dropped;
      });
      if (outcome == null) {
        await waitForTaskIdle(bookUrl);
        continue;
      }
      if (outcome == DownloadRequestOutcome.queued) {
        update();
        if (!isTaskRetiring(bookUrl) && !isDownloading) {
          unawaited(startDownloads());
        }
      }
      return outcome;
    }
    return dropped;
  }

  final _network = DeviceNetwork.instance;
  bool _watching = false;
  bool _waitingForNetwork = false;
  Timer? _reconnect;
  Completer<void>? _nextCheck;

  void _wakeScheduler() {
    _nextCheck?.complete();
    _nextCheck = null;
  }

  // 手機確定斷線才停下這一輪，取消在途請求與還沒開始的重試。
  // 連穩一秒後只叫醒排程，不把已失敗或手動暫停的任務排回去（ADR 0008）。
  void _networkChanged() {
    _reconnect?.cancel();
    _reconnect = null;
    if (_network.state == DeviceNetworkState.offline) {
      _waitingForNetwork = true;
      for (final url in activeTaskUrls) {
        cancelRun(url, reason: DeviceNetworkState.offline);
      }
      _wakeScheduler();
    } else if (_waitingForNetwork &&
        _network.state == DeviceNetworkState.online) {
      _reconnect = Timer(const Duration(seconds: 1), () {
        _reconnect = null;
        _waitingForNetwork = false;
        _wakeScheduler();
        if (!isScheduling) unawaited(startDownloads());
      });
    }
  }

  void _stopWatchingIfIdle() {
    if (!_watching || isScheduling) return;
    // 暫停的寫入可能失敗。等結果確定後再決定是否還要等網路回來。
    if (!isPaused &&
        _waitingForNetwork &&
        (_changes.isNotEmpty || tasks.any((t) => t.isWaiting))) {
      return;
    }
    _network.removeListener(_networkChanged);
    _watching = false;
    _waitingForNetwork = false;
    _reconnect?.cancel();
    _reconnect = null;
  }

  @override
  void update() {
    _stopWatchingIfIdle();
    super.update();
  }

  Future<void> startDownloads() async {
    if (isScheduling || isDownloading || isPaused || _waitingForNetwork) return;
    if (!tasks.any((t) => t.isWaiting)) return;
    isScheduling = true;
    isDownloading = true;
    try {
      if (!_watching) {
        _watching = true;
        _network.addListener(_networkChanged);
        _networkChanged();
      }
      update();
      while (true) {
        // 換源停下的任務不佔名額，刪掉還在收尾的仍然佔著。
        if (!isPaused &&
            !_waitingForNetwork &&
            activeTaskUrls.length < maxConcurrent) {
          final next = tasks
              .where(
                (task) =>
                    task.isWaiting &&
                    !activeTaskUrls.contains(task.bookUrl) &&
                    !_changes.containsKey(task.bookUrl) &&
                    !isTaskRetiring(task.bookUrl),
              )
              .firstOrNull;
          if (next != null) unawaited(processTask(next));
        }
        // 這本書還有操作在排時不算沒事做：排在後面的重試或暫停可能什麼都
        // 不改，之後沒有人再叫它開跑。
        if (activeTaskUrls.isEmpty &&
            (isPaused ||
                _waitingForNetwork ||
                !tasks.any(
                  (task) =>
                      task.isWaiting && _changes.containsKey(task.bookUrl),
                ))) {
          break;
        }

        // 照舊每秒至多開一本。暫停或斷線就只等收尾或繼續的通知，不輪詢。
        final check = _nextCheck = Completer<void>();
        final tick = isPaused || _waitingForNetwork
            ? null
            : Timer(const Duration(seconds: 1), _wakeScheduler);
        await check.future;
        tick?.cancel();
      }
    } finally {
      isDownloading = false;
      isScheduling = false;
      update();
    }
  }
}

enum _DownloadTaskAdmissionIntent { userRequested, shelfAuto }

/// 使用者要下載的範圍怎麼處理了（[DownloadScheduler.addDownloadTask]）。
enum DownloadRequestOutcome {
  /// 新任務，或取代已完成的任務。
  queued,

  /// 這本書已經有排隊中或在跑的任務（或按了暫停、那一輪還在收尾）：那一輪
  /// 結束後再排。
  afterCurrentRun,

  /// 選取已保存，保留讀者的暫停或前段失敗。等讀者繼續或重試。
  afterResume,
  afterRetry,

  /// 沒排：這本書正在移出書架或換源，或排的途中被讀者從佇列刪掉。
  dropped,
}

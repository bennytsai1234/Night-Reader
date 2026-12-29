import 'dart:async';
import 'dart:math' as math;

import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/database/dao/download_dao.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/engine/source_isolate/source_isolate.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/source/book_source_logic.dart';
import 'package:night_reader/core/models/download_task.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/storage/book_illustration_storage.dart';
import 'package:night_reader/core/storage/reader_chapter_content_store.dart';
import 'package:night_reader/core/source_switch/source_switch_operation_lease.dart';

import 'download_base.dart';
import 'download_scheduler.dart';
import 'download_executor.dart';
import 'download_failure.dart';

export 'download_base.dart';
export 'download_scheduler.dart';
export 'download_executor.dart';

/// 失敗的書架自動下載，要隔多久才在開 App 時自動再試（ADR 0008）。
const Duration shelfDownloadRetryInterval = Duration(hours: 24);

enum ShelfDownloadDecision {
  /// 排進佇列。
  queue,

  /// 這本書的任務正在跑，等這輪結束再排。
  afterCurrentRun,

  /// 不動：使用者暫停的，或剛失敗、還沒到重試時間的。
  leave,
}

/// 書架自動下載對一本還有章節沒下載的書該怎麼做（ADR 0008）。
ShelfDownloadDecision decideShelfDownload({
  required DownloadTask? task,
  required bool running,
  required bool hasNewChapters,
  required int now,
}) {
  if (running || task != null && (task.isWaiting || task.isDownloading)) {
    return ShelfDownloadDecision.afterCurrentRun;
  }
  if (task == null || task.isCompleted) return ShelfDownloadDecision.queue;
  if (task.isPaused) return ShelfDownloadDecision.leave;
  // 失敗過：剛抓到新章節（書源此刻能用）就再試；否則至少隔一段時間。
  final waited = now - task.lastUpdateTime;
  return hasNewChapters || waited >= shelfDownloadRetryInterval.inMilliseconds
      ? ShelfDownloadDecision.queue
      : ShelfDownloadDecision.leave;
}

/// 書架上一本書要整本下載時排隊顯示的書名與總章數。
typedef ShelfDownloadNeed = ({String bookName, int totalCount});

/// 書架上這本書還有章節沒下載時回傳 [ShelfDownloadNeed]；不在書架、本地
/// 書、有聲書（音訊由使用者手動下載，ADR 0055）、書源不能讀，或都下載好了
/// 時回傳 null。漫畫要讀整本目錄比對已存的檔，所以
/// 在書源 isolate 做，只傳回摘要（ADR 0028）；開 App 時書架上每本書都會
/// 比對一次。
Future<ShelfDownloadNeed?> _shelfDownloadNeedInSourceIsolate(String bookUrl) =>
    SourceIsolate.run((_) => _shelfDownloadNeed(bookUrl));

Future<ShelfDownloadNeed?> _shelfDownloadNeed(String bookUrl) async {
  final book = await getIt<BookDao>().getByUrl(bookUrl);
  if (book == null ||
      book.isLocal ||
      book.bookKind == BookSourceKind.audio ||
      !book.isInBookshelf) {
    return null;
  }
  final source = await getIt<BookSourceDao>().getByUrl(book.origin);
  if (source == null || !source.isReadingEnabledByRuntime) return null;
  // 還沒有目錄（例如匯入時沒附）也要排：任務開跑時先抓目錄，抓不到就
  // 記為失敗，照重試規則再試。有目錄而且都下載好了就不排。
  if (book.bookKind == BookSourceKind.comic) {
    final chapters = await getIt<ChapterDao>().getByBook(bookUrl);
    // 沒有目錄就沒有要比對的檔：不去列資料夾，列不出來也照樣排。
    if (chapters.isEmpty) return (bookName: book.name, totalCount: 0);
    final downloaded = await downloadedComicChapterUrls(book, chapters);
    // 分卷標題、還沒買的付費話不下載（[chapterIsDownloadable]），不算缺。
    if (chaptersMissingContent(chapters, downloaded).isEmpty) return null;
    return (
      bookName: book.name,
      totalCount: chapters.where(chapterIsDownloadable).length,
    );
  }
  final count = await getIt<ReaderChapterContentDao>().countMissingChapters(
    origin: book.origin,
    bookUrl: bookUrl,
  );
  // 還原備份帶回的正文裡有插圖時，正文都在也要排，把插圖抓下來（ADR
  // 0050）。
  if (count.total > 0 &&
      count.missing == 0 &&
      !await BookIllustrationStorage.isUnfetched(book)) {
    return null;
  }
  return (bookName: book.name, totalCount: count.downloadable);
}

/// 從佇列刪掉的任務（刪掉前的樣子與位置），交給 [DownloadService.restoreTask]
/// 放回去。
class DownloadTaskRemoval {
  DownloadTaskRemoval._(this.task, this.index);

  final DownloadTask task;
  final int index;
}

/// DownloadService - 書籍章節背景下載服務
class DownloadService extends DownloadBase
    with DownloadScheduler, DownloadExecutor {
  static final DownloadService _instance = DownloadService._internal();
  factory DownloadService() => _instance;

  // 同時來的操作共用同一次載入。成功後不重讀，失敗則讓下一次操作重試。
  Future<void>? _loading;

  Future<void> get _initialization => _loading ??= _loadTasks().catchError((
    Object error,
    StackTrace stackTrace,
  ) {
    _loading = null;
    AppLog.e('讀取下載佇列失敗', error: error, stackTrace: stackTrace);
    Error.throwWithStackTrace(error, stackTrace);
  });

  double get progress => totalProgress;

  DownloadService._internal() {
    // 建立服務時先讀，這時還沒有人等待結果。
    _initialization.ignore();
  }

  @override
  Future<DownloadRequestOutcome> addDownloadTask(
    Book book,
    List<BookChapter> chapters, {
    BookChapter? from,
    BookChapter? to,
  }) async {
    if (chapters.isEmpty || isTaskRetiring(book.bookUrl)) {
      return DownloadRequestOutcome.dropped;
    }
    final removals = removalsOf(book.bookUrl);
    await _initialization;
    if (removalsOf(book.bookUrl) != removals) {
      return DownloadRequestOutcome.dropped;
    }
    return super.addDownloadTask(book, chapters, from: from, to: to);
  }

  /// 換源與移出書架前停下這本書的下載（[holdBooks]）；沒換成、沒移出就放行
  /// 照常下載，換好、移出了就拿掉任務。
  Future<SourceSwitchOperationLease> quiesceForSourceSwitch(
    Book oldBook,
  ) async {
    final bookUrl = oldBook.bookUrl;
    final release = await holdBooks([bookUrl]);
    return _DownloadSourceSwitchLease(
      owner: this,
      bookUrl: bookUrl,
      release: release,
    );
  }

  void _commitSourceSwitchRetirement(String bookUrl) {
    tasks.removeWhere((task) => task.bookUrl == bookUrl);
    clearTaskRetiring(bookUrl);
    update();
  }

  /// 上次標成完成、還來不及排下一段就被關掉，或還原的備份停在這一步。
  /// 暫停的任務原樣保留，等讀者按繼續。
  Future<DownloadTask> _resumeSelection(DownloadTask task) async {
    if (!task.canAdvance) {
      return task;
    }
    return downloadDao.advance(task);
  }

  /// 從資料庫恢復任務：上次關 App 時還在下載的改回排隊，先不開跑
  /// （[resumeRestoredDownloads]）。
  Future<void> _loadTasks() async {
    await restorePausedAll();
    final storedTasks = [
      for (final task in await downloadDao.getAll())
        await _resumeSelection(task),
    ];
    for (final task in storedTasks.where((task) => task.isDownloading)) {
      task.status = DownloadTask.statusWaiting;
      await downloadDao.updateProgress(
        task.bookUrl,
        status: DownloadTask.statusWaiting,
      );
    }
    for (final task in storedTasks) {
      await rememberKind(task.bookUrl);
    }
    tasks.clear();
    tasks.addAll(storedTasks);
    update();
  }

  /// 書的來源身分在別處改變時（書源改了網址、換源、移出），先停下 [bookUrls]
  /// 進行中的下載並等它們停住，改的途中也不開新的一輪；改完呼叫回傳的函式放行。
  /// 任務狀態不在這裡拍快照、事後還原：被停下的那一輪（還是「下載中」）改回
  /// 排隊重新開一輪，用的是新的書源網址；期間使用者暫停、移除或新加入的任務
  /// 照當下的樣子（使用者暫停的不碰，ADR 0008）。
  Future<void Function()> holdBooks(Iterable<String> bookUrls) async {
    await _initialization;
    final held = bookUrls.toSet();
    for (final bookUrl in held) {
      markTaskRetiring(bookUrl);
    }
    for (final bookUrl in held) {
      await waitForTaskIdle(bookUrl);
    }
    return () {
      for (final bookUrl in held) {
        clearTaskRetiring(bookUrl);
      }
      for (final task in tasks) {
        if (!held.contains(task.bookUrl) || isTaskRetiring(task.bookUrl)) {
          continue;
        }
        if (task.isDownloading) {
          unawaited(requeueStoppedRun(task));
        } else if (task.pendingRanges.isNotEmpty) {
          onTaskFinished(task);
        }
      }
      update();
      if (tasks.any((t) => t.isWaiting) && !isDownloading) {
        unawaited(startDownloads());
      }
    };
  }

  /// 接著下載上次沒下載完的書。服務在開 App 建書架時就建立，建立時就開跑
  /// 的話，抓目錄、收正文、寫入與每秒一次的排程都落在開 App 的進場動畫裡；
  /// 改由主頁面等進場播完才呼叫（ADR 0018）。
  Future<void> resumeRestoredDownloads() {
    // 主頁面不等待這個結果。失敗已記在載入處，主動等待的呼叫端仍能得知失敗。
    final ready = _initialization;
    ready.then((_) => unawaited(startDownloads())).ignore();
    return ready;
  }

  Future<void> pauseTask(String bookUrl) => changeTask(bookUrl, () async {
    final task = tasks.where((t) => t.bookUrl == bookUrl).firstOrNull;
    if (task == null || !task.isWaiting && !task.isDownloading) return;
    // 先擋下下一章，寫不進去時還原可操作的狀態，讓讀者能再按一次。
    final previous = task.status;
    task.status = DownloadTask.statusPaused;
    update();
    try {
      await downloadDao.updateProgress(
        bookUrl,
        status: DownloadTask.statusPaused,
      );
    } catch (_) {
      if (tasks.contains(task) && task.isPaused) {
        task.status =
            previous == DownloadTask.statusDownloading &&
                !activeTaskUrls.contains(bookUrl)
            ? DownloadTask.statusWaiting
            : previous;
        update();
      }
      rethrow;
    }
  });

  Future<void> resumeTask(String bookUrl) => _queueAgain(bookUrl, retry: false);

  /// [task] 現在可以重試：停在失敗，而且上一輪已經停住。下載中、排隊中，或
  /// 按了暫停但那一輪還有章節在收尾時不行：歸零計數後，舊一輪的結果會寫回
  /// 來、把它結算掉。列上的重試鈕、頁首「重試失敗的」與 [retryTask] 共用。
  bool canRetry(DownloadTask task) =>
      task.endedWithFailures && !activeTaskUrls.contains(task.bookUrl);

  Future<void> retryTask(String bookUrl) => _queueAgain(bookUrl, retry: true);

  Future<void> _queueAgain(String bookUrl, {required bool retry}) async {
    final queued = await changeTask(bookUrl, () async {
      final task = tasks.where((t) => t.bookUrl == bookUrl).firstOrNull;
      if (task == null) return false;
      if (retry) {
        if (!canRetry(task) ||
            DownloadFailure.isBookRemoved(task.lastErrorReason)) {
          return false;
        }
        // 先存再改畫面，失敗時原有進度、失敗原因與重試鈕都還在。
        await downloadDao.updateProgress(
          bookUrl,
          status: DownloadTask.statusWaiting,
          currentChapterIndex: 0,
          successCount: 0,
          errorCount: 0,
          failureOf: DownloadTask(bookUrl: bookUrl, bookName: task.bookName),
        );
        task
          ..currentChapterIndex = 0
          ..successCount = 0
          ..errorCount = 0
          ..clearFailure();
      } else {
        if (!task.isPaused) return false;
        await downloadDao.updateProgress(
          bookUrl,
          status: DownloadTask.statusWaiting,
        );
      }
      task.status = DownloadTask.statusWaiting;
      update();
      return true;
    });
    if (queued) unawaited(startDownloads());
  }

  /// 從佇列刪掉 [bookUrl] 的任務；寫入成功才把原本的樣子與位置交給「復原」。
  Future<DownloadTaskRemoval?> removeTask(String bookUrl) {
    noteRemoval(bookUrl);
    _keepAfterHold.remove(bookUrl);
    cancelRun(bookUrl);
    return changeTask(bookUrl, () async {
      final index = tasks.indexWhere((t) => t.bookUrl == bookUrl);
      final task = index == -1 ? null : tasks[index];
      final removal = task == null
          ? null
          : DownloadTaskRemoval._(DownloadTask.fromJson(task.toJson()), index);
      try {
        await downloadDao.deleteByUrl(bookUrl);
      } catch (_) {
        // 停下的那一輪不會再跑。保留原來的範圍，讓讀者重試刪除。
        if (task != null && tasks.contains(task) && task.isDownloading) {
          task.status = DownloadTask.statusWaiting;
          update();
        }
        rethrow;
      }
      if (task == null || !tasks.remove(task)) return null;
      update();
      return removal;
    });
  }

  /// 只清掉按下時已完成、寫入時也仍然完成的紀錄。重排的新任務不碰。
  Future<int> clearCompleted() async {
    final completed = {
      for (final task in tasks.where(canClearCompleted)) task.bookUrl: task,
    };
    if (completed.isEmpty) return 0;
    final removed = await downloadDao.deleteCompleted(completed.keys);
    if (removed.isNotEmpty) {
      tasks.removeWhere(
        (task) =>
            removed.contains(task.bookUrl) &&
            completed[task.bookUrl] == task &&
            task.isCompleted,
      );
      update();
    }
    return removed.length;
  }

  /// 「復原」刪掉的任務：放回原本的位置，進度、失敗原因與下載範圍照刪掉前
  /// 的樣子；刪掉時正在下載的改回排隊，重新開一輪（已下載好的章節不重抓）。
  /// 刪掉時那一輪還在收尾就等它收完；這段期間同一本書已經重新排進佇列
  /// （書架自動下載、使用者重新加入）或正在退役時，不放回去。
  Future<void> restoreTask(DownloadTaskRemoval removal) async {
    await _initialization;
    final bookUrl = removal.task.bookUrl;
    if (isTaskRetiring(bookUrl)) return;
    await waitForTaskIdle(bookUrl);
    final restored = await changeTask(bookUrl, () async {
      if (isTaskRetiring(bookUrl) || tasks.any((t) => t.bookUrl == bookUrl)) {
        return false;
      }
      var task = DownloadTask.fromJson(removal.task.toJson());
      if (task.canAdvance) {
        task = task.nextRange();
      }
      if (task.isDownloading) task.status = DownloadTask.statusWaiting;
      await rememberKind(bookUrl);
      final order = [for (final t in tasks) t.bookUrl];
      order.insert(math.min(removal.index, order.length), bookUrl);
      await downloadDao.transaction(() async {
        await downloadDao.upsert(task);
        await downloadDao.saveOrder(order);
      });
      tasks.insert(math.min(removal.index, tasks.length), task);
      for (var i = 0; i < tasks.length; i++) {
        tasks[i].sortOrder = i;
      }
      update();
      return task.isWaiting;
    });
    if (restored) unawaited(startDownloads());
  }

  /// 跑完後要再補一次的書：排進來時這本書的任務正在跑，這一輪要下載的
  /// 章節在開跑時就定了，新章節要等這輪結束再排。值是這段期間有沒有從書源
  /// 抓到新章節，結束後照樣交給重試規則判斷。
  final _keepAfterRun = Expando<bool>();

  /// 換源、移出或書源改網址停著這本書時要排的自動下載：放行後再看一次。書
  /// 已經不在、或換到別的書源時，那時就不用排（[_shelfDownloadNeed]）。值是
  /// 有沒有抓到新章節。
  final Map<String, bool> _keepAfterHold = {};

  /// [removals] 是開始排的時候的 [removalsOf]：之後被讀者從佇列刪掉就不排。
  void _keepLater(String bookUrl, bool hasNewChapters, int removals) {
    if (removalsOf(bookUrl) != removals) return;
    _keepAfterHold[bookUrl] =
        (_keepAfterHold[bookUrl] ?? false) || hasNewChapters;
  }

  @override
  void clearTaskRetiring(String bookUrl) {
    super.clearTaskRetiring(bookUrl);
    if (isTaskRetiring(bookUrl)) return;
    if (_keepAfterHold.remove(bookUrl) case final hasNewChapters?) {
      unawaited(
        keepShelfBookDownloaded(bookUrl, hasNewChapters: hasNewChapters),
      );
    }
  }

  /// 書架上的網路書整本下載好（ADR 0008）：把目錄裡還沒有正文的章節排進
  /// 背景下載。[hasNewChapters] 表示剛從書源抓到新章節，書源此刻是好的，
  /// 失敗過的任務可以馬上再試。
  Future<void> keepShelfBookDownloaded(
    String bookUrl, {
    bool hasNewChapters = false,
  }) async {
    try {
      final removals = removalsOf(bookUrl);
      final revision = await bookDao.revisionOf(bookUrl);
      await _initialization;
      if (isTaskRetiring(bookUrl)) {
        return _keepLater(bookUrl, hasNewChapters, removals);
      }
      final need = await _shelfDownloadNeedInSourceIsolate(bookUrl);
      if (need == null || await bookDao.revisionOf(bookUrl) != revision) {
        return;
      }
      if (isTaskRetiring(bookUrl)) {
        return _keepLater(bookUrl, hasNewChapters, removals);
      }

      final task = tasks.cast<DownloadTask?>().firstWhere(
        (candidate) => candidate?.bookUrl == bookUrl,
        orElse: () => null,
      );
      final decision = decideShelfDownload(
        task: task,
        running: activeTaskUrls.contains(bookUrl),
        hasNewChapters: hasNewChapters,
        now: DateTime.now().millisecondsSinceEpoch,
      );
      switch (decision) {
        case ShelfDownloadDecision.queue:
          // 書架允許重試時先接回失敗的那段，不能把後面選好的範圍整筆換掉。
          if (task != null && task.pendingRanges.isNotEmpty && canRetry(task)) {
            _keepAfterRun[task] = false;
            await retryTask(bookUrl);
            return;
          }
          final queued = await queueShelfDownload(
            bookName: need.bookName,
            totalCount: need.totalCount,
            revision: revision,
            removals: removals,
          );
          if (!queued && isTaskRetiring(bookUrl)) {
            _keepLater(bookUrl, hasNewChapters, removals);
          }
        case ShelfDownloadDecision.afterCurrentRun:
          if (task != null) {
            _keepAfterRun[task] =
                (_keepAfterRun[task] ?? false) || hasNewChapters;
          }
        case ShelfDownloadDecision.leave:
          break;
      }
    } catch (error, stackTrace) {
      AppLog.e(
        '書架自動下載排程失敗 $bookUrl: $error',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  @override
  void queueAfterRun(DownloadTask task) {
    final hasNewChapters = _keepAfterRun[task];
    _keepAfterRun[task] = null;
    if (hasNewChapters == null) return;
    // 完成了就補這輪之後的新章節；失敗了照重試規則，期間抓到新章節就馬上再試。
    unawaited(
      keepShelfBookDownloaded(task.bookUrl, hasNewChapters: hasNewChapters),
    );
  }

  Future<void> retireBook(String bookUrl) async {
    await _initialization;
    markTaskRetiring(bookUrl);
    try {
      for (final task in tasks.where((task) => task.bookUrl == bookUrl)) {
        task.status = DownloadTask.statusPaused;
      }
      update();
      await waitForTaskIdle(bookUrl);
      await downloadDao.deleteByUrl(bookUrl);
      tasks.removeWhere((task) => task.bookUrl == bookUrl);
    } finally {
      clearTaskRetiring(bookUrl);
      update();
    }
  }

  /// 還原備份前呼叫：備份裡有下載任務的 [bookUrls]，正在跑的那一輪先停下、
  /// 等它收尾，整份還原期間也不開新的一輪，舊的那一輪不會事後把還原的狀態
  /// 蓋掉（暫停的照樣暫停，ADR 0008）。在還原的資料庫交易之外等：那一輪
  /// 收尾時可能還要寫資料庫。還原寫完後呼叫回傳的函式，照資料庫換掉記憶體
  /// 裡這幾本的任務；備份時還在下載的照開 App 讀回的規則改回排隊。
  Future<Future<void> Function()> holdForRestore(
    Iterable<String> bookUrls,
  ) async {
    await _initialization;
    final held = bookUrls.toSet();
    for (final bookUrl in held) {
      markTaskRetiring(bookUrl);
    }
    for (final bookUrl in held) {
      await waitForTaskIdle(bookUrl);
    }
    return () async {
      try {
        final stored = {
          for (final task in await downloadDao.getAll())
            if (held.contains(task.bookUrl))
              task.bookUrl: await _resumeSelection(task),
        };
        for (final bookUrl in held) {
          final index = tasks.indexWhere((t) => t.bookUrl == bookUrl);
          final task = stored[bookUrl] ?? (index == -1 ? null : tasks[index]);
          if (task == null) continue;
          if (task.isDownloading) {
            task.status = DownloadTask.statusWaiting;
            await downloadDao.updateProgress(
              bookUrl,
              status: DownloadTask.statusWaiting,
            );
          }
          await rememberKind(bookUrl);
          if (index == -1) {
            tasks.add(task);
          } else {
            tasks[index] = task;
          }
        }
      } finally {
        for (final bookUrl in held) {
          clearTaskRetiring(bookUrl);
        }
        update();
      }
    };
  }

  void moveTask(String bookUrl, int delta) {
    final current = tasks.indexWhere((t) => t.bookUrl == bookUrl);
    if (current < 0) return;
    final next = current + delta;
    if (next < 0 || next >= tasks.length) return;
    final task = tasks.removeAt(current);
    tasks.insert(next, task);
    // 順序寫回資料庫，重開 App 後照使用者排的先後下載。
    for (var i = 0; i < tasks.length; i++) {
      tasks[i].sortOrder = i;
    }
    unawaited(downloadDao.saveOrder([for (final t in tasks) t.bookUrl]));
    update();
  }
}

class _DownloadSourceSwitchLease implements SourceSwitchOperationLease {
  _DownloadSourceSwitchLease({
    required this.owner,
    required this.bookUrl,
    required this.release,
  });

  final DownloadService owner;
  final String bookUrl;
  final void Function() release;
  bool _finalized = false;

  @override
  Future<void> retireInTransaction(AppDatabase db) {
    return DownloadDao(db).deleteByUrl(bookUrl);
  }

  @override
  void committed() {
    if (_finalized) return;
    _finalized = true;
    owner._commitSourceSwitchRetirement(bookUrl);
  }

  @override
  void rolledBack() {
    if (_finalized) return;
    _finalized = true;
    release();
  }
}

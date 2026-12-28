import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:night_reader/core/background_work/work_phase.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/background_work/background_work.dart';
import 'package:night_reader/core/background_work/reading_fetches.dart';
import 'package:night_reader/features/source_manager/ai_repair/repair_runs.dart';
import 'package:path_provider/path_provider.dart';

import 'search_model.dart';
import 'search_page.dart';
import 'search_results_file.dart';
import 'search_run.dart';

/// 放到背景的搜尋放在哪：哪一件、背景工作的位置、結果檔的資料夾、閱讀時的
/// 抓章（ADR 0070）。一次只有一件；測試換成自己的一份。
class BackgroundSearches {
  BackgroundSearches({
    RepairRuns? runs,
    BackgroundWork? work,
    Future<Directory> Function()? directory,
    ReadingFetches? readingFetches,
    this.loader,
  }) : runs = runs ?? RepairRuns(newEndsPaused: true),
       work = work ?? BackgroundWork.instance,
       readingFetches = readingFetches ?? ReadingFetches.instance,
       _directory = directory ?? _defaultDirectory;

  static BackgroundSearches instance = BackgroundSearches();

  /// 暫停中的那件不擋新的一件：再把一次搜尋放到背景時它就結束（同修書源）。
  final RepairRuns runs;
  final BackgroundWork work;
  final ReadingFetches readingFetches;
  final Future<Directory> Function() _directory;

  /// 向書源搜尋的那一步（測試從記憶體回傳）。
  final SearchBookLoader? loader;

  static Future<Directory> _defaultDirectory() async => Directory(
    '${(await getApplicationSupportDirectory()).path}/paused_work/search',
  );

  BackgroundSearchRun? get current => runs.current as BackgroundSearchRun?;

  /// 沒帶關鍵字打開的搜尋頁接回的那一件：正在跑、暫停中，或做完還沒看過。
  BackgroundSearchRun? get resumable {
    final run = current;
    return run != null && !run.isDone && !run.abandoned ? run : null;
  }

  /// 開 App 時讀回上次那一件做完時完成：開 App 後馬上打開的搜尋頁等它，讀回
  /// 了再接回（[restore]）。
  Future<void> get restored => _restored.future;
  final Completer<void> _restored = Completer<void>();

  /// 啟動時還沒讀回就放了新的一件：即使新結果已看過、關掉，也不接回舊的。
  String? _startedFile;

  /// 「放到背景」能不能按：沒有別的背景工作在跑、沒有一件做完還沒看過。
  bool get canMoveToBackground => runs.canStartNew && !work.isBusy;

  /// 把 [search] 放到背景；不能放時是 null。要在 App 看得到時呼叫（使用者
  /// 剛按下去）：Android 不讓背景的 App 開前景服務。
  BackgroundSearchRun? moveToBackground(SearchRun search) {
    if (!canMoveToBackground) return null;
    final previous = current;
    final name = '${DateTime.now().microsecondsSinceEpoch}.jsonl';
    final run = BackgroundSearchRun(
      search,
      file: SearchResultsFile(
        () async => File('${(await _directory()).path}/$name'),
      ),
      work: work,
    );
    if (!runs.adopt(run)) {
      run.dispose();
      return null;
    }
    _startedFile = name;
    // 另一頁也可能還在替暫停的那次重試儲存，換掉它就不再寫回。
    if (previous != null && previous.isPaused) previous.abandon();
    return run;
  }

  /// 開 App 時讀回上次的那一件（被系統收掉、從最近使用滑掉都算暫停，做完
  /// 還沒看過的照舊留著）。結果檔在背景 isolate 讀與解析，壞掉的尾巴截掉；
  /// 合併成卡等搜尋頁打開、進場播完才做（ADR 0018）。最新的讀不出來時用
  /// 前一份。清掉已經被取代的搜尋與暫存檔，暫時無法開啟的保留。
  Future<void> restore() async {
    try {
      await _restore();
    } catch (error) {
      AppLog.w('BackgroundSearches: 讀不回上次的搜尋（${error.runtimeType}）');
    } finally {
      if (!_restored.isCompleted) _restored.complete();
    }
  }

  Future<void> _restore() async {
    if (current != null) return;
    final dir = await _directory();
    if (!await dir.exists()) return;
    final files = <File>[];
    final owned = RegExp(r'^\d+\.jsonl(?:\.tmp)?$');
    await for (final entry in dir.list(followLinks: false)) {
      if (entry is File && owned.hasMatch(entry.uri.pathSegments.last)) {
        files.add(entry);
      }
    }
    files.sort((a, b) => b.path.compareTo(a.path));
    RestoredSearch? restored;
    File? kept;
    final unreadable = <File>{};
    for (final file in files) {
      if (_startedFile != null) break;
      if (runs.current != null) return;
      if (file.path.endsWith('.tmp')) continue;
      try {
        restored = await SearchResultsFile.read(file);
      } on FileSystemException catch (error) {
        // 暫時打不開不代表內容壞了，先用前一份，不把它當壞檔刪掉。
        unreadable.add(file);
        AppLog.w('BackgroundSearches: 開不了結果檔（${error.runtimeType}）');
        continue;
      }
      if (restored != null) {
        kept = file;
        break;
      }
    }
    for (final file in files) {
      if (identical(file, kept) || unreadable.contains(file)) continue;
      if (_startedFile case final active?) {
        final name = file.uri.pathSegments.last;
        if (name == active || name == '$active.tmp') continue;
      } else if (current != null) {
        return;
      }
      await file.delete().catchError((Object _) => file);
    }
    if (restored == null || kept == null) return;
    final read = restored;
    final file = kept;
    // 清理其餘檔案時也可能開始了新搜尋。最後再決定這一份要接回或清掉。
    if (_startedFile != null) {
      if (file.uri.pathSegments.last != _startedFile) {
        await file.delete().catchError((Object _) => file);
      }
      return;
    }
    if (current != null) return;
    final finished =
        read.ended ||
        (read.sourceUrls.isNotEmpty &&
            read.sourceUrls.every(
              (url) =>
                  read.searched.containsKey(url) ||
                  read.failed.containsKey(url),
            ));
    final run = BackgroundSearchRun.restored(
      SearchRun.restored(
        loader: loader,
        readingFetches: readingFetches,
        key: read.key,
        conditions: read.conditions,
        sourceUrls: read.sourceUrls,
        searched: read.searched,
        failed: read.failed,
      ),
      file: SearchResultsFile(() async => file, failed: read.needsRepair),
      finished: finished,
      work: work,
    );
    if (!runs.adopt(run)) {
      run
        ..disposeWork()
        ..dispose();
    }
  }
}

/// 一件放到背景的搜尋（ADR 0070，ADR 0058 的第五件背景工作）：搜尋頁關了照跑，
/// 通知欄標題「搜尋書籍 · 關鍵字」、內文同搜尋頁的進度那一列。暫停是不再送
/// 新的書源、正在搜的取消，按繼續只搜沒搜完的；結束是結果留著、不再續搜。
class BackgroundSearchRun extends RepairRun implements SearchRecorder {
  BackgroundSearchRun(this.search, {required this._file, super.work}) {
    _adopt();
  }

  /// 開 App 時讀回的那一件：暫停中，或做完還沒看過。
  BackgroundSearchRun.restored(
    this.search, {
    required this._file,
    required super.finished,
    super.work,
  }) : super(paused: !finished) {
    _adopt();
  }

  final SearchRun search;
  final SearchResultsFile _file;

  /// 暫停後仍能在這次開啟中繼續；能否在重開後接回，要看結果檔是否存好。
  bool get saveFailed => _file.failed && !_abandoned && !_disposed;
  bool _retryingSave = false;
  bool get canRetrySave =>
      saveFailed &&
      !_retryingSave &&
      !isSettling &&
      (!isRunning || (_searchPhase == WorkPhase.running && search.isSearching));

  Future<void> retrySave() async {
    if (!canRetrySave) return;
    _retryingSave = true;
    notifyListeners();
    try {
      await _file.save(search, ended: isFinished);
    } finally {
      _retryingSave = false;
      if (!_disposed) notifyListeners();
    }
  }

  /// 搜尋走到哪：做著、正在暫停、正在結束（結束蓋過暫停：正在暫停時按結束，
  /// 就是結束）。搜尋本身不知道暫停，由這裡記。
  WorkPhase _searchPhase = WorkPhase.running;
  bool _disposed = false;

  /// 按了繼續、讀回好了、下一次 [run] 要接著搜的：`remaining` 是要搜的書源，
  /// `null` 是照條件重新搜（還沒選好書源就暫停的）。不是接著搜時是 null。
  ({List<BookSource>? remaining})? _resume;

  /// 接回它的搜尋頁開始了別的搜尋：結束、做完、頁面都關了就收掉，不再接回。
  bool get abandoned => _abandoned;
  bool _abandoned = false;

  /// 已經放掉了：還開著的搜尋頁照舊顯示，但不再對它做任何事。
  bool get isDisposed => _disposed;

  void _adopt() {
    _file.onFailureChanged = notifyListeners;
    search
      ..background = true
      ..recorder = this
      ..addListener(changed)
      ..progressUpdates.addListener(changed);
  }

  @override
  bool get isDone =>
      super.isDone || (_abandoned && isFinished && openPages == 0);

  @override
  bool get canPause => true;

  @override
  WorkPhase get workPhase => _searchPhase;

  @override
  BackgroundWorkStatus get runningStatus {
    final progress = search.total > 0 ? search.completed / search.total : 0.0;
    return BackgroundWorkStatus(
      title: '搜尋書籍 · ${search.key}',
      text: searchProgressText(
        completed: search.completed,
        total: search.total,
        waiting: search.waitingSources,
      ),
      progress: progress,
      pausable: true,
    );
  }

  @override
  Future<WorkPhase> run() async {
    _searchPhase = WorkPhase.running;
    if (_resume case (:final remaining)) {
      _resume = null;
      if (saveFailed && !_retryingSave) unawaited(_file.save(search));
      await search.continueWith(remaining);
    } else {
      // 還沒選好書源也要記條件：這時暫停，重開後能從選書源接著做。
      unawaited(_file.save(search));
      await search.running;
    }
    await _file.flush();
    if (_searchPhase == WorkPhase.pausing) {
      // 寫入曾失敗時再試一次。仍失敗就保留記憶體裡的結果，讓讀者重試儲存。
      if (saveFailed) await _file.save(search);
      if (_searchPhase == WorkPhase.pausing) {
        search.markPaused();
        return WorkPhase.paused;
      }
    }
    await _finishResults();
    return WorkPhase.finished;
  }

  Future<void> _finishResults() =>
      saveFailed ? _file.save(search, ended: true) : _file.finish();

  @override
  void sourcesChosen() {
    if (isRunning) unawaited(_file.save(search));
  }

  @override
  void sourceDone(
    String url,
    List<SearchBook>? books,
    SearchFailureNote? failure,
  ) {
    unawaited(_file.append(url, books, failure));
  }

  @override
  void stop() {
    _searchPhase = WorkPhase.ending;
    search.stop();
  }

  @override
  void pause() {
    // 搜尋本身已經搜完、只剩寫結果檔：沒有東西可暫停，照做完收尾。
    if (_searchPhase != WorkPhase.running || !search.isSearching) return;
    _searchPhase = WorkPhase.pausing;
    search.halt();
    // 搜尋本身停下時不通知（結果與進度都沒變）：頁面靠這裡換成「正在暫停…」。
    notifyListeners();
  }

  /// 讀取可接著搜的書源時也能按結束。先收掉結果檔，但要等「繼續」回來、
  /// 確認不用再送書源，才能放掉這件工作和它的監聽者。
  Future<void>? _resuming;

  @override
  Future<void> resume() async {
    if (!canResume) return;
    try {
      _resuming = super.resume();
      await _resuming;
    } finally {
      _resuming = null;
    }
  }

  @override
  Future<void> endPaused() async {
    await _finishResults();
    await _resuming;
  }

  @override
  Future<bool> prepareResume() async {
    await search.mergeRestored();
    if (search.sourceUrls.isEmpty) {
      _resume = (remaining: null);
    } else {
      final done = {...search.searched.keys, ...search.failedNotes.keys};
      final enabled = {
        for (final source in await getIt<BookSourceDao>().getEnabled())
          if (source.isSearchEnabledByRuntime) source.bookSourceUrl: source,
      };
      _resume = (
        remaining: [
          for (final url in search.sourceUrls)
            if (!done.contains(url)) ?enabled[url],
        ],
      );
    }
    return true;
  }

  @override
  void discardResume() => _resume = null;

  /// 接回它的搜尋頁開始了別的搜尋：正在跑或暫停中的結束，結果不留。
  void abandon() {
    if (_abandoned || _disposed) return;
    _abandoned = true;
    unawaited(_file.delete());
    if (isFinished) {
      scheduleMicrotask(() {
        if (!_disposed) notifyListeners();
      });
    } else {
      unawaited(end());
    }
  }

  @override
  Widget page() => const SearchPage();

  @override
  void disposeWork() {
    search
      ..removeListener(changed)
      ..progressUpdates.removeListener(changed)
      ..recorder = null;
    // 還開著、接回它的搜尋頁照舊讀這一份：等下一個微任務、頁面都換掉監聽
    // 之後再放。
    scheduleMicrotask(search.dispose);
    unawaited(_file.delete());
  }

  @override
  void dispose() {
    _disposed = true;
    _file.onFailureChanged = null;
    super.dispose();
  }
}

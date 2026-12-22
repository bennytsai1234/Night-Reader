import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:night_reader/core/background_work/work_phase.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/diagnostics/crash_trail.dart';
import 'package:night_reader/core/source_check/source_check_diagnostics.dart';
import 'package:night_reader/core/source_check/source_check_isolate.dart';
import 'package:night_reader/core/engine/js/js_engine.dart';
import 'package:night_reader/core/engine/js/js_extensions_base.dart';
import 'package:night_reader/core/constant/source_wait.dart';

class SourceCheckEntry {
  final String sourceUrl;
  final String sourceName;
  final String stage;
  final String message;
  final SourceRuntimeHealth health;

  const SourceCheckEntry({
    required this.sourceUrl,
    required this.sourceName,
    required this.stage,
    required this.message,
    required this.health,
  });

  bool get isHealthy => health.category == SourceHealthCategory.healthy;
  bool get cleanupCandidate => health.cleanupCandidate;

  /// 存進暫停的校驗（背景工作接著做，ADR 0058）。
  Map<String, Object?> toJson() => {
    'sourceUrl': sourceUrl,
    'sourceName': sourceName,
    'stage': stage,
    'message': message,
    'category': health.category.name,
    'label': health.label,
    'description': health.description,
    'allowsSearch': health.allowsSearch,
    'allowsReading': health.allowsReading,
    'cleanupCandidate': health.cleanupCandidate,
    'quarantined': health.quarantined,
  };

  /// 讀回 [toJson] 存的；格式不對是 null。
  static SourceCheckEntry? fromJson(Object? json) {
    if (json case {
      'sourceUrl': final String sourceUrl,
      'sourceName': final String sourceName,
      'stage': final String stage,
      'message': final String message,
      'category': final String category,
      'label': final String label,
      'description': final String description,
      'allowsSearch': final bool allowsSearch,
      'allowsReading': final bool allowsReading,
      'cleanupCandidate': final bool cleanupCandidate,
      'quarantined': final bool quarantined,
    }) {
      return SourceCheckEntry(
        sourceUrl: sourceUrl,
        sourceName: sourceName,
        stage: stage,
        message: message,
        health: SourceRuntimeHealth(
          category: SourceHealthCategory.values.firstWhere(
            (value) => value.name == category,
            orElse: () => SourceHealthCategory.upstreamUnstable,
          ),
          label: label,
          description: description,
          allowsSearch: allowsSearch,
          allowsReading: allowsReading,
          cleanupCandidate: cleanupCandidate,
          quarantined: quarantined,
        ),
      );
    }
    return null;
  }
}

/// 一個書源校驗完了（沒被停下打斷）：[entry] 是結果，書源不在了是 null。
typedef SourceCheckFinished = void Function(
  String sourceUrl,
  SourceCheckEntry? entry,
);

/// 一個書源這次校驗的完整結果；逾時是 null（[CheckSourceService.check]）。
typedef SourceCheckResultListener = void Function(
  String sourceUrl,
  SourceCheckIsolateResult? result,
);

/// 開一個書源的校驗（[spawnSourceCheck]）。
typedef SourceCheckSpawner = Future<SourceCheckIsolateHandle> Function(
  BookSource source,
  IsolateCheckConfig config,
  Duration timeout,
);

class SourceCheckReport {
  final List<SourceCheckEntry> entries;

  const SourceCheckReport(this.entries, {this.plannedCount});

  /// 中途停止時這次本來要校驗幾個書源；跑完是 null。
  final int? plannedCount;

  /// 這次是按暫停或結束中途停下的：[entries] 只有停下前校驗完的那些。
  bool get stopped => plannedCount != null;

  static const empty = SourceCheckReport(<SourceCheckEntry>[]);

  int get total => entries.length;
  int get healthyCount => entries.where((entry) => entry.isHealthy).length;
  int get affectedCount => total - healthyCount;
  int get cleanupCandidateCount =>
      entries.where((entry) => entry.cleanupCandidate).length;
  int get quarantinedCount =>
      entries.where((entry) => entry.health.quarantined).length;

  List<SourceCheckEntry> get affectedEntries =>
      entries.where((entry) => !entry.isHealthy).toList();

  List<SourceCheckEntry> get cleanupCandidates =>
      entries.where((entry) => entry.cleanupCandidate).toList();

  List<String> get cleanupCandidateUrls =>
      cleanupCandidates.map((entry) => entry.sourceUrl).toList();

  bool get hasEntries => entries.isNotEmpty;

  /// 有這次校驗的結果可看：校驗了至少一個，或一個都還沒校驗完就停止（摘要
  /// 寫「已停止，校驗了 0/N 個」）。
  bool get isPresent => hasEntries || stopped;

  String get summary =>
      '${stopped ? '已結束，校驗了 $total/$plannedCount 個：' : ''}'
      '可用 $healthyCount / 異常 $affectedCount / 建議清理 $cleanupCandidateCount';
}

class SourceCheckLogEntry {
  final DateTime time;
  final String message;

  const SourceCheckLogEntry({required this.time, required this.message});

  String get formattedTime =>
      '[${_twoDigits(time.hour)}:${_twoDigits(time.minute)}:${_twoDigits(time.second)}.${_threeDigits(time.millisecond)}]';
}

class SourceCheckProgress {
  final String sourceName;
  final String message;
  final bool isFinal;
  final bool hasIssue;

  /// 記下這筆進度時書源的分組與註解：校驗寫進資料庫的就是這兩個。書源之後
  /// 被別處改寫（AI 修好存檔、清除校驗標記），資料庫和它對不上，這筆進度
  /// 就不再代表書源現在的樣子（[CheckSourceService.forgetOutdatedProgress]）。
  final String? group;
  final String? comment;

  const SourceCheckProgress({
    required this.sourceName,
    required this.message,
    required this.isFinal,
    required this.hasIssue,
    this.group,
    this.comment,
  });

  bool describes(BookSource source) =>
      (source.bookSourceGroup ?? '') == (group ?? '') &&
      (source.bookSourceComment ?? '') == (comment ?? '');
}

class SourceCheckConfig {
  final String keyword;
  final int timeoutSeconds;
  final bool checkSearch;
  final bool checkDiscovery;
  final bool checkInfo;
  final bool checkCategory;
  final bool checkContent;

  const SourceCheckConfig({
    required this.keyword,
    required this.timeoutSeconds,
    required this.checkSearch,
    required this.checkDiscovery,
    required this.checkInfo,
    required this.checkCategory,
    required this.checkContent,
  });

  static const SourceCheckConfig defaults = SourceCheckConfig(
    keyword: '我的',
    timeoutSeconds: sourceWaitSeconds,
    checkSearch: true,
    checkDiscovery: true,
    checkInfo: true,
    checkCategory: true,
    checkContent: true,
  );

  factory SourceCheckConfig.fromPreferences(SharedPreferences prefs) {
    return SourceCheckConfig(
      keyword:
          prefs.getString(PreferKey.checkSourceKeyword) ?? defaults.keyword,
      timeoutSeconds:
          prefs.getInt(PreferKey.checkSourceTimeout) ?? defaults.timeoutSeconds,
      checkSearch:
          prefs.getBool(PreferKey.checkSourceSearch) ?? defaults.checkSearch,
      checkDiscovery:
          prefs.getBool(PreferKey.checkSourceDiscovery) ??
          defaults.checkDiscovery,
      checkInfo: prefs.getBool(PreferKey.checkSourceInfo) ?? defaults.checkInfo,
      checkCategory:
          prefs.getBool(PreferKey.checkSourceCategory) ??
          defaults.checkCategory,
      checkContent:
          prefs.getBool(PreferKey.checkSourceContent) ?? defaults.checkContent,
    ).normalized();
  }

  SourceCheckConfig copyWith({
    String? keyword,
    int? timeoutSeconds,
    bool? checkSearch,
    bool? checkDiscovery,
    bool? checkInfo,
    bool? checkCategory,
    bool? checkContent,
  }) {
    return SourceCheckConfig(
      keyword: keyword ?? this.keyword,
      timeoutSeconds: timeoutSeconds ?? this.timeoutSeconds,
      checkSearch: checkSearch ?? this.checkSearch,
      checkDiscovery: checkDiscovery ?? this.checkDiscovery,
      checkInfo: checkInfo ?? this.checkInfo,
      checkCategory: checkCategory ?? this.checkCategory,
      checkContent: checkContent ?? this.checkContent,
    );
  }

  SourceCheckConfig normalized() {
    var normalizedSearch = checkSearch;
    var normalizedDiscovery = checkDiscovery;
    if (!normalizedSearch && !normalizedDiscovery) {
      normalizedSearch = true;
    }

    var normalizedInfo = checkInfo;
    var normalizedCategory = checkCategory;
    var normalizedContent = checkContent;
    if (!normalizedInfo) {
      normalizedCategory = false;
      normalizedContent = false;
    } else if (!normalizedCategory) {
      normalizedContent = false;
    }

    final trimmedKeyword = keyword.trim().isEmpty
        ? defaults.keyword
        : keyword.trim();
    final normalizedTimeout = timeoutSeconds < 1 ? 1 : timeoutSeconds;
    return SourceCheckConfig(
      keyword: trimmedKeyword,
      timeoutSeconds: normalizedTimeout,
      checkSearch: normalizedSearch,
      checkDiscovery: normalizedDiscovery,
      checkInfo: normalizedInfo,
      checkCategory: normalizedCategory,
      checkContent: normalizedContent,
    );
  }

  Duration get timeoutDuration => Duration(seconds: timeoutSeconds);

  /// 送進校驗 worker 的那一份（[spawnSourceCheck]）。
  IsolateCheckConfig get forIsolate => IsolateCheckConfig(
    keyword: keyword,
    timeoutSeconds: timeoutSeconds,
    checkSearch: checkSearch,
    checkDiscovery: checkDiscovery,
    checkInfo: checkInfo,
    checkCategory: checkCategory,
    checkContent: checkContent,
  );

  /// 一個書源整個校驗的時限：每一段各自照 [timeoutDuration]，整份是時限乘
  /// 上要跑的段數；時限調高時總時限跟著變長。正文抽查的中段、後段算多一
  /// 段。
  Duration get sourceTimeoutDuration {
    final activeFlows = (checkSearch ? 1 : 0) + (checkDiscovery ? 1 : 0);
    final stageBudget =
        activeFlows +
        (checkInfo ? activeFlows : 0) +
        (checkCategory ? activeFlows : 0) +
        (checkContent ? activeFlows * 2 : 0);
    final multiplier = math.max(2, math.min(stageBudget, 6));
    return Duration(seconds: timeoutSeconds * multiplier);
  }

  String get summary {
    final parts = <String>[
      if (checkSearch) '搜尋',
      if (checkDiscovery) '發現',
      if (checkInfo) '詳情',
      if (checkCategory) '目錄',
      if (checkContent) '正文',
    ];
    return '超時 ${timeoutSeconds}s · ${parts.join('/')}';
  }
}

class _SourceCheckTask {
  final int index;
  final String sourceUrl;

  const _SourceCheckTask({required this.index, required this.sourceUrl});
}

class _SourceCheckTaskQueue {
  final List<String> _sourceUrls;
  int _nextIndex = 0;

  _SourceCheckTaskQueue(this._sourceUrls);

  _SourceCheckTask? takeNext() {
    final index = _nextIndex;
    if (index >= _sourceUrls.length) return null;
    _nextIndex = index + 1;
    return _SourceCheckTask(index: index, sourceUrl: _sourceUrls[index]);
  }
}

class _SourceCheckExecutionPool {
  final int workerCount;
  final Future<SourceCheckEntry?> Function(String sourceUrl) checkSource;
  final Future<SourceCheckEntry?> Function(String sourceUrl, Object error)
  recordFailure;
  final bool Function() shouldContinue;

  /// 一個書源校驗完（停下時被打斷的不算，接著做時重校）。
  final SourceCheckFinished onFinished;

  _SourceCheckExecutionPool({
    required this.workerCount,
    required this.checkSource,
    required this.recordFailure,
    required this.shouldContinue,
    required this.onFinished,
  });

  Future<List<SourceCheckEntry?>> run(List<String> sourceUrls) async {
    final queue = _SourceCheckTaskQueue(sourceUrls);
    final results = List<SourceCheckEntry?>.filled(sourceUrls.length, null);
    final effectiveWorkerCount = math.min(
      workerCount,
      math.max(1, sourceUrls.length),
    );

    Future<void> worker() async {
      while (shouldContinue()) {
        final task = queue.takeNext();
        if (task == null) break;
        try {
          results[task.index] = await checkSource(task.sourceUrl);
        } catch (error, stack) {
          AppLog.e(
            '書源校驗任務失敗: ${task.sourceUrl}',
            error: error,
            stackTrace: stack,
          );
          results[task.index] = await recordFailure(task.sourceUrl, error);
        } finally {
          // 停下的那一刻剛好有結果的也算校驗完；沒有結果的是被打斷了。
          if (shouldContinue() || results[task.index] != null) {
            onFinished(task.sourceUrl, results[task.index]);
          }
        }
      }
    }

    await Future.wait(List.generate(effectiveWorkerCount, (_) => worker()));
    return results;
  }
}

/// 一輪校驗走到哪：互斥，按停止到結果寫完之間是 [stopping]。
enum _CheckPhase {
  /// 沒有在校驗：可以開始新的一輪。
  idle,

  /// 校驗中：照常派發書源。
  checking,

  /// 全部校驗完，剩下的結果正在寫進資料庫。
  writing,

  /// 按了停止（或服務放掉了）：不再派發，等跑著的書源停下、結果寫進資料庫。
  stopping,
}

/// CheckSourceService - 書源校驗服務
/// 參考 legado CheckSourceService，以 group/comment 持久化校驗結果，
/// 讓來源管理、搜尋池與執行期策略共用同一套狀態。
/// 整個 App 共用一份（DI 單例）：離開書源管理頁校驗照跑，回來接著看進度。
class CheckSourceService extends ChangeNotifier {
  static const int _sourceCheckConcurrency = 8;
  static const int _statusWriteBatchSize = 16;
  static const Duration _notifyThrottleInterval = Duration(milliseconds: 350);
  final BookSourceDao _sourceDao;

  /// 一輪校驗開始到結果全寫進資料庫為止不是 [_CheckPhase.idle]：按停止時
  /// 先變成 [_CheckPhase.stopping]，這一輪還要等跑著的書源停下、把結果寫進去
  /// 才算完。
  _CheckPhase _phase = _CheckPhase.idle;
  int _finishedRunCount = 0;
  int _totalCount = 0;
  int _currentCount = 0;
  String _statusMsg = '';
  SourceCheckReport _lastReport = SourceCheckReport.empty;
  SourceCheckConfig _config = SourceCheckConfig.defaults;
  final List<SourceCheckLogEntry> _logs = <SourceCheckLogEntry>[];
  final Map<String, SourceCheckProgress> _sourceProgress =
      <String, SourceCheckProgress>{};
  final Set<String> _timedOutSourceUrls = <String>{};
  final Map<String, SourceCheckIsolateHandle> _activeTasks =
      <String, SourceCheckIsolateHandle>{};

  /// 等著寫進資料庫的校驗結果：校驗後的書源，與校驗有沒有改寫類型
  /// （[withCheckMarks]）。
  final Map<String, ({BookSource checked, bool typeChanged})>
  _pendingStatusWrites = {};

  /// 結果還沒寫進資料庫的書源：排著的（[_pendingStatusWrites]）加上正在寫的。
  final Set<String> _unwrittenUrls = {};

  /// 校驗完、還沒回報 [SourceCheckFinished] 的書源：等它的結果寫進資料庫。
  /// 先回報的話，進度存了「校驗完」、結果還沒寫就被系統收掉，接著做時不會
  /// 重校，那次的結果就不見了。
  final Map<String, SourceCheckEntry?> _unreported = {};
  SourceCheckFinished? _onFinished;
  Timer? _notifyTimer;
  bool _isDisposed = false;

  CheckSourceService({
    BookSourceDao? sourceDao,
    SourceCheckDiagnostics? diagnostics,
    this._spawn = spawnSourceCheck,
  }) : _sourceDao = sourceDao ?? getIt<BookSourceDao>(),
       diagnostics = diagnostics ?? SourceCheckDiagnostics();

  /// 開一個書源的校驗；測試換成直接給結果的。
  final SourceCheckSpawner _spawn;

  /// 最近一次校驗的診斷（「校驗詳情」的「複製診斷」）。
  final SourceCheckDiagnostics diagnostics;

  bool get isChecking => _phase == _CheckPhase.checking;

  /// 這一輪走到哪：結果寫完之前都算做著，按了停止是正在結束；沒有在校驗是
  /// null。暫停只有背景工作知道（`SourceCheckJob`）。
  WorkPhase? get workPhase => switch (_phase) {
    _CheckPhase.idle => null,
    _CheckPhase.checking || _CheckPhase.writing => WorkPhase.running,
    _CheckPhase.stopping => WorkPhase.ending,
  };

  /// 已結束（含取消）的校驗次數；結果全部寫進資料庫後才加一，
  /// 書源清單看到它變了就重新讀取。
  int get finishedRunCount => _finishedRunCount;
  int get totalCount => _totalCount;
  int get currentCount => _currentCount;
  String get statusMsg => _statusMsg;
  SourceCheckReport get lastReport => _lastReport;
  bool get hasLastReport => _lastReport.isPresent;
  SourceCheckConfig get config => _config;
  UnmodifiableListView<SourceCheckLogEntry> get logs =>
      UnmodifiableListView<SourceCheckLogEntry>(_logs);
  UnmodifiableMapView<String, SourceCheckProgress> get sourceProgress =>
      UnmodifiableMapView<String, SourceCheckProgress>(_sourceProgress);

  SourceCheckProgress? progressOf(String sourceUrl) =>
      _sourceProgress[sourceUrl];

  /// 書源清單照資料庫重讀了（[sources] 是全部書源），丟掉不再代表書源現況
  /// 的進度，那些列改照資料庫顯示：校驗之後被別處改寫或刪掉的書源（和
  /// 「沒有異常」篩選一致），和校驗停下時還沒做完、停在「等待校驗」的。
  /// 這一輪還沒做完（停下中也算）不丟：結果分批寫進資料庫，按了停止
  /// 也要等跑著的書源停下、寫完才算數，清單要等做完才重讀。
  void forgetOutdatedProgress(Iterable<BookSource> sources) {
    if (_phase != _CheckPhase.idle || _sourceProgress.isEmpty) return;
    final byUrl = {for (final source in sources) source.bookSourceUrl: source};
    _sourceProgress.removeWhere((url, progress) {
      final source = byUrl[url];
      return !progress.isFinal || source == null || !progress.describes(source);
    });
  }

  Future<void> loadConfig() async {
    final prefs = await _safeGetPreferences();
    if (prefs == null) return;
    _config = SourceCheckConfig.fromPreferences(prefs);
    _notifyIfAlive();
  }

  Future<void> updateConfig(SourceCheckConfig next) async {
    final normalized = next.normalized();
    _config = normalized;
    final prefs = await _safeGetPreferences();
    if (prefs != null) {
      await prefs.setString(PreferKey.checkSourceKeyword, normalized.keyword);
      await prefs.setInt(
        PreferKey.checkSourceTimeout,
        normalized.timeoutSeconds,
      );
      await prefs.setBool(PreferKey.checkSourceSearch, normalized.checkSearch);
      await prefs.setBool(
        PreferKey.checkSourceDiscovery,
        normalized.checkDiscovery,
      );
      await prefs.setBool(PreferKey.checkSourceInfo, normalized.checkInfo);
      await prefs.setBool(
        PreferKey.checkSourceCategory,
        normalized.checkCategory,
      );
      await prefs.setBool(
        PreferKey.checkSourceContent,
        normalized.checkContent,
      );
      await prefs.setString(PreferKey.checkSource, normalized.summary);
    }
    _notifyIfAlive();
  }

  /// 校驗 [urls]。[onResult] 收到每個書源這次校驗的完整結果（含診斷），
  /// 逾時是 null：整批修復交給 AI 那段沿用，不再校驗一次。
  ///
  /// 暫停後接著做（ADR 0058）：[earlier] 是暫停前校驗完的結果，進度從它的
  /// 個數接著數、報告接在它後面；[onFinished] 收到每個校驗完、而且結果已經
  /// 寫進資料庫的書源，背景工作照它存進度。
  Future<SourceCheckReport> check(
    List<String> urls, {
    SourceCheckResultListener? onResult,
    int doneBefore = 0,
    List<SourceCheckEntry> earlier = const [],
    SourceCheckFinished? onFinished,
  }) async {
    // 上一輪按了停止、還在寫結果時也不開始：開始了，上一輪收尾時會蓋掉這一輪。
    if (_phase != _CheckPhase.idle) return _lastReport;

    return _checkAll(urls, onResult, doneBefore, earlier, onFinished);
  }

  /// 暫停中的校驗按了結束（App 重開過，記憶體裡沒有那次的報告）：照存的
  /// 結果寫成上次校驗摘要。
  void showStoppedReport(List<SourceCheckEntry> entries, int plannedCount) {
    if (_phase != _CheckPhase.idle) return;
    _lastReport = SourceCheckReport(entries, plannedCount: plannedCount);
    _statusMsg = _lastReport.summary;
    _notifyIfAlive();
  }

  Future<SourceCheckReport> _checkAll(
    List<String> urls,
    SourceCheckResultListener? onResult,
    int doneBefore,
    List<SourceCheckEntry> earlier,
    SourceCheckFinished? onFinished,
  ) async {
    final normalizedUrls = LinkedHashSet<String>.from(
      urls.map((url) => url.trim()).where((url) => url.isNotEmpty),
    ).toList(growable: false);
    final config = _config.normalized();
    _phase = _CheckPhase.checking;
    CrashTrail.action('開始校驗書源（${normalizedUrls.length} 個）');
    _totalCount = doneBefore + normalizedUrls.length;
    _currentCount = doneBefore;
    _statusMsg = '準備校驗';
    _lastReport = SourceCheckReport.empty;
    _logs.clear();
    _sourceProgress.clear();
    _timedOutSourceUrls.clear();
    _activeTasks.clear();
    _pendingStatusWrites.clear();
    _unwrittenUrls.clear();
    _unreported.clear();
    _onFinished = onFinished;
    // 清除上次校驗殘留的 JS 靜態快取，避免大量 jsLib / TTF 字型佔用記憶體。
    JsEngine.clearCaches();
    JsExtensionsBase.clearCaches();
    unawaited(diagnostics.begin());

    _appendLog('開始校驗，共 $_totalCount 個書源 (${config.summary})');
    _notifyIfAlive();

    List<SourceCheckEntry?> results;
    try {
      results = await _SourceCheckExecutionPool(
        workerCount: _sourceCheckConcurrency,
        checkSource: (url) =>
            _checkSingleSourceWithBudget(url, config, onResult),
        recordFailure: _recordUnexpectedSourceFailure,
        shouldContinue: () => isChecking,
        onFinished: (url, entry) {
          _currentCount++;
          _notifyIfAlive();
          _unreported[url] = entry;
          _reportFinished();
        },
      ).run(normalizedUrls);
    } catch (_) {
      // 夜讀自己的校驗流程出錯（記錄錯誤時又讀不到書源）：這一輪沒有結果，
      // 已經排的寫照寫，回到閒著，不然下一輪永遠開不了。
      _phase = _CheckPhase.stopping;
      _activeTasks.clear();
      try {
        await _flushPendingStatusWrites();
      } finally {
        _phase = _CheckPhase.idle;
        _notifyIfAlive(immediate: true);
      }
      rethrow;
    } finally {
      // 校驗結束（無論正常、取消或例外）都清除 JS 靜態快取。
      // _resolvedJsLibCache 的 key 本身就是完整 jsLib 字串，
      // ttfCache 存放字型二進位；兩者在大量書源後會顯著佔用記憶體。
      JsEngine.clearCaches();
      JsExtensionsBase.clearCaches();
    }

    final stopped = !isChecking;
    if (stopped) {
      _appendLog('校驗停下了，校驗了 $_currentCount / $_totalCount 個，結果照留');
    }

    _phase = stopped ? _CheckPhase.stopping : _CheckPhase.writing;
    _activeTasks.clear();
    try {
      await _flushPendingStatusWrites();
    } finally {
      _phase = _CheckPhase.idle;
    }
    _lastReport = SourceCheckReport([
      ...earlier,
      ...results.whereType<SourceCheckEntry>(),
    ], plannedCount: stopped ? _totalCount : null);
    _statusMsg = _lastReport.summary;
    _appendLog('校驗完成：${_lastReport.summary}');
    CrashTrail.action('校驗書源結束：${_lastReport.summary}');
    _finishedRunCount++;
    _notifyIfAlive();
    return _lastReport;
  }

  Future<SourceCheckEntry?> _checkSingleSourceWithBudget(
    String url,
    SourceCheckConfig config,
    SourceCheckResultListener? onResult,
  ) async {
    final source = await _sourceDao.getByUrl(url);
    if (source == null || _shouldIgnoreSourceUpdate(url)) return null;

    _statusMsg = '正在校驗: ${source.bookSourceName}';
    _setSourceProgress(source, '等待校驗', isFinal: false, hasIssue: false);
    _notifyIfAlive();

    SourceCheckIsolateHandle handle;
    try {
      handle = await _spawn(
        source,
        config.forIsolate,
        config.sourceTimeoutDuration,
      );
    } catch (e, stack) {
      AppLog.e('書源校驗 Isolate 啟動失敗: $url', error: e, stackTrace: stack);
      return _recordUnexpectedSourceFailure(url, e);
    }

    if (_shouldIgnoreSourceUpdate(url)) {
      handle.abort();
      return null;
    }

    _activeTasks[url] = handle;
    try {
      final SourceCheckIsolateResult? result;
      try {
        result = await handle.result;
      } catch (e) {
        // 錯誤在發生的地方記過了（[spawnSourceCheck]）。
        return await _recordUnexpectedSourceFailure(url, e);
      }
      final entry = result == null
          ? await _recordSourceTimeout(url, config)
          : await _applyIsolateResult(url, result, started: source);
      if (entry != null) onResult?.call(url, result);
      return entry;
    } finally {
      _activeTasks.remove(url);
    }
  }

  Future<SourceCheckEntry?> _applyIsolateResult(
    String url,
    SourceCheckIsolateResult result, {
    required BookSource started,
  }) async {
    if (_shouldIgnoreSourceUpdate(url)) return null;
    final source = BookSource.fromJson(result.updatedSourceJson)
      ..lastCheckTime = DateTime.now().millisecondsSinceEpoch;
    for (final log in result.logs) {
      _appendLog(log, sourceUrl: url);
    }
    await _queueStatusWrite(
      source,
      typeChanged: source.bookSourceType != started.bookSourceType,
    );
    // AI 已確認網站不穩定的結論要保留到使用者清除校驗標記。
    // 校驗本次偶爾成功，不會將「無法修復、可移除」改寫成健康。
    final confirmedUnstable = source.hasGroupTag(unstableSourceGroupTag);
    final hasIssue = confirmedUnstable || !result.isHealthy;
    final message = confirmedUnstable
        ? source.errorComment ?? 'AI：網站不穩定，無法修復'
        : result.message;
    unawaited(
      diagnostics.record(
        sourceName: source.bookSourceName,
        sourceUrl: source.bookSourceUrl,
        outcome: hasIssue ? source.runtimeHealth.label : '校驗成功',
        entries: result.diagnostics,
      ),
    );
    final progressMsg = hasIssue
        ? '${source.runtimeHealth.label}: $message'
        : '校驗成功';
    _setSourceProgress(source, progressMsg, isFinal: true, hasIssue: hasIssue);
    return SourceCheckEntry(
      sourceUrl: source.bookSourceUrl,
      sourceName: source.bookSourceName,
      stage: confirmedUnstable ? 'upstream' : result.stage,
      message: hasIssue ? message : '校驗成功',
      health: source.runtimeHealth,
    );
  }

  Future<SourceCheckEntry?> _recordSourceTimeout(
    String url,
    SourceCheckConfig config,
  ) async {
    if (_isDisposed || !isChecking) return null;
    _timedOutSourceUrls.add(url);
    final source = await _sourceDao.getByUrl(url);
    if (source == null) return null;

    final message =
        '整體校驗超時 (${config.sourceTimeoutDuration.inSeconds}s)，已停止此書源後續步驟';
    const health = SourceRuntimeHealth(
      category: SourceHealthCategory.upstreamUnstable,
      label: timeoutSourceGroupTag,
      description: '來源響應過慢或上游阻擋，先隔離避免拖慢批次校驗',
      allowsSearch: false,
      allowsReading: false,
      cleanupCandidate: false,
      quarantined: true,
    );

    await _persistStatus(source, health, message, force: true);
    _appendLog(
      '  ✕ [${source.bookSourceName}] $message',
      sourceUrl: url,
      force: true,
    );
    _setSourceProgress(
      source,
      message,
      isFinal: true,
      hasIssue: true,
      force: true,
    );
    return SourceCheckEntry(
      sourceUrl: source.bookSourceUrl,
      sourceName: source.bookSourceName,
      stage: 'timeout',
      message: message,
      health: source.runtimeHealth,
    );
  }

  Future<SourceCheckEntry?> _recordUnexpectedSourceFailure(
    String url,
    Object error,
  ) async {
    if (_shouldIgnoreSourceUpdate(url)) return null;
    final source = await _sourceDao.getByUrl(url);
    if (source == null || _shouldIgnoreSourceUpdate(url)) return null;

    final message = _compactMessage(
      error.toString().trim().isEmpty ? '校驗失敗' : error.toString(),
    );
    // 校驗跑到一半意外出錯：判不出是網站的哪一種，標「已隔離」，一樣建議移除
    // 或交給 AI 修（ADR 0081）。
    final health = upstreamHealth(quarantineSourceGroupTag);

    await _persistStatus(source, health, message);
    _appendLog('  ✕ [${source.bookSourceName}] $message', sourceUrl: url);
    _setSourceProgress(source, message, isFinal: true, hasIssue: true);
    return SourceCheckEntry(
      sourceUrl: source.bookSourceUrl,
      sourceName: source.bookSourceName,
      stage: 'error',
      message: message,
      health: source.runtimeHealth,
    );
  }

  Future<void> _persistStatus(
    BookSource source,
    SourceRuntimeHealth health,
    String message, {
    Iterable<SourceRuntimeHealth> extraHealths = const <SourceRuntimeHealth>[],
    bool force = false,
  }) async {
    if (!force && _shouldIgnoreSourceUpdate(source.bookSourceUrl)) return;
    source.removeInvalidGroups();
    source.removeErrorComment();
    source.lastCheckTime = DateTime.now().millisecondsSinceEpoch;

    final seenCategories = <SourceHealthCategory>{};
    for (final nextHealth in <SourceRuntimeHealth>[health, ...extraHealths]) {
      if (!seenCategories.add(nextHealth.category)) {
        continue;
      }
      source.addHealthGroups(nextHealth);
    }

    if (message.trim().isNotEmpty) {
      source.addErrorComment(message.trim());
    }
    await _queueStatusWrite(source);
  }

  Future<void> _queueStatusWrite(
    BookSource source, {
    bool typeChanged = false,
  }) async {
    // 「網站不穩定」由 AI 根據多次請求證據判定；單次重新校驗不能推翻。
    // 只有使用者明確清除校驗標記，才允許重新判定。
    if (source.hasGroupTag(aiUnfixableSourceGroupTag)) {
      final saved = await _sourceDao.getByUrl(source.bookSourceUrl);
      if (saved?.hasGroupTag(unstableSourceGroupTag) ?? false) {
        source
          ..removeInvalidGroups()
          ..removeErrorComment()
          ..addHealthGroups(upstreamHealth(unstableSourceGroupTag))
          ..addErrorComment(saved!.errorComment ?? 'AI：網站不穩定，無法修復');
      }
    }
    _unwrittenUrls.add(source.bookSourceUrl);
    _pendingStatusWrites[source.bookSourceUrl] = (
      checked: source,
      typeChanged: typeChanged,
    );
    if (_pendingStatusWrites.length >= _statusWriteBatchSize) {
      await _flushPendingStatusWrites();
    }
  }

  /// 回報校驗完、結果也寫進去了的書源。
  void _reportFinished() {
    final written = [
      for (final url in _unreported.keys)
        if (!_unwrittenUrls.contains(url)) url,
    ];
    for (final url in written) {
      _onFinished?.call(url, _unreported.remove(url));
    }
  }

  Future<void> _flushPendingStatusWrites() async {
    if (_pendingStatusWrites.isEmpty) return;
    final writes = Map.of(_pendingStatusWrites);
    _pendingStatusWrites.clear();
    // 校驗帶回來的是開始時那一份書源：這段時間別處（發現頁、書籍詳情的書源
    // 編輯器、同步）改了或刪了它，照現在的那一份只寫校驗管的欄位，刪掉的
    // 不寫回來。讀與寫在同一個交易裡。
    await _sourceDao.transaction(() async {
      final merged = <BookSource>[];
      for (final write in writes.values) {
        final current = await _sourceDao.getByUrl(write.checked.bookSourceUrl);
        if (current == null) continue;
        merged.add(
          withCheckMarks(
            current,
            write.checked,
            typeChanged: write.typeChanged,
          ),
        );
      }
      if (merged.isNotEmpty) await _sourceDao.upsertAll(merged);
    });
    _unwrittenUrls.removeAll(writes.keys);
    _reportFinished();
  }

  /// [current] 換上 [checked] 的校驗結果：狀態標記、錯誤註解與校驗時間；
  /// 校驗照正文改寫了類型（[typeChanged]，ADR 0051）時連類型與更新時間。
  /// 其他欄位（名稱、使用者的分組、規則、開關）照 [current]。修復異常書源
  /// 重新校驗後也照這個接回寫進去的那一份。
  static BookSource withCheckMarks(
    BookSource current,
    BookSource checked, {
    required bool typeChanged,
  }) {
    current
      ..removeInvalidGroups()
      ..removeErrorComment()
      ..lastCheckTime = checked.lastCheckTime;
    final marks = splitSourceGroups(checked.bookSourceGroup)
        .where(sourceRuntimeStatusTags.contains);
    if (marks.isNotEmpty) current.addGroup(marks.join(','));
    if (checked.errorComment case final error?) current.addErrorComment(error);
    if (typeChanged) {
      current
        ..bookSourceType = checked.bookSourceType
        ..lastUpdateTime = checked.lastUpdateTime;
    }
    return current;
  }

  /// 書源的校驗標記被清掉後，上次的摘要已經對不上，一併收起。
  void clearLastReport() {
    if (isChecking || !_lastReport.isPresent) return;
    _lastReport = SourceCheckReport.empty;
    _statusMsg = '';
    _logs.clear();
    _sourceProgress.clear();
    _notifyIfAlive();
  }

  /// 停下這一輪；都校驗完、正在寫結果時按的，寫完就結束，結果照樣算完整。
  void cancel() {
    if (_phase == _CheckPhase.writing) {
      _phase = _CheckPhase.stopping;
      _notifyIfAlive(immediate: true);
      return;
    }
    if (!isChecking) return;
    CrashTrail.action('停止校驗書源（做完 $_currentCount／$_totalCount 個）');
    _phase = _CheckPhase.stopping;
    for (final handle in _activeTasks.values) {
      handle.abort();
    }
    _activeTasks.clear();
    _appendLog('收到取消指令，停止派發新校驗任務');
    _notifyIfAlive(immediate: true);
  }

  Future<SharedPreferences?> _safeGetPreferences() async {
    try {
      return await SharedPreferences.getInstance();
    } catch (_) {
      return null;
    }
  }

  bool _shouldIgnoreSourceUpdate(String sourceUrl) =>
      _isDisposed || !isChecking || _timedOutSourceUrls.contains(sourceUrl);

  void _appendLog(String msg, {String? sourceUrl, bool force = false}) {
    if (_isDisposed) return;
    if (!force && sourceUrl != null && _shouldIgnoreSourceUpdate(sourceUrl)) {
      return;
    }
    _logs.add(SourceCheckLogEntry(time: DateTime.now(), message: msg));
    if (_logs.length > 400) {
      _logs.removeAt(0);
    }
    _notifyIfAlive();
  }

  void _setSourceProgress(
    BookSource source,
    String message, {
    required bool isFinal,
    required bool hasIssue,
    bool force = false,
  }) {
    if (_isDisposed) return;
    if (!force && _shouldIgnoreSourceUpdate(source.bookSourceUrl)) return;
    _sourceProgress[source.bookSourceUrl] = SourceCheckProgress(
      sourceName: source.bookSourceName,
      message: message,
      isFinal: isFinal,
      hasIssue: hasIssue,
      group: source.bookSourceGroup,
      comment: source.bookSourceComment,
    );
  }

  void _notifyIfAlive({bool immediate = false}) {
    if (_isDisposed) return;
    if (immediate || !isChecking) {
      _notifyTimer?.cancel();
      _notifyTimer = null;
      notifyListeners();
      return;
    }
    if (_notifyTimer?.isActive ?? false) return;
    _notifyTimer = Timer(_notifyThrottleInterval, () {
      if (_isDisposed) return;
      notifyListeners();
    });
  }

  @override
  void dispose() {
    if (_isDisposed) return;
    _isDisposed = true;
    if (isChecking) _phase = _CheckPhase.stopping;
    for (final handle in _activeTasks.values) {
      handle.abort();
    }
    _activeTasks.clear();
    _pendingStatusWrites.clear();
    _notifyTimer?.cancel();
    _notifyTimer = null;
    super.dispose();
  }
}

String _compactMessage(String input) {
  final trimmed = input.trim();
  if (trimmed.isEmpty) {
    return '未知錯誤';
  }
  final firstLine = trimmed.split('\n').first.trim();
  return firstLine.length > 220
      ? '${firstLine.substring(0, 220)}...'
      : firstLine;
}

String _twoDigits(int value) => value.toString().padLeft(2, '0');

String _threeDigits(int value) => value.toString().padLeft(3, '0');

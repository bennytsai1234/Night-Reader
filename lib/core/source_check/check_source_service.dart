import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:night_reader/core/ai_repair/ai_repair_prompt.dart'
    show rulesReplaced;
import 'package:night_reader/core/background_work/work_phase.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/diagnostics/crash_trail.dart';
import 'package:night_reader/core/source_check/source_check_diagnostics.dart';
import 'package:night_reader/core/source_check/source_check_isolate.dart';
import 'package:night_reader/core/source_check/source_check_verdict.dart'
    show SiteOutage, checkStageLabel, connectionDropped;
import 'package:night_reader/core/engine/js/js_engine.dart';
import 'package:night_reader/core/engine/js/js_extensions_base.dart';
import 'package:night_reader/core/constant/source_wait.dart';

class SourceCheckEntry {
  final String sourceUrl;
  final String sourceName;
  final String stage;
  final String message;
  final SourceRuntimeHealth health;

  /// 校驗完是哪一類（正文看起來是別類時已經改過，ADR 0051）；讀回沒有
  /// 記類別的舊存檔時是 null。
  final BookSourceKind? kind;

  const SourceCheckEntry({
    required this.sourceUrl,
    required this.sourceName,
    required this.stage,
    required this.message,
    required this.health,
    this.kind,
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
    'kind': ?kind?.name,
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
        kind: BookSourceKind.values.asNameMap()[json['kind']],
      );
    }
    return null;
  }
}

/// 一個書源校驗完了（沒被停下打斷）：[entry] 是結果，書源不在了或途中換過規則
/// 是 null。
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

  const SourceCheckReport(
    this.entries, {
    this.plannedCount,
    this.unsaved = const {},
    this.skipped = 0,
  });

  /// 中途停止、或有結果沒存成功時這次本來要校驗幾個書源；跑完是 null。
  final int? plannedCount;

  /// 結果一直寫不進資料庫的書源：不在 [entries] 裡，要再校驗一次。
  final Set<String> unsaved;

  /// 校驗途中換過規則、或已經刪掉的書源有幾個：算校驗過，但沒有結果。
  final int skipped;

  /// 這次沒有全部校驗完（按了暫停或結束，或有結果沒存成功）：[entries] 只有
  /// 校驗完、也存好的那些。
  bool get stopped => plannedCount != null;

  static const empty = SourceCheckReport(<SourceCheckEntry>[]);

  int get total => entries.length;
  int get healthyCount => entries.where((entry) => entry.isHealthy).length;
  int get affectedCount => total - healthyCount;
  int get cleanupCandidateCount =>
      entries.where((entry) => entry.cleanupCandidate).length;
  bool get hasEntries => entries.isNotEmpty;

  /// 有這次校驗的結果可看：校驗了至少一個，或一個都還沒校驗完就停止（摘要
  /// 寫「已停止，校驗了 0/N 個」）。
  bool get isPresent => hasEntries || stopped || skipped > 0;

  /// 每一類各校驗幾個、可用幾個，照 [BookSourceKind] 的順序。只有一類，或有
  /// 不知道類別的（[SourceCheckEntry.kind]）時是空的：[summary] 就夠了。
  List<({BookSourceKind kind, int total, int healthy})> get byKind {
    if (entries.any((entry) => entry.kind == null)) return const [];
    final kinds = [
      for (final kind in BookSourceKind.values)
        if (entries.where((entry) => entry.kind == kind) case final of
            when of.isNotEmpty)
          (
            kind: kind,
            total: of.length,
            healthy: of.where((entry) => entry.isHealthy).length,
          ),
    ];
    return kinds.length > 1 ? kinds : const [];
  }

  String get summary =>
      '${stopped ? '${unsaved.isEmpty ? '已結束' : '${unsaved.length} 個沒存成功'}，'
                '校驗了 ${total + skipped}/$plannedCount 個：' : ''}'
      '可用 $healthyCount / 異常 $affectedCount / 建議清理 $cleanupCandidateCount'
      '${skipped > 0 ? ' / 略過 $skipped' : ''}';
}

class SourceCheckLogEntry {
  /// 暫停前校驗完、從存檔讀回來的結果沒有時間。
  final DateTime? time;
  final String message;

  /// 校驗途中的細部步驟：只留最近的（[CheckSourceService.logs]）。
  final bool isStep;

  const SourceCheckLogEntry({
    required this.time,
    required this.message,
    this.isStep = false,
  });

  /// 一個書源的結果，一行。
  SourceCheckLogEntry.result(SourceCheckEntry entry, {this.time})
    : message = entry.isHealthy
          ? '  ✓ [${entry.sourceName}] 校驗成功'
          : '  ✕ [${entry.sourceName}] ${entry.health.label}: ${entry.message}',
      isStep = false;

  /// 畫面上的那一行：時間接內容。
  String get line => switch (time) {
    final time? =>
      '[${_twoDigits(time.hour)}:${_twoDigits(time.minute)}:${_twoDigits(time.second)}.${_threeDigits(time.millisecond)}] $message',
    null => message,
  };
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
  /// 段；搜不到時改搜發現頁上的書多兩段，漫畫開一張圖、一個請求逾時重試各
  /// 多一段（這幾段只有遇到時才跑，少算會在做完之前被總時限停掉）。
  Duration get sourceTimeoutDuration {
    final activeFlows = (checkSearch ? 1 : 0) + (checkDiscovery ? 1 : 0);
    final stageBudget =
        activeFlows +
        (checkInfo ? activeFlows : 0) +
        (checkCategory ? activeFlows : 0) +
        (checkContent ? activeFlows * 2 : 0);
    final multiplier =
        math.max(2, math.min(stageBudget, 6)) +
        (checkSearch ? 2 : 0) +
        (checkContent ? 1 : 0) +
        1;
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

class _SourceCheckTaskQueue {
  final List<String> _sourceUrls;
  int _nextIndex = 0;

  _SourceCheckTaskQueue(this._sourceUrls);

  String? takeNext() =>
      _nextIndex < _sourceUrls.length ? _sourceUrls[_nextIndex++] : null;
}

class _SourceCheckExecutionPool {
  final int workerCount;
  final Future<SourceCheckEntry?> Function(String sourceUrl) checkSource;
  final Future<SourceCheckEntry?> Function(
    String sourceUrl,
    Object error,
    StackTrace stack,
  )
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

  Future<void> run(List<String> sourceUrls) async {
    final queue = _SourceCheckTaskQueue(sourceUrls);
    final effectiveWorkerCount = math.min(
      workerCount,
      math.max(1, sourceUrls.length),
    );

    Future<void> worker() async {
      while (shouldContinue()) {
        final url = queue.takeNext();
        if (url == null) break;
        SourceCheckEntry? entry;
        try {
          entry = await checkSource(url);
        } catch (error, stack) {
          AppLog.e('書源校驗任務失敗（${error.runtimeType}）', stackTrace: stack);
          // 記不下來的往外丟，不算校驗完。
          entry = await recordFailure(url, error, stack);
        }
        // 停下的那一刻剛好有結果的也算校驗完；沒有結果的是被打斷了。
        if (shouldContinue() || entry != null) onFinished(url, entry);
      }
    }

    await Future.wait(List.generate(effectiveWorkerCount, (_) => worker()));
  }
}

typedef _StatusWrite = ({
  BookSource started,
  BookSource checked,
  bool typeChanged,
});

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

  /// 第一輪逾時、斷線的書源再校驗時同時跑幾個：手機同時跑八個時自己就會忙
  /// 不過來。
  static const int _recheckConcurrency = 2;

  /// [logs] 留最近幾行細部步驟。
  static const int _keptLogSteps = 400;

  /// 結果湊到幾個才寫進資料庫。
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

  /// 第一輪逾時、斷線的書源：第一輪全部跑完後再校驗一次，照第二次的結果。
  /// 在那之前不算校驗完，也不寫標記。
  final Set<String> _awaitingRecheck = <String>{};

  /// 正在跑第二次：每個都慢，結果做完一個寫一個。湊著等的話，夜讀在這時被
  /// 收掉，做完的接著做時又要重校。
  bool _checkingAgain = false;
  final Map<String, SourceCheckIsolateHandle> _activeTasks =
      <String, SourceCheckIsolateHandle>{};

  /// 等著寫進資料庫的校驗結果：開始校驗時的書源、校驗後的書源，與校驗有沒有
  /// 改寫類型（[withCheckMarks]）。
  final Map<String, _StatusWrite> _pendingStatusWrites = {};

  /// 寫回時書源已經換過規則或刪掉了的：這次的結果不算，不進報告。
  final Set<String> _discarded = {};

  /// 結果還沒寫進資料庫的書源：排著的（[_pendingStatusWrites]）、正在寫的，加上
  /// 暫停前沒存成功、這一輪還沒存好的。寫進去，或發現書源換過規則、刪掉了才
  /// 拿掉，收尾時剩下的就是沒存成功的。
  final Set<String> _unwrittenUrls = {};

  /// 校驗完、還沒回報 [SourceCheckFinished] 的書源：等它的結果寫進資料庫。
  /// 先回報的話，進度存了「校驗完」、結果還沒寫就被系統收掉，接著做時不會
  /// 重校，那次的結果就不見了。
  final Map<String, SourceCheckEntry?> _unreported = {};
  SourceCheckFinished? _onFinished;

  /// 這一輪校驗過、卻沒有結果的書源數（[SourceCheckReport.skipped]）。
  int _skippedCount = 0;
  Timer? _notifyTimer;
  bool _isDisposed = false;

  /// 這一輪已經記過結果寫不進資料庫：每個書源校驗完都會再寫一次，只記第一次。
  bool _writeFailureLogged = false;

  CheckSourceService({
    BookSourceDao? sourceDao,
    SourceCheckDiagnostics? diagnostics,
    this._spawn,
  }) : _sourceDao = sourceDao ?? getIt<BookSourceDao>(),
       diagnostics = diagnostics ?? SourceCheckDiagnostics();

  /// 開一個書源的校驗；測試換成直接給結果的。
  final SourceCheckSpawner? _spawn;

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

  /// 已結束（含取消，和校驗到一半讀不到書源）的校驗次數；結果都寫過了才加
  /// 一，書源清單看到它變了就重新讀取。
  int get finishedRunCount => _finishedRunCount;
  int get totalCount => _totalCount;
  int get currentCount => _currentCount;
  String get statusMsg => _statusMsg;
  SourceCheckReport get lastReport => _lastReport;
  bool get hasLastReport => _lastReport.isPresent;
  SourceCheckConfig get config => _config;

  /// 這一次校驗的日誌：每個書源一行結果，整次都查得到；細部步驟只留最近
  /// [_keptLogSteps] 行，書源再多也不會一直長。
  UnmodifiableListView<SourceCheckLogEntry> get logs =>
      UnmodifiableListView<SourceCheckLogEntry>(_logs);

  /// 停下的那次校驗（結果 [entries]，本來要校驗 [plannedCount] 個）的日誌：
  /// 還記得就是 [logs]，App 重開過或之後校驗過別的就只有每個書源的結果。
  List<SourceCheckLogEntry> stoppedLogs(
    List<SourceCheckEntry> entries,
    int plannedCount,
  ) =>
      _lastReport.plannedCount == plannedCount &&
          _lastReport.total == entries.length
      ? logs
      : [for (final entry in entries) SourceCheckLogEntry.result(entry)];
  UnmodifiableMapView<String, SourceCheckProgress> get sourceProgress =>
      UnmodifiableMapView<String, SourceCheckProgress>(_sourceProgress);

  SourceCheckProgress? progressOf(String sourceUrl) =>
      _sourceProgress[sourceUrl];

  /// 書源清單照資料庫重讀了（[sources] 是全部書源），丟掉不再代表書源現況
  /// 的進度，那些列改照資料庫顯示：校驗之後被別處改寫或刪掉的書源（和
  /// 「沒有異常」篩選一致）。這一輪還沒做完（停下中也算）不丟：結果分批寫進
  /// 資料庫，按了停止也要等跑著的書源停下、寫完才算數，清單要等做完才重讀。
  void forgetOutdatedProgress(Iterable<BookSource> sources) {
    if (_phase != _CheckPhase.idle || _sourceProgress.isEmpty) return;
    final byUrl = {for (final source in sources) source.bookSourceUrl: source};
    _sourceProgress.removeWhere((url, progress) {
      final source = byUrl[url];
      return source == null || !progress.describes(source);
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

  /// [urls] 裡能校驗的：去掉空白的與重複的，照原本的順序。書源網址是書源的
  /// 識別，頭尾有空格也是它的一部分（匯入原樣保留），整理過就找不到它，或
  /// 找到同一個網站的另一個書源。
  static List<String> checkableUrls(Iterable<String> urls) => [
    ...{
      for (final url in urls)
        if (url.trim().isNotEmpty) url,
    },
  ];

  /// 校驗 [urls]。[onResult] 收到每個書源這次校驗的完整結果（含診斷），
  /// 逾時是 null：整批修復交給 AI 那段沿用，不再校驗一次。
  /// [spawn] 只在這一輪使用，讓整批修復先備妥這個書源要遮的值。
  ///
  /// 暫停後接著做（ADR 0058）：[earlier] 是暫停前校驗完的結果，進度從它的
  /// 個數接著數、報告接在它後面；[onFinished] 收到每個校驗完、而且結果已經
  /// 寫進資料庫的書源，背景工作照它存進度。
  ///
  /// 一次校驗兩個以上時，第一輪逾時、斷線的書源等其他的都校驗完再校驗一次，
  /// 照第二次的結果：[onAwaitingRecheck] 收到它們，[awaitingRecheck] 是暫停
  /// 前就等著的（[urls] 裡的），接著做時直接從第二次開始。
  ///
  /// 有書源讀不到時，其他的校驗完、照常收尾（[lastReport] 是這一輪的）才丟出
  /// 錯誤。[unsaved] 是暫停前沒存成功的（[urls] 裡的）；收尾後還是沒存成功的，
  /// 連同這一輪的，丟不丟出錯誤都整份交給 [onUnsaved]，和報告是同一份。
  Future<SourceCheckReport> check(
    List<String> urls, {
    SourceCheckResultListener? onResult,
    SourceCheckSpawner? spawn,
    int doneBefore = 0,
    List<SourceCheckEntry> earlier = const [],
    SourceCheckFinished? onFinished,
    Set<String> awaitingRecheck = const {},
    void Function(String sourceUrl)? onAwaitingRecheck,
    Set<String> unsaved = const {},
    void Function(Set<String> sourceUrls)? onUnsaved,
  }) async {
    // 上一輪按了停止、還在寫結果時也不開始：開始了，上一輪收尾時會蓋掉這一輪。
    if (_phase != _CheckPhase.idle) return _lastReport;

    try {
      return await _checkAll(
        urls,
        onResult,
        doneBefore,
        earlier,
        onFinished,
        awaitingRecheck,
        onAwaitingRecheck,
        unsaved,
        onUnsaved,
        _spawn ?? spawn ?? spawnSourceCheck,
      );
    } catch (_) {
      // 夜讀自己的校驗流程出錯，或讀不到書源：回到閒著並馬上通知，不然下一輪
      // 開不了，看著校驗狀態的人也以為還在跑。
      _phase = _CheckPhase.idle;
      _sourceProgress.removeWhere((_, progress) => !progress.isFinal);
      _notifyIfAlive(immediate: true);
      rethrow;
    }
  }

  /// 暫停中的校驗按了結束（App 重開過，記憶體裡沒有那次的報告）：照存的
  /// 結果寫成上次校驗摘要。
  void showStoppedReport(
    List<SourceCheckEntry> entries,
    int plannedCount, {
    Set<String> unsaved = const {},
    int skipped = 0,
  }) {
    if (_phase != _CheckPhase.idle) return;
    final logs = [...stoppedLogs(entries, plannedCount)];
    _logs
      ..clear()
      ..addAll(logs);
    _lastReport = SourceCheckReport(
      entries,
      plannedCount: plannedCount,
      unsaved: {...unsaved},
      skipped: skipped,
    );
    _statusMsg = _lastReport.summary;
    _notifyIfAlive();
  }

  Future<SourceCheckReport> _checkAll(
    List<String> urls,
    SourceCheckResultListener? onResult,
    int doneBefore,
    List<SourceCheckEntry> earlier,
    SourceCheckFinished? onFinished,
    Set<String> awaitingRecheck,
    void Function(String sourceUrl)? onAwaitingRecheck,
    Set<String> unsavedBefore,
    void Function(Set<String> sourceUrls)? onUnsaved,
    SourceCheckSpawner spawn,
  ) async {
    final sourceUrls = checkableUrls(urls);
    final config = _config.normalized();
    _phase = _CheckPhase.checking;
    _checkingAgain = false;
    _writeFailureLogged = false;
    CrashTrail.action('開始校驗書源（${sourceUrls.length} 個）');
    _totalCount = doneBefore + sourceUrls.length;
    _currentCount = doneBefore;
    _statusMsg = '準備校驗';
    _lastReport = SourceCheckReport.empty;
    _logs.clear();
    _sourceProgress.clear();
    _timedOutSourceUrls.clear();
    _awaitingRecheck
      ..clear()
      ..addAll(sourceUrls.where(awaitingRecheck.contains));
    _activeTasks.clear();
    _pendingStatusWrites.clear();
    _unwrittenUrls
      ..clear()
      ..addAll(sourceUrls.where(unsavedBefore.contains));
    _unreported.clear();
    _discarded.clear();
    _skippedCount = doneBefore - earlier.length;
    _onFinished = onFinished;
    // 清除上次校驗殘留的 JS 靜態快取，避免大量 jsLib / TTF 字型佔用記憶體。
    JsEngine.clearCaches();
    JsExtensionsBase.clearCaches();
    unawaited(diagnostics.begin());

    _appendLog('開始校驗，共 $_totalCount 個書源 (${config.summary})');
    for (final entry in earlier) {
      _logs.add(SourceCheckLogEntry.result(entry));
    }
    _notifyIfAlive();

    final results = <String, SourceCheckEntry>{};
    Future<void> checkRound(List<String> urls, {required bool again}) async {
      // 正在校驗的書源開始時的樣子：結果是那一版規則的。
      final started = <String, BookSource>{};
      await _SourceCheckExecutionPool(
        workerCount: again ? _recheckConcurrency : _sourceCheckConcurrency,
        checkSource: (url) async {
          final source = await _readSource(url);
          if (source == null) _unwrittenUrls.remove(url);
          if (source == null || _shouldIgnoreSourceUpdate(url)) return null;
          started[url] = source;
          final entry = await _checkSingleSourceWithBudget(
            source,
            config,
            onResult,
            spawn,
            again: again,
          );
          started.remove(url);
          return entry;
        },
        recordFailure: (url, error, stack) async {
          final source = started.remove(url);
          // 連書源都讀不到：不是書源的問題，不標它，也不算校驗完；其他的校驗
          // 完，這一輪以出錯收尾。
          if (source == null) Error.throwWithStackTrace(error, stack);
          return _recordUnexpectedSourceFailure(source, error);
        },
        shouldContinue: () => isChecking,
        onFinished: (url, entry) {
          if (!again && _awaitingRecheck.contains(url)) {
            onAwaitingRecheck?.call(url);
            return;
          }
          if (entry != null) results[url] = entry;
          _currentCount++;
          _notifyIfAlive();
          _unreported[url] = entry;
          _reportFinished();
        },
      ).run(urls);
    }

    (Object, StackTrace)? failure;
    try {
      await checkRound([
        for (final url in sourceUrls)
          if (!_awaitingRecheck.contains(url)) url,
      ], again: false);
      if (isChecking && _awaitingRecheck.isNotEmpty) {
        _appendLog('重新校驗 ${_awaitingRecheck.length} 個逾時或斷線的書源');
        _checkingAgain = true;
        await _flushPendingStatusWrites();
        await checkRound([..._awaitingRecheck], again: true);
      }
    } catch (error, stack) {
      // 讀不到書源：和按了停止一樣收尾，做完的照寫、照說，收完才丟出去。
      failure = (error, stack);
    } finally {
      // 校驗結束（無論正常、取消或例外）都清除 JS 靜態快取。
      // _resolvedJsLibCache 的 key 本身就是完整 jsLib 字串，
      // ttfCache 存放字型二進位；兩者在大量書源後會顯著佔用記憶體。
      JsEngine.clearCaches();
      JsExtensionsBase.clearCaches();
    }

    final stopped = failure != null || !isChecking;
    if (stopped) {
      _appendLog('校驗停下了，校驗了 $_currentCount / $_totalCount 個，結果照留');
    }

    _phase = stopped ? _CheckPhase.stopping : _CheckPhase.writing;
    _activeTasks.clear();
    await _flushPendingStatusWrites(last: true);
    _phase = _CheckPhase.idle;
    final unsaved = {..._unwrittenUrls};
    final checkedAny = _sourceProgress.isNotEmpty;
    // 沒做完的（「等待校驗」「等待重新校驗」）也拿掉：清單可能重讀不了，不能
    // 靠重讀時才丟。
    _sourceProgress.removeWhere(
      (url, progress) => !progress.isFinal || unsaved.contains(url),
    );
    if (unsaved.isNotEmpty) {
      _appendLog('${unsaved.length} 個書源的結果沒存成功，要再校驗一次');
    }
    _lastReport = SourceCheckReport(
      [
        ...earlier,
        for (final url in sourceUrls)
          if (!_discarded.contains(url) && !unsaved.contains(url))
            ?results[url],
      ],
      plannedCount: stopped || unsaved.isNotEmpty ? _totalCount : null,
      unsaved: unsaved,
      skipped: _skippedCount,
    );
    _statusMsg = _lastReport.summary;
    _appendLog('校驗完成：${_lastReport.summary}');
    CrashTrail.action('校驗書源結束：${_lastReport.summary}');
    // 一個都還沒校驗就讀不到書源的，清單沒有要重讀的。
    if (failure == null || checkedAny) _finishedRunCount++;
    _notifyIfAlive();
    try {
      onUnsaved?.call(unsaved);
    } catch (error, stack) {
      AppLog.e('交出沒存成功的書源時出錯：${loggableError(error)}', stackTrace: stack);
      failure ??= (error, stack);
    }
    if (failure case (final error, final stack)) {
      Error.throwWithStackTrace(error, stack);
    }
    return _lastReport;
  }

  /// 讀一次出錯（例如資料庫忙）就再讀一次。
  Future<BookSource?> _readSource(String url) async {
    try {
      return await _sourceDao.getByUrl(url);
    } catch (error, stack) {
      AppLog.e('校驗時讀不到書源，再讀一次：${loggableError(error)}', stackTrace: stack);
      return _sourceDao.getByUrl(url);
    }
  }

  Future<SourceCheckEntry?> _checkSingleSourceWithBudget(
    BookSource source,
    SourceCheckConfig config,
    SourceCheckResultListener? onResult,
    SourceCheckSpawner spawn, {
    required bool again,
  }) async {
    final url = source.bookSourceUrl;
    _statusMsg = '${again ? '正在重新校驗' : '正在校驗'}: ${source.bookSourceName}';
    _setSourceProgress(
      source,
      again ? '正在重新校驗' : '等待校驗',
      isFinal: false,
      hasIssue: false,
    );
    _notifyIfAlive();

    SourceCheckIsolateHandle handle;
    try {
      handle = await spawn(
        source,
        config.forIsolate,
        config.sourceTimeoutDuration,
      );
    } catch (e, stack) {
      AppLog.e('書源校驗 Isolate 啟動失敗（${e.runtimeType}）', stackTrace: stack);
      return _recordUnexpectedSourceFailure(source, e);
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
        return await _recordUnexpectedSourceFailure(source, e);
      }
      if (!again &&
          isChecking &&
          _totalCount > 1 &&
          !source.hasGroupTag(unstableSourceGroupTag) &&
          _mayPassLater(result)) {
        _awaitRecheck(source, result, config);
        return null;
      }
      final entry = result == null
          ? await _recordSourceTimeout(source, config)
          : await _applyIsolateResult(url, result, started: source);
      if (entry != null) onResult?.call(url, result);
      return entry;
    } finally {
      _activeTasks.remove(url);
    }
  }

  /// 第一輪的結果先不定案：[source] 等其他書源校驗完再校驗一次。
  void _awaitRecheck(
    BookSource source,
    SourceCheckIsolateResult? result,
    SourceCheckConfig config,
  ) {
    _awaitingRecheck.add(source.bookSourceUrl);
    _appendSteps(result);
    final why =
        result?.message ??
        '整體校驗超時 (${config.sourceTimeoutDuration.inSeconds}s)';
    _addLog('  ↻ [${source.bookSourceName}] $why，稍後重新校驗', isStep: true);
    if (result != null) {
      unawaited(
        diagnostics.record(
          sourceName: source.bookSourceName,
          sourceUrl: source.bookSourceUrl,
          outcome: '逾時或斷線，稍後重新校驗',
          entries: result.diagnostics,
        ),
      );
    }
    _setSourceProgress(source, '等待重新校驗', isFinal: false, hasIssue: false);
  }

  Future<SourceCheckEntry?> _applyIsolateResult(
    String url,
    SourceCheckIsolateResult result, {
    required BookSource started,
  }) async {
    if (_shouldIgnoreSourceUpdate(url)) return null;
    final source = BookSource.fromJson(result.updatedSourceJson)
      ..lastCheckTime = DateTime.now().millisecondsSinceEpoch;
    await _queueStatusWrite(
      source,
      started: started,
      typeChanged: source.bookSourceType != started.bookSourceType,
    );
    if (_discarded.contains(url)) return null;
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
    _appendSteps(result);
    return _logResult(
      SourceCheckEntry(
        sourceUrl: source.bookSourceUrl,
        sourceName: source.bookSourceName,
        stage: confirmedUnstable ? 'upstream' : result.stage,
        message: hasIssue ? message : '校驗成功',
        health: source.runtimeHealth,
        kind: source.sourceKind,
      ),
    );
  }

  Future<SourceCheckEntry?> _recordSourceTimeout(
    BookSource started,
    SourceCheckConfig config,
  ) async {
    if (_isDisposed || !isChecking) return null;
    _timedOutSourceUrls.add(started.bookSourceUrl);
    final source = BookSource.fromJson(started.toJson());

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

    await _persistStatus(
      source,
      health,
      message,
      started: started,
      force: true,
    );
    if (_discarded.contains(source.bookSourceUrl)) return null;
    _setSourceProgress(
      source,
      message,
      isFinal: true,
      hasIssue: true,
      force: true,
    );
    return _logResult(
      SourceCheckEntry(
        sourceUrl: source.bookSourceUrl,
        sourceName: source.bookSourceName,
        stage: 'timeout',
        message: message,
        health: source.runtimeHealth,
        kind: source.sourceKind,
      ),
    );
  }

  Future<SourceCheckEntry?> _recordUnexpectedSourceFailure(
    BookSource started,
    Object error,
  ) async {
    if (_shouldIgnoreSourceUpdate(started.bookSourceUrl)) return null;
    final source = BookSource.fromJson(started.toJson());

    // 工作沒回來，拿不到當時的登入值，例外原文不能安全地寫進註記。
    final message = error is SourceCheckBroken ? '校驗環境出錯' : '校驗失敗';
    // 校驗跑到一半意外出錯：判不出是網站的哪一種，標「已隔離」，一樣建議移除
    // 或交給 AI 修（ADR 0081）。
    final health = upstreamHealth(quarantineSourceGroupTag);

    await _persistStatus(source, health, message, started: started);
    if (_discarded.contains(source.bookSourceUrl)) return null;
    _setSourceProgress(source, message, isFinal: true, hasIssue: true);
    return _logResult(
      SourceCheckEntry(
        sourceUrl: source.bookSourceUrl,
        sourceName: source.bookSourceName,
        stage: 'error',
        message: message,
        health: source.runtimeHealth,
        kind: source.sourceKind,
      ),
    );
  }

  Future<void> _persistStatus(
    BookSource source,
    SourceRuntimeHealth health,
    String message, {
    required BookSource started,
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
    await _queueStatusWrite(source, started: started);
  }

  Future<void> _queueStatusWrite(
    BookSource source, {
    required BookSource started,
    bool typeChanged = false,
  }) async {
    // 「網站不穩定」由 AI 根據多次請求證據判定；單次重新校驗不能推翻。
    // 只有使用者明確清除校驗標記，才允許重新判定。
    if (source.hasGroupTag(aiUnfixableSourceGroupTag)) {
      // 讀不到就照開始時的那一份，不把讀取失敗算成書源的問題。
      final saved = await _readSource(source.bookSourceUrl)
          .catchError((Object _) => started);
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
      started: started,
      checked: source,
      typeChanged: typeChanged,
    );
    await _flushPendingStatusWrites();
  }

  /// 回報校驗完、結果也寫進去了的書源。
  void _reportFinished() {
    final written = [
      for (final url in _unreported.keys)
        if (!_unwrittenUrls.contains(url)) url,
    ];
    for (final url in written) {
      final checked = _unreported.remove(url);
      final entry = _discarded.contains(url) ? null : checked;
      if (entry == null) _skippedCount++;
      _onFinished?.call(url, entry);
    }
  }

  /// 把等著的結果寫進資料庫，一次最多 [_statusWriteBatchSize] 個，第一輪湊滿
  /// 才寫。寫不進去的排回最後，下次再寫；[last] 是這一輪最後一次，改成一個
  /// 一個再寫一次，還是寫不進去的留在 [_unwrittenUrls]，不算校驗完。
  Future<void> _flushPendingStatusWrites({bool last = false}) async {
    while (_pendingStatusWrites.length >=
        (last || _checkingAgain ? 1 : _statusWriteBatchSize)) {
      final writes = <String, _StatusWrite>{
        for (final url in [
          ..._pendingStatusWrites.keys.take(_statusWriteBatchSize),
        ])
          url: _pendingStatusWrites.remove(url)!,
      };
      if (await _tryWriteStatuses(writes)) continue;
      if (!last) {
        writes.forEach((url, write) {
          _pendingStatusWrites.putIfAbsent(url, () => write);
        });
        return;
      }
      for (final MapEntry(key: url, value: write) in writes.entries) {
        await _tryWriteStatuses({url: write});
      }
    }
  }

  Future<bool> _tryWriteStatuses(Map<String, _StatusWrite> writes) async {
    try {
      await _writeStatuses(writes);
      return true;
    } catch (error, stack) {
      if (!_writeFailureLogged) {
        _writeFailureLogged = true;
        AppLog.e('校驗結果寫不進資料庫：${loggableError(error)}', stackTrace: stack);
      }
      return false;
    }
  }

  Future<void> _writeStatuses(Map<String, _StatusWrite> writes) async {
    // 校驗帶回來的是開始時那一份書源：這段時間別處（發現頁、書籍詳情的書源
    // 編輯器、同步、匯入）改了或刪了它，照現在的那一份只寫校驗管的欄位；規則
    // 換過的，舊規則的結果不寫進新版（[rulesReplaced]），刪掉的不寫回來。讀、
    // 核對與寫在同一個交易裡。
    final discarded = <String>[];
    await _sourceDao.transaction(() async {
      final merged = <BookSource>[];
      for (final write in writes.values) {
        final current = await _sourceDao.getByUrl(write.checked.bookSourceUrl);
        if (current == null || rulesReplaced(write.started, current)) {
          discarded.add(write.checked.bookSourceUrl);
          continue;
        }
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
    for (final url in discarded) {
      _discarded.add(url);
      _sourceProgress.remove(url);
      _addLog(
        '  ↷ [${writes[url]!.checked.bookSourceName}] '
        '校驗途中書源換過規則或刪掉了，這次的結果不算',
      );
    }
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

  void _appendLog(String msg) {
    _addLog(msg);
    _notifyIfAlive();
  }

  void _addLog(String msg, {bool isStep = false}) {
    if (_isDisposed) return;
    _logs.add(
      SourceCheckLogEntry(time: DateTime.now(), message: msg, isStep: isStep),
    );
  }

  /// 這個書源校驗途中的步驟；它自己寫的最後一行結論拿掉，結果由 [_logResult]
  /// 寫。放不下的從最舊的步驟丟起。
  void _appendSteps(SourceCheckIsolateResult? result) {
    final steps = [...?result?.logs];
    if (steps.isNotEmpty && _conclusion.hasMatch(steps.last)) {
      steps.removeLast();
    }
    for (final step in steps) {
      _addLog(step, isStep: true);
    }
    var extra = _logs.where((log) => log.isStep).length - _keptLogSteps;
    if (extra > 0) _logs.removeWhere((log) => log.isStep && extra-- > 0);
  }

  static final RegExp _conclusion = RegExp(r'^\s*[✓✕] \[');

  /// 一個書源定案：寫一行結果，整次都留著。
  SourceCheckEntry _logResult(SourceCheckEntry entry) {
    if (!_isDisposed) {
      _logs.add(SourceCheckLogEntry.result(entry, time: DateTime.now()));
      _notifyIfAlive();
    }
    return entry;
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

/// 第一輪的這個結果是不是手機一時忙不過來也會有的：整個書源或主要壞掉的那
/// 一段逾時、連線中途斷掉。網站明確拒絕（封鎖、要登入、要驗證、網域查不到、
/// 連線被拒）與規則解析失敗不算。
bool _mayPassLater(SourceCheckIsolateResult? result) {
  if (result == null) return true;
  if (result.isHealthy) return false;
  final health = BookSource.fromJson(result.updatedSourceJson).runtimeHealth;
  if (health.label == timeoutSourceGroupTag) return true;
  // 主要壞掉的是發現那一段：逾時也只標「發現失效」，看它是哪一種。
  if (result.stage.startsWith('discovery')) {
    return result.discoveryOutage == SiteOutage.passing;
  }
  // 斷線沒有自己的標記，看結論裡主要的那一段（`composeIssueMessage`）。
  final primary = '${checkStageLabel(result.stage)}: ';
  return result.message
      .split('；')
      .any((part) => part.startsWith(primary) && connectionDropped(part));
}

String _twoDigits(int value) => value.toString().padLeft(2, '0');

String _threeDigits(int value) => value.toString().padLeft(3, '0');

import 'dart:async';

import 'package:dio/dio.dart';
import 'package:night_reader/core/engine/source_isolate/source_isolate.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/exception/app_exception.dart';

import 'source_check_verdict.dart';
import 'source_checker.dart';

// ═══════════════════════════════════════════════════════════════════
//  Public types
// ═══════════════════════════════════════════════════════════════════

class IsolateCheckConfig {
  final String keyword;
  final int timeoutSeconds;
  final bool checkSearch;
  final bool checkDiscovery;
  final bool checkInfo;
  final bool checkCategory;
  final bool checkContent;

  const IsolateCheckConfig({
    required this.keyword,
    required this.timeoutSeconds,
    required this.checkSearch,
    required this.checkDiscovery,
    required this.checkInfo,
    required this.checkCategory,
    required this.checkContent,
  });

  Duration get timeoutDuration => Duration(seconds: timeoutSeconds);

  Map<String, dynamic> toMap() => {
    'keyword': keyword,
    'timeoutSeconds': timeoutSeconds,
    'checkSearch': checkSearch,
    'checkDiscovery': checkDiscovery,
    'checkInfo': checkInfo,
    'checkCategory': checkCategory,
    'checkContent': checkContent,
  };

  factory IsolateCheckConfig.fromMap(Map<String, dynamic> map) =>
      IsolateCheckConfig(
        keyword: map['keyword'] as String,
        timeoutSeconds: map['timeoutSeconds'] as int,
        checkSearch: map['checkSearch'] as bool,
        checkDiscovery: map['checkDiscovery'] as bool,
        checkInfo: map['checkInfo'] as bool,
        checkCategory: map['checkCategory'] as bool,
        checkContent: map['checkContent'] as bool,
      );
}

class SourceCheckIsolateResult {
  final String stage;
  final String message;
  final bool isHealthy;
  final Map<String, dynamic> updatedSourceJson;
  final List<String> logs;

  /// 每個問題一段診斷（`SourceChecker._diagnosis`），主 isolate 寫進
  /// `SourceCheckDiagnostics`。
  final List<String> diagnostics;

  /// 這次校驗看發現時，網站沒有好好回內容是哪一種（[SiteOutage]）。
  /// 發現頁正常、發現規則抓不到東西、書源程式超過上限、要登入或要驗證都是
  /// null；還沒看到發現就停下的（搜尋到正文已經隔離）也是。
  ///
  /// 只說發現那一段，不代表搜尋與閱讀正常：那要看書源的狀態標記。
  final SiteOutage? discoveryOutage;

  /// 同 [discoveryOutage]，出在搜尋、詳情、目錄或正文。斷線、5xx 標的是那一
  /// 段失效（例如「搜尋失效」），看標記分不出是網站的事還是規則抓不到。
  final SiteOutage? readingOutage;

  /// 發現頁是連不上，不是規則抓不到。
  bool get discoveryUnreachable => discoveryOutage != null;

  const SourceCheckIsolateResult({
    required this.stage,
    required this.message,
    required this.isHealthy,
    required this.updatedSourceJson,
    required this.logs,
    this.diagnostics = const [],
    this.discoveryOutage,
    this.readingOutage,
  });

  Map<String, dynamic> toMap() => {
    'stage': stage,
    'message': message,
    'isHealthy': isHealthy,
    'updatedSourceJson': updatedSourceJson,
    'logs': logs,
    'diagnostics': diagnostics,
    'discoveryOutage': discoveryOutage?.name,
    'readingOutage': readingOutage?.name,
  };

  factory SourceCheckIsolateResult.fromMap(Map<String, dynamic> map) =>
      SourceCheckIsolateResult(
        stage: map['stage'] as String,
        message: map['message'] as String,
        isHealthy: map['isHealthy'] as bool,
        updatedSourceJson: Map<String, dynamic>.from(
          map['updatedSourceJson'] as Map,
        ),
        logs: List<String>.from(map['logs'] as List),
        diagnostics: List<String>.from(map['diagnostics'] as List),
        discoveryOutage: SiteOutage.values.asNameMap()[map['discoveryOutage']],
        readingOutage: SiteOutage.values.asNameMap()[map['readingOutage']],
      );
}

/// 校驗的背景環境自己出錯（worker 開不起來、跑到一半壞掉）：不是這個書源
/// 校驗逾時。
class SourceCheckBroken implements Exception {
  const SourceCheckBroken(this.cause);
  final Object cause;

  @override
  String toString() => '校驗環境出錯（${cause.runtimeType}）';
}

class SourceCheckIsolateHandle {
  /// 逾時或取消是 null；背景環境自己出錯時以 [SourceCheckBroken] 結束。
  final Future<SourceCheckIsolateResult?> result;
  final void Function() abort;

  const SourceCheckIsolateHandle({required this.result, required this.abort});
}

// ═══════════════════════════════════════════════════════════════════
//  Public API
// ═══════════════════════════════════════════════════════════════════

/// 開一個書源 worker（[SourceWorker]）校驗 [source]：和閱讀時一樣的環境，
/// 網頁渲染、Cloudflare 檢查、Cookie 與資料庫都交給主 isolate。到了
/// [timeout] 還沒做完就結束 worker，結果不再等它（[SourceWorker.kill]）。
/// 結果見 [SourceCheckIsolateHandle.result]。
///
/// 立刻交回 handle：還沒真的結束的臨時 worker 太多時，worker 要等名額才開
/// （[SourceWorker.maxTemporaryWorkers]），等的時候也能 abort；[timeout] 從
/// worker 開好才算。
///
/// [secrets] 是校驗紀錄的回應開頭截短前先遮掉的值（AI 修書源的開場校驗，
/// [SourceChecker]）。[openWorker] 給測試換掉。
Future<SourceCheckIsolateHandle> spawnSourceCheck(
  BookSource source,
  IsolateCheckConfig config,
  Duration timeout, {
  Set<String> secrets = const {},
  Future<SourceWorker> Function(CancelToken stop) openWorker = _openWorker,
}) async {
  final completer = Completer<SourceCheckIsolateResult?>();
  final stop = CancelToken();
  SourceWorker? worker;
  Timer? timer;
  // 呼叫端可能已經不等結果了（停止校驗）。
  completer.future.ignore();

  void end(void Function() complete) {
    if (completer.isCompleted) return;
    timer?.cancel();
    worker?.kill(StateError('書源校驗已結束'));
    stop.cancel();
    complete();
  }

  void finish(SourceCheckIsolateResult result) =>
      end(() => completer.complete(result));

  /// 還沒做完就不要了（逾時、停止校驗）：結果立刻交回，先叫 worker 斷開手上
  /// 的請求再結束它。直接結束的話，連線要等系統回收才關，網站照樣一直送。
  void abandon() {
    if (completer.isCompleted) return;
    timer?.cancel();
    stop.cancel();
    completer.complete(null);
    final stopping = worker;
    if (stopping == null) return;
    Timer(_disconnectGrace, () => stopping.kill(StateError('書源校驗已結束')));
  }

  void fail(Object error, StackTrace stack) =>
      end(() => completer.completeError(SourceCheckBroken(error), stack));

  Future<void> run() async {
    try {
      worker = await openWorker(stop);
    } catch (e, stack) {
      if (!stop.isCancelled) {
        AppLog.e('書源校驗 worker 開不起來（${e.runtimeType}）', stackTrace: stack);
      }
      fail(e, stack);
      return;
    }
    if (completer.isCompleted) {
      worker!.kill(StateError('書源校驗已結束'));
      return;
    }
    timer = Timer(timeout, abandon);
    try {
      final map = await worker!.run(
        _checkTask(source.toJson(), config.toMap(), secrets),
        cancelToken: stop,
      );
      finish(SourceCheckIsolateResult.fromMap(map));
    } on RuleJsResourceLimitException {
      // 書源的程式停不下來，worker 被換掉（[SourceWorker.run]）：是這個書源
      // 太久，和 [timeout] 到了一樣。
      abandon();
    } catch (error, stack) {
      // 記成錯誤（App 日誌；App 沒有閃退，不寫崩潰日誌）；結束 worker 的那
      // 一次不算。
      if (!completer.isCompleted) {
        AppLog.e('書源校驗失敗（${error.runtimeType}）', stackTrace: stack);
      }
      fail(error, stack);
    }
  }

  unawaited(run());
  return SourceCheckIsolateHandle(result: completer.future, abort: abandon);
}

/// 不要的校驗留多久給 worker 斷開請求；書源程式還在跑、收不到通知的，到了
/// 就直接結束。
const Duration _disconnectGrace = Duration(milliseconds: 200);

Future<SourceWorker> _openWorker(CancelToken stop) => SourceWorker.spawn(
  debugName: 'SourceCheck',
  withDictionaries: false,
  cancelToken: stop,
);

/// 在 worker 裡跑的校驗；只捕捉書源與設定的資料。
Future<Map<String, dynamic>> Function(CancelToken) _checkTask(
  Map<String, dynamic> sourceJson,
  Map<String, dynamic> configMap,
  Set<String> secrets,
) => (_) async {
  final checker = SourceChecker(
    source: BookSource.fromJson(sourceJson),
    config: IsolateCheckConfig.fromMap(configMap),
    secrets: secrets,
  );
  return (await checker.run()).toMap();
};

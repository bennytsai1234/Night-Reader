import 'dart:async';

import 'package:dio/dio.dart';
import 'package:night_reader/core/engine/source_isolate/source_isolate.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/exception/app_exception.dart';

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

  const SourceCheckIsolateResult({
    required this.stage,
    required this.message,
    required this.isHealthy,
    required this.updatedSourceJson,
    required this.logs,
    this.diagnostics = const [],
  });

  Map<String, dynamic> toMap() => {
    'stage': stage,
    'message': message,
    'isHealthy': isHealthy,
    'updatedSourceJson': updatedSourceJson,
    'logs': logs,
    'diagnostics': diagnostics,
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
      );
}

/// 校驗的背景環境自己出錯（worker 開不起來、跑到一半壞掉）：不是這個書源
/// 校驗逾時。
class SourceCheckBroken implements Exception {
  const SourceCheckBroken(this.cause);
  final Object cause;

  @override
  String toString() => '$cause';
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

  void finish(SourceCheckIsolateResult? result) =>
      end(() => completer.complete(result));

  void fail(Object error, StackTrace stack) =>
      end(() => completer.completeError(SourceCheckBroken(error), stack));

  Future<void> run() async {
    try {
      worker = await openWorker(stop);
    } catch (e, stack) {
      if (!stop.isCancelled) {
        AppLog.e('書源校驗 worker 開不起來: $e', error: e, stackTrace: stack);
      }
      fail(e, stack);
      return;
    }
    if (completer.isCompleted) {
      worker!.kill(StateError('書源校驗已結束'));
      return;
    }
    timer = Timer(timeout, () => finish(null));
    try {
      final map = await worker!.run(
        _checkTask(source.toJson(), config.toMap(), secrets),
      );
      finish(SourceCheckIsolateResult.fromMap(map));
    } on RuleJsResourceLimitException {
      // 書源的程式停不下來，worker 被換掉（[SourceWorker.run]）：是這個書源
      // 太久，和 [timeout] 到了一樣。
      finish(null);
    } catch (error, stack) {
      // 記成錯誤（App 日誌；App 沒有閃退，不寫崩潰日誌）；結束 worker 的那
      // 一次不算。
      if (!completer.isCompleted) {
        AppLog.e(
          '書源校驗失敗 [${source.bookSourceName}] '
          '(${source.bookSourceUrl})',
          error: error,
          stackTrace: stack,
        );
      }
      fail(error, stack);
    }
  }

  unawaited(run());
  return SourceCheckIsolateHandle(
    result: completer.future,
    abort: () => finish(null),
  );
}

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

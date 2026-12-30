import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:drift/isolate.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_js/flutter_js.dart'
    show JsInterruptFlag, JsRunWatch, QuickJsRuntime2;
import 'package:native_synchronization/mailbox.dart';
import 'package:native_synchronization/sendable.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/engine/js/js_extensions.dart';
import 'package:night_reader/core/engine/js/rule_js_budget.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/models/source/base_source.dart';
import 'package:night_reader/core/network/cloudflare.dart';
import 'package:night_reader/core/network/local_network.dart';
import 'package:night_reader/core/network/request_log.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/network/backstage_webview.dart';
import 'package:night_reader/core/utils/cache_manager.dart';
import 'package:night_reader/core/chinese/chinese_utils.dart';
import 'package:night_reader/core/network/cookie_store.dart';
import 'package:night_reader/core/network/network_service.dart';
import 'package:night_reader/core/network/concurrent_rate_limiter.dart';
import 'package:night_reader/core/network/response_limits.dart';
import 'package:night_reader/core/network/secret_text.dart';
import 'package:night_reader/core/source/source_interaction.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:night_reader/core/source/source_progress.dart';

import 'isolate_channel.dart';

part 'blocking_call.dart';

/// 書源 isolate：常駐的背景 isolate，書源的抓取與解析（含規則 JS）在這裡
/// 跑，主 isolate 只收結果，畫面不會被解析卡住（ADR 0028）。共有
/// [workerCount] 條，每條是一個 [SourceWorker]；規則 JS 等網路時那一條整條
/// 停住（[BlockingCall]，ADR 0034），其他條照常跑。
abstract final class SourceIsolate {
  /// 只在 App 的主 isolate 開（`main.dart`）。測試與 Workmanager 不開，
  /// [run] 原地執行。
  static bool enabled = false;

  /// 書源 isolate 的條數。規則 JS 等網路時整條停住，一條的話一個書源在等，
  /// 其他書源全部排隊；搜尋一次上百個書源，等的時間會疊起來。每條約多
  /// 1MB（幾乎都是繁簡字典）。手機多半八核，畫面、繪製、資料庫、網路
  /// （[SourceIo]）各佔一條，留四條給書源。
  static const int workerCount = 4;

  static List<Future<SourceWorker?>>? _workers;
  static int _nextUnkeyed = 0;

  /// 開始開書源 isolate（[enabled] 時），不等它開好，[run] 會等。開不起來
  /// 的那一條記下原因，送到那一條的工作改回主 isolate 執行。[database]
  /// 預設為主 isolate 的資料庫；[databaseFile] 是它的檔案，網路 isolate
  /// 用它另開一條連線（見 [SourceIo]），沒給時（例如測試的記憶體資料庫）
  /// 改連同一個。給了 [database] 的，要先開過（查詢過一次）再呼叫。
  static void start({
    Future<DriftIsolate>? database,
    Future<String?>? databaseFile,
  }) {
    if (!enabled || _workers != null) return;
    SourceIo.configure(
      database: database,
      databaseFile:
          databaseFile ?? (database == null ? AppDatabase.sharedFile : null),
    );
    // 先在主 isolate 把資料庫開好：版本升級（migration）跑完，網路 isolate
    // 另開的連線才不會碰到升級到一半的資料庫，也不必先經過 drift isolate
    // 確認（那會排在書源 isolate 的交易後面，見 [SourceIo]）。
    final opened = database == null
        ? AppDatabase().customSelect('SELECT 1').get()
        : Future<void>.value();
    final workers = <Future<SourceWorker?>>[];
    _workers = workers;
    for (var i = 0; i < workerCount; i++) {
      workers.add(_spawnWorker(workers, i, opened, database));
    }
  }

  /// 開 [workers] 的第 [index] 條。開好的那條結束了（當掉、規則把它弄壞）
  /// 就在原位補開一條，比照網路 isolate（[SourceIo]）：常駐的只有
  /// [workerCount] 條，少一條就有四分之一的書源工作永遠等不到回覆。
  static Future<SourceWorker?> _spawnWorker(
    List<Future<SourceWorker?>> workers,
    int index,
    Future<void> opened,
    Future<DriftIsolate>? database,
  ) => opened
      .then(
        (_) => SourceWorker._spawn(
          debugName: 'SourceIsolate ${index + 1}',
          role: _Role.source,
          withDictionaries: true,
          database: database,
          temporary: false,
        ),
      )
      .then<SourceWorker?>(
        (worker) {
          worker._onExit = () {
            // 結束書源 isolate（[stop]）時不補。
            if (!identical(_workers, workers)) return;
            AppLog.w('第 ${index + 1} 條書源 isolate 結束了，補開一條');
            workers[index] = _spawnWorker(
              workers,
              index,
              Future<void>.value(),
              database,
            );
          };
          return worker;
        },
        onError: (Object error, StackTrace stackTrace) {
          AppLog.e(
            '第 ${index + 1} 條書源 isolate 開不起來，送到這條的書源工作改在主 '
            'isolate 執行: $error',
            error: error,
            stackTrace: stackTrace,
          );
          return null;
        },
      );

  /// 在書源 isolate 執行 [task] 並傳回結果；沒開時原地執行。[task] 拿到的
  /// [CancelToken] 屬於執行它的 isolate，[cancelToken] 取消時跟著取消。
  /// 錯誤照原樣丟出（送不回來時見 [IsolateTaskError]）。
  ///
  /// [affinity] 相同的工作送到同一條：同一個書源的工作共用那條的 jsLib 與
  /// 規則引擎快取；下載一輪的書與章節只存在規劃它的那一條。沒給時輪流送。
  ///
  /// [onProgress] 收工作一邊跑一邊交回的紀錄（[reportSourceProgress]），在
  /// 呼叫 [run] 的 Zone 裡執行，一筆一筆照順序，都在結果之前。
  ///
  /// [task] 連同它捕捉的變數會複製到書源 isolate，要在只捕捉書源、書籍與
  /// 字串這類資料的地方建立（例如頂層函式），不能捕捉頁面、回呼或資料庫
  /// 連線。
  static Future<R> run<R>(
    Future<R> Function(CancelToken cancelToken) task, {
    String? affinity,
    CancelToken? cancelToken,
    void Function(Object entry)? onProgress,
  }) async {
    final workers = _workers;
    final index = workers == null
        ? 0
        : (affinity?.hashCode ?? _nextUnkeyed++) % workers.length;
    final worker = workers == null ? null : await workers[index];
    if (worker == null) {
      // 測試多半不開書源 isolate；照樣試送一次，捕捉了送不出去的東西時
      // 在測試裡就失敗，不等到 App 裡才改回主 isolate。
      assert(_sendable(task));
      return _runInPlace(task, cancelToken, onProgress);
    }
    try {
      return await worker.run(
        task,
        cancelToken: cancelToken,
        onProgress: onProgress,
      );
    } on _TaskNotSendable catch (e) {
      assert(_sendable(task));
      AppLog.e('書源工作送不進書源 isolate，改在主 isolate 執行: ${e.error}', error: e.error);
      return _runInPlace(task, cancelToken, onProgress);
    } on SourceWorkerExited {
      // 拿到的那條結束了（當掉、被看門狗換掉）：補開的那條再送一次，只送
      // 一次。被判定跑太久的那件工作本身不在這裡（它以上限的錯誤失敗）。
      final again = identical(_workers, workers) ? await workers![index] : null;
      if (again == null || identical(again, worker)) rethrow;
      return again.run(task, cancelToken: cancelToken, onProgress: onProgress);
    }
  }

  /// 測試用：結束書源 isolate 與網路 isolate，回到原地執行。
  @visibleForTesting
  static Future<void> stop() async {
    final workers = _workers;
    _workers = null;
    for (final worker in await Future.wait(
      workers ?? const <Future<SourceWorker?>>[],
    )) {
      worker?.kill(StateError('書源 isolate 已結束'));
    }
    await SourceIo.stop();
  }
}

/// 網路 isolate：替停住的書源 isolate 做要等的事（[BlockingCall]）——網路、
/// 快取與 Cookie 的資料庫讀取、平台的檔案路徑。它自己從不停住，也不跑規則
/// JS，所以停住的那一條等得到它（ADR 0034）。
///
/// 資料庫另開一條連線（[_databaseFile]）：drift 的交易進行中，同一個 drift
/// isolate 的其他查詢都要等它結束；停住的書源 isolate 手上若有一段交易，
/// 它等的讀取又排在這段交易後面，兩邊就互相等死。
abstract final class SourceIo {
  static Future<DriftIsolate>? _database;
  static Future<String?>? _databaseFile;
  static Future<SourceWorker>? _worker;

  static void configure({
    Future<DriftIsolate>? database,
    Future<String?>? databaseFile,
  }) {
    _database = database;
    _databaseFile = databaseFile;
  }

  /// 第一次有書源 isolate 停住時才開；結束了（例如當掉）下一次再開。
  static Future<SourceWorker> get worker => _worker ??= () async {
    try {
      final worker = await SourceWorker._spawn(
        debugName: 'SourceIo',
        role: _Role.io,
        withDictionaries: false,
        temporary: false,
        database: _database,
        databaseFile: await _databaseFile,
      );
      worker._onExit = () => _worker = null;
      return worker;
    } catch (_) {
      _worker = null;
      rethrow;
    }
  }();

  static Future<void> stop() async {
    final worker = _worker;
    _worker = null;
    try {
      (await worker)?.kill(StateError('網路 isolate 已結束'));
    } catch (_) {
      // 本來就沒開起來。
    }
  }
}

/// 送一次 [task] 給自己，看它連同捕捉的變數能不能跨 isolate；不能時丟出
/// 錯誤，指出要改在只捕捉資料的頂層函式裡建立。
bool _sendable(Object task) {
  final port = RawReceivePort();
  try {
    port.sendPort.send(task);
    return true;
  } on ArgumentError catch (e) {
    throw ArgumentError(
      '送進書源 isolate 的工作捕捉了不能跨 isolate 的東西，要在只捕捉資料的'
      '頂層函式裡建立：$e',
    );
  } finally {
    port.close();
  }
}

/// 執行書源工作的背景 isolate。主 isolate 替它做只有主 isolate 能做的事：
///
/// - 資料庫：兩邊連到同一個 drift isolate（[AppDatabase.sharedIsolate]）。
/// - Cookie 檔與書源限流：在主 isolate；這裡的請求經由 [_MainCookieJar]、
///   [_MainRateLimits] 交給主 isolate。worker 可能被一段同步的規則 JS 佔住
///   好幾秒，擁有者放在這裡的話，主 isolate 上的請求都得等它。
/// - WebView（渲染網頁、通過 Cloudflare 檢查）：平台訊息只送到主
///   isolate，交給主 isolate。
/// - 紀錄：送回主 isolate（[AppLog.delegate]），未接住的錯誤寫進
///   主 isolate 的 App 日誌（錯誤）。
/// - 快取與 Cookie 的記憶體層：每個 isolate 各一份，寫入轉送給其他所有
///   isolate。
///
/// - 規則 JS 要等的呼叫：worker 整條停住，交給網路 isolate（[SourceIo]）
///   做，結果由主 isolate 放進 worker 的 [_replies]（[BlockingCall]）。
///
/// 書源 isolate 是常駐的 worker；書源校驗每個書源開一個，逾時就結束它。
/// 結束時手上的工作立刻以失敗結束，正在跑的規則 JS 在下一個檢查點停下，
/// isolate 等這段程式回到 Dart 才結束（見 [kill]）；iOS 的規則 JS 停不下來，
/// 等它自己跑完。還沒真的結束的臨時 worker 有上限（[maxTemporaryWorkers]）。
final class SourceWorker {
  SourceWorker._(
    this._isolate,
    this._channel,
    this._inbox,
    this._errors,
    this._replies,
    this._interrupt,
    this._watch,
  );

  final Isolate _isolate;
  final IsolateChannel _channel;
  final ReceivePort _inbox;
  final ReceivePort _errors;
  int _nextTaskId = 0;
  bool _killed = false;

  /// 結束了（被 [kill]、看門狗換掉或自己當掉）：再 [run] 只會失敗，要用就
  /// 另開一個。
  bool get exited => _killed;

  /// 停住的 worker 從這裡拿回結果。由主 isolate 建立與擁有：worker 被結束
  /// 時網路 isolate 可能還在做它的事，信箱的記憶體不能跟著 worker 釋放。
  final Mailbox _replies;

  /// [kill] 時舉起，worker 裡正在跑的規則 JS 在下一個檢查點停下、回到 Dart，
  /// isolate 才結束得了（寫成無窮迴圈的也是）。由主 isolate 建立與擁有，
  /// isolate 真的結束後才釋放。規則 JS 停不下來的平台（iOS）是 null。
  final JsInterruptFlag? _interrupt;

  /// worker 正在跑的規則 JS 最晚該停的時間與工作編號（書源 isolate 寫，
  /// [RuleJsBudget.onCompute]）。看門狗（[_watchdog]）讀它：過了
  /// [watchdogGrace] 還在跑，就是停不下來（iOS 的 JavaScriptCore 不能中途停，
  /// QuickJS 的中斷失靈時也一樣），換掉整條 worker。網路 isolate 是 null。
  final JsRunWatch? _watch;
  Timer? _watchdog;

  /// 看門狗多久看一次。
  @visibleForTesting
  static Duration watchdogInterval = const Duration(seconds: 5);

  /// 規則的純 JS 過了上限（[RuleJsBudget.computeLimit]）再等多久還沒停，
  /// 看門狗才結束 worker。QuickJS 在上限一到就停下，這段時間留給被停下的
  /// 規則收尾（丟掉 JS 環境、交回錯誤）；慢的手機也用不到幾秒，取 10 秒。
  /// 加上看門狗的間隔，停不下的規則最晚在上限後 15 秒讓出 worker。
  @visibleForTesting
  static Duration watchdogGrace = const Duration(seconds: 10);

  /// 看門狗判定跑太久的工作（[run] 的編號）；它以上限的錯誤失敗、不重送。
  int? _overrunTask;

  /// worker 現在停住等的那一次呼叫。停住的 worker 不會再發，所以同時只有
  /// 一次。
  _Blocked? _blocked;

  /// isolate 結束（當掉或被結束）時呼叫一次。
  void Function()? _onExit;

  /// 臨時 worker 被結束後 [stuckWorkerGrace] 還沒真的結束時呼叫（讓出名額）。
  void Function()? _onStuck;
  Timer? _stuck;

  /// 這個 worker 借走、還沒交回的限流紀錄；結束 worker 時一併交回，否則
  /// 固定間隔限流的書源之後的請求會一直排隊。
  final Set<int> _tickets = {};

  /// 這個 worker 還在排隊等的限流名額；它說不等了就取消，不讓沒人要的排在
  /// 前面。
  final Map<int, CancelToken> _rateWaits = {};

  /// 活著的 worker；主 isolate 的記憶體寫入轉送給它們。
  static final Set<SourceWorker> _live = {};

  /// worker 借走、還沒交回的限流紀錄。worker 停住時它的紀錄提早交回，
  /// 這裡留著 null，之後真的交回時什麼都不做。
  static final Map<int, ConcurrentRecord?> _rateTickets = {};
  static int _nextRateTicket = 0;
  static int _nextBlockedCall = 0;

  /// 開一個臨時的 worker（書源校驗每個書源一個、AI 修書源的工具、登入），
  /// 等它連上資料庫、網路設定好才傳回。[withDictionaries] 為 false 時不載入
  /// 繁簡字典（校驗用，省下每個書源解析一次字典），`java.t2s` 這類轉換原樣
  /// 返回。
  ///
  /// 同時存在的臨時 worker 最多 [maxTemporaryWorkers] 條，滿了就等前面的
  /// 真的結束才開；[cancelToken] 取消時不再等，丟出取消的錯誤。
  static Future<SourceWorker> spawn({
    required String debugName,
    required bool withDictionaries,
    Future<DriftIsolate>? database,
    CancelToken? cancelToken,
  }) => _spawn(
    debugName: debugName,
    role: _Role.source,
    withDictionaries: withDictionaries,
    database: database,
    temporary: true,
    cancelToken: cancelToken,
  );

  /// 同時存在的臨時 worker（[spawn]）最多幾條。算到 isolate 真的結束為止，
  /// 不是到 [kill]：被結束時卡在規則 JS 裡的 worker 要等那段跑完才結束，
  /// 只算還在做事的話，一批校驗裡好幾個卡住的書源會讓 isolate 越開越多
  /// （CPU、耗電、記憶體）。校驗同時 8 個；修復異常書源的網站檢查、AI
  /// 修書源的工具、登入同時用時排隊。
  @visibleForTesting
  static int maxTemporaryWorkers = 12;

  /// 被結束的臨時 worker 最多佔名額多久。規則 JS 停不下來時（iOS 的
  /// JavaScriptCore 不能中途停；卡在 Dart 的正規表示式裡也停不了）它永遠
  /// 不結束，一直佔著的話，累積到上限後校驗、AI 修書源、登入全部停住、沒有
  /// 提示；到時就記下來、讓出名額，那條 isolate 照樣留著。
  @visibleForTesting
  static Duration stuckWorkerGrace = const Duration(seconds: 60);

  /// 開了、還沒真的結束的臨時 worker 數。
  static int _temporaryAlive = 0;

  /// 等名額的；有 worker 真的結束時全部叫醒，各自再看一次。
  static final Set<Completer<void>> _placeWaiters = {};

  @visibleForTesting
  static int get waitingForPlace => _placeWaiters.length;

  static Future<void> _takePlace(CancelToken? cancelToken) async {
    while (_temporaryAlive >= maxTemporaryWorkers) {
      if (cancelToken?.cancelError case final cancelled?) throw cancelled;
      final waiter = Completer<void>();
      _placeWaiters.add(waiter);
      try {
        await Future.any([waiter.future, ?cancelToken?.whenCancel]);
      } finally {
        _placeWaiters.remove(waiter);
      }
    }
    if (cancelToken?.cancelError case final cancelled?) throw cancelled;
    _temporaryAlive++;
  }

  static void _releasePlace() {
    _temporaryAlive--;
    final waiters = [..._placeWaiters];
    _placeWaiters.clear();
    for (final waiter in waiters) {
      waiter.complete();
    }
  }

  /// [databaseFile] 只給網路 isolate：另開一條連到這個檔案的連線，不排在
  /// drift isolate 的交易後面（見 [SourceIo]）。
  ///
  /// [temporary] 的佔一個臨時 worker 的名額，到 isolate 真的結束才還
  /// （[maxTemporaryWorkers]）。
  static Future<SourceWorker> _spawn({
    required String debugName,
    required _Role role,
    required bool withDictionaries,
    required bool temporary,
    Future<DriftIsolate>? database,
    String? databaseFile,
    CancelToken? cancelToken,
  }) async {
    if (temporary) await _takePlace(cancelToken);
    var holdsPlace = temporary;
    void givePlaceBack() {
      if (!holdsPlace) return;
      holdsPlace = false;
      _releasePlace();
    }

    final inbox = ReceivePort('$debugName main');
    final errors = ReceivePort('$debugName errors');
    final exit = ReceivePort('$debugName exit');
    errors.listen(_recordUncaughtError);
    final remote = Completer<SendPort>();
    IsolateChannel? channel;
    inbox.listen((message) {
      if (!remote.isCompleted) {
        remote.complete(message as SendPort);
        return;
      }
      channel?.receive(message);
    });
    JsInterruptFlag? interrupt;
    JsRunWatch? watch;
    final Isolate isolate;
    try {
      interrupt = role == _Role.source && JsInterruptFlag.supported
          ? JsInterruptFlag()
          : null;
      watch = role == _Role.source ? JsRunWatch() : null;
      isolate = await Isolate.spawn(
        _main,
        inbox.sendPort,
        debugName: debugName,
        // 規則 JS 留下的非同步錯誤不能讓 worker 結束，否則之後的書源工作
        // 都等不到回覆。
        errorsAreFatal: false,
        onError: errors.sendPort,
        onExit: exit.sendPort,
      );
    } catch (_) {
      inbox.close();
      errors.close();
      exit.close();
      interrupt?.free();
      watch?.free();
      givePlaceBack();
      rethrow;
    }
    SourceWorker? created;
    var exitedEarly = false;
    // 開好之前就結束的（送出連線前當掉）也要還名額、釋放旗標。
    exit.listen((_) {
      exit.close();
      final worker = created;
      if (worker == null) {
        exitedEarly = true;
        inbox.close();
        errors.close();
        remote.future.ignore();
        if (!remote.isCompleted) {
          remote.completeError(StateError('$debugName 開不起來'));
        }
      } else {
        worker.kill(SourceWorkerExited('$debugName 已結束'));
        worker._stuck?.cancel();
      }
      // isolate 已經不在了，沒有人會再讀它。
      interrupt?.free();
      watch?.free();
      givePlaceBack();
    });
    late final SourceWorker worker;
    channel = IsolateChannel(
      await remote.future,
      onRequest: (request) => _answerWorker(worker, request),
      onNotice: (notice) => _onWorkerNotice(worker, notice),
    );
    worker = created = SourceWorker._(
      isolate,
      channel,
      inbox,
      errors,
      Mailbox(),
      interrupt,
      watch,
    );
    if (exitedEarly) {
      worker.kill(StateError('$debugName 開不起來'));
      throw StateError('$debugName 開不起來');
    }
    if (temporary) {
      worker._onStuck = () {
        AppLog.w(
          '$debugName 結束 ${stuckWorkerGrace.inSeconds} 秒後還沒停下'
          '（規則卡住、停不下來），不再佔臨時 worker 的名額',
        );
        givePlaceBack();
      };
    }
    _live.add(worker);
    _installMainMirrors();
    try {
      await channel.request(
        _Initialize(
          role: role,
          databasePort:
              (await (database ?? AppDatabase.sharedIsolate)).connectPort,
          databaseFile: databaseFile,
          interruptFlag: interrupt?.address,
          runWatch: watch?.address,
          replies: role == _Role.source ? worker._replies.asSendable : null,
          rootToken: RootIsolateToken.instance,
          dictionaries: withDictionaries ? await _dictionaries() : null,
          storageRoots: await _storageRoots(),
          webViewUserAgent: WebViewUserAgent.value,
          webViewUserAgentSites: WebViewUserAgent.sites,
        ),
      );
    } catch (_) {
      worker.kill(StateError('$debugName 開不起來'));
      rethrow;
    }
    return worker;
  }

  /// 在 worker 執行 [task] 並傳回結果。[task] 拿到的 [CancelToken] 屬於
  /// worker，[cancelToken] 取消時跟著取消。[onProgress] 同
  /// [SourceIsolate.run]：worker 停住等網路時，網路 isolate 記下的紀錄也當下
  /// 交過來；工作結束（或 worker 被結束）後才到的不交。
  Future<R> run<R>(
    Future<R> Function(CancelToken cancelToken) task, {
    CancelToken? cancelToken,
    void Function(Object entry)? onProgress,
  }) async {
    if (cancelToken?.cancelError case final error?) throw error;
    final id = _nextTaskId++;
    // 在草稿裡送出的工作，到了 worker 也在同一份草稿裡跑（AI 修書源的試抓、
    // 解析、校驗，[BaseSource.inDraftVariables]）。
    final draft = BaseSource.draftVariables;
    var run = draft == null ? task : _inDraft(draft, task);
    // 送出的書源工作能不能連區域網路，到了 worker 照樣（ADR 0089）。
    if (SourceNetPolicy.current case final policy?) {
      run = _inNetPolicy(policy, run);
    }
    // 呼叫端只等一段時間的（搜尋、書源校驗），worker 上的規則照樣不超過它
    // （[RuleJsBudget.limitStage]）。
    if (RuleJsBudget.stageWindow case final window?) {
      run = _inStage(window, run);
    }
    final Future<Object?> result;
    try {
      result = _channel.request(
        _RunTask(id, run, progress: onProgress != null),
      );
    } on ArgumentError catch (e) {
      throw _TaskNotSendable(e);
    }
    _running[id] = (token: cancelToken, progress: _bound(onProgress));
    // 同一條上可以有多件工作，直到最後一件真的交回結果才停下檢查。
    if (_watch != null && !_killed) {
      _watchdog ??= Timer.periodic(watchdogInterval, (_) => _checkWatch());
    }
    final cancellation = cancelToken == null
        ? null
        : _listenForCancel(id, cancelToken);
    try {
      return await result as R;
    } on SourceWorkerExited {
      if (id == _overrunTask) {
        throw RuleJsResourceLimitException(RuleJsLimit.time);
      }
      rethrow;
    } finally {
      _running.remove(id);
      if (_running.isEmpty) {
        _watchdog?.cancel();
        _watchdog = null;
      }
      unawaited(cancellation?.cancel());
    }
  }

  /// 看門狗：worker 正在跑的規則 JS 過了該停的時間再 [watchdogGrace] 還沒
  /// 停（[_watch]），就是停不下來：那件工作以「書源程式執行太久」失敗，
  /// worker 結束（常駐的由 [SourceIsolate] 補開一條，其他工作改送過去）。
  /// 卡住的 isolate 停不下，只能留著；它不再佔著書源工作的位置。
  void _checkWatch() {
    final watch = _watch;
    if (watch == null || _killed) return;
    final stopBy = watch.stopBy;
    // worker 同時在寫：讀的途中規則剛好跑完時讀到 0，是沒在跑，不是早就過了
    // 時間。
    if (stopBy == null || stopBy == 0) return;
    final now = DateTime.now().microsecondsSinceEpoch;
    if (now < stopBy + watchdogGrace.inMicroseconds) return;
    final owner = watch.owner;
    // 剛好停下、換成下一件的不算：再讀一次還是同一個時間，才是這一件卡住。
    if (watch.stopBy != stopBy) return;
    _overrunTask = owner - 1;
    AppLog.w('書源程式執行太久、停不下來，換掉這條書源 isolate');
    kill(SourceWorkerExited('書源程式執行太久，書源 isolate 已換掉'));
  }

  /// 工作完成就移除。停在同步呼叫裡的 worker 收不到取消通知，主 isolate
  /// 直接看這一輪的 token，醒來後再發的請求也不會送出。
  final _running =
      <int, ({CancelToken? token, void Function(Object)? progress})>{};

  // 搜尋會把同一個取消訊號交給很多工作。每個訊號只等一次 Future，
  // 各工作只在執行中訂閱，才不會把已結束的工作一路留到搜尋取消。
  final _cancellations = Expando<Stream<DioException>>();

  StreamSubscription<DioException> _listenForCancel(int id, CancelToken token) {
    final events = _cancellations[token] ??= token.whenCancel
        .asStream()
        .asBroadcastStream();
    return events.listen((_) {
      if (_killed) return;
      _channel.notify(_CancelTask(id));
      final blocked = _blocked;
      if (blocked != null && blocked.taskId == id) blocked.cancel();
    });
  }

  /// 結束 worker：還在等的工作立刻以 [error] 結束，isolate 等它手上這段
  /// 同步的程式（規則 JS）跑完才真的結束。
  ///
  /// 不能用 [Isolate.immediate]：規則 JS 跑在 QuickJS 的原生程式裡，常常
  /// 回呼 Dart（`java.*`、`source.*` 這類）；isolate 在回呼中途被結束，
  /// QuickJS 下一次回呼就進到已經不在的 isolate，整個 App 原生閃退
  /// （2026-11-11 beta.73 在修書源時按停止的閃退）。改成舉起停止旗標
  /// （[_interrupt]）：QuickJS 自己在檢查點停下、丟錯回到 Dart，這段程式
  /// 跑完就輪到結束。
  void kill(Object error) {
    if (_killed) return;
    _killed = true;
    _watchdog?.cancel();
    _interrupt?.raise();
    if (_onStuck case final onStuck?) {
      _stuck = Timer(stuckWorkerGrace, onStuck);
    }
    _live.remove(this);
    if (_live.isEmpty) _uninstallMainMirrors();
    for (final ticket in _tickets) {
      ConcurrentRateLimiter.release(_rateTickets.remove(ticket));
    }
    _tickets.clear();
    // 還在排隊的沒有人要了，不再佔後面的名額。
    for (final waiting in _rateWaits.values.toList()) {
      waiting.cancel();
    }
    _blocked?.cancel();
    _running.clear();
    // 停在原生的等待裡時 isolate 結束不了；關掉信箱叫醒它。
    _replies.close();
    _channel.close(error);
    _isolate.kill(priority: Isolate.beforeNextEvent);
    _inbox.close();
    _errors.close();
    _onExit?.call();
  }

  /// worker 停住了：交給網路 isolate 做 [block]，把結果放進 [_replies]。
  /// 規則給了時間（[_Block.timeLimit]）時，到了就取消這件事、先叫醒 worker。
  Future<void> _serveBlock(_Block block) async {
    final call = _Blocked(block.taskId, _nextBlockedCall++);
    _blocked = call;
    _releaseTicketsWhileBlocked();
    final timeLimit = block.timeLimit;
    final timer = timeLimit == null
        ? null
        : Timer(timeLimit, () {
            _answer(
              call,
              _Outcome.failure(
                RuleJsResourceLimitException(RuleJsLimit.time),
                null,
              ),
            );
            call.cancel();
          });
    Uint8List outcome;
    try {
      final running = _running[block.taskId];
      if (running?.token?.isCancelled ?? false) throw _cancelled();
      final io = await SourceIo.worker;
      // 開網路 isolate 的這段時間裡被取消了。
      if (call.cancelled || (running?.token?.isCancelled ?? false)) {
        throw _cancelled();
      }
      call.io = io;
      final reply = await io._channel.request(
        _Perform(
          call.id,
          block.task,
          netPolicy: block.netPolicy,
          requestLog: block.requestLog,
          progress:
              (block.requestLog?.live ?? false) && running?.progress != null,
        ),
      );
      outcome = (reply as TransferableTypedData).materialize().asUint8List();
    } catch (error) {
      outcome = _Outcome.failure(error, null);
    }
    timer?.cancel();
    _answer(call, outcome);
  }

  /// 把 [call] 的結果交給停住的 worker，只交一次：時間到先交了的，之後
  /// 網路 isolate 的回覆不再放進信箱（worker 那時可能停在下一次呼叫上）。
  void _answer(_Blocked call, Uint8List outcome) {
    if (call.answered) return;
    call.answered = true;
    if (identical(_blocked, call)) _blocked = null;
    if (_killed) return;
    _replies.put(outcome);
  }

  static DioException _cancelled() => DioException(
    requestOptions: RequestOptions(),
    type: DioExceptionType.cancel,
    error: '已取消',
  );

  /// 停住的 worker 手上的限流名額先交回：它在等的請求可能正是同一個書源，
  /// 名額卻被它自己凍住的另一個請求佔著，網路 isolate 永遠借不到。被凍住
  /// 的那些請求多半已經送出，回應躺在 worker 的連線裡等它醒來。
  void _releaseTicketsWhileBlocked() {
    for (final ticket in _tickets) {
      ConcurrentRateLimiter.release(_rateTickets[ticket]);
      _rateTickets[ticket] = null;
    }
  }

  // ── 主 isolate 一次讀好、給每個 worker 的資源 ──────────────────────

  static Future<List<String>?>? _dictionariesFuture;
  static Future<StorageRoots>? _storageRootsFuture;

  /// 路徑不會變，問一次就好：書源校驗每個書源開一個 worker。
  static Future<StorageRoots> _storageRoots() =>
      _storageRootsFuture ??= AppStoragePaths.roots();

  static Future<List<String>?> _dictionaries() =>
      _dictionariesFuture ??= _loadOrNull(
        () => Future.wait(
          ChineseUtils.dictionaryAssetPaths.map(rootBundle.loadString),
        ),
      );

  /// 讀不到（例如測試沒有這個資源）時給 null：繁簡轉換原樣返回，其他照常。
  static Future<T?> _loadOrNull<T>(Future<T> Function() load) async {
    try {
      return await load();
    } catch (e) {
      AppLog.w('書源 worker 的資源讀不到: $e');
      return null;
    }
  }

  static void _recordUncaughtError(Object? message) {
    if (message is! List || message.isEmpty) return;
    final error = '${message[0]}';
    final stack = message.length > 1 ? message[1]?.toString() : null;
    final stackTrace = stack == null || stack.isEmpty
        ? null
        : StackTrace.fromString(stack);
    // 書源 isolate 照跑、App 沒有閃退：記成錯誤（App 日誌），不寫崩潰日誌。
    AppLog.e('書源 isolate 未處理的錯誤: $error', stackTrace: stackTrace);
  }

  // ── 主 isolate 替 worker 做的事 ────────────────────────────────────

  static Future<Object?> _answerWorker(
    SourceWorker from,
    Object request,
  ) async {
    switch (request) {
      case final BackstageWebView webView:
        return webView.getStrResponse();
      case _Clearance(:final uri, :final policy, :final userAgent):
        return CloudflareClearance.clear(
          uri,
          policy: policy,
          userAgent: userAgent,
        );
      case _ClearanceRejected(:final uri, :final policy, :final userAgent):
        await CloudflareClearance.markRejected(uri, policy, userAgent);
        return null;
      case _ClearanceAccepted(:final uri, :final userAgent):
        await CloudflareClearance.markAccepted(uri, userAgent);
        return null;
      case final SourceInteractionRequest interaction:
        return SourceInteraction.serve(interaction);
      case _CookieJarLoad(:final uri):
        return NetworkService().cookieJar.loadForRequest(uri);
      case _CookieJarSave(:final uri, :final cookies):
        await NetworkService().cookieJar.saveFromResponse(uri, cookies);
        return null;
      case _CookieJarDelete(:final uri, :final withDomainSharedCookie):
        final jar = NetworkService().cookieJar;
        if (uri == null) {
          await jar.deleteAll();
        } else {
          await jar.delete(uri, withDomainSharedCookie);
        }
        return null;
      case _RateAcquire(:final id, :final key, :final concurrentRate):
        final waiting = from._rateWaits[id] = CancelToken();
        final ConcurrentRecord? record;
        try {
          record = await ConcurrentRateLimiter.acquire(
            key,
            concurrentRate,
            cancelToken: waiting,
          );
        } finally {
          from._rateWaits.remove(id);
        }
        if (from._killed) {
          // 排隊時 worker 已經結束，沒有人會交回。
          ConcurrentRateLimiter.release(record);
          throw StateError('書源 worker 已結束');
        }
        final ticket = _nextRateTicket++;
        from._tickets.add(ticket);
        // 排到時 worker 停住了：它收不到這張票，名額照停住的規則先交回。
        if (from._blocked != null) {
          ConcurrentRateLimiter.release(record);
          _rateTickets[ticket] = null;
        } else {
          _rateTickets[ticket] = record;
        }
        return ticket;
    }
    throw UnsupportedError('Unknown source worker request: $request');
  }

  static void _onWorkerNotice(SourceWorker from, Object notice) {
    switch (notice) {
      case final _Block block:
        unawaited(from._serveBlock(block));
      case _Progress(:final taskId, :final entry):
        from._running[taskId]?.progress?.call(entry);
      case _PerformProgress(:final callId, :final entry):
        // 網路 isolate 替停住的 worker 做事時記下的：交給停住的那個工作。
        for (final worker in _live) {
          final blocked = worker._blocked;
          if (blocked == null || blocked.id != callId) continue;
          worker._running[blocked.taskId]?.progress?.call(entry);
          return;
        }
      case _Log(
        :final message,
        :final error,
        :final stackTrace,
        :final isError,
      ):
        AppLog.put(
          message,
          error: error,
          stackTrace: stackTrace == null
              ? null
              : StackTrace.fromString(stackTrace),
          isError: isError,
        );
      case _RateCancel(:final id):
        from._rateWaits[id]?.cancel();
      case _RateRelease(:final ticket):
        from._tickets.remove(ticket);
        ConcurrentRateLimiter.release(_rateTickets.remove(ticket));
      case final SourceMessage message:
        SourceInteraction.deliver(message);
      case _CacheWrite(:final key, :final value, :final deadline):
        CacheManager().applyMirroredWrite(key, value, deadline);
        _notifyWorkers(notice, except: from);
      case _CookieWrite(:final domain, :final cookie):
        CookieStore().applyMirroredWrite(domain, cookie);
        _notifyWorkers(notice, except: from);
      case _SecretsNoted(:final values):
        noteSecrets(values);
    }
  }

  static void _installMainMirrors() {
    CacheManager.onMemoryWrite = (key, value, deadline) =>
        _notifyWorkers(_CacheWrite(key, value, deadline));
    CookieStore.onMemoryWrite = (domain, cookie) =>
        _notifyWorkers(_CookieWrite(domain, cookie));
    WebViewUserAgent.onChanged = (userAgent) =>
        _notifyWorkers(_UserAgent(userAgent));
    WebViewUserAgent.onSiteAdded = (site) =>
        _notifyWorkers(_UserAgentSite(site));
  }

  static void _uninstallMainMirrors() {
    CacheManager.onMemoryWrite = null;
    CookieStore.onMemoryWrite = null;
    WebViewUserAgent.onChanged = null;
    WebViewUserAgent.onSiteAdded = null;
  }

  static void _notifyWorkers(Object notice, {SourceWorker? except}) {
    for (final worker in _live) {
      if (identical(worker, except)) continue;
      _tryNotify(worker._channel, notice);
    }
  }
}

/// [task] 在草稿 [draft] 裡跑（[BaseSource.inDraftVariables]）。寫成頂層函式：
/// 包裝只捕捉 [draft] 與 [task]，送得進 worker。
Future<R> Function(CancelToken) _inDraft<R>(
  String draft,
  Future<R> Function(CancelToken cancelToken) task,
) =>
    (token) => BaseSource.inDraftVariables(draft, () => task(token));

/// [task] 在書源的連線規則 [policy] 裡跑（[SourceNetPolicy.run]）。寫成頂層
/// 函式，理由同 [_inDraft]。
Future<R> Function(CancelToken) _inNetPolicy<R>(
  SourceNetPolicy policy,
  Future<R> Function(CancelToken cancelToken) task,
) =>
    (token) => SourceNetPolicy.run(policy, () => task(token));

/// [task] 在開始與結束時間是 [window] 的一段工作裡跑
/// （[RuleJsBudget.untilDeadline]）。寫成頂層函式，理由同 [_inDraft]。
Future<R> Function(CancelToken) _inStage<R>(
  StageWindow window,
  Future<R> Function(CancelToken cancelToken) task,
) =>
    (token) => RuleJsBudget.untilDeadline(window, () => task(token));

/// 送去的書源 isolate 結束了（當掉、被看門狗換掉），工作沒有跑完。常駐的
/// 那幾條由 [SourceIsolate.run] 換到補開的那條再送一次。
final class SourceWorkerExited implements Exception {
  const SourceWorkerExited(this.message);

  final String message;

  @override
  String toString() => message;
}

/// [SourceWorker.run] 的工作連同捕捉的變數送不進 worker。
final class _TaskNotSendable implements Exception {
  const _TaskNotSendable(this.error);

  final ArgumentError error;
}

/// 正在執行的書源工作的取消訊號。規則 JS 自己發的請求（`java.ajax` 這類）
/// 和規則裡的資源載入拿不到呼叫端傳的 [CancelToken]，從這裡取；工作被取消
/// 時它們跟著停。
CancelToken? get currentSourceCancelToken =>
    Zone.current[_cancelTokenZoneKey] as CancelToken?;

final Object _cancelTokenZoneKey = Object();

/// worker 上正在執行的工作在主 isolate 的編號；停住時主 isolate 用它把
/// 那一次呼叫跟著工作一起取消。
final Object _taskIdZoneKey = Object();

/// worker 上正在執行的工作交回紀錄的出口（送給主 isolate 的 onProgress）；
/// 停住時用它判斷網路 isolate 記下的能不能直接交回（[BlockingCall]）。
final Object _taskProgressZoneKey = Object();

/// 在記著 [cancelToken] 的 Zone 裡執行 [task]。沒給時沿用外層工作的：書源
/// 工作裡又叫 [SourceIsolate.run] 的（原地執行），跟著外層一起取消。
/// [progress] 收 [task] 交回的紀錄；沒給時交給外層收的人。
Future<R> _runCancellable<R>(
  Future<R> Function(CancelToken cancelToken) task,
  CancelToken? cancelToken, {
  int? taskId,
  void Function(Object entry)? progress,
}) {
  final token = cancelToken ?? currentSourceCancelToken ?? CancelToken();
  if (token.cancelError case final error?) throw error;
  return runZoned(
    () => task(token),
    zoneValues: {
      _cancelTokenZoneKey: token,
      _taskIdZoneKey: ?taskId,
      sourceProgressZoneKey: ?progress,
    },
  );
}

/// [onProgress] 改成在現在這個 Zone 裡執行：收紀錄的人寫書源除錯紀錄時要在
/// 那一輪除錯的 Zone 裡，自己再交出去的也交給外層收的人，不交回給自己。
void Function(Object entry)? _bound(void Function(Object entry)? onProgress) =>
    onProgress == null ? null : Zone.current.bindUnaryCallback(onProgress);

/// 原地執行 [task]，[onProgress] 只收到它返回為止：工作留下的計時器之後才
/// 交的不收，和 worker 上的工作一樣。
Future<R> _runInPlace<R>(
  Future<R> Function(CancelToken cancelToken) task,
  CancelToken? cancelToken,
  void Function(Object entry)? onProgress,
) async {
  final bound = _bound(onProgress);
  if (bound == null) return _runCancellable(task, cancelToken);
  var open = true;
  try {
    return await _runCancellable(
      task,
      cancelToken,
      progress: (entry) {
        if (open) bound(entry);
      },
    );
  } finally {
    open = false;
  }
}

/// 快取裡存的值理論上都是字串；送不過去的不同步，只記下來。
void _tryNotify(IsolateChannel channel, Object notice) {
  try {
    channel.notify(notice);
  } on ArgumentError catch (e) {
    AppLog.w('記憶體快取的寫入無法同步到另一個 isolate: $e');
  }
}

// ── worker 這一端 ───────────────────────────────────────────────────

void _main(SendPort mainPort) {
  final inbox = ReceivePort('SourceWorker');
  final tasks = <int, CancelToken>{};
  final performs = <int, CancelToken>{};
  late final IsolateChannel channel;
  channel = IsolateChannel(
    mainPort,
    onRequest: (request) async {
      switch (request) {
        case _RunTask(:final id, :final task, :final progress):
          final cancelToken = CancelToken();
          tasks[id] = cancelToken;
          final void Function(Object entry)? sink = progress
              ? (entry) => channel.notify(_Progress(id, entry))
              : null;
          final writes = <Future<void>>{};
          try {
            return await JsExtensions.taskWrites(
              writes,
              () => runZoned(
                () => _runCancellable(
                  task,
                  cancelToken,
                  taskId: id,
                  progress: sink,
                ),
                zoneValues: {_taskProgressZoneKey: ?sink},
              ),
            );
          } finally {
            // 這件工作的規則 JS 寫入（快取、Cookie、登入資料、變數）不等；交回
            // 之前寫完：呼叫的一方常在拿到結果後就收掉這個 worker，Cookie 這類
            // 轉送回主 isolate 的也要排在結果前面。只等這件工作自己的，同一個
            // isolate 上別的工作的寫入不算。
            await JsExtensions.settleTaskWrites(writes);
            tasks.remove(id);
          }
        case _Perform(
          :final id,
          :final task,
          :final netPolicy,
          :final requestLog,
          :final progress,
        ):
          final cancelToken = CancelToken();
          performs[id] = cancelToken;
          try {
            return TransferableTypedData.fromList([
              await _perform(
                task,
                cancelToken,
                netPolicy: netPolicy,
                requestLog: requestLog,
                progress: progress
                    ? (entry) => channel.notify(_PerformProgress(id, entry))
                    : null,
              ),
            ]);
          } finally {
            performs.remove(id);
          }
        case final _Initialize init:
          await _initialize(init, channel);
          return null;
      }
      throw UnsupportedError('Unknown request for the source worker: $request');
    },
    onNotice: (notice) {
      switch (notice) {
        case _CancelTask(:final id):
          tasks[id]?.cancel('已取消');
        case _CancelPerform(:final id):
          performs[id]?.cancel('已取消');
        case _CacheWrite(:final key, :final value, :final deadline):
          CacheManager().applyMirroredWrite(key, value, deadline);
        case _CookieWrite(:final domain, :final cookie):
          CookieStore().applyMirroredWrite(domain, cookie);
        case _UserAgent(:final userAgent):
          WebViewUserAgent.value = userAgent;
        case _UserAgentSite(:final site):
          WebViewUserAgent.restoreSites([site]);
      }
    },
  );
  inbox.listen(channel.receive);
  mainPort.send(inbox.sendPort);
}

Future<void> _initialize(_Initialize init, IsolateChannel channel) async {
  final rootToken = init.rootToken;
  // 讓外掛（例如規則檔案 API 用的 path_provider）能用；平台送來的訊息仍
  // 只到主 isolate，所以 WebView 交給主 isolate。
  if (rootToken != null) {
    BackgroundIsolateBinaryMessenger.ensureInitialized(rootToken);
  }
  AppLog.delegate = (message, error, stackTrace, isError) => channel.notify(
    _Log(
      message,
      error: error?.toString(),
      stackTrace: stackTrace?.toString(),
      isError: isError,
    ),
  );
  BackstageWebView.delegate = (request) async =>
      (await channel.request(request) as Map).cast<String, dynamic>();
  CloudflareClearance.delegate = (uri, policy, userAgent) async =>
      await channel.request(_Clearance(uri, policy, userAgent))
          as ClearanceResult;
  CloudflareClearance.rejectedDelegate = (uri, policy, userAgent) =>
      channel.request(_ClearanceRejected(uri, policy, userAgent));
  CloudflareClearance.acceptedDelegate = (uri, userAgent) =>
      channel.request(_ClearanceAccepted(uri, userAgent));
  // 登入頁的書源要使用者操作：書源 isolate 停住，網路 isolate 把請求轉給
  // 主 isolate 的登入頁；訊息不用等，書源 isolate 直接送過去。
  SourceInteraction.delegate = channel.request;
  SourceInteraction.messageDelegate = (message) => _tryNotify(channel, message);
  WebViewUserAgent.value = init.webViewUserAgent;
  WebViewUserAgent.restoreSites(init.webViewUserAgentSites);
  ConcurrentRateLimiter.delegate = _MainRateLimits(channel);
  CacheManager.onMemoryWrite = (key, value, deadline) =>
      _tryNotify(channel, _CacheWrite(key, value, deadline));
  CookieStore.onMemoryWrite = (domain, cookie) =>
      _tryNotify(channel, _CookieWrite(domain, cookie));
  onSecretsNoted = (values) => _tryNotify(channel, _SecretsNoted(values));

  AppStoragePaths.useRoots(init.storageRoots);
  if (init.interruptFlag case final address?) {
    QuickJsRuntime2.interruptFlag = JsInterruptFlag.fromAddress(address);
  }
  if (init.runWatch case final address?) {
    final watch = JsRunWatch.fromAddress(address);
    RuleJsBudget.onCompute = (left) {
      if (left == null) return watch.idle();
      final taskId = Zone.current[_taskIdZoneKey] as int?;
      watch.running(
        stopBy: DateTime.now().add(left).microsecondsSinceEpoch,
        owner: taskId == null ? 0 : taskId + 1,
      );
    };
  }
  final dictionaries = init.dictionaries;
  if (dictionaries != null) {
    ChineseUtils.initializeFromDictionaryData(dictionaries);
  }

  final databaseFile = init.databaseFile;
  // 另開的連線不經過 drift isolate：開書源 isolate 之前主 isolate 已經把
  // 資料庫開好（[SourceIsolate.start]），版本升級（migration）跑完了。
  registerDatabase(
    databaseFile == null
        ? AppDatabase.connected(
            await DriftIsolate.fromConnectPort(init.databasePort).connect(),
          )
        : AppDatabase.separateConnection(databaseFile),
  );
  await NetworkService().init(cookieJar: _MainCookieJar(channel));

  final replies = init.replies;
  if (init.role == _Role.source && replies != null) {
    BlockingCall._install(channel, replies.materialize());
  }
}

/// 網路 isolate 做停住的 worker 交來的 [task]，結果編成一段位元組
/// （[_Outcome]）。取消時 [task] 裡的請求跟著停。
/// [progress] 收一邊跑一邊交回的紀錄（停住的工作要的話）。
Future<Uint8List> _perform(
  Future<Object?> Function() task,
  CancelToken cancelToken, {
  required SourceNetPolicy? netPolicy,
  required RequestLogSettings? requestLog,
  required void Function(Object entry)? progress,
}) async {
  final log = requestLog == null ? null : RequestLog.from(requestLog);
  final secrets = log?.secrets ?? <String>{};
  Set<String> noted() => secrets.difference(requestLog?.secrets ?? const {});
  // 停住的書源工作能不能連區域網路，網路 isolate 替它發的請求照樣
  // （ADR 0089）。
  final inPolicy = netPolicy == null
      ? task
      : () => SourceNetPolicy.run(netPolicy, task);
  try {
    final value = await collectSecrets(
      secrets,
      () => _runCancellable(
        (_) => log == null ? inPolicy() : log.run(inPolicy),
        cancelToken,
        progress: progress,
      ),
    );
    return _Outcome.success(value, log, noted());
  } catch (error) {
    return _Outcome.failure(error, log, noted());
  }
}

/// Cookie 檔在主 isolate：載入與寫入都交給它。
final class _MainCookieJar implements CookieJar {
  _MainCookieJar(this._channel);

  final IsolateChannel _channel;

  @override
  bool get ignoreExpires => false;

  @override
  Future<List<Cookie>> loadForRequest(Uri uri) async =>
      (await _channel.request(_CookieJarLoad(uri)) as List).cast<Cookie>();

  @override
  Future<void> saveFromResponse(Uri uri, List<Cookie> cookies) =>
      _channel.request(_CookieJarSave(uri, cookies));

  @override
  Future<void> delete(Uri uri, [bool withDomainSharedCookie = false]) =>
      _channel.request(_CookieJarDelete(uri, withDomainSharedCookie));

  @override
  Future<void> deleteAll() => _channel.request(const _CookieJarDelete(null));
}

/// 書源限流紀錄在主 isolate：發請求前向它借，結束時交回。
final class _MainRateLimits implements ConcurrentRateDelegate {
  _MainRateLimits(this._channel);

  final IsolateChannel _channel;
  int _nextId = 0;

  @override
  Future<int> acquire(
    String key,
    String concurrentRate, {
    CancelToken? cancelToken,
  }) async {
    final id = _nextId++;
    var waiting = true;
    unawaited(
      cancelToken?.whenCancel.then((_) {
        if (waiting) _channel.notify(_RateCancel(id));
      }),
    );
    try {
      return await _channel.request(_RateAcquire(id, key, concurrentRate))
          as int;
    } finally {
      waiting = false;
    }
  }

  @override
  void release(int ticket) => _channel.notify(_RateRelease(ticket));
}

// ── 訊息 ────────────────────────────────────────────────────────────

/// 書源 isolate 跑書源工作、可以停住等；網路 isolate 替它們做要等的事，
/// 自己從不停住（[SourceIo]）。
enum _Role { source, io }

final class _Initialize {
  const _Initialize({
    required this.role,
    required this.databasePort,
    required this.databaseFile,
    required this.interruptFlag,
    required this.runWatch,
    required this.replies,
    required this.rootToken,
    required this.dictionaries,
    required this.storageRoots,
    required this.webViewUserAgent,
    required this.webViewUserAgentSites,
  });

  final _Role role;
  final SendPort databasePort;
  final String? databaseFile;

  /// 停止旗標的位址（[SourceWorker._interrupt]）；不能停的平台與網路
  /// isolate 是 null。
  final int? interruptFlag;

  /// 書源 isolate 寫正在跑的規則 JS 何時該停（[JsRunWatch]）；網路 isolate
  /// 是 null。
  final int? runWatch;
  final Sendable<Mailbox>? replies;
  final RootIsolateToken? rootToken;
  final List<String>? dictionaries;
  final StorageRoots storageRoots;
  final String? webViewUserAgent;
  final List<String> webViewUserAgentSites;
}

final class _RunTask {
  const _RunTask(this.id, this.task, {required this.progress});

  final int id;
  final Future<Object?> Function(CancelToken cancelToken) task;

  /// 呼叫端要一邊收紀錄（[_Progress]）。
  final bool progress;
}

/// worker 上的工作 [taskId] 交回的一筆紀錄（[reportSourceProgress]）。
final class _Progress {
  const _Progress(this.taskId, this.entry);

  final int taskId;
  final Object entry;
}

/// 網路 isolate 替停住的那一次呼叫 [callId]（[_Blocked.id]）記下的一筆紀錄。
final class _PerformProgress {
  const _PerformProgress(this.callId, this.entry);

  final int callId;
  final Object entry;
}

final class _CancelTask {
  const _CancelTask(this.id);

  final int id;
}

/// worker 停住了，請主 isolate 交給網路 isolate 做 [task]。[taskId] 是它
/// 停在哪一個書源工作裡。
final class _Block {
  const _Block(
    this.taskId,
    this.task, {
    required this.netPolicy,
    required this.requestLog,
    required this.timeLimit,
  });

  final int? taskId;
  final Future<Object?> Function() task;

  /// 停住的書源工作能不能連區域網路（[SourceNetPolicy.current]）。
  final SourceNetPolicy? netPolicy;

  /// 書源除錯、校驗或 AI 修書源正在記這個工作送出的請求時，照同樣的設定記
  /// （`RequestLog`）；沒在記是 null。
  final RequestLogSettings? requestLog;

  /// 停在規則裡時，規則剩下的時間（[RuleJsBudget.beginWait]）；不限時是 null。
  final Duration? timeLimit;
}

/// 主 isolate 請網路 isolate 做停住的 worker 交來的 [task]。
final class _Perform {
  const _Perform(
    this.id,
    this.task, {
    required this.netPolicy,
    required this.requestLog,
    required this.progress,
  });

  final int id;
  final Future<Object?> Function() task;
  final SourceNetPolicy? netPolicy;
  final RequestLogSettings? requestLog;

  /// 停住的工作要一邊收紀錄（[_PerformProgress]）。
  final bool progress;
}

final class _CancelPerform {
  const _CancelPerform(this.id);

  final int id;
}

/// 主 isolate 這邊記著的、某個 worker 停住等的那一次呼叫。
final class _Blocked {
  _Blocked(this.taskId, this.id);

  final int? taskId;
  final int id;

  /// 做這件事的網路 isolate；還在開時是 null，開好後看 [cancelled]。
  SourceWorker? io;
  bool cancelled = false;

  /// 結果已經放進 worker 的信箱（[SourceWorker._answer]）。
  bool answered = false;

  void cancel() {
    cancelled = true;
    io?._channel.notify(_CancelPerform(id));
  }
}

final class _Log {
  const _Log(
    this.message, {
    required this.error,
    required this.stackTrace,
    required this.isError,
  });

  final String message;
  final String? error;
  final String? stackTrace;
  final bool isError;
}

final class _Clearance {
  const _Clearance(this.uri, this.policy, this.userAgent);

  final Uri uri;
  final SourceNetPolicy policy;
  final String? userAgent;
}

final class _ClearanceRejected {
  const _ClearanceRejected(this.uri, this.policy, this.userAgent);

  final Uri uri;
  final SourceNetPolicy policy;
  final String? userAgent;
}

final class _ClearanceAccepted {
  const _ClearanceAccepted(this.uri, this.userAgent);

  final Uri uri;
  final String? userAgent;
}

final class _CookieJarLoad {
  const _CookieJarLoad(this.uri);

  final Uri uri;
}

final class _CookieJarSave {
  const _CookieJarSave(this.uri, this.cookies);

  final Uri uri;
  final List<Cookie> cookies;
}

/// [uri] 為 null 是全部刪除。
final class _CookieJarDelete {
  const _CookieJarDelete(this.uri, [this.withDomainSharedCookie = false]);

  final Uri? uri;
  final bool withDomainSharedCookie;
}

final class _RateAcquire {
  const _RateAcquire(this.id, this.key, this.concurrentRate);

  final int id;
  final String key;
  final String concurrentRate;
}

/// 排隊中的 [_RateAcquire] 不等了。
final class _RateCancel {
  const _RateCancel(this.id);

  final int id;
}

final class _RateRelease {
  const _RateRelease(this.ticket);

  final int ticket;
}

final class _CacheWrite {
  const _CacheWrite(this.key, this.value, this.deadline);

  final String key;
  final Object? value;
  final int deadline;
}

/// 這個 isolate 剛寫入或讀到的登入值與 Cookie（[noteSecrets]），主 isolate 上
/// 正在做的 AI 工作要遮。
final class _SecretsNoted {
  const _SecretsNoted(this.values);

  final Set<String> values;
}

final class _CookieWrite {
  const _CookieWrite(this.domain, this.cookie);

  final String? domain;
  final String? cookie;
}

final class _UserAgentSite {
  const _UserAgentSite(this.site);

  final String site;
}

final class _UserAgent {
  const _UserAgent(this.userAgent);

  final String userAgent;
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';
import 'package:night_reader/core/background_work/work_phase.dart';
import 'package:night_reader/core/models/source/base_source.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/diagnostics/crash_trail.dart';
import 'package:night_reader/core/network/local_network.dart';
import 'package:night_reader/core/network/secret_text.dart';
import 'package:night_reader/core/source_check/source_check_isolate.dart';

import 'agent_loop.dart';
import 'ai_chat_client.dart';
import 'ai_repair_apply.dart';
import 'ai_create_prompt.dart';
import 'ai_repair_backups.dart';
import 'ai_repair_defaults.dart';
import 'ai_repair_log.dart';
import 'ai_repair_prompt.dart';
import 'ai_repair_secrets.dart';
import 'ai_repair_settings.dart';
import 'ai_repair_step.dart';
import 'ai_task_preference.dart';
import 'repair_pages.dart';
import 'repair_agent.dart';
import 'repair_rule_tools.dart';
import 'repair_verdict.dart';
import 'opening_facts.dart';
import 'site_check.dart';
import 'source_probe.dart';
import 'trial_boundary.dart';

/// 一個書源修完的結果。
enum AiRepairOutcome { repaired, failed }

/// 一個書源的修復：做過的步驟與結果。
class AiRepairJob {
  AiRepairJob(this.original, {this.create});

  /// 修的書源；從空白建立時是只有網址開頭的空白書源（[aiCreateBlankSource]）。
  final BookSource original;

  /// 從空白建立書源時使用者貼的網址與樣本書名；修書源是 null。
  final AiCreateRequest? create;

  /// 讀者透過對話助手交來的單次要求，不改日後的偏好。
  String? request;
  final List<AiRepairStep> steps = [];
  AiRepairOutcome? outcome;

  /// 結果的說明：AI 最後說的話，或卡在哪。
  String? explanation;

  /// AI 明確放棄時才標「AI 修不好」；網路、金鑰、系統錯誤、校驗超過時間、
  /// 按暫停、結束與只有發現頁不穩定（[aiDiscoveryUnstable]）都不標。
  bool confirmedUnfixable = false;

  /// AI 放棄時選的原因（[aiGiveUpLabels] 的 key）。
  String? giveUpWhy;

  /// 剪貼簿：已複製給 AI，等使用者貼回修好的書源。
  bool awaitingPaste = false;

  /// 修好之後又還原了。
  bool restored = false;

  /// 修好存進去的那份：AI 換了網址開頭時網址和原本的不同。
  BookSource? repairedSource;

  /// 修好存進去時的網址。
  String? get repairedUrl => repairedSource?.bookSourceUrl;

  /// 給 AI 與剪貼簿用的現況：原本的校驗結果與試抓。
  String? _checkResult;

  /// 原本的書源校驗出來壞在哪；校驗逾時是 null。
  SourceHealthCategory? _before;

  /// 原本的書源校驗時網站沒回內容：這次開場（[_beforeUnreachable]）或上一次
  /// 的校驗（[_markedUnreachable]，書源上留著的標記）是「上游異常」（連不上、
  /// 回錯誤）或「校驗超時」的那個標記，其他是 null。AI 沒改規則、再校驗就
  /// 通過時，網站是時好時壞（[AiRepairSession._validate]，使用者 2026-11-16）。
  String? _beforeUnreachable;
  String? _markedUnreachable;

  /// 開場的校驗只有發現頁連不上（[onlyDiscoveryDown]）。
  bool _beforeDiscoveryDown = false;

  /// 原本的規則這次校驗過，搜尋到正文都正常（[readsFine]）。
  bool _originalReads = false;

  /// 原本的規則這次校驗時，搜尋到正文連不上過（開場，或規則沒改就交出）是
  /// 怎麼說的（[_readingUnreachable]）：後來通過了也是時好時壞，不能只算發現
  /// 頁不穩定。
  String? _originalUnreachable;

  /// 這次修復的校驗出現過：只有發現頁連不上、搜尋到正文有問題（或沒有結果）。
  bool _sawDiscoveryDown = false;
  bool _sawReadingFail = false;

  /// 問過 AI「真的是整個網站不穩定嗎」（[AiRepairSession._questionGiveUp]），
  /// 只問一次。
  bool _questionedUnstable = false;

  /// 開場的試抓抓到的原樣；標上頁碼、給 AI 的那份在 [RepairAgent]，整件
  /// 重跑時照這份重新標頁碼。
  SourceProbeReport? _firstProbe;

  /// 這個書源的登入資料、Cookie 與變數的值，送出前遮掉（[aiRepairSecretsOf]）。
  Set<String> _secrets = const {};

  /// 問了 AI 幾輪，跨重跑接著數。
  int _rounds = 0;

  /// 開始存修好的書源了：這時按暫停或結束也停不下來，結果照存的結果。
  bool _committing = false;
}

/// 一次校驗的結果；逾時是 null（同書源校驗，ADR 0051），背景環境自己出錯時
/// 丟 [SourceCheckBroken]。
typedef AiRepairChecker = Future<SourceCheckIsolateResult?> Function(
  BookSource source,
  CancelToken cancelToken,
);

/// 一次試抓（[probeSource]）：[start] 是 null 時用校驗的關鍵字從搜尋開始，
/// 不然照書源除錯的寫法從那一段開始（[probeStart]）。
typedef AiRepairProber = Future<SourceProbeReport> Function(
  BookSource source,
  CancelToken cancelToken, {
  String? start,
});

/// 把已經抓到的一頁當成某一段解析（[parseRepairPage]）。
typedef AiRepairPageParser = Future<String> Function(
  BookSource source,
  String stage,
  RepairPage page,
  CancelToken cancelToken,
);

/// 在書源規則 JS 的環境跑一段程式（[runRepairJs]）；[pages] 是程式用到的
/// 頁碼與原文。
typedef AiRepairJsRunner = Future<String> Function(
  BookSource source,
  String code,
  Map<int, String> pages,
  CancelToken cancelToken,
);

/// AI 要看的一頁（[fetchPageForAi]）。
typedef AiRepairFetcher = Future<AiPage> Function(
  BookSource source,
  String url,
  CancelToken cancelToken,
);

/// 檢查一個網站（[checkSite]）。
typedef AiSiteChecker = Future<SiteCheck> Function(
  BookSource source,
  CancelToken cancelToken,
);

/// 整批修復剛校驗過原本的書源：修復頁沿用，不再校驗一次；`result` 是 null
/// 表示那次校驗逾時。
typedef AiRepairPriorCheck = ({SourceCheckIsolateResult? result});

/// AI 修一個書源（ADR 0054）：先校驗（整批修復剛校驗過的沿用 [priorCheck]）、
/// 抓網頁；有 AI 服務時讓 AI 邊看網頁邊
/// 改、試抓，交出後再校驗，通過才存進去並留下改前版本。沒有 AI 服務時把
/// 提示詞複製下來，等使用者貼回 AI 修好的書源（[submitPaste]）。一批書源
/// 由整批修復（[SourceRepairBatch]）每個網站開一個。
class AiRepairSession extends ChangeNotifier {
  AiRepairSession({
    required BookSource source,
    required this.service,
    AiRepairChecker? check,
    AiRepairProber? probe,
    AgentAsk? ask,
    AiRepairFetcher? fetchPage,
    AiRepairPageParser? parsePage,
    AiRepairJsRunner? runJs,
    Future<void> Function(BookSource repaired, BookSource original)? apply,
    Future<void> Function(String text)? copy,
    AiRepairBackups? backups,
    Future<Set<String>> Function(BookSource source)? secrets,
    this.recheckDelay = const Duration(seconds: 30),
    this._priorCheck,
    String preference = '',
    void Function(AiUsage usage)? onUsage,
    this._gate,
    Future<Directory> Function()? logDirectory,
    AiCreateRequest? create,
    AiSiteChecker? siteCheck,
  }) : _source = source,
       preference = maskPreferenceKey(preference, service?.apiKey),
       job = AiRepairJob(_sourceForRepair(source), create: create),
       log = AiRepairLog(
         sourceName: source.bookSourceName,
         sourceUrl: source.bookSourceUrl,
         directory: logDirectory,
       ),
       _check =
           check ??
           (create == null
               ? AiRepairDefaults.check
               : AiRepairDefaults.checkAll),
       _probe = probe ?? AiRepairDefaults.probe,
       _fetchPage = fetchPage ?? AiRepairDefaults.fetchPage,
       _parsePage = parsePage ?? AiRepairDefaults.parsePage,
       _runJs = runJs ?? AiRepairDefaults.runJs,
       _copy = copy ?? AiRepairDefaults.copy,
       _secretsOf = secrets ?? aiRepairSecretsOf,
       _siteCheck =
           siteCheck ??
           ((source, cancelToken) =>
               checkSite(source, cancelToken: cancelToken)),
       _backups = backups ?? AiRepairBackups.instance {
    _apply =
        apply ??
        (create != null
            ? (created, _) => saveCreatedSource(created, create.url)
            : (repaired, original) =>
                  saveRepairedSource(repaired, original, backups: _backups));
    _onUsage = onUsage;
    _ask = ask ?? (service == null ? null : AiRepairDefaults.ask(service!));
  }

  /// 校驗、試抓與存檔核對仍使用原書源。
  final BookSource _source;

  /// 以前留下的錯誤註解可能只剩半段登入值。給 AI 的副本保留失效分類，詳細原因
  /// 只取這次的校驗（含整批剛做完的那次），原書源與改前備份照舊。
  static BookSource _sourceForRepair(BookSource source) {
    if (source.errorComment == null) return source;
    return BookSource.fromJson(source.toJson())
      ..lastCheckTime = source.lastCheckTime
      ..removeErrorComment();
  }

  void Function(AiUsage usage)? _onUsage;

  /// 整批修復共用的送出時間；單獨修時是 null。
  final AiSendGate? _gate;

  /// 試抓成功、校驗沒過時，隔多久再校驗一次。
  final Duration recheckDelay;

  /// 整批修復剛做的校驗；null 時修復頁自己校驗原本的書源。開場用完就放掉
  /// （帶著整份診斷與書源 JSON）。
  AiRepairPriorCheck? _priorCheck;

  /// 讀者替修書源（或建立書源）寫的平常偏好，沒寫是空字串。
  final String preference;

  /// 使用者的 AI 服務；null 時用剪貼簿。
  final AiService? service;
  final AiRepairJob job;
  final AiRepairChecker _check;
  final AiRepairProber _probe;
  final AiRepairFetcher _fetchPage;
  final AiRepairPageParser _parsePage;
  final AiRepairJsRunner _runJs;
  late final AgentAsk? _ask;

  /// 這次修復抓到的網頁，AI 用頁碼指（[RepairPages]）；修完就丟。
  final RepairPages _pages = RepairPages();
  final Future<void> Function(String text) _copy;
  final Future<Set<String>> Function(BookSource source) _secretsOf;
  final AiSiteChecker _siteCheck;
  final AiRepairBackups _backups;
  late final Future<void> Function(BookSource repaired, BookSource original)
  _apply;

  final CancelToken _cancelToken = CancelToken();

  /// 這次修復的草稿（[BaseSource.inDraftVariables]）：AI 拿改過的書源試抓、
  /// 解析、跑程式與校驗時，規則存的變數、登入資訊與登入標頭寫在這一份，
  /// 修好套用時才寫回書源。
  final String _draft = const Uuid().v4();

  /// 草稿開始時從書源抄進來的變數（[BaseSource.startDraftVariables]）：套用
  /// 時只寫回草稿改過的。
  Map<String, String> _draftStart = const {};

  /// 這次修復試跑的邊界（[trialPolicyFor]，ADR 0054）：登入資料只送往修之前
  /// 的書源原本用到的網站（建立書源是貼上的網址），規則 JS 只動得到那些網站
  /// 的 Cookie，代理照原本的。
  late final SourceNetPolicy _trial = trialPolicyFor(
    job.original,
    pastedUrl: job.create?.url,
  );

  /// 在這次修復的草稿與試跑邊界裡跑 [work]：開場的校驗、試抓與網站檢查也
  /// 在裡面，跑書源的程式寫的變數不碰書源的，請求照試跑的邊界。
  Future<T> _inDraft<T>(Future<T> Function() work) =>
      BaseSource.inDraftVariables(
        _draft,
        () => SourceNetPolicy.run(_trial, work),
      );

  /// 這次修復的紀錄：「複製摘要」與「分享完整紀錄」（[AiRepairLog]）。
  final AiRepairLog log;

  /// 這次修復的統計（輪數、用量、時間），跑完 AI 才有。
  AgentStats? _stats;

  /// 這次修復問 AI 的統計；沒問過 AI（剪貼簿、還沒跑到）是 null。
  AgentStats? get stats => _stats;

  /// AI 服務要求等很久、還沒到，所以一句都沒有送出就停下：不算試過。
  bool get notAsked =>
      job.outcome == AiRepairOutcome.failed && _stats?.sent == 0;
  Future<void>? _startTask;
  Completer<void>? _pasteCompletion;
  WorkPhase _phase = WorkPhase.ready;
  bool _disposed = false;

  bool get usesClipboard => service == null;

  /// 走到哪：還沒開始、做著、正在暫停、正在結束、已暫停（停下、書源不改，
  /// 不算結束；接著做是這個書源從頭重修，ADR 0058）、等貼回（剪貼簿）、做完
  /// （含結束）。
  WorkPhase get phase => _phase;
  bool get isRunning => _phase.active;

  /// 按了結束、還沒停好（正在暫停時按的也算：結束蓋過暫停）。
  bool get isStopped => _phase == WorkPhase.ending;

  bool get isPaused => _phase == WorkPhase.paused;

  /// 做完（或結束）。剪貼簿等使用者貼回時不算。
  bool get isFinished => _phase == WorkPhase.finished;

  /// 按了暫停或結束、還沒停好：做著的那一步看到就收手。
  bool get _halting => _phase.settling;

  /// 一段跑完（[_run] 或貼回的校驗）：照結果與按了什麼定下一個階段。暫停時
  /// 正好在存修好的書源：存完就算做完，不再是暫停。
  void _settle() {
    _phase = switch (_phase) {
      _ when job.outcome != null => WorkPhase.finished,
      WorkPhase.pausing => WorkPhase.paused,
      WorkPhase.ending => WorkPhase.finished,
      _ => job.awaitingPaste ? WorkPhase.waiting : WorkPhase.finished,
    };
  }

  Future<void> get completion =>
      _pasteCompletion?.future ?? _startTask ?? Future<void>.value();

  /// 有紀錄可以複製、分享。
  bool get hasLog => !log.isEmpty;

  Future<void> start() {
    if (_startTask != null) return _startTask!;
    if (_phase != WorkPhase.ready || _disposed || job.outcome != null) {
      return Future<void>.value();
    }
    return _startTask = _run();
  }

  Future<void> _run() async {
    _phase = WorkPhase.running;
    CrashTrail.action('開始 AI 修復：${job.original.bookSourceName}');
    _notify();
    try {
      await _noting(() => _repair(job));
    } catch (error, stack) {
      // 校驗、試抓或存檔丟出沒料到的錯：記成沒修好，做著的步驟標失敗，
      // 不讓畫面停在轉圈。
      AppLog.e('AI 修書源出錯（${error.runtimeType}）', stackTrace: stack);
      if (job.outcome == null && !_halting) {
        for (final step in job.steps) {
          if (step.state == AiRepairStepState.running) {
            step
              ..state = AiRepairStepState.failed
              ..detail = '出錯';
          }
        }
        _fail(job, '修復出錯，書源沒有改：$error');
      }
    } finally {
      final ended = _phase == WorkPhase.ending;
      // 等貼回書源的，貼回校驗完才丟（[submitPaste]）。
      if (!job.awaitingPaste) await _discardDraft();
      _settle();
      // 開場診斷與網頁原文只供這次對話使用，等貼回時也不再需要。
      _pages.clear();
      job
        .._firstProbe = null
        .._checkResult = null;
      // 暫停了也不再寫這份（接著做是另開一段），紀錄放回一般的修剪。
      if (_phase == WorkPhase.paused) log.finish();
      if (job.outcome != null) {
        log.finish();
        // 迴圈到了未收斂的門檻直接結束，那一輪的步驟還是執行中：標成沒做完，
        // 畫面不停在轉圈。
        for (final step in job.steps) {
          if (step.state == AiRepairStepState.running) {
            step
              ..state = AiRepairStepState.failed
              ..detail = step.detail ?? '沒有做完';
          }
        }
      }
      CrashTrail.action(
        'AI 修復${_phase == WorkPhase.paused
            ? '暫停了'
            : ended
            ? '結束了'
            : '做完了'}：${job.original.bookSourceName}',
      );
      _notify();
    }
  }

  /// 結束：做著的那一步標成結束，修到一半的不改。暫停中的直接收尾。
  void stop() {
    if (job.outcome != null) return;
    switch (_phase) {
      case WorkPhase.paused:
        _phase = WorkPhase.finished;
        _endSteps();
        _notify();
        return;
      case WorkPhase.ending || WorkPhase.finished:
        return;
      case WorkPhase.running || WorkPhase.pausing:
        // 正在暫停時按結束：結束蓋過暫停，照做著時按結束的走。
        _phase = WorkPhase.ending;
      case _:
        // 等貼回書源時按結束（或關掉頁面）：不會再校驗貼回的，草稿丟掉。
        _phase = WorkPhase.finished;
        unawaited(_discardDraft());
    }
    CrashTrail.action('按了結束：AI 修復 ${job.original.bookSourceName}');
    if (!_cancelToken.isCancelled) _cancelToken.cancel('已結束');
    if (!job._committing) _endSteps();
    _notify();
  }

  void _endSteps() {
    for (final step in job.steps) {
      if (step.state == AiRepairStepState.running) {
        step
          ..state = AiRepairStepState.failed
          ..detail = '已結束';
      }
    }
    if (job.steps.isNotEmpty && job.outcome == null) {
      job
        ..awaitingPaste = false
        ..outcome = AiRepairOutcome.failed
        ..explanation = '已結束，書源沒有改。';
      _logOutcome('已結束，書源沒有改。');
    }
  }

  /// 暫停：做著的那一步停下、書源不改，結果不寫（背景工作接著做，ADR 0058）。
  /// 正在存修好的書源時停不下來，存完就算做完。剪貼簿的修復不暫停。
  void pause() {
    if (job.outcome != null || usesClipboard) return;
    switch (_phase) {
      case WorkPhase.running:
        _phase = WorkPhase.pausing;
      case WorkPhase.ready:
        // 還沒輪到就暫停（整批暫停時）：直接停好。
        _priorCheck = null;
        _phase = WorkPhase.paused;
      case _:
        return;
    }
    CrashTrail.action('按了暫停：AI 修復 ${job.original.bookSourceName}');
    if (!_cancelToken.isCancelled) _cancelToken.cancel('已暫停');
    if (!job._committing) {
      for (final step in job.steps) {
        if (step.state == AiRepairStepState.running) {
          step
            ..state = AiRepairStepState.failed
            ..detail = '已暫停';
        }
      }
    }
    _notify();
  }

  /// 剪貼簿：使用者貼回 AI 修好的書源。讀不出書源時傳回原因、什麼都不做。
  Future<String?> submitPaste(String text) async {
    if (!job.awaitingPaste || _phase != WorkPhase.waiting || _disposed) {
      return null;
    }
    if (text.length > aiRepairMaxReplyLength) return '貼回的內容太長';
    final json = pastedSourceJson(text);
    final candidate = json == null
        ? null
        : candidateOrNull(job.original, json, creating: job.create != null);
    if (candidate == null) return '讀不出書源 JSON';
    job.awaitingPaste = false;
    final pending = Completer<void>();
    _pasteCompletion = pending;
    _phase = WorkPhase.running;
    _notify();
    try {
      await _noting(() async {
        // 貼回的標頭可能帶了新值。紀錄寫的是原文，連試跑時會拿掉的代理也要遮。
        if (json?['header'] case final header?) {
          noteSecrets(
            BaseSource.sensitiveHeaderValuesOf(
              header is String ? header : jsonEncode(header),
            ),
          );
        }
        log
          ..section('貼回的書源')
          ..both(text);
        await _validate(job, candidate, '');
      });
    } catch (error, stack) {
      AppLog.e('AI 貼回書源出錯（${error.runtimeType}）', stackTrace: stack);
      if (!_halting) {
        _fail(job, '校驗貼回的書源出錯，書源沒有改：$error');
      }
    } finally {
      await _discardDraft();
      _settle();
      _notify();
      pending.complete();
      if (identical(_pasteCompletion, pending)) _pasteCompletion = null;
    }
    return null;
  }

  /// 修好之後還原成改前的版本。
  /// 傳回真的還原了沒：書源在這段時間被刪掉了就沒有。
  Future<bool> restore() async {
    if (job.outcome != AiRepairOutcome.repaired || job.restored) return false;
    final restored = await restoreAiRepair(
      job.repairedUrl ?? job.original.bookSourceUrl,
      backups: _backups,
    );
    job.restored = restored;
    _notify();
    return restored;
  }

  Future<void> _repair(AiRepairJob job) async {
    final original = _source;
    _draftStart = await BaseSource.startDraftVariables(
      _draft,
      original.getKey(),
    );
    await _refreshSecrets(job);
    log
      ..redact = ((text) => _redact(job, text))
      ..header(_serviceText, prompt: _promptVersion);
    if (_halting) return;
    if (job.create case final request?) return _create(job, request);

    final checkStep = _addStep(job, aiRepairCheckStage);
    log.section(aiRepairCheckStage);
    final checkWatch = Stopwatch()..start();
    final prior = _priorCheck;
    _priorCheck = null;
    final (checked, :broken) = prior != null
        ? _judged(prior.result, isOriginal: true)
        : await _checkOnce(original, isOriginal: true);
    if (_halting) return;
    final checkText = _checkText(checked, broken: broken);
    final before = checked == null
        ? null
        : BookSource.fromJson(checked.updatedSourceJson).runtimeHealth;
    // 這次開場的校驗，或送來修的原因（書源上留著的上一次校驗的結論）：
    // 整批沿用一天內校驗過的書源時，開場重校驗可能已經過了。開場校驗整個
    // 超過時間也算校驗超時；背景環境自己出錯不是網站的事，不算。
    job
      .._before = before?.category
      .._beforeDiscoveryDown = onlyDiscoveryDown(checked)
      .._originalReads = checked != null && readsFine(checked)
      .._markedUnreachable = _unreachable(original.runtimeHealth.label)
      .._beforeUnreachable = job._originalUnreachable;
    job._checkResult = _redact(
      job,
      [checkText, ...?checked?.diagnostics].join('\n\n'),
    );
    _finish(checkStep, prior == null ? checkText : '沿用剛才的校驗：$checkText');
    log
      ..both(
        prior == null
            ? '${AiRepairLog.seconds(checkWatch)}：$checkText'
            : '沿用整批修復剛才的校驗：$checkText',
      )
      ..both([...?checked?.diagnostics].join('\n\n'));

    final fetchStep = _addStep(job, aiRepairFetchStage);
    log.section(aiRepairFetchStage);
    final probeWatch = Stopwatch()..start();
    final probe = await _guard(
      () => _inDraft(() => _probe(original, _cancelToken)),
    );
    if (_halting || probe == null) return;
    job._firstProbe = probe;
    final numbered = withPageIds(_pages, probe);
    _finish(fetchStep, _fetchText(probe));
    _logProbe('${AiRepairLog.seconds(probeWatch)}：${_fetchText(probe)}', probe);

    // 程式讀得到、AI 要好幾輪才推得出來的事實，寫進開場。
    for (final fact in openingFacts(original, probe)) {
      job._checkResult = '${job._checkResult}\n\n${_redact(job, fact)}';
      log.both(fact);
    }

    if (usesClipboard) {
      final prompt = _redact(
        job,
        aiRepairClipboardPrompt(
          source: job.original,
          checkResult: job._checkResult!,
          probe: probe.withoutPages,
          preference: preference,
        ),
      );
      log
        ..section('複製給 AI')
        ..note('${prompt.length} 字，全文見完整紀錄')
        ..full(prompt);
      await _copy(prompt);
      if (_halting) return;
      _finish(_addStep(job, '已複製給 AI'), null);
      job.awaitingPaste = !_halting;
      _notify();
      return;
    }
    await _converse(job, numbered);
  }

  /// 從空白建立書源：檢查網站、抓使用者貼的那一頁，交給 AI 從空白寫。網站
  /// 不在了就不問 AI。
  Future<void> _create(AiRepairJob job, AiCreateRequest request) async {
    final siteStep = _addStep(job, aiCreateSiteStage);
    log.section(aiCreateSiteStage);
    final site = await _guard(
      () => _inDraft(() => _siteCheck(job.original, _cancelToken)),
    );
    if (_halting || site == null) return;
    final detail = _redact(job, site.detail);
    final siteText = '${_siteVerdictLabel(site.verdict)}：$detail';
    final gone = site.verdict == SiteVerdict.gone;
    _finish(siteStep, siteText, failed: gone);
    log.both(siteText);
    if (gone) {
      _fail(job, '網站失效：$detail');
      return;
    }
    job._checkResult = siteText;

    final fetchStep = _addStep(job, aiCreateFetchStage);
    log.section(aiCreateFetchStage);
    final watch = Stopwatch()..start();
    final page = await _guard(
      () => _inDraft(() => _fetchPage(job.original, request.url, _cancelToken)),
    );
    if (_halting || page == null) return;
    final probe = SourceProbeReport(
      logs: const [],
      requests: page.lines,
      pages: page.pages,
    );
    job._firstProbe = probe;
    final numbered = withPageIds(_pages, probe);
    _finish(fetchStep, request.url);
    _logProbe('${AiRepairLog.seconds(watch)}：${request.url}', probe);
    if (userAgentFact(job.original, probe) case final fact?) {
      job._checkResult = '$siteText\n\n${_redact(job, fact)}';
      log.both(fact);
    }
    if (usesClipboard) {
      _fail(job, '還沒設定 AI 服務');
      return;
    }
    await _converse(job, numbered);
  }

  static String _siteVerdictLabel(SiteVerdict verdict) => switch (verdict) {
    SiteVerdict.alive => '網站在',
    SiteVerdict.gone => '網站失效',
    SiteVerdict.unreachable => '首頁連不上',
    SiteVerdict.moved => '首頁轉到別的網域',
    SiteVerdict.blocked => '首頁要驗證才放行',
  };

  String get _promptVersion =>
      job.create == null ? aiRepairPromptVersion : aiCreatePromptVersion;

  /// 和 AI 來回（ADR 0054）：交給和任務無關的迴圈（[runAgent]），書源修復
  /// 的開場、指令與驗收在 [RepairAgent]。對話照原樣一路接下去，前面的內容
  /// 不改寫：AI 要靠前面看過的網頁推下一步，開頭不變也讓服務的快取打得中。
  /// 卡住、失控、沒收斂時整件換新對話重跑，次數照 [AiAgentKnobs]。
  Future<void> _converse(AiRepairJob job, SourceProbeReport probe) async {
    final agent = RepairAgent(
      _AgentHost(this, job),
      job,
      log: log,
      pages: _pages,
      prober: _probe,
      fetchPage: _fetchPage,
      parsePage: _parsePage,
      runJs: _runJs,
      onUsage: _onUsage,
      checkResult: job._checkResult!,
      firstProbe: job._firstProbe!,
      openingProbe: probe,
      preference: preference,
    );
    log.full('（迴圈的設定：${AiAgentKnobs.summary}）');
    log.tools(
      const JsonEncoder.withIndent('  ').convert(aiToolsJson(aiRepairTools)),
    );
    final end = await runAgent(
      agent,
      ask: _ask!,
      cancelToken: _cancelToken,
      gate: _gate,
    );
    _stats = end.stats;
    if (_halting || job.outcome != null) {
      _logStats(end);
      return;
    }
    switch (end.kind) {
      case AgentEndKind.completed || AgentEndKind.cancelled:
        break;
      case AgentEndKind.unconfirmed:
        _fail(job, '沒有修完，書源沒有改：${end.reason}。');
      case AgentEndKind.failed:
        _fail(
          job,
          end.reason == '整批的 AI 用量到了上限'
              ? '整批的 AI 用量到了上限，沒修完，書源沒有改。'
              : end.reason,
        );
    }
    _logStats(end);
  }

  /// 這一件的統計寫進紀錄最後；完整紀錄另寫一行 JSON 給評估表
  void _logStats(AgentEnd end) {
    final stats = end.stats;
    String time(Duration value) =>
        '${(value.inMilliseconds / 1000).toStringAsFixed(1)} 秒';
    log
      ..section('統計')
      ..both(
        '${_endLabel(end.kind)}：${end.reason}；跑了 ${stats.attempts} 次、'
        '${stats.rounds} 輪、${stats.toolCalls} 個指令（交出被退 '
        '${stats.rejections} 次、讀不懂 ${stats.badCommands} 次、沒有指令 '
        '${stats.noCommands} 次、卡住 ${stats.stalls} 次）；時間：等 AI '
        '${time(stats.model)}、跑工具 ${time(stats.tools)}、其他 '
        '${time(stats.other)}',
      );
    if (stats.restarts.isNotEmpty) {
      log.both('重跑的原因：${stats.restarts.join('；')}');
    }
    final row = {
      'source': job.original.bookSourceName,
      'url': job.original.bookSourceUrl,
      'end': end.kind.name,
      'reason': end.reason,
      'outcome': job.outcome?.name,
      'unfixable': job.confirmedUnfixable,
      'why': job.giveUpWhy,
      'promptVersion': _promptVersion,
      ...stats.toMap(),
    };
    log.full('$aiRepairStatsMarker${jsonEncode(row)}');
  }

  static String _endLabel(AgentEndKind kind) => switch (kind) {
    AgentEndKind.completed => '完成',
    AgentEndKind.unconfirmed => '無法確認',
    AgentEndKind.cancelled => '取消',
    AgentEndKind.failed => '停下',
  };

  /// 校驗 AI 交出（或貼回）的書源，通過才存進去。
  ///
  /// 試抓一路抓到了正文、校驗卻沒過時（網站限流、偶爾回慢），隔
  /// [recheckDelay] 再校驗一次。
  ///
  /// 沒通過時傳回要回給 AI 的校驗結果，讓它接著改；[last]（貼回的書源，沒有
  /// AI 可以接著改）就記成沒修好，傳回 null。修好、存不進去或停下時是 null。
  Future<String?> _validate(
    AiRepairJob job,
    BookSource candidate,
    String note, {
    bool probeSucceeded = false,
    bool last = true,
  }) async {
    final stage = job.create == null
        ? aiRepairVerifyStage
        : aiCreateVerifyStage;
    final step = _addStep(job, stage);
    log.section(stage);
    final checkWatch = Stopwatch()..start();
    final unchanged =
        job.create == null && changedParts(job.original, candidate).isEmpty;
    var (checked, :broken) = await _checkOnce(candidate, isOriginal: unchanged);
    if (_halting) return null;
    bool usable(SourceCheckIsolateResult? result) =>
        usableFix(result, job.original, candidate, before: job._before);
    if (probeSucceeded && (!usable(checked) || onlyDiscoveryDown(checked))) {
      final firstText = _checkText(checked, broken: broken);
      step.detail = '$firstText；稍後再校驗一次…';
      log
        ..both(
          '${AiRepairLog.seconds(checkWatch)}：$firstText，'
          '${recheckDelay.inSeconds} 秒後再校驗一次',
        )
        ..full([...?checked?.diagnostics].join('\n\n'));
      _notify();
      await Future.any<Object?>([
        Future<void>.delayed(recheckDelay),
        _cancelToken.whenCancel,
      ]);
      if (_halting) return null;
      checkWatch.reset();
      (checked, :broken) = await _checkOnce(candidate, isOriginal: unchanged);
      if (_halting) return null;
    }
    final checkText = _checkText(checked, broken: broken);
    log.both('${AiRepairLog.seconds(checkWatch)}：$checkText');
    if (checked != null && !usable(checked)) {
      log.both(checked.diagnostics.join('\n\n'));
    }
    if (unchanged &&
        job._beforeUnreachable == null &&
        checked != null &&
        readsFine(checked)) {
      job._originalReads = true;
    }
    if (_createStopReason(job, checked) case final why?) {
      _finish(step, checkText, failed: true);
      job
        ..confirmedUnfixable = true
        ..giveUpWhy = why;
      _fail(job, '${aiGiveUpLabels[why]}。校驗：$checkText');
      return null;
    }
    if (checked == null || !usable(checked)) {
      _finish(step, checkText, failed: true);
      if (!last) {
        return aiRepairCheckReply(checkText, [
          ?discoveryNote(checked, job.original, candidate),
          ...?checked?.diagnostics,
        ]);
      }
      _fail(job, ['校驗：$checkText', if (note.isNotEmpty) 'AI：$note'].join('\n'));
      return null;
    }
    // 網站時好時壞：原本校驗時沒回內容，規則沒改再校驗就過了。偶爾通過不算
    // 能用（網站不穩定＝修不好，使用者 2026-11-16），不存回去當成沒問題。
    // 書源上留著的標記看不出是哪一段：這次連不上的只有發現頁時，上一次的
    // 也當成它，除非這次修復裡搜尋到正文也連不上過。
    final downNow = onlyDiscoveryDown(checked);
    final onlyDiscovery = job._beforeDiscoveryDown || downNow;
    if (job._beforeUnreachable ??
            (onlyDiscovery ? job._originalUnreachable : job._markedUnreachable)
        case final before? when unchanged) {
      _finish(step, checkText);
      job
        ..confirmedUnfixable = true
        ..giveUpWhy = 'site_unstable';
      _fail(
        job,
        'AI：${aiGiveUpLabels['site_unstable']}。原本的校驗是「$before」，'
        '規則沒改再校驗就通過，網站時好時壞',
      );
      return null;
    }
    // 時好時壞的只有發現頁，搜尋到正文都正常：讀者照樣能用，只記發現失效。
    if (unchanged && onlyDiscovery) {
      _finish(step, checkText);
      job.giveUpWhy = aiDiscoveryUnstable;
      _fail(
        job,
        'AI：${aiGiveUpLabels[aiDiscoveryUnstable]}。規則沒有要改的，'
        '${downNow ? '這次' : '原本的'}校驗只有發現頁連不上、回錯誤或太慢',
      );
      return null;
    }
    job._committing = true;
    final saved = BookSource.fromJson(checked.updatedSourceJson);
    try {
      await _apply(saved, _source);
    } on AiRepairConflict catch (error) {
      _finish(step, error.message, failed: true);
      _fail(job, error.message);
      return null;
    } catch (error, stack) {
      AppLog.e('存 AI 修好的書源失敗（${error.runtimeType}）', stackTrace: stack);
      _finish(step, '存不進去', failed: true);
      _fail(job, '校驗通過了，但存不進去：$error');
      return null;
    } finally {
      job._committing = false;
    }
    // 存好了：草稿試抓時規則改過的變數換進書源（網址換了開頭的是新網址）。
    // 換到原本沒用到的網站時不寫：草稿是從舊網站的登入資料抄來的，同存檔
    // 不搬登入資料（[keepsLoginData]）。寫不進去只記下來：書源已經存好了，
    // 結果照修好。
    if (keepsLoginData(job.original, saved)) {
      try {
        await BaseSource.commitDraftVariables(
          _draft,
          saved.getKey(),
          started: _draftStart,
        );
      } catch (error) {
        AppLog.w('AI 修書源的草稿變數沒寫回書源（${error.runtimeType}）');
      }
    }
    _finish(step, checkText);
    // 交出的規則和原本一樣（2026-11-13 一個書源：AI 查過每一段都沒問題）：照樣
    // 存回去拿掉舊的標記，但不說修好了。
    final result = job.create != null
        ? '建立好了，已加入書源'
        : unchanged
        ? 'AI 查過，沒有要改的規則；重新校驗沒有問題'
        : '修好了，已套用';
    final explanation = [
      if (unchanged) 'AI 查過，沒有要改的規則',
      if (note.isNotEmpty) 'AI：$note',
    ].join('\n');
    job
      ..outcome = AiRepairOutcome.repaired
      ..repairedSource = saved
      ..explanation = explanation.isEmpty ? null : _redact(job, explanation);
    _logOutcome('$result${note.isEmpty ? '' : '\nAI：$note'}');
    _notify();
    return null;
  }

  /// 建立書源時，校驗判成付費、要登入或要網頁驗證：照「一看到就放棄」直接
  /// 結束，不再退回給 AI（ADR 0082）；傳回放棄的原因（[aiGiveUpLabels] 的
  /// key），其他是 null。
  static String? _createStopReason(
    AiRepairJob job,
    SourceCheckIsolateResult? checked,
  ) {
    if (job.create == null || checked == null || checked.isHealthy) return null;
    return switch (BookSource.fromJson(checked.updatedSourceJson)
        .runtimeHealth
        .category) {
      SourceHealthCategory.paid => 'paid',
      SourceHealthCategory.loginRequired => 'login',
      SourceHealthCategory.verificationRequired => 'human_check',
      _ => null,
    };
  }

  /// AI 放棄的原因和這次校驗的結果對不上時回給它的事實，沒有是 null：
  /// - 說只有發現頁不穩定，原本的規則卻沒有一次從搜尋到正文都過，或這次連
  ///   不上過：照收的話，搜不到、讀不到的書源會變回能用的樣子。站上沒有校驗
  ///   關鍵字時，校驗改從發現頁拿書名搜，發現頁連不上就驗不到搜尋：換了
  ///   checkKeyWord 交出就驗得到。
  /// - 說網站不穩定，校驗連不上的卻只有發現頁：整個書源會排出搜尋與閱讀。
  ///   AI 可能在自己抓的網頁看到搜尋也時好時壞，所以只問一次，再說就照它的。
  String? _questionGiveUp(AiRepairJob job, String why) {
    if (why == aiDiscoveryUnstable) {
      if (job.create != null) {
        return '建立書源不記發現頁不穩定：拿掉 exploreUrl 與 ruleExplore 再交出';
      }
      if (job._originalUnreachable case final label?) {
        return '夜讀這次的校驗，原本的規則在搜尋到正文也出現過「$label」，不能只算'
            '發現頁不穩定。搜尋到正文時好時壞用 site_unstable；改好了就交出改好的'
            '規則（發現頁的規則不動）';
      }
      if (job._originalReads) return null;
      return '夜讀這次的校驗，原本的規則不是從搜尋到正文都通過，不能只算發現頁'
          '不穩定。只是站上沒有校驗用的關鍵字時，把 ruleSearch.checkKeyWord 改成'
          '站上有的書名再交出；其他的改好了搜尋到正文就交出改好的規則（發現頁的'
          '規則都不動）；搜尋到正文也時好時壞用 site_unstable';
    }
    if (why != 'site_unstable' ||
        job.create != null ||
        job._questionedUnstable ||
        !job._originalReads ||
        !job._sawDiscoveryDown ||
        job._sawReadingFail) {
      return null;
    }
    job._questionedUnstable = true;
    return '夜讀這次的校驗，搜尋、詳情、目錄、正文每次都通過，連不上的只有發現頁。'
        '只有發現頁這樣用 $aiDiscoveryUnstable；你抓到搜尋到正文也時好時壞時，'
        '再用一次 site_unstable，證據寫那一段';
  }

  /// 送給 AI、寫進紀錄的文字都經過這裡：開始時讀到的秘密、修復途中重讀
  /// 的（[_refreshSecrets]），加上記憶體裡現在的 Cookie 值。
  String _redact(AiRepairJob job, String text) =>
      redactAiRepairSecrets(text, _secretSet(job));

  /// 現在要遮的秘密（[_redact]）：截短前先遮的地方拿這一份（讀頁、找字，
  /// 與 [_guard] 裡在背景 worker 截的）。
  Set<String> _secretSet(AiRepairJob job) => {
    ...job._secrets,
    ..._noted,
    ...aiRepairLiveCookieSecrets({job.original.getKey(), ?job.repairedUrl}),
  };

  /// 修復途中寫入或讀到的登入值與 Cookie（[watchSecrets]）：寫了又馬上刪掉
  /// 的，重讀時已經看不到（[_refreshSecrets]）。
  final Set<String> _noted = {};

  Future<void> _noting(Future<void> Function() work) async {
    final stop = watchSecrets(_noted);
    try {
      await work();
    } finally {
      stop();
    }
  }

  /// 重讀這個書源的秘密，併進已知的：修復途中規則可能寫了新的 Cookie、登入
  /// 標頭或書源變數，舊的也照樣遮（ADR 0054）。AI 服務的金鑰也算。
  Future<void> _refreshSecrets(AiRepairJob job) async {
    job._secrets = {
      ...job._secrets,
      ...await _secretsOf(_source),
      // 草稿試抓時規則存的變數在草稿那一份（[BaseSource.inDraftVariables]）。
      ...await _inDraft(() => _secretsOf(_source)),
      if (service?.apiKey case final key? when key.length >= 6) key,
    };
  }

  /// 一次試抓寫進紀錄：[title] 一句結果、除錯紀錄與送出的請求；完整紀錄
  /// 另外寫每個回應的整頁原文。
  void _logProbe(String title, SourceProbeReport probe) {
    log.both(title);
    if (probe.logs.isNotEmpty) {
      log.both(probe.logs.map((entry) => entry.$2).join('\n'));
    }
    log.requests(probe.requests, pages: probe.pages);
  }

  /// 結果與這次的用量，寫在紀錄最後。
  void _logOutcome(String result) {
    log
      ..section('結果')
      ..both(result);
    if (job._rounds == 0) return;
    final stats = _stats;
    final usage = stats == null || stats.prompt + stats.completion == 0
        ? ''
        : '；用量：送出 ${_tokens(stats.prompt)} token（打中快取 '
              '${_tokens(stats.cached)}）、回覆 ${_tokens(stats.completion)}'
              '（思考 ${_tokens(stats.reasoning)}）';
    log.both('問了 AI ${job._rounds} 輪$usage');
  }

  String get _serviceText {
    final service = this.service;
    if (service == null) return '沒有 AI 服務，用剪貼簿';
    final host = Uri.tryParse(service.baseUrl)?.host ?? service.baseUrl;
    return 'AI：$host · ${service.model}'
        '${service.effort.isEmpty ? '' : '（思考程度 ${service.effort}）'}';
  }

  static String _tokens(int count) =>
      NumberFormat.decimalPattern().format(count);

  AiRepairStep _addStep(
    AiRepairJob job,
    String title, {
    String? detail,
    AiRepairStepKind kind = AiRepairStepKind.stage,
  }) {
    final step = AiRepairStep(
      _redact(job, title),
      detail: detail == null ? null : _redact(job, detail),
      kind: kind,
    );
    job.steps.add(step);
    _notify();
    return step;
  }

  void _finish(AiRepairStep step, String? detail, {bool failed = false}) {
    step
      ..detail = detail == null ? null : _redact(job, detail)
      ..state = failed ? AiRepairStepState.failed : AiRepairStepState.done;
    _notify();
  }

  void _fail(AiRepairJob job, String explanation) {
    job
      ..outcome = AiRepairOutcome.failed
      ..explanation = _redact(job, explanation);
    _logOutcome('沒修好：$explanation');
    _notify();
  }

  /// 停下時正在等的那件事以取消結束，當成 null。
  ///
  /// 做完（含出錯）先重讀秘密再交回：跑書源的程式（校驗、試抓、看網頁、
  /// 試解析、跑程式）可能寫了新的 Cookie、登入標頭或變數，交回的結果接著就
  /// 寫進紀錄、送給 AI。寫入在背景 isolate 做，轉送回這裡的那份比結果先到。
  ///
  /// 在背景 worker 裡截短的地方（試抓、看網頁、試解析、跑程式）照
  /// [currentAiRepairSecrets] 先遮再截。
  Future<T?> _guard<T>(Future<T> Function() work) async {
    try {
      return await withAiRepairSecrets(_secretSet(job), work);
    } on DioException catch (error) {
      if (CancelToken.isCancel(error) || _halting) return null;
      rethrow;
    } finally {
      // 重讀不成不蓋掉這件事本身的結果或錯誤：舊的秘密照樣遮。
      try {
        await _refreshSecrets(job);
      } catch (error) {
        AppLog.w('AI 修書源重讀秘密失敗: ${error.runtimeType}');
      }
    }
  }

  /// 校驗一次。背景環境自己出錯（[spawnSourceCheck] 記過了）和逾時一樣沒有
  /// 結果，修復照樣往下走；`broken` 讓紀錄與結論不把它當成網站逾時。
  /// [isOriginal] 是規則和原本的一樣。
  Future<_Checked> _checkOnce(
    BookSource source, {
    required bool isOriginal,
  }) async {
    try {
      final result = await _guard(
        () => _inDraft(() => _check(source, _cancelToken)),
      );
      return _judged(result, isOriginal: isOriginal);
    } on SourceCheckBroken {
      return (null, broken: true);
    }
  }

  /// 一次校驗的結果，記下它看到的事。
  _Checked _judged(
    SourceCheckIsolateResult? result, {
    required bool isOriginal,
  }) {
    if (onlyDiscoveryDown(result)) job._sawDiscoveryDown = true;
    if (result == null || !readsFine(result)) job._sawReadingFail = true;
    if (isOriginal) job._originalUnreachable ??= _readingUnreachable(result);
    return (result, broken: false);
  }

  /// 這次校驗網站沒回內容、不能說搜尋到正文正常的說法；沒有是 null。
  static String? _readingUnreachable(SourceCheckIsolateResult? result) {
    // 整個校驗超過時間沒有結果，也算校驗超時。
    if (result == null) return timeoutSourceGroupTag;
    final label = BookSource.fromJson(result.updatedSourceJson)
        .runtimeHealth
        .label;
    if (_unreachable(label) case final marked?) return marked;
    // 斷線、5xx 標的是那一段失效。網域查不到是網站不在了，不是時好時壞。
    if (result.readingOutage == null || label == siteBrokenSourceGroupTag) {
      return null;
    }
    return '連線中斷或網站回錯誤';
  }

  /// 網站沒回內容的那兩個標記（連不上或回錯誤、超過時間），其他是 null。
  static String? _unreachable(String? label) =>
      const {
        upstreamBlockedSourceGroupTag,
        timeoutSourceGroupTag,
      }.contains(label)
      ? label
      : null;

  /// 丟掉這次修復的草稿；丟不掉只記下來，不影響修復的結果。
  Future<void> _discardDraft() async {
    // 等貼回時仍要遮，貼回、取消、暫停或完成後不再把登入值留在歷史工作裡。
    _draftStart = const {};
    _noted.clear();
    job._secrets = const {};
    _priorCheck = null;
    try {
      await BaseSource.discardDraftVariables(_draft);
    } catch (error) {
      AppLog.w('AI 修書源的草稿變數沒丟掉（${error.runtimeType}）');
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    stop();
    log.finish();
    super.dispose();
  }

  static String _checkText(
    SourceCheckIsolateResult? result, {
    required bool broken,
  }) {
    if (broken) return '夜讀的背景校驗出錯，這次沒有結果';
    if (result == null) return '校驗超過時間';
    if (result.isHealthy) return '沒有問題';
    final health = BookSource.fromJson(result.updatedSourceJson).runtimeHealth;
    return '${health.label}：${result.message}';
  }

  static String _fetchText(SourceProbeReport probe) {
    if (probe.pageCount == 0) return probe.summary;
    final stages = probe.stagesReached;
    return '${stages.isEmpty ? '' : '$stages，'}共 ${probe.pageCount} 頁';
  }
}

/// 一次校驗的結果（[AiRepairSession._checkOnce]）。
typedef _Checked = (SourceCheckIsolateResult?, {bool broken});

/// 修復流程給 AI 對話的事（[RepairAgentHost]）：轉給 [AiRepairSession] 的
/// 私有成員，修復頁看不到。
final class _AgentHost implements RepairAgentHost {
  _AgentHost(this.s, this.job);

  final AiRepairSession s;
  final AiRepairJob job;

  @override
  bool get stopped => s._halting;

  /// AI 的工具都拿草稿做事：在這次修復的草稿裡跑。
  @override
  Future<T?> guard<T>(Future<T> Function(CancelToken cancelToken) work) =>
      s._guard(() => s._inDraft(() => work(s._cancelToken)));

  @override
  AiRepairStep addStep(
    String title, {
    String? detail,
    AiRepairStepKind kind = AiRepairStepKind.stage,
  }) => s._addStep(job, title, detail: detail, kind: kind);

  @override
  void finish(AiRepairStep step, String? detail, {bool failed = false}) =>
      s._finish(step, detail, failed: failed);

  @override
  void fail(String explanation) => s._fail(job, explanation);

  @override
  void notify() => s._notify();

  @override
  void logProbe(String title, SourceProbeReport probe) =>
      s._logProbe(title, probe);

  @override
  String redact(String text) => s._redact(job, text);

  @override
  Set<String> get secrets => s._secretSet(job);

  @override
  Future<String?> validate(
    BookSource candidate,
    String note, {
    required bool probeSucceeded,
  }) => s._validate(
    job,
    candidate,
    note,
    probeSucceeded: probeSucceeded,
    last: false,
  );

  @override
  String? questionGiveUp(String why) => s._questionGiveUp(job, why);

  @override
  void countRound() => job._rounds++;
}

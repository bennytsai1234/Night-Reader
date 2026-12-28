import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:night_reader/core/ai_repair/ai_chat_client.dart';
import 'package:night_reader/core/ai_repair/ai_repair_log.dart';
import 'package:night_reader/core/ai_repair/ai_repair_settings.dart';
import 'package:night_reader/core/ai_repair/ai_task_preference.dart';
import 'package:night_reader/core/ai_shelf_ads/ai_shelf_ads_library.dart';
import 'package:night_reader/core/ai_shelf_ads/ai_shelf_ads_session.dart';
import 'package:night_reader/core/background_work/background_work.dart';
import 'package:night_reader/core/background_work/paused_work_file.dart';
import 'package:night_reader/core/background_work/work_phase.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/features/source_manager/ai_repair/repair_runs.dart';
import 'package:night_reader/shared/navigation/root_navigator.dart';

import 'package:night_reader/shared/widgets/popups/app_notice.dart';

import 'ai_shelf_ads_page.dart';
import 'app_ai_shelf_ads_library.dart';

const String aiShelfAdsTitle = 'AI 找廣告';

/// 有一次還沒處理完，帶來的新描述沒有用上。頁面的提示和對話助手說同一句。
const String aiShelfAdsKept = '已開啟上一次的找廣告，未送出新要求';

/// 正在跑、暫停中，或候選還沒處理完的那一次找廣告；一次一件由背景工作的
/// 位置管（ADR 0058）。
final RepairRuns aiShelfAdsRuns = RepairRuns();

/// 暫停的找廣告存在哪個檔（[PausedWorkFile.name]）。
const String aiShelfAdsProgressName = 'ai_shelf_ads';

/// 照存檔建一個接著做的，用現在的 AI 服務設定；沒有 AI 服務時是 null。
typedef AiShelfAdsReopen = Future<AiShelfAdsSession?> Function(
  String progress,
  AiRepairLog? log,
);

/// 打開「AI 找廣告」：有一次在跑、暫停中或候選還沒處理完時回到那一頁，不然是
/// 開始頁，[description] 先填好、讀者自己按開始。
///
/// 不需要畫面的 context，任何地方都能叫（替換規則頁、對話助手）。回到上一頁時
/// 完成。暫停的那一次在這裡才讀回：開 App 時不多讀一個檔。
Future<void> openAiShelfAds({
  String description = '',
  NavigatorState? navigator,
}) async {
  await restorePausedAiShelfAds();
  final host = navigator ?? rootNavigatorKey.currentState;
  if (host == null || !host.mounted) return;
  final current = aiShelfAdsRuns.current;
  if (current is AiShelfAdsRun &&
      !current.isDone &&
      description.trim().isNotEmpty &&
      description.trim() != current.session.description) {
    AppNotice.of(host.context).show(aiShelfAdsKept);
  }
  await host.push(
    current != null && !current.isDone
        ? current.pageRoute()
        : MaterialPageRoute<void>(
            builder: (_) => AiShelfAdsPage(description: description),
          ),
  );
}

/// 一次找廣告的背景工作：頁面關了照跑，通知標題「AI 找廣告」。
///
/// 候選存好、放棄或沒有候選才算處理完：看過、離開後再進來還是同一份結果，App
/// 重開後按繼續只重新試套，不再花 AI 用量。
class AiShelfAdsRun extends RepairRun {
  AiShelfAdsRun(
    this._session, {
    PausedWorkFile? progress,
    AiShelfAdsReopen? reopen,
    super.work,
    super.navigator,
  }) : _file = progress ?? PausedWorkFile(aiShelfAdsProgressName),
       _reopen = reopen ?? _reopenWithService {
    _adopt(_session);
  }

  AiShelfAdsRun.paused(
    this._session, {
    required String this._progress,
    required this._file,
    AiShelfAdsReopen? reopen,
    super.work,
    super.navigator,
  }) : _reopen = reopen ?? _reopenWithService,
       super(paused: true) {
    _adopt(_session);
  }

  AiShelfAdsSession _session;
  AiShelfAdsSession get session => _session;
  final PausedWorkFile _file;
  final AiShelfAdsReopen _reopen;
  String? _progress;
  bool _settled = false;

  static Future<AiShelfAdsSession?> _reopenWithService(
    String progress,
    AiRepairLog? log,
  ) async {
    final service = await AiRepairSettings().service();
    if (service == null) return null;
    return AiShelfAdsSession.restore(
      progress,
      library: AppAiShelfAdsLibrary(),
      preference: await AiTaskPreference.replaceRule.load(),
      service: service,
      serviceLabel: aiShelfAdsServiceLabel(service),
      log: log,
    );
  }

  void _adopt(AiShelfAdsSession session) {
    _session = session
      ..onCheckpoint = _checkpoint
      ..addListener(_sessionChanged);
  }

  void _checkpoint(String progress) {
    _progress = progress;
    _file.save(progress);
  }

  void _sessionChanged() {
    changed();
    notifyListeners();
  }

  /// 候選還沒存也沒放棄。
  bool get hasPendingResult =>
      isFinished && !_settled && _session.candidates.isNotEmpty;

  @override
  bool get isDone => super.isDone && !hasPendingResult;

  /// 候選存好了或不要了：這一次就此結束。
  void settle() {
    if (_settled) return;
    _settled = true;
    unawaited(_file.close());
    notifyListeners();
  }

  @override
  bool get canPause => true;

  @override
  WorkPhase get workPhase => _session.phase;

  @override
  BackgroundWorkStatus get runningStatus => BackgroundWorkStatus(
    title: aiShelfAdsTitle,
    text: _session.now,
    pausable: true,
  );

  @override
  Future<WorkPhase> run() async {
    await _session.start();
    if (_session.isPaused) await _file.flush();
    // 等存檔寫完時按了結束的，照結束收尾。
    if (_session.isPaused) {
      if (_progress case final progress?) {
        _replace(_display(progress, _session.log));
      }
      return WorkPhase.paused;
    }
    // 有候選時存檔留著，等讀者處理完（[settle]）。
    if (_session.candidates.isEmpty) await _file.close();
    return WorkPhase.finished;
  }

  @override
  void stop() {
    unawaited(_file.close());
    _session.stop();
  }

  @override
  void pause() => _session.pause();

  @override
  Future<void> endPaused() async {
    _session.stop();
    await _file.close();
  }

  Future<bool> Function(String label)? _confirmChange;

  @override
  Future<void> resume({
    Future<bool> Function(String label)? confirmChange,
  }) async {
    if (!canResume) return;
    _confirmChange = confirmChange;
    try {
      await super.resume();
    } finally {
      _confirmChange = null;
    }
  }

  AiShelfAdsSession? _next;

  @override
  Future<bool> prepareResume() async {
    final progress = _progress ?? await _file.read();
    if (progress == null) return false;
    final AiShelfAdsSession? next;
    try {
      next = await _reopen(progress, _session.log);
    } on FormatException catch (error) {
      AppLog.w('AiShelfAdsRun: 接不下去：$error');
      return false;
    }
    if (next == null) return false;
    // 換過服務：先前的對話（含正文片段）會送到新的那個，讀者同意才接著做。
    if (next.serviceChanged &&
        !(await _confirmChange?.call(next.serviceLabel) ?? false)) {
      next.dispose();
      return false;
    }
    _next = next;
    return true;
  }

  @override
  void commitResume() {
    final next = _next;
    if (next == null) return;
    _next = null;
    _replace(next);
    notifyListeners();
  }

  @override
  void discardResume() {
    _next?.dispose();
    _next = null;
  }

  void _replace(AiShelfAdsSession next) {
    final previous = _session;
    previous
      ..removeListener(_sessionChanged)
      ..onCheckpoint = null;
    _adopt(next);
    scheduleMicrotask(previous.dispose);
  }

  @override
  Widget page() => AiShelfAdsPage(run: this);

  @override
  void disposeWork() {
    _session
      ..removeListener(_sessionChanged)
      ..onCheckpoint = null
      ..dispose();
  }
}

/// 「主機名 · 模型」。
String aiShelfAdsServiceLabel(AiService service) =>
    '${Uri.tryParse(service.baseUrl)?.host ?? service.baseUrl} · '
    '${service.model}';

/// 暫停中只用來顯示的那一份：不讀書架、不問 AI。
AiShelfAdsSession _display(String progress, AiRepairLog? log) =>
    AiShelfAdsSession.restore(
      progress,
      library: const _NoLibrary(),
      ask: _noAsk,
      log: log,
    );

class _NoLibrary implements AiShelfAdsLibrary {
  const _NoLibrary();

  @override
  Future<List<AiShelfAdsBook>> pick(
    List<String> bookUrls,
    CancelToken cancelToken,
  ) => throw StateError('暫停中不讀書架');

  @override
  Future<AiShelfAdsSample> read(
    List<AiShelfAdsBook> books,
    CancelToken cancelToken, {
    int? chineseConvertType,
    void Function(int done, int total)? onProgress,
  }) => throw StateError('暫停中不讀書架');
}

Future<AiReply> _noAsk(List<AiMessage> messages, CancelToken cancelToken) =>
    throw StateError('暫停中不問 AI');

Future<void>? _restoring;

/// 讀回暫停的那一次；已經有一次在手上就不讀。同時叫兩次只讀一次。
Future<void> restorePausedAiShelfAds({
  PausedWorkFile? file,
  AiShelfAdsReopen? reopen,
  BackgroundWork? work,
}) => _restoring ??= _restore(
  file,
  reopen,
  work,
).whenComplete(() => _restoring = null);

Future<void> _restore(
  PausedWorkFile? file,
  AiShelfAdsReopen? reopen,
  BackgroundWork? work,
) async {
  if (aiShelfAdsRuns.current != null) return;
  final store = file ?? PausedWorkFile(aiShelfAdsProgressName);
  final progress = await store.read();
  if (progress == null || aiShelfAdsRuns.current != null) return;
  final AiShelfAdsSession session;
  try {
    session = _display(progress, null);
  } on FormatException catch (error) {
    AppLog.w('AiShelfAdsRun: 暫停的找廣告讀不出來：$error');
    await store.close();
    return;
  }
  final run = AiShelfAdsRun.paused(
    session,
    progress: progress,
    file: store,
    reopen: reopen,
    work: work,
  );
  if (!aiShelfAdsRuns.adopt(run)) {
    run
      ..disposeWork()
      ..dispose();
  }
}

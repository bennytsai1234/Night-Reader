import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:night_reader/core/ai_repair/agent_loop.dart';
import 'package:night_reader/core/ai_repair/ai_chat_client.dart';
import 'package:night_reader/core/ai_repair/ai_repair_log.dart';
import 'package:night_reader/core/ai_repair/ai_repair_secrets.dart';
import 'package:night_reader/core/ai_repair/ai_repair_settings.dart';
import 'package:night_reader/core/ai_repair/ai_repair_step.dart';
import 'package:night_reader/core/ai_repair/ai_service_wait.dart';
import 'package:night_reader/core/ai_repair/ai_task_preference.dart';
import 'package:night_reader/core/ai_replace_rule/ai_replace_rule_book.dart';
import 'package:night_reader/core/ai_replace_rule/ai_replace_rule_matches.dart';
import 'package:night_reader/core/ai_replace_rule/ai_replace_rule_trial.dart';
import 'package:night_reader/core/background_work/work_phase.dart';
import 'package:night_reader/core/models/replace_rule.dart';
import 'package:night_reader/features/replace_rule/replace_rule_preview.dart';

import 'ai_shelf_ads_library.dart';
import 'ai_shelf_ads_prompt.dart';

/// 暫停的找廣告存檔的格式版本：改了存什麼就加一。
// 第二版的書目只存比對用的識別。第一版的文字與網址仍能接續，下次存改用新版。
const int aiShelfAdsProgressVersion = 2;

/// 完整紀錄裡統計那一行的開頭，後面接 JSON（同 AI 找書）。
const String aiShelfAdsStatsMarker = 'NR-AI-SHELF-ADS-STATS ';

enum AiShelfAdsOutcome {
  /// 有候選規則（或全部用不了，原因在 [AiShelfAdsSession.failures]）。
  found,

  /// AI 看完沒有符合要求的。
  nothing,

  /// 按了結束。
  stopped,

  /// 沒做完，原因在 [AiShelfAdsSession.failure]。
  unfinished,
}

/// 一條候選規則：試套的結果，加上抽查時改到哪幾本。
final class AiShelfAdsCandidate {
  const AiShelfAdsCandidate({required this.suggestion, required this.books});

  final AiReplaceRuleSuggestion suggestion;

  /// 改到的書（[AiShelfAdsSession.books] 的第幾本）。
  final List<int> books;
}

/// 一次全書架找廣告（ADR 0107）：抽查已存的正文、請 AI 找候選規則、照選字找
/// 規則的同一套試套與防誤刪核對，有問題請 AI 收窄一次。結果只是候選，勾選與
/// 儲存在頁面上。
///
/// 每一輪問 AI 之前、收到清單和試套完畢時保存進度（[onCheckpoint]）；接著做時重讀同樣
/// 的章節，已經交出的只重新試套、不再問 AI。
class AiShelfAdsSession extends ChangeNotifier {
  AiShelfAdsSession({
    required String description,
    required this._library,
    this.bookUrls = const [],
    String preference = '',
    AgentAsk? ask,
    AiService? service,
    this.serviceLabel = '',
    AiRepairLog? log,
    this.trialTimeLimit = const Duration(seconds: 10),
  }) : assert(ask != null || service != null),
       description = _own(description, service),
       preference = _own(preference, service),
       log =
           log ?? AiRepairLog.shelfAds(description: _own(description, service)),
       _apiKey = service?.apiKey ?? '',
       _serviceStamp = service == null ? null : _stamp(service) {
    _ask = ask ?? _askService(service!);
  }

  /// 讀回 [onCheckpoint] 存的進度，還沒開始；[start] 從那裡接著做，[preference]
  /// 是現在設定的偏好。格式不對時丟 [FormatException]。
  factory AiShelfAdsSession.restore(
    String progress, {
    required AiShelfAdsLibrary library,
    String preference = '',
    AgentAsk? ask,
    AiService? service,
    String? serviceLabel,
    AiRepairLog? log,
  }) {
    final json = switch (jsonDecode(progress)) {
      final Map<String, Object?> map
          when map['version'] == 1 ||
              map['version'] == aiShelfAdsProgressVersion =>
        map,
      _ => throw const FormatException('不是這一版存的找廣告'),
    };
    T read<T>(String key) => switch (json[key]) {
      final T value => value,
      _ => throw FormatException('找廣告的存檔少了 $key'),
    };
    final description = read<String>('description');
    final session = AiShelfAdsSession(
      description: description,
      bookUrls: read<List<Object?>>('bookUrls').whereType<String>().toList(),
      preference: preference,
      library: library,
      ask: ask,
      service: service,
      serviceLabel: serviceLabel ?? read<String>('serviceLabel'),
      log:
          log ??
          AiRepairLog.shelfAds(
            description: description,
            fileName: read<String>('log'),
          ),
    );
    final same =
        service == null || json['serviceStamp'] == session._serviceStamp;
    final loop = switch (json['loop']) {
      final Map<String, Object?> loop => AgentCheckpoint.fromJson(loop),
      _ => null,
    };
    if (json['pending'] case final Map<String, Object?> pending) {
      final reply = agentMessageFromJson(pending);
      session._pending = same ? reply : reply.withoutServiceData;
    }
    session
      ..tokens = read<int>('tokens')
      .._interrupted = json['interrupted'] == true
      .._retryAt = same ? aiRetryAtFrom(json) : null
      .._narrowed = json['narrowed'] == true
      .._books = [
        for (final book in read<List<Object?>>('books'))
          AiShelfAdsBook.fromJson(book),
      ]
      .._chineseConvertType = switch (json['chineseConvertType']) {
        final int type => type,
        _ => null,
      }
      .._previous = switch (json['previous']) {
        final List<Object?> rules => rules,
        _ => null,
      }
      .._submitted = switch (json['submitted']) {
        final List<Object?> rules => rules,
        _ => null,
      }
      .._serviceChanged = !same && json['submitted'] == null
      .._resume = same ? loop : loop?.withoutServiceData();
    session._syncStages();
    return session;
  }

  // 讀者可能把金鑰或登入資料一起貼進來：一開始就遮，存檔、紀錄與送出的都一樣。
  static String _own(String text, AiService? service) =>
      aiPreferenceText(maskPreferenceKey(text, service?.apiKey));

  // 只比對端點、模型與思考程度有沒有變；存檔不放服務網址或金鑰。
  static String _stamp(AiService service) => sha256
      .convert(
        utf8.encode(
          jsonEncode([
            AiChatClient.endpoint(service.baseUrl),
            service.model,
            service.effort,
          ]),
        ),
      )
      .toString();

  static AgentAsk _askService(AiService service) {
    final client = AiChatClient(service);
    return (messages, cancelToken) => client.complete(
      messages,
      tools: aiShelfAdsTools,
      cancelToken: cancelToken,
    );
  }

  final String description;

  /// 讀者指定抽查的書；空的是自動挑。
  final List<String> bookUrls;
  final String preference;
  final String serviceLabel;
  final AiRepairLog log;
  final AiShelfAdsLibrary _library;
  final Duration trialTimeLimit;
  final String _apiKey;
  final String? _serviceStamp;
  late final AgentAsk _ask;
  final CancelToken _cancelToken = CancelToken();
  final ReplaceRulePreview _preview = ReplaceRulePreview();

  /// 存進度：背景工作寫進檔案。
  void Function(String progress)? onCheckpoint;

  AgentCheckpoint? _resume;
  // 試套中的回覆與上一輪已試套的清單。重開時前者就地重播、後者在
  // 服務無法完成收窄時仍可預覽。都不保存試套用的整章。
  AiMessage? _pending;
  List<Object?>? _previous;
  List<Object?>? _submitted;
  int? _chineseConvertType;
  bool _narrowed = false;
  String? _lastSaved;

  /// 接著做時，要求或先前的對話會送到換過的服務：要先讓讀者確認。
  bool get serviceChanged => _serviceChanged;
  bool _serviceChanged = false;

  /// AI 服務中斷才停下的。
  bool get interrupted => _interrupted;

  /// 服務中斷時要求等到什麼時候；沒有要求時是 null。
  DateTime? get retryAt => _retryAt;
  DateTime? _retryAt;
  bool _interrupted = false;

  /// 抽查的書；還沒挑好時是空的。
  List<AiShelfAdsBook> get books => _books;
  List<AiShelfAdsBook> _books = const [];

  AiShelfAdsSample? get sample => _sample;
  AiShelfAdsSample? _sample;

  /// 這次用了多少 token（送出加回覆）。
  int tokens = 0;

  List<AiShelfAdsCandidate> candidates = const [];

  /// 用不了的候選，每條一句原因。
  List<String> failures = const [];

  AiShelfAdsOutcome? outcome;
  String? failure;

  /// 頁面上固定的三段。
  final AiRepairStep reading = AiRepairStep(
    '讀已存的章節',
    state: AiRepairStepState.waiting,
  );
  final AiRepairStep asking = AiRepairStep(
    'AI 找廣告',
    state: AiRepairStepState.waiting,
  );
  final AiRepairStep trying = AiRepairStep(
    '試套規則',
    state: AiRepairStepState.waiting,
  );
  List<AiRepairStep> get stages => [reading, asking, trying];

  WorkPhase _phase = WorkPhase.ready;
  bool _disposed = false;

  WorkPhase get phase => _phase;
  bool get isPaused => _phase == WorkPhase.paused;
  bool get isFinished => _phase == WorkPhase.finished;

  /// 通知內文：正在做的那一段。
  String get now =>
      stages
          .where((stage) => stage.state == AiRepairStepState.running)
          .lastOrNull
          ?.line ??
      '準備中…';

  Set<String> get _secrets => {
    ...?_sample?.secrets,
    if (_apiKey.isNotEmpty) _apiKey,
  };

  /// 開始，或從存下的地方接著做；做完、結束或暫停好時完成。
  Future<void> start() async {
    if (_phase != WorkPhase.ready) return;
    _phase = WorkPhase.running;
    _interrupted = false;
    _retryAt = null;
    log.redact = (text) => redactAiRepairSecrets(text, _secrets);
    log.header(serviceLabel, prompt: aiShelfAdsPromptVersion);
    // 重開先讀這幾本書的登入值。讀取途中暫停仍有原存檔可接續。
    if (_books.isEmpty && _resume == null) _save(null);
    AiReplaceRuleBookJob? job;
    try {
      final sample = await _read();
      if (sample == null) return;
      job = await _openJob(sample);
      final submitted = _submitted;
      if (submitted != null) {
        _step(asking, AiRepairStepState.done);
        await _judge(submitted, job, sample);
        _finish();
        return;
      }
      if (_previous case final rules?) {
        await _judge(rules, job, sample);
      }
      await _askAi(sample, job);
    } catch (error, stack) {
      if (_cancelToken.isCancelled) {
        _halt();
        return;
      }
      log.both('找廣告中斷：$error\n$stack');
      _end(AiShelfAdsOutcome.unfinished, '找廣告中斷，請再試一次');
    } finally {
      job?.close();
      _preview.cancel();
      log.finish();
    }
  }

  /// 讀抽查的章節；沒有東西可讀時收尾並傳回 null。
  Future<AiShelfAdsSample?> _read() async {
    _step(reading, AiRepairStepState.running);
    if (_books.isEmpty) {
      _books = await _library.pick(bookUrls, _cancelToken);
      _checkCancelled();
      _save(null);
    }
    final sample = _sample = await _library.read(
      _books,
      _cancelToken,
      chineseConvertType: _chineseConvertType,
      onProgress: (done, total) =>
          _step(reading, AiRepairStepState.running, '第 $done／$total 章'),
    );
    _checkCancelled();
    _books = sample.books;
    _chineseConvertType = sample.chineseConvertType;
    if (sample.chapters.isEmpty) {
      _step(reading, AiRepairStepState.failed);
      _end(AiShelfAdsOutcome.unfinished, '抽查的書沒有已下載的正文');
      return null;
    }
    final count = {for (final chapter in sample.chapters) chapter.book}.length;
    _step(
      reading,
      AiRepairStepState.done,
      '$count 本書，共 ${sample.chapters.length} 章',
    );
    log
      ..section('讀已存的章節')
      ..both(reading.detail!);
    return sample;
  }

  Future<AiReplaceRuleBookJob> _openJob(AiShelfAdsSample sample) async {
    final chapters = [
      for (final chapter in sample.chapters)
        (number: chapter.number, text: chapter.text),
    ];
    final job = await AiReplaceRuleBookJob.open(
      chapters.first,
      _cancelToken,
      labels: {
        for (final (:number, text: _) in chapters)
          number: sample.labelOf(number),
      },
    );
    chapters.skip(1).forEach(job.addChapter);
    return job;
  }

  Future<AiReply> _askOrReplay(
    List<AiMessage> messages,
    CancelToken token,
  ) async {
    final reply = _pending;
    if (reply == null) return _ask(messages, token);
    _pending = null;
    // 用量在收到回覆時就算過了。
    return AiReply(
      content: reply.content,
      toolCalls: reply.toolCalls,
      reasoning: reply.reasoning,
      reasoningDetails: reply.reasoningDetails,
      responseItems: reply.responseItems,
      dropsThinking: reply.dropsThinking,
    );
  }

  Future<void> _askAi(AiShelfAdsSample sample, AiReplaceRuleBookJob job) async {
    _step(asking, AiRepairStepState.running);
    final resume = _resume;
    final secrets = _secrets;
    final wish = description;
    final habit = preference;
    final opening = await Isolate.run(
      () => aiShelfAdsMessages(
        sample: sample,
        description: wish,
        preference: habit,
        secrets: secrets,
      ),
    );
    _checkCancelled();
    // 接著做時偏好可能改了，開場換成照現在的；後面的對話照舊。
    resume?.messages.setRange(0, opening.length, opening);
    final end = await runAgent(
      _AdsAgent(this, opening, job, sample),
      ask: _askOrReplay,
      cancelToken: _cancelToken,
      resume: resume,
    );
    log.full('$aiShelfAdsStatsMarker${jsonEncode(end.stats.toMap())}');
    if (_cancelToken.isCancelled) {
      _halt();
      return;
    }
    if (end.kind == AgentEndKind.completed) {
      _finish();
      return;
    }
    if (end.serviceInterrupted && _lastSaved != null) {
      final progress = jsonDecode(_lastSaved!) as Map<String, Object?>
        ..['interrupted'] = true
        ..[aiRetryAtKey] = end.retryAt?.millisecondsSinceEpoch
        ..['tokens'] = tokens;
      if (progress['loop'] case final Map<String, Object?> loop) {
        AgentCheckpoint.afterInterruption(loop, end.stats);
      }
      onCheckpoint?.call(jsonEncode(progress));
      log.both('AI 服務中斷，已暫停：${end.reason}');
      _phase = WorkPhase.paused;
      _notify();
      return;
    }
    _step(asking, AiRepairStepState.failed);
    _end(AiShelfAdsOutcome.unfinished, end.reason);
  }

  /// 試套 AI 交的整份清單；有要收窄的傳回給 AI 的原因，結果先記著。
  Future<List<String>> _judge(
    List<Object?> rules,
    AiReplaceRuleBookJob job,
    AiShelfAdsSample sample,
  ) async {
    _step(trying, AiRepairStepState.running, '${rules.length} 條規則');
    final trial = AiReplaceRuleTrial(
      preview: _preview,
      book: job,
      cancelToken: _cancelToken,
      chineseConvertType: sample.chineseConvertType,
      secrets: _secrets,
      skippedJsRules: sample.skippedJsRules,
      aiSelected: true,
      timeLimit: trialTimeLimit,
    );
    final bookOf = {
      for (final chapter in sample.chapters) chapter.number: chapter.book,
    };
    final found = <AiShelfAdsCandidate>[];
    final failed = <String>[];
    final problems = <String>[];
    final seen = <(String, String, bool)>{};
    for (final (i, data) in rules.indexed) {
      _checkCancelled();
      try {
        final rule = readAiReplaceRule(data, scope: null);
        if (!seen.add((rule.pattern, rule.replacement, rule.isRegex))) continue;
        final (:chapter, :selection) = await Isolate.run(
          () => _locate(data, sample),
        );
        _checkCancelled();
        final suggestion = await trial.run(
          rule,
          chapter: chapter.text,
          number: chapter.number,
          selection: selection,
        );
        problems.addAll(suggestion.problems);
        found.add(
          AiShelfAdsCandidate(
            suggestion: suggestion,
            books: {
              for (final number
                  in suggestion.bookReview?.changedNumbers ?? [chapter.number])
                ?bookOf[number],
            }.toList()..sort(),
          ),
        );
      } on FormatException catch (error) {
        failed.add('第 ${i + 1} 條：${error.message}');
        if (error is AiReplaceRuleTrialException) {
          problems.add('第 ${i + 1} 條：${error.feedback}');
        }
      }
    }
    _checkCancelled();
    candidates = found;
    failures = failed;
    final all = [...failed, ...problems];
    _step(
      trying,
      AiRepairStepState.done,
      all.isEmpty ? '${found.length} 條可用' : '${found.length} 條可用，有規則要收窄',
    );
    log
      ..section('試套規則')
      ..both(all.isEmpty ? '${found.length} 條，沒有問題' : all.join('\n'));
    return all;
  }

  /// AI 抄來的那一處在哪一章：先找它說的那本，再找其他本。
  static ({AiShelfAdsChapter chapter, ReplaceRuleSelection selection}) _locate(
    Object? data,
    AiShelfAdsSample sample,
  ) {
    final example = switch (data) {
      {'example': final String text} => text.trim(),
      _ => '',
    };
    final book = switch (data) {
      {'book': final int number} => number - 1,
      _ => -1,
    };
    if (example.isEmpty) {
      throw const FormatException('少了 example，請逐字抄一處要刪的雜訊');
    }
    for (final own in [true, false]) {
      for (final chapter in sample.chapters) {
        if ((chapter.book == book) != own) continue;
        final start = chapter.text.indexOf(example);
        if (start < 0) continue;
        return (
          chapter: chapter,
          selection: (start: start, end: start + example.length),
        );
      }
    }
    throw const FormatException('在抽查的章節裡找不到 example，請逐字抄原文');
  }

  /// 勾選的幾條一起套用會不會把哪一章清空；沒問題是 null。
  Future<String?> checkTogether(
    List<AiShelfAdsCandidate> picked, {
    String? Function(AiShelfAdsCandidate)? scopeOf,
  }) async {
    if (picked.length < 2) return null;
    final rules = aiShelfAdsRules(picked, scopeOf: scopeOf ?? (_) => null);
    for (final chapter in _sample!.chapters) {
      final book = books[chapter.book];
      final applicable = [
        for (final rule in rules)
          if (rule.matchesScope(bookName: book.name, bookOrigin: book.origin))
            rule,
      ];
      if (applicable.length < 2) continue;
      final result = await _preview.run(
        applicable,
        chapter.text,
        chineseConvertType: _chineseConvertType ?? 0,
      );
      final message = switch (result) {
        ReplaceRulePreviewDone(:final text) =>
          aiReplaceRuleChapterIsEmpty(text) ? '勾選的規則一起套用會清空一章' : null,
        null => '規則試跑已停止',
        _ => result.display,
      };
      if (message != null) return message;
    }
    return null;
  }

  void _finish() {
    _end(
      candidates.isEmpty && failures.isEmpty
          ? AiShelfAdsOutcome.nothing
          : AiShelfAdsOutcome.found,
      null,
    );
  }

  /// 按了暫停或結束，手上那一步停好了。
  void _halt() {
    if (_phase == WorkPhase.pausing) {
      _phase = WorkPhase.paused;
      log
        ..section('暫停')
        ..both('已暫停');
      _notify();
      return;
    }
    _end(AiShelfAdsOutcome.stopped, null);
  }

  void _end(AiShelfAdsOutcome value, String? reason) {
    outcome = value;
    failure = reason;
    _phase = WorkPhase.finished;
    for (final stage in stages) {
      if (stage.state == AiRepairStepState.running) {
        stage.state = AiRepairStepState.failed;
      }
    }
    log
      ..section('結果')
      ..both(switch (value) {
        AiShelfAdsOutcome.found =>
          '${candidates.length} 條候選，${failures.length} 條用不了',
        AiShelfAdsOutcome.nothing => '沒有找到',
        AiShelfAdsOutcome.stopped => '已結束',
        AiShelfAdsOutcome.unfinished => '沒有做完：$reason',
      });
    _notify();
  }

  void pause() {
    if (_phase != WorkPhase.running) return;
    _phase = WorkPhase.pausing;
    _cancelToken.cancel('已暫停');
    _notify();
  }

  void stop() {
    switch (_phase) {
      case WorkPhase.ending || WorkPhase.finished:
        return;
      case WorkPhase.ready || WorkPhase.paused:
        _end(AiShelfAdsOutcome.stopped, null);
        return;
      case _:
        _phase = WorkPhase.ending;
    }
    if (!_cancelToken.isCancelled) _cancelToken.cancel('已結束');
    _notify();
  }

  void _checkCancelled() {
    if (_cancelToken.cancelError case final error?) throw error;
  }

  void _step(AiRepairStep step, AiRepairStepState state, [String? detail]) {
    step
      ..state = state
      ..detail = detail ?? step.detail;
    _notify();
  }

  /// 讀回存檔時，已經做完的段畫成做完。
  void _syncStages() {
    if (_submitted == null) return;
    asking.state = AiRepairStepState.done;
  }

  // 規則要原樣試套，不能在搜尋文字或替換文字中插入遮蔽符號。
  // 連附帶的說明、例句也確認，遇到包含登入資料的整條略過。
  List<Object?>? _savedRules(List<Object?>? rules, Set<String> secrets) {
    if (rules == null || secrets.isEmpty) return rules;
    return rules.where((rule) {
      final json = jsonEncode(rule);
      return redactAiRepairSecrets(json, secrets) == json;
    }).toList();
  }

  void _save(AgentCheckpoint? loop, {AiMessage? received}) {
    final save = onCheckpoint;
    if (save == null) return;
    final secrets = _secrets;
    final checkpoint = loop?.toJson();
    if (checkpoint != null && secrets.isNotEmpty) {
      AgentCheckpoint.hideSecretsIn(checkpoint, secrets);
    }
    final progress = jsonEncode({
      'version': aiShelfAdsProgressVersion,
      'prompt': aiShelfAdsPromptVersion,
      'description': redactAiRepairSecrets(description, secrets),
      'bookUrls': bookUrls.map(AiShelfAdsBook.savedKey).toList(),
      'serviceLabel': redactAiRepairSecrets(serviceLabel, secrets),
      'serviceStamp': ?_serviceStamp,
      'log': log.fileName,
      'tokens': tokens,
      'narrowed': _narrowed,
      'books': [for (final book in _books) book.checkpoint()],
      'chineseConvertType': ?_chineseConvertType,
      if ((received ?? _pending) case final reply?)
        'pending': agentMessageToJson(
          hideSecretsInMessages([reply], secrets).single,
        ),
      'previous': ?_savedRules(_previous, secrets),
      'submitted': ?_savedRules(_submitted, secrets),
      'loop': ?checkpoint,
    });
    _lastSaved = progress;
    save(progress);
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    if (!_cancelToken.isCancelled) _cancelToken.cancel('已關閉');
    _preview.cancel();
    log.finish();
    super.dispose();
  }
}

/// 找廣告這件事（[AgentTask]）：只有一個交回清單的工具。
final class _AdsAgent extends AgentTask<List<Object?>> {
  _AdsAgent(this.s, this._opening, this._job, this._sample);

  final AiShelfAdsSession s;
  final List<AiMessage> _opening;
  final AiReplaceRuleBookJob _job;
  final AiShelfAdsSample _sample;
  int _logged = 0;

  /// 剛收到、還沒試套的清單。
  AiMessage? _received;

  @override
  List<AiMessage> opening() => _opening;

  @override
  String redact(String text) => redactAiRepairSecrets(text, s._secrets);

  @override
  Set<String> get secrets => s._secrets;

  @override
  void restart(int attempt, String why) => _logged = 0;

  @override
  void checkpoint(AgentCheckpoint state) {
    s._resume = state;
    s._save(state);
  }

  @override
  int get maxToolCallsPerReply => 1;

  @override
  void roundStarted(int attempt, int round, List<AiMessage> messages) {
    s._step(
      s.asking,
      AiRepairStepState.running,
      s._narrowed ? '收窄規則' : '看 ${_sample.books.length} 本書的片段',
    );
    s.log.section('第 $round 輪', round: true);
    for (final message in messages.skip(_logged)) {
      s.log.message(message.role, message.content);
    }
    _logged = messages.length;
  }

  @override
  void resending(AgentRoundRecord record, Duration wait) {
    if (record.usage case final usage?) {
      s.tokens += usage.prompt + usage.completion;
    }
    s.log
      ..both(agentRoundText(record))
      ..both(agentResendText(wait))
      ..full(record.error ?? '');
    s._notify();
  }

  /// 等補送、試套規則時暫停或關掉夜讀，剛才那次的用量也算得到。收到的清單
  /// 一起存，接著做時就地重播，不再算一次用量。
  @override
  void spent(AgentStats stats) {
    final received = _received;
    _received = null;
    s._save(s._resume?..spend(stats), received: received);
  }

  @override
  void roundEnded(AgentRoundRecord record) {
    if (record.usage case final usage?) {
      s.tokens += usage.prompt + usage.completion;
    }
    s.log.both(agentRoundText(record));
    final reply = record.reply;
    if (reply == null) {
      s.log.full(record.error ?? '沒有回覆');
    } else {
      if (reply.toolCalls.isNotEmpty) {
        _received = AiMessage.reply(reply);
      }
      if (reply.reasoning.isNotEmpty) s.log.thinking(reply.reasoning);
      if (reply.content.trim().isNotEmpty) s.log.reply(reply.content);
      for (final call in reply.toolCalls) {
        s.log.toolCall(call.name, call.arguments);
      }
      _logged = record.sentMessages + 1;
    }
    s._notify();
  }

  @override
  AgentParse<List<Object?>> parse(AiToolCall call) {
    const badCall = '# 讀不懂工具呼叫';
    final (:args, :fact, :malformed) = decodeToolCall(
      call,
      aiShelfAdsTools,
      badCall: badCall,
    );
    if (args == null) return AgentBadCommand(fact, malformed: malformed);
    if (args['rules'] case final List<Object?> rules
        when rules.length <= aiShelfAdsMaxRules) {
      return AgentCommand(rules, agentCommandKey(call.name, args));
    }
    return AgentBadCommand(
      '${missingToolArguments(call, aiShelfAdsTools, badCall)}'
      '，最多 $aiShelfAdsMaxRules 條',
    );
  }

  @override
  String noToolCall(AiReply reply) => '# 這一輪沒有呼叫工具。請用 $aiShelfAdsSubmit 交回規則清單';

  @override
  Future<AgentResult> execute(List<Object?> rules) async {
    s._step(s.asking, AiRepairStepState.done, '找到 ${rules.length} 條候選');
    final problems = await s._judge(rules, _job, _sample);
    // 只請 AI 收窄一次；還有問題的留在清單，附警告、預設不勾（同 ADR 0091）。
    if (problems.isNotEmpty && !s._narrowed) {
      s._previous = rules;
      s._narrowed = true;
      return AgentRejected(aiShelfAdsFeedback(problems));
    }
    // 交出了：App 這時被收掉，接著做只要重新試套。
    s
      .._previous = null
      .._submitted = rules
      .._save(null);
    return const AgentAccepted();
  }
}

/// 存進替換規則的那幾條：套用範圍由讀者選，不沿用 AI 給的。
List<ReplaceRule> aiShelfAdsRules(
  Iterable<AiShelfAdsCandidate> picked, {
  required String? Function(AiShelfAdsCandidate candidate) scopeOf,
}) => [
  for (final item in picked)
    ReplaceRule.fromJson(item.suggestion.rule.toJson())..scope = scopeOf(item),
];

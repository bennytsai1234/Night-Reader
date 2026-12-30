import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:night_reader/core/background_work/work_phase.dart';
import 'package:night_reader/core/ai_repair/agent_loop.dart';
import 'package:night_reader/core/ai_repair/ai_chat_client.dart';
import 'package:night_reader/core/ai_repair/ai_repair_log.dart';
import 'package:night_reader/core/ai_repair/ai_repair_secrets.dart';
import 'package:night_reader/core/ai_repair/ai_repair_settings.dart';
import 'package:night_reader/core/ai_repair/ai_repair_step.dart';
import 'package:night_reader/core/ai_repair/ai_service_wait.dart';
import 'package:night_reader/core/ai_repair/ai_task_preference.dart';
import 'package:night_reader/core/models/search/ai_find_record.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source_logic.dart';
import 'package:night_reader/core/chinese/chinese_utils.dart';
import 'package:night_reader/core/network/secret_text.dart';
import 'package:night_reader/core/utils/string_utils.dart';
import 'package:pool/pool.dart';
import 'package:uuid/uuid.dart';

import 'ai_find_library.dart';
import 'ai_find_prompt.dart';
import 'ai_find_privacy.dart';
import 'ai_find_progress.dart';
import 'ai_find_scope.dart';
import '../models/json_read.dart';

/// 完整紀錄裡統計那一行的開頭，後面接 JSON（同 AI 修復的評估表）。
const String aiFindStatsMarker = 'NR-AI-FIND-STATS ';

/// 第 2 版起只存本機可核對的搜尋範圍。能核對的第 1 版仍可接續。
const int aiFindProgressVersion = 2;

/// AI 回覆中、還沒叫工具時，這一輪寫的事。
const String aiFindThinking = '想下一步…';

/// 一次 AI 找書（ADR 0060）：使用者的描述與深度交給和任務無關的迴圈
/// （[runAgent]），工具的實際抓取在 [AiFindLibrary]。頁面看 [rounds]、
/// [tokens] 與結果；返回或離開夜讀照跑（背景工作）。
class AiFindSession extends ChangeNotifier {
  AiFindSession({
    required this.description,
    required this.depth,
    required this._library,
    AgentAsk? ask,
    AiService? service,
    String? conversationId,
    String preference = '',
    this.count = aiFindDefaultCount,
    this.avoid = const [],
    this.serviceLabel = '',
    String scope = '',
    AiRepairLog? log,
    String? id,
    DateTime? startedAt,
  }) : assert(ask != null || service != null),
       scope = AiFindScope.save(scope),
       preference = maskPreferenceKey(preference, service?.apiKey),
       _apiKey = service?.apiKey ?? '',
       log = log ?? AiRepairLog.find(description: description),
       id = id ?? const Uuid().v4(),
       conversationId = conversationId ?? const Uuid().v4(),
       _serviceStamp = service == null ? null : _stamp(service),
       startedAt = startedAt ?? DateTime.now() {
    _ask =
        ask ??
        _apart(askService(service!, conversationId: this.conversationId));
  }

  /// 存檔、寫紀錄、組請求與讀回覆都要一小段時間，接在一起會佔住畫面。
  static AgentAsk _apart(AgentAsk send) => (messages, cancelToken) async {
    await _yield();
    final reply = await send(messages, cancelToken);
    await _yield();
    return reply;
  };

  // 標籤只連起同一段對話。端點、模型或思考設定有變就換掉，
  // 服務專用資料也不沿用。存檔不放服務網址或金鑰。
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

  final String conversationId;
  final String? _serviceStamp;
  bool _serviceChanged = false;
  bool get serviceChanged => _serviceChanged;
  bool _interrupted = false;
  bool get interrupted => _interrupted;

  /// 服務中斷時要求等到什麼時候；沒有要求時是 null。
  DateTime? get retryAt => _retryAt;
  DateTime? _retryAt;
  final String preference;

  /// 讀回暫停時存的 [progress]（每一輪開頭存的那份），還沒開始；[start] 從
  /// 存的那一輪接著問（背景工作接著做，ADR 0058）。[library] 收到存檔裡的
  /// 搜尋範圍。[serviceLabel] 沒給是照存檔的（只顯示、不接著做）。[log] 是同
  /// 一次開 App 裡暫停前的紀錄；App 重開後沒有，接著寫同一個檔。格式不對時
  /// 丟 [FormatException]。
  factory AiFindSession.restore(
    AiFindProgress progress, {
    required AiFindLibrary Function(String scope) library,
    AgentAsk? ask,
    AiService? service,
    String? serviceLabel,
    AiRepairLog? log,
  }) {
    final json = progress.data;
    if (json['version'] != 1 && json['version'] != aiFindProgressVersion) {
      throw const FormatException('不是這一版存的找書');
    }
    T read<T>(String key) => switch (json[key]) {
      final T value => value,
      _ => throw FormatException('找書的存檔少了 $key'),
    };
    final description = read<String>('description');
    final scope = _savedScope(json['version'], read<String>('scope'));
    final savedLabel = json['serviceLabel'];
    final label = serviceLabel ?? (savedLabel is String ? savedLabel : '');
    final same = service == null
        ? savedLabel == label
        : json['serviceStamp'] == _stamp(service);
    final tag = json['conversationId'];
    final session = AiFindSession(
      conversationId:
          same &&
              tag is String &&
              RegExp(r'^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$')
                  .hasMatch(tag)
          ? tag
          : null,
      service: service,
      description: description,
      depth: AiFindDepth.fromName(read<String>('depth')),
      // 早於本數與清單的存檔沒有這兩項；接著做時它們已在存下的對話裡。
      count: switch (json['count']) {
        final int count => count,
        _ => aiFindDefaultCount,
      },
      avoid: switch (json['avoid']) {
        final List<Object?> items => items.whereType<String>().toList(),
        _ => const [],
      },
      library: library(scope),
      ask: ask,
      serviceLabel: label,
      scope: scope,
      log:
          log ??
          AiRepairLog.find(
            description: description,
            fileName: read<String>('log'),
          ),
      id: read<String>('id'),
      startedAt: DateTime.fromMillisecondsSinceEpoch(read<int>('startedAt')),
    );
    session
      .._serviceChanged = !same
      .._encoder = progress.encoder ?? AiFindProgressEncoder()
      .._interrupted = json['interrupted'] == true
      .._retryAt = same ? aiRetryAtFrom(json) : null
      .._newTurn = json['newTurn'] == true
      ..tokens = read<int>('tokens')
      ..rounds.addAll([
        for (final round in read<List<Object?>>('rounds'))
          AiRepairStep.fromJson(round, kind: AiRepairStepKind.round),
      ])
      // 暫停後換了服務或模型：舊服務專用的思考資料不送給新的（程式審查）。
      .._resume = same ? progress.loop : progress.loop.withoutServiceData()
      .._agentState = read<Map<String, Object?>>('agent');
    return session;
  }

  static String _savedScope(Object? version, String scope) {
    if (version == 1) return AiFindScope.save(scope);
    if (version == aiFindProgressVersion &&
        (scope.isEmpty || AiFindScope.isReference(scope))) {
      return scope;
    }
    return AiFindScope.unavailable;
  }

  /// 存檔裡看得出來的那幾項（描述、深度、開始的時刻），接不下去時用來
  /// 照沒找完收尾；連這些都讀不出來是 null。
  static AiFindRecord? brokenRecord(String progress, String why) {
    try {
      final json = jsonDecode(progress);
      if (json case {
        'id': final String id,
        'description': final String description,
        'depth': final String depth,
        'startedAt': final int startedAt,
      }) {
        return AiFindRecord(
          id: id,
          description: description,
          depth: depth,
          createdAt: startedAt,
          outcome: AiFindOutcome.unfinished,
          failure: why,
          rounds: switch (json['rounds']) {
            final List<Object?> rounds => rounds.length,
            _ => 0,
          },
          tokens: switch (json['tokens']) {
            final int tokens => tokens,
            _ => 0,
          },
        );
      }
    } on FormatException {
      // 讀不出來就不留。
    }
    return null;
  }

  /// 這次找書的編號：存成「過去的找書」那一筆時用（兩台不會撞號）。
  final String id;

  /// 問使用者的 AI 服務，帶著找書的工具。
  static AgentAsk askService(AiService service, {String? conversationId}) {
    final client = AiChatClient(service, conversationId: conversationId);
    return (messages, cancelToken) =>
        client.complete(messages, tools: aiFindTools, cancelToken: cancelToken);
  }

  final String description;
  final AiFindDepth depth;

  /// 這次要找幾本：交出超過就退回。
  final int count;

  /// 這次找書送給 AI 的「不想看的」清單（開始那一刻的，之後改清單不影響）。
  final List<String> avoid;

  /// 「送到 主機名 · 模型」那行。
  final String serviceLabel;

  /// 搜尋範圍的本機識別。接續和補充條件都沿用。
  final String scope;
  final AiRepairLog log;
  final AiFindLibrary _library;
  late final AgentAsk _ask;
  final CancelToken _cancelToken = CancelToken();
  final DateTime startedAt;

  /// 每一輪開頭存下的那份，給背景工作寫進檔案。
  void Function(AiFindProgress progress)? onCheckpoint;

  /// 接著做時迴圈與工具的狀態（[restore] 讀回來的）。
  AgentCheckpoint? _resume;

  /// 最近一次存的內容，還沒遮登入值；對話與工具狀態是存的當下另外抄的一份。
  /// `secrets` 是那時遮掉的登入值。
  _Saved? _lastSaved;
  AiFindProgressEncoder _encoder = AiFindProgressEncoder();
  bool _newTurn = false;
  List<AiMessage>? _accepted;

  final String _apiKey;
  Set<String> get _secrets =>
      _apiKey.isEmpty ? _library.secrets : {..._library.secrets, _apiKey};
  AiFindPrivacy get _privacy => AiFindPrivacy(_secrets);

  /// 存這一份並記著內容，之後補用量、暫停時直接改它再存。
  void _save(
    Map<String, Object?> head,
    AgentCheckpoint loop,
    Map<String, Object?> agent,
  ) {
    final secrets = {..._secrets};
    final progress = _encoder.encode(
      head: head,
      loop: loop,
      agent: agent,
      secrets: secrets,
    );
    _lastSaved = (head: head, loop: loop, agent: agent, secrets: secrets);
    onCheckpoint?.call(progress);
  }

  bool get canFollowUp => outcome == AiFindOutcome.found && _accepted != null;

  /// 只讓眼前的結果接著問。報告、用量和本輪上限另算，舊的對話和書號照留。
  /// 原對話與標籤不進「過去的找書」或跟著報告同步。
  AiFindProgress followUpProgress(String text) {
    final extra = text.trim();
    if (extra.isEmpty || !canFollowUp) throw StateError('沒有可接續的找書或補充條件');
    final updated = '$description\n補充：$extra';
    final turn = redactAiRepairSecrets(
      '# 補充條件\n$extra\n請沿用先前的要求和查過的書，條件有變時以這次為準，重新交出推薦。',
      _secrets,
    );
    return _encoder.encode(
      head: {
        ..._conversation(),
        'id': const Uuid().v4(),
        'description': updated,
        'newTurn': true,
        'startedAt': DateTime.now().millisecondsSinceEpoch,
        'log': AiRepairLog.find(description: updated).fileName,
        'tokens': 0,
        'rounds': const <Object?>[],
      },
      loop: _opening([..._accepted!, AiMessage.user(turn)]),
      agent: {...?_agentState, 'readChars': 0},
      secrets: _secrets,
    );
  }

  static AgentCheckpoint _opening(List<AiMessage> messages) => AgentCheckpoint(
    attempt: 1,
    round: 0,
    messages: messages,
    noCommand: 0,
    badCommand: 0,
    rejections: 0,
    calls: const {},
    lastResult: const {},
    stats: const {},
  );

  Map<String, Object?>? _agentState;

  /// AI 問過的每一輪：頁面上最後一輪是「現在在做的事」，之前的收在「經過」。
  final List<AiRepairStep> rounds = [];

  /// 這次找書用了多少 token（服務回報的送出加回覆，含打中快取的）。
  int tokens = 0;

  /// 這次找書的工具輸出累計幾個字：到 [aiFindReadBudget] 就不再讀，請 AI 交出
  /// （寫進暫停存檔，接著做時照存的值算）。
  int readChars = 0;

  List<AiFindPick> picks = const [];

  /// 差一點的書：和描述有共同點、只差一個條件沒推薦；理由寫差在哪、像在哪。
  List<AiFindPick> passed = const [];

  /// AI 交出時寫的說明。
  String summary = '';

  AiFindOutcome? outcome;

  /// 沒找完時的原因。
  String? failure;

  AgentStats? stats;

  WorkPhase _phase = WorkPhase.ready;
  bool _disposed = false;

  /// 走到哪：還沒開始、做著、正在暫停、正在結束、已暫停（停在一輪開頭，等
  /// 使用者按繼續或結束）、做完（[outcome] 有值）。
  WorkPhase get phase => _phase;

  bool get isFinished => _phase == WorkPhase.finished;

  bool get isPaused => _phase == WorkPhase.paused;

  /// 現在在做的事：最後一輪的工具（同一輪幾個用「；」接起來），還沒叫工具
  /// 時是 [aiFindThinking]。頁面與通知內文用它。
  String get now {
    final round = rounds.lastOrNull;
    if (round == null) return '準備中…';
    final detail = (round.detail ?? '').trim();
    return detail.isEmpty ? aiFindThinking : detail;
  }

  /// 接著做時從第幾輪問起（紀錄裡寫）。
  int get nextRound => rounds.length + 1;

  /// 開始找，或從存的那一輪接著找；回傳找完（結束、出錯也算）或暫停好的
  /// 時刻。
  Future<void> start() async {
    if (_phase != WorkPhase.ready) return;
    _phase = WorkPhase.running;
    _notify();
    // 書源的規則寫了又馬上刪掉的登入值與 Cookie，重讀時已經看不到。
    final stopWatching = watchSecrets(_library.secrets);
    try {
      await _find();
    } finally {
      stopWatching();
    }
  }

  Future<void> _find() async {
    final resume = _resume;
    _resume = null;
    _interrupted = false;
    _retryAt = null;
    log.redact = (text) => _privacy.text(text);
    if (resume == null || _newTurn) {
      log
        ..header(
          '$serviceLabel · 深度 ${depth.label}',
          prompt: aiFindPromptVersion,
        )
        ..full(
          '（迴圈的設定：${AiAgentKnobs.summary}；找書：一則回覆最多 '
          '$aiFindMaxToolCallsPerReply 個呼叫、同時 $aiFindMaxParallelTools 個、'
          '讀取上限 $aiFindReadBudget 字）',
        )
        ..tools(
          const JsonEncoder.withIndent('  ').convert(aiToolsJson(aiFindTools)),
        );
    } else {
      log
        ..section('接著做')
        ..both('從第 $nextRound 輪接著問（$serviceLabel）');
    }
    // 找不到原來的站或分組時，不能把關鍵字送到使用者沒有選的站。
    if (_library case final AiFindScopeGuard guard) {
      bool available;
      try {
        available = await guard.acceptsScope(scope);
      } catch (_) {
        available = false;
      }
      if (!available && _phase == WorkPhase.running) {
        _end(AiFindOutcome.unfinished, AiFindScope.message);
        return;
      }
    }
    final agent = _FindAgent(this);
    if (resume != null) {
      try {
        await agent.restore(_agentState ?? const {}, resume);
        await _library.learnSecrets(agent.origins);
      } catch (_) {
        // 核對失敗時，不能拿可能仍有登入值的舊對話再問一次。
        _end(AiFindOutcome.unfinished, AiFindScope.message);
        return;
      }
    }
    // 讀取分組或還原來源時已可按暫停。取消後不會進入第一輪，先補存
    // 這一輪的開頭，接續時一樣要核對原來的範圍，不能先送出詢問。
    if (_phase == WorkPhase.pausing) {
      agent.checkpoint(resume ?? _opening(agent.opening()));
    }
    _agentState = null;
    final AgentEnd end;
    try {
      end = await runAgent(
        agent,
        ask: _ask,
        cancelToken: _cancelToken,
        resume: resume,
        attempts: 1,
        onAccepted: (messages) => _accepted = messages,
      );
    } catch (error, stack) {
      // 迴圈本身不該丟；丟了也要有結果，不讓頁面停在進行中。
      log.both('找書中斷：$error\n$stack');
      _end(AiFindOutcome.unfinished, '找書中斷：$error');
      return;
    }
    stats = end.stats;
    final saved = _lastSaved;
    _lastSaved = null;
    if (end.serviceInterrupted &&
        saved != null &&
        _phase == WorkPhase.running) {
      // 不保存錯誤回應（可能含帳戶資訊）或未完成的半輪。開銷仍照服務回報。
      _interrupted = true;
      _retryAt = end.retryAt;
      _save(
        {
          ...saved.head,
          'interrupted': true,
          aiRetryAtKey: _retryAt?.millisecondsSinceEpoch,
          'tokens': tokens,
        },
        saved.loop..spend(end.stats),
        saved.agent,
      );
      _phase = WorkPhase.paused;
      log
        ..section('AI 服務中斷')
        ..both('已暫停，繼續時重問這一輪。')
        ..finish();
      _notify();
      return;
    }
    if (end.kind == AgentEndKind.cancelled && _phase == WorkPhase.pausing) {
      // 暫停：結果不寫；接著做的是最後存的那一輪開頭，另開一段接著寫同
      // 一個檔，這一段的紀錄放回一般的修剪。
      if (saved != null && !setEquals(saved.secrets, _secrets)) {
        // 開頭已經存過，之後才知道的登入值也要遮掉。
        _save(saved.head, saved.loop, saved.agent);
      }
      _phase = WorkPhase.paused;
      log
        ..section('暫停')
        ..both('暫停了，存的是第 ${stats!.rounds} 輪問完之後的樣子')
        ..finish();
      _notify();
      return;
    }
    switch (end.kind) {
      case AgentEndKind.completed:
        _agentState = agent.snapshot();
        _end(AiFindOutcome.found, null);
      case AgentEndKind.cancelled:
        _end(AiFindOutcome.stopped, '已結束');
      case AgentEndKind.unconfirmed || AgentEndKind.failed:
        _end(AiFindOutcome.unfinished, end.reason);
    }
    _logStats(end);
  }

  /// 這次找書的報告（「過去的找書」的一筆）；還沒結束時是 null。停止與沒
  /// 找完的也留著（ADR 0060：每一次找書都留著）。
  ///
  /// 結束後不會再變，只整理一次：頁面每次重畫都會讀，書單每次重遮一遍登入值
  /// 會佔住主執行緒。
  AiFindRecord? get record => outcome == null ? null : _record ??= _report();
  AiFindRecord? _record;

  AiFindRecord _report() {
    return AiFindRecord(
      id: id,
      description: _privacy.text(description),
      depth: depth.name,
      createdAt: startedAt.millisecondsSinceEpoch,
      outcome: outcome!,
      failure: _privacy.text(failure ?? ''),
      summary: _privacy.text(summary),
      picks: _privacy.picks(picks),
      passed: _privacy.picks(passed),
      rounds: rounds.length,
      tokens: tokens,
    );
  }

  /// 結束：正在跑的搜尋與抓取跟著取消，結果照「已結束」收尾。暫停中（或
  /// 還沒開始接著做）的直接收尾。
  void stop() {
    switch (_phase) {
      case WorkPhase.ending || WorkPhase.finished:
        return;
      case WorkPhase.ready || WorkPhase.paused:
        _end(AiFindOutcome.stopped, '已結束');
        return;
      case _:
        _phase = WorkPhase.ending;
    }
    if (!_cancelToken.isCancelled) _cancelToken.cancel('已結束');
    final last = rounds.lastOrNull;
    if (last != null && last.state == AiRepairStepState.running) {
      last
        ..state = AiRepairStepState.failed
        ..detail = '已結束';
    }
    _notify();
  }

  /// 暫停：正在跑的搜尋與抓取跟著取消；接著做時從最後存的那一輪開頭問起，
  /// 這一輪做到一半的不留。
  void pause() {
    if (_phase != WorkPhase.running) return;
    _phase = WorkPhase.pausing;
    if (!_cancelToken.isCancelled) _cancelToken.cancel('已暫停');
    _notify();
  }

  Map<String, Object?> _conversation() => {
    'version': aiFindProgressVersion,
    'prompt': aiFindPromptVersion,
    'conversationId': conversationId,
    'serviceStamp': ?_serviceStamp,
    'depth': depth.name,
    'count': count,
    'avoid': avoid,
    'scope': scope,
    'serviceLabel': serviceLabel,
  };

  /// 存一份「這一輪開頭」的樣子（[AgentTask.checkpoint] 叫的）：同步編成
  /// 文字，之後的工具改了狀態也不影響存下的這份。用量之後會補進這一份
  /// （[_spent]），所以另抄一份。
  void _checkpoint(AgentCheckpoint state, Map<String, Object?> agent) {
    if (onCheckpoint == null) return;
    _save(
      {
        ..._conversation(),
        'id': id,
        'description': description,
        'startedAt': startedAt.millisecondsSinceEpoch,
        'log': log.fileName,
        'tokens': tokens,
        // 存的時候上一輪的每個呼叫都有結果了：還在轉的那一列存成做完。正在問的
        // 這一輪接續時會重問，不算。
        'rounds': [
          for (final round in rounds.take(state.round))
            if (round.state == AiRepairStepState.running)
              (AiRepairStep(
                round.title,
                detail: round.detail,
                kind: round.kind,
              )..state = AiRepairStepState.done).toJson()
            else
              round.toJson(),
        ],
      },
      AgentCheckpoint(
        attempt: state.attempt,
        round: state.round,
        messages: state.messages,
        noCommand: state.noCommand,
        badCommand: state.badCommand,
        rejections: state.rejections,
        calls: state.calls,
        lastResult: state.lastResult,
        stats: {...state.stats},
      ),
      agent,
    );
  }

  /// 剛花掉的用量存進這一輪開頭的那份：等補送、跑工具時暫停或關掉夜讀也算
  /// 得到。
  void _spent(AgentStats stats) {
    final saved = _lastSaved;
    if (saved == null) return;
    if (saved.head['tokens'] == tokens) return;
    _save(
      {...saved.head, 'tokens': tokens},
      saved.loop..spend(stats),
      saved.agent,
    );
  }

  void _end(AiFindOutcome value, String? reason) {
    outcome = value;
    failure = reason;
    _phase = WorkPhase.finished;
    final last = rounds.lastOrNull;
    if (last != null && last.state == AiRepairStepState.running) {
      last.state = value == AiFindOutcome.found
          ? AiRepairStepState.done
          : AiRepairStepState.failed;
    }
    final passedLine = passed.isEmpty
        ? ''
        : '看過沒推薦 ${passed.length} 本：'
              '${passed.map((p) => p.book.name).join('、')}\n';
    log
      ..section('結果')
      ..both(switch (value) {
        AiFindOutcome.found =>
          '推薦 ${picks.length} 本：'
              '${picks.map((p) => p.book.name).join('、')}\n$passedLine$summary',
        AiFindOutcome.stopped => '已結束',
        AiFindOutcome.unfinished => '沒有找完：$reason',
      })
      ..finish();
    _notify();
  }

  void _logStats(AgentEnd end) {
    final s = end.stats;
    log.full(
      '$aiFindStatsMarker${jsonEncode({'description': description, 'depth': depth.name, 'end': end.kind.name, 'reason': end.reason, 'picks': picks.length, 'passed': passed.length, 'promptVersion': aiFindPromptVersion, ...s.toMap()})}',
    );
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    if (!_cancelToken.isCancelled) _cancelToken.cancel('已關閉');
    log.finish();
    super.dispose();
  }
}

/// 一輪開頭存下的內容（[AiFindSession._save]）。
typedef _Saved = ({
  Map<String, Object?> head,
  AgentCheckpoint loop,
  Map<String, Object?> agent,
  Set<String> secrets,
});

/// 讓出主執行緒：等著畫的那一格先畫。
Future<void> _yield() => Future<void>.delayed(Duration.zero);

/// 整理上百本書時，每做滿 [_limit] 讓出一次主執行緒。
class _Slice {
  static const _limit = Duration(milliseconds: 2);
  final Stopwatch _spent = Stopwatch()..start();

  bool get isOver => _spent.elapsed >= _limit;

  Future<void> next() async {
    await _yield();
    _spent.reset();
  }
}

/// 工具找到的一本書與 AI 查過它什麼。
class _Found {
  _Found(this.id, this.book);
  final String id;
  SearchBook book;
  Book? detail;
  bool detailTried = false;
  bool readTried = false;

  /// 讀過（或試過讀）最後一章：深入時看是不是太監。
  bool lastTried = false;

  /// 上次存的樣子（[toSaved]），或讀回來的那一份。
  Map<String, Object?>? saved;

  /// 存進進度的樣子。和上次一樣時給同一份，存檔就沿用編好的文字
  /// （[AiFindProgressEncoder]），不重編每一本。
  Map<String, Object?> toSaved() {
    final now = {
      'id': id,
      'book': book.toJson(),
      if (book.cover case final cover?) 'cover': [cover.url, cover.origin],
      'origins': [
        for (final (i, origin) in book.origins.indexed)
          [origin, book.sourceLabels[i]],
      ],
      'detailTried': detailTried,
      'readTried': readTried,
      'lastTried': lastTried,
      if (detail case final detail?)
        'detail': {
          'coverUrl': detail.coverUrl,
          'origin': detail.origin,
          'intro': detail.intro,
          'wordCount': detail.wordCount,
          'kind': detail.kind,
        },
    };
    final last = saved;
    if (last != null && _same(last, now)) return last;
    return saved = now;
  }

  /// 編出來的文字一樣：每一欄的值與先後都相同。
  static bool _same(Object? a, Object? b) {
    if (a is Map<Object?, Object?> && b is Map<Object?, Object?>) {
      if (a.length != b.length) return false;
      final other = b.entries.iterator;
      for (final MapEntry(:key, :value) in a.entries) {
        other.moveNext();
        final MapEntry(key: otherKey, value: otherValue) = other.current;
        if (key != otherKey || !_same(value, otherValue)) return false;
      }
      return true;
    }
    if (a is List<Object?> && b is List<Object?>) {
      if (a.length != b.length) return false;
      for (final (i, value) in a.indexed) {
        if (!_same(value, b[i])) return false;
      }
      return true;
    }
    return a == b;
  }
}

/// 找書這件事（[AgentTask]）：開場是描述與深度，指令是 [AiFindCommand]，
/// 交出由這裡照深度驗收。
final class _FindAgent implements AgentTask<AiFindCommand> {
  _FindAgent(this.s);

  final AiFindSession s;

  final Map<String, _Found> _books = {};
  int _bookNumber = 0;
  final Map<String, String> _idByIdentity = {};
  final Map<String, String> _idByUrl = {};

  /// 搜過的關鍵字：結果與那次搜尋實際的情況（送了幾個書源、花多久），接著
  /// 拿下一批時不再搜一次。編號在給 AI 看到時才給：一次搜尋常有上萬本，
  /// 全部編號的話後面的書編到 b15226（2026-11-15 實跑）。
  final Map<String, Future<_Search>> _searches = {};
  List<AiFindExploreSource>? _exploreSources;

  /// 同時跑幾個搜尋：一個搜尋就同時問 `SearchModel.threadCount` 個書源（16），
  /// 每個搜尋 50 秒到就停（書庫的 `aiFindSearchLimit`）。一起送的越多，50 秒內
  /// 回來的越少（2026-11-15 量的，396 個書源：單獨搜有 2 到 5 個沒回來，兩個
  /// 一起搜 48 到 52 個）。使用者 2026-11-15 選兩個，其餘排隊。
  final Pool _searchSlots = Pool(2);

  /// 篩選一次做一個：幾個一起做的話，它們的每一小段會接在一起佔住畫面。
  final Pool _filterSlot = Pool(1);
  final Map<String, List<String>> _categories = {};
  AiRepairStep? _round;

  /// 這一輪每個呼叫各一句（[_say]），頁面的副標是它們用「；」接起來。
  final List<String> _roundParts = [];
  int _logged = 0;

  AiFindLibrary get _library => s._library;
  CancelToken get _cancel => s._cancelToken;

  @override
  List<AiMessage> opening() => aiFindOpening(
    description: s.description,
    depth: s.depth,
    count: s.count,
    avoid: s.avoid,
    preference: s.preference,
  );

  @override
  String redact(String text) => s._privacy.text(text);

  @override
  Set<String> get secrets => s._secrets;

  /// 查過的書各自的書源。
  Set<String> get origins => {
    for (final found in _books.values) ...found.book.origins,
  };

  /// 每一輪開頭存下工具的狀態：書的編號（對話裡用編號指書）、看過詳情與
  /// 正文沒有、發現頁的書源（編號照順序）。搜過的結果不存：書多，接著做時
  /// 要下一批會重搜一次。發現頁的分類也不存：分類的網址在書庫裡，接著做時
  /// 書庫是新的，重抓一次分類，名稱與抓的網址才出自同一份清單（書源的分類
  /// 會變時，回給 AI 的是現在那個編號的名稱）。
  @override
  void checkpoint(AgentCheckpoint state) => s._checkpoint(state, snapshot());

  Map<String, Object?> snapshot() => {
    if (_bookNumber != _books.length) 'bookNumber': _bookNumber,
    'books': [
      for (final found in _books.values)
        if (found.saved case final saved? when _prepared)
          saved
        else
          found.toSaved(),
    ],
    if (_exploreSources case final sources?)
      'exploreSources': [
        for (final source in sources)
          {
            'url': source.url.isEmpty ? '' : AiFindScope.source(source.url),
            'name': source.name,
            'kind': source.kind.name,
          },
      ],
    // 舊存檔沒有這欄：當成 0，不讓暫停中的找書作廢。
    'readChars': s.readChars,
  };

  /// 正在跑的工具有幾個。
  int _working = 0;

  /// 有幾個工具出錯結束：它動過的書沒有自己編好（[_prepareSave]）。
  int _failures = 0;

  /// 每本書的 [_Found.saved] 都是最新的，存檔不必再逐本比對。
  bool _prepared = false;

  /// 存檔要在一輪開頭一次做完，分不了段；一次搜到幾百本時，逐本編好就要好幾
  /// 格。所以工具做完先分段編好。別的工具還在跑時它可能再改書，由最後做完的
  /// 那個來算數；分段途中有工具出錯結束，它動過的書可能已經編過，重來一遍。
  Future<void> _prepareSave() async {
    final secrets = {...s._secrets};
    final slice = _Slice();
    int failures;
    do {
      failures = _failures;
      for (final found in [..._books.values]) {
        if (slice.isOver) await slice.next();
        final saved = found.toSaved();
        if (s.onCheckpoint != null) s._encoder.prepare(saved, secrets);
      }
    } while (_working <= 1 && failures != _failures);
    _prepared = _working <= 1;
  }

  /// 讀回 [checkpoint] 存的工具狀態；[resume] 的對話已經寫進紀錄。
  Future<void> restore(
    Map<String, Object?> json,
    AgentCheckpoint resume,
  ) async {
    _logged = resume.messages.length;
    if (s._newTurn && _logged > 0) _logged--;
    s.readChars = switch (json['readChars']) {
      final int chars => chars,
      _ => 0,
    };
    // 含登入值的書址不能存下來，但舊對話的書號不能重新配給另一本。
    if (json['bookNumber'] case final int number) _bookNumber = number;
    final slice = _Slice();
    for (final item in switch (json['books']) {
      final List<Object?> list => list,
      _ => const <Object?>[],
    }) {
      if (slice.isOver) await slice.next();
      if (item case {'id': final String id} when id.startsWith('b')) {
        final number = int.tryParse(id.substring(1)) ?? 0;
        if (number > _bookNumber) _bookNumber = number;
      }
      if (item case {
        'id': final String id,
        'book': final Map<String, Object?> data,
      }) {
        // 舊進度的書卡可能把補圖記成自己的。只恢復有配對書源的圖。
        final book = SearchBook.fromJson(data)..cover = null;
        if (item['origins'] case final List<Object?> origins) {
          for (final origin in origins) {
            if (origin case [final String url, final String name]) {
              book.addOrigin(url, name: name == url ? null : name);
            }
          }
        }
        if (item['cover'] case [final String url, final String origin]
            when origin.isNotEmpty && book.origins.contains(origin)) {
          book.cover = (url: url, origin: origin);
        }
        final found = _Found(id, book)
          ..detailTried = item['detailTried'] == true
          ..readTried = item['readTried'] == true
          ..lastTried = item['lastTried'] == true
          ..saved = item as Map<String, Object?>;
        if (item['detail'] case final Map<String, Object?> detail) {
          String? text(String key) => switch (detail[key]) {
            final String value => value,
            _ => null,
          };
          final origin = text('origin');
          final paired =
              origin != null &&
              origin.isNotEmpty &&
              book.origins.contains(origin);
          found.detail = Book(
            name: book.name,
            author: book.author ?? '',
            coverUrl: paired ? text('coverUrl') : null,
            origin: origin ?? book.origin,
            intro: text('intro'),
            wordCount: text('wordCount'),
            kind: text('kind'),
          );
        }
        _books[id] = found;
        _index(id, book);
      }
    }
    if (json['exploreSources'] case final List<Object?> sources) {
      // 用現有書庫重新對照，不照目前的排列補位。舊檔存的是網址，這裡只在
      // 本機換成識別再比對。原來源消失時保留編號，不能讓下一站遞補。
      final available = {
        for (final source in await _library.exploreSources())
          AiFindScope.source(source.url): source,
      };
      _exploreSources = [
        for (final saved in sources) _restoreSource(saved, available),
      ];
    }
    await _prepareSave();
  }

  AiFindExploreSource _restoreSource(
    Object? saved,
    Map<String, AiFindExploreSource> available,
  ) {
    if (saved case {'url': final String url, 'kind': final String kind}
        when url.isNotEmpty) {
      final key = AiFindScope.isSingle(url) ? url : AiFindScope.source(url);
      final source = available[key];
      // 舊版的名稱可能也含登入值。來源已移除或改名時，不能再拿舊名稱
      // 去問服務；編號仍保留，接續時不讓別站冒用。
      if (saved case {'name': final String name}
          when !AiFindScope.isSingle(url) &&
              name != source?.name &&
              name.length >= minSecretLength) {
        _library.secrets.add(name);
      }
      if (source != null && source.kind.name == kind) return source;
    }
    return (url: '', name: '原書源已無法使用', kind: BookSourceKind.novel);
  }

  @override
  void restart(int attempt, String why) {
    _books.clear();
    _bookNumber = 0;
    _idByIdentity.clear();
    _idByUrl.clear();
    _searches.clear();
    _exploreSources = null;
    _categories.clear();
    _logged = 0;
    s.readChars = 0;
    s.log
      ..section('重新開始（第 $attempt 次）')
      ..both('上一次沒跑完：$why；換一段新的對話，從開場重來');
  }

  @override
  void roundStarted(int attempt, int round, List<AiMessage> messages) {
    final previous = _round;
    if (previous != null && previous.state == AiRepairStepState.running) {
      previous.state = AiRepairStepState.done;
    }
    final title = attempt == 1 ? '第 $round 輪' : '第 $attempt 次 · 第 $round 輪';
    _roundParts.clear();
    _round = AiRepairStep(
      title,
      detail: aiFindThinking,
      kind: AiRepairStepKind.round,
    );
    s.rounds.add(_round!);
    s._notify();
    s.log.section(title, round: true);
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

  @override
  void spent(AgentStats stats) => s._spent(stats);

  @override
  void roundEnded(AgentRoundRecord record) {
    if (record.usage case final usage?) {
      s.tokens += usage.prompt + usage.completion;
    }
    s.log.both(agentRoundText(record));
    final reply = record.reply;
    if (reply == null) {
      if (s._phase != WorkPhase.ending) {
        _finishRound((record.error ?? '沒有回覆').split('\n').first, failed: true);
      }
      s.log.full(record.error ?? '沒有回覆');
      s._notify();
      return;
    }
    if (reply.reasoning.isNotEmpty) s.log.thinking(reply.reasoning);
    if (reply.content.trim().isNotEmpty) s.log.reply(reply.content);
    for (final call in reply.toolCalls) {
      s.log.toolCall(call.name, call.arguments);
    }
    if (reply.toolCalls.isNotEmpty) {
      _roundParts.clear();
      _round?.detail = '';
    }
    _logged = record.sentMessages + 1;
    s._notify();
  }

  @override
  void factAdded(String fact) {}

  @override
  AgentParse<AiFindCommand> parse(AiToolCall call) {
    final read = readAiFindCall(call);
    if (read.command case final command?) {
      return AgentCommand(command, read.key);
    }
    _say('讀不懂工具呼叫');
    s.log.both(
      '讀不懂工具呼叫：${read.fact}'
      '${read.malformed ? '（這則回覆不接進對話，同一段對話重送）' : ''}',
    );
    return AgentBadCommand(read.fact, malformed: read.malformed);
  }

  @override
  String noToolCall(AiReply reply) {
    _finishRound('沒有呼叫工具', failed: true);
    s.log.both('沒有呼叫工具');
    return '# 這一輪沒有呼叫工具';
  }

  /// 交出以外都是只讀的查詢：同一則回覆的幾個搜尋一起送（一次搜尋要等
  /// 全部書源，約 70 到 90 秒）。交出要看前面查過哪幾本，照順序。
  @override
  bool runsAlongside(AiFindCommand command) => command is! AiFindSubmit;

  @override
  int get maxToolCallsPerReply => aiFindMaxToolCallsPerReply;

  @override
  int get maxParallelTools => aiFindMaxParallelTools;

  @override
  Future<AgentResult> execute(AiFindCommand command) async {
    if (_cancel.isCancelled) return const AgentToolResult('已停止');
    // 額度用完就不能再讀：交出照舊，免得進退兩難整次失敗。
    if (command is! AiFindSubmit && s.readChars >= aiFindReadBudget) {
      return const AgentToolResult(aiFindReadBudgetSpent);
    }
    _prepared = false;
    _working++;
    final AgentResult result;
    try {
      // 交出和收尾之間不能讓出：那時按暫停，交出的結果會被當成沒做完。
      if (command is AiFindSubmit) {
        await _prepareSave();
        if (_cancel.isCancelled) return const AgentToolResult('已停止');
      }
      result = switch (command) {
        AiFindSearch() => await _search(command),
        AiFindDetail() => await _detail(command),
        AiFindRead() => await _read(command),
        AiFindExplore() => await _explore(command),
        AiFindNames() => await _names(command),
        AiFindShelf() => await _shelf(),
        AiFindSubmit() => _submit(command),
      };
      if (command is AiFindSubmit) {
        // 交出時書卡會補上詳情。
        for (final pick in [...command.books, ...command.passed]) {
          _books[pick.book]?.toSaved();
        }
      } else {
        await _prepareSave();
      }
    } catch (error) {
      _failures++;
      if (_cancel.isCancelled) return const AgentToolResult('已停止');
      final message = error is DioException
          ? (error.message ?? '$error')
          : '$error';
      s.log.both('工具出錯：$message');
      return _metered(AgentToolResult('# 出錯：$message'));
    } finally {
      _working--;
    }
    // 停止或暫停後才回來的不算數：不扣讀取額度，接著做時重問這一輪。
    if (_cancel.isCancelled) return const AgentToolResult('已停止');
    return _metered(result);
  }

  /// 工具輸出計入累計字數；剩不多時附上提醒，用完時說不能再讀。
  AgentResult _metered(AgentResult result) {
    final text = switch (result) {
      AgentToolResult(:final text) => text,
      AgentRejected(:final reason) => reason,
      _ => null,
    };
    if (text == null) return result;
    s.readChars += text.length;
    final left = aiFindReadBudget - s.readChars;
    final todo = switch (s.depth) {
      AiFindDepth.quick => '先挑出最合的幾本再交出',
      AiFindDepth.normal => '先補齊候選書的詳情再交出',
      AiFindDepth.deep => '先補齊候選書要看的詳情與末章再交出',
    };
    final note = left <= 0
        ? '\n\n（這次找書的讀取額度用完了；不能再讀，請照已經看過的書交出推薦。）'
        : left <= aiFindReadWarnLeft
        ? '\n\n（這次找書的讀取額度還剩約 $left 字；$todo。）'
        : '';
    if (note.isEmpty) return result;
    return switch (result) {
      AgentToolResult(:final same) => AgentToolResult(
        '$text$note',
        same: same ?? text,
      ),
      AgentRejected() => AgentRejected('$text$note'),
      _ => result,
    };
  }

  // ---------- 工具 ----------

  Future<AgentResult> _search(AiFindSearch command) async {
    final filter = command.filter;
    final label =
        '搜尋「${command.keyword}」${_kindLabel(command.kind)}'
        '${filter == null ? '' : '，篩「$filter」'}';
    _say('$label…');
    final cacheKey = '${command.kind.name}\u0000${command.keyword}';
    // 存的是搜尋本身：同一則回覆裡同樣的搜尋一起開始時，第二個等第一個。
    final pending = _searches.putIfAbsent(cacheKey, () => _runSearch(command));
    final _Search search;
    try {
      search = await pending;
    } catch (_) {
      // 出錯的不留著：下次同樣的搜尋重搜。
      _searches.remove(cacheKey)?.ignore();
      _say('$label，出錯', replacing: '$label…');
      rethrow;
    }
    _checkCancelled();
    var books = search.books;
    var tiers = search.tiers;
    var heading =
        '# 搜尋「${command.keyword}」（${_kindLabel(command.kind)}，${search.facts}）';
    if (filter != null) {
      final groups = aiFindFilterGroups(filter);
      // 開始篩時一次取好文字：同時跑的另一個搜尋會替同一本書補上更長的
      // 簡介，邊篩邊讀的話同一批書用到的是不同時刻的資料。
      final cards = [for (final book in books) _MatchCard(book)];
      final otherCards = [for (final book in search.others) _MatchCard(book)];
      final (kept, others) = await _filterSlot.withResource(() async {
        // 幾個搜尋剛一起取好文字，或前一個篩選剛做完最後一小段：先讓出一次。
        await Future<void>.delayed(Duration.zero);
        return (
          await _matching(cards, groups),
          (await _matching(otherCards, groups)).length,
        );
      });
      heading += '，篩選「$filter」：${books.length} 本裡符合 ${kept.length} 本';
      // 書名不含關鍵字、沒列給 AI 的那些裡有幾本也符合：只記進紀錄，量過再定
      // 要不要也篩它們（2026-11-15 定只給完全相符與部分相符）。
      if (search.others.isNotEmpty) {
        s.log.note(
          '書名與作者不含「${command.keyword}」的 ${search.others.length} 本裡另有 $others 本符合篩選（沒列出）',
        );
      }
      books = [for (final i in kept) books[i]];
      tiers = [for (final i in kept) tiers[i]];
    }
    if (_shelving != null) await _shelfRegistered();
    _say('$label，找到 ${books.length} 本', replacing: '$label…');
    final text = _bookPage(
      heading,
      books,
      command.page,
      empty: filter == null ? '沒有搜到書' : '沒有符合的書',
      tiers: tiers,
    );
    s.log.note(_head(text));
    return AgentToolResult(text);
  }

  /// [cards] 裡第幾本符合：書名、作者、分類與標籤、簡介裡，[groups] 的每一組
  /// 都有其中一個詞（繁簡、全半形、大小寫都不分）。一次搜尋常有上萬本，每做
  /// [_filterSlice] 就讓出畫面執行緒，讀者正在翻頁時不卡；停止或暫停時丟出
  /// 取消，不再往下比。
  Future<List<int>> _matching(
    List<_MatchCard> cards,
    List<List<String>> groups,
  ) async {
    final wanted = [
      for (final words in groups) [for (final word in words) _matchText(word)],
    ];
    final kept = <int>[];
    final slice = Stopwatch()..start();
    for (final (i, card) in cards.indexed) {
      if (slice.elapsed >= _filterSlice) {
        await Future<void>.delayed(Duration.zero);
        slice.reset();
      }
      _checkCancelled();
      final text = _matchText(card.text);
      if (wanted.every((words) => words.any(text.contains))) kept.add(i);
    }
    return kept;
  }

  static const _filterSlice = Duration(milliseconds: 4);

  void _checkCancelled() {
    if (_cancel.cancelError case final error?) throw error;
  }

  static String _matchText(String? text) =>
      ChineseUtils.t2s(StringUtils.fullToHalf(text ?? '').toLowerCase());

  Future<_Search> _runSearch(AiFindSearch command) =>
      // 計時從輪到它開始：排隊等的時間不算這次搜尋花的。
      _searchSlots.withResource(() async {
        final watch = Stopwatch()..start();
        final result = await _library.search(
          command.keyword,
          command.kind,
          _cancel,
        );
        // 只給完全相符與部分相符（使用者 2026-11-15）：其他結果多半是不理
        // 關鍵字、回固定書單的書源給的，搜一部熱門作品時 682 本裡有 458 本。
        final books = <SearchBook>[];
        final tiers = <int>[];
        final others = <SearchBook>[];
        for (final (i, book) in result.books.indexed) {
          final tier = i < result.tiers.length ? result.tiers[i] : 2;
          if (tier > 1) {
            others.add(book);
            continue;
          }
          books.add(book);
          tiers.add(tier);
        }
        final dropped = others.length;
        return (
          books: books,
          tiers: tiers,
          others: others,
          facts:
              '送了 ${result.sources} 個書源'
              '${result.failed > 0 ? '，${result.failed} 個出錯或逾時' : ''}'
              '${result.pending > 0 ? '，${result.pending} 個到時限還沒回來、不等了' : ''}，'
              '花 ${(watch.elapsedMilliseconds / 1000).toStringAsFixed(1)} 秒'
              '${dropped > 0 ? '；另有 $dropped 本書名與作者都不含這個詞，沒列出' : ''}',
        );
      });

  Future<AgentResult> _detail(AiFindDetail command) async {
    final found = _books[command.book];
    if (found == null) return _unknownBook(command.book);
    _say('看詳情：${found.book.name}');
    found.detailTried = true;
    final Book book;
    try {
      book = await _library.detail(found.book, _cancel);
    } catch (error) {
      if (_cancel.isCancelled) rethrow;
      return AgentToolResult('# ${found.id} 的詳情抓不到：$error');
    }
    found.detail = book;
    // 書源規則抓到的欄位常帶 HTML 標籤與換行（2026-11-15 實跑：簡介是
    // `<div class=…>`、分類跨好幾行），照正文一樣清成純文字。
    String field(String label, String? value) {
      final text = aiFindPlainText(value ?? '').replaceAll('\n', ' ');
      return text.isEmpty ? '' : '$label：$text\n';
    }

    final intro = _clip(
      aiFindPlainText(
        redact(book.customIntro ?? book.intro ?? found.book.intro ?? ''),
      ),
      aiFindDetailIntroLength,
    );
    final text =
        '# ${found.id} 的詳情\n'
        '書名：${book.name.isEmpty ? found.book.name : book.name}\n'
        '${field('作者', book.author.isEmpty ? found.book.author : book.author)}'
        '${field('分類與標籤', book.kind ?? found.book.kind)}'
        '${field('字數', book.wordCount ?? found.book.wordCount)}'
        '${field('最新章節', book.latestChapterTitle ?? found.book.latestChapterTitle)}'
        // ADR 0060 的詳情有章數；詳情頁多半沒寫，要讀目錄才知道，不知道就說。
        '章數：${book.totalChapterNum > 0 ? '${book.totalChapterNum} 章' : '詳情頁沒寫（讀章節時會知道）'}\n'
        '簡介：${intro.isEmpty ? '（沒有）' : intro}';
    s.log.note(_head(text));
    return AgentToolResult(text);
  }

  Future<AgentResult> _read(AiFindRead command) async {
    final found = _books[command.book];
    if (found == null) return _unknownBook(command.book);
    if (found.book.bookKind != BookSourceKind.novel) {
      return AgentToolResult(
        '# ${found.id} 是${_kindLabel(found.book.bookKind)}，讀不了正文；看詳情就好',
      );
    }
    final last = command.chapter == aiFindLastChapter;
    final which = last ? '最後一章' : '第 ${command.chapter} 章';
    _say('讀《${found.book.name}》$which');
    // 只讀最後一章不算讀過正文：深入要從開頭看文筆與節奏。
    if (last) {
      found.lastTried = true;
    } else {
      found.readTried = true;
    }
    final AiFindChapter chapter;
    try {
      chapter = await _library.chapter(found.book, command.chapter, _cancel);
    } on AiFindUnreadable catch (error) {
      return AgentToolResult('# ${found.id} $which讀不到：${error.message}');
    }
    if (chapter.number == chapter.total) found.lastTried = true;
    if (chapter.total == 1) found.readTried = true;
    // 給 AI 的那一段遮掉秘密，切點落在一段秘密中間時往外延到整段：分段切在
    // 秘密中間，兩半各自認不出來。位置照原文算。
    final text = chapter.text;
    final slice = aiRepairSlice(
      text,
      command.from.clamp(0, text.length),
      (command.from.clamp(0, text.length) + aiFindReadLength).clamp(
        0,
        text.length,
      ),
      secrets,
    );
    final from = slice.start;
    final to = slice.end;
    final next = to < text.length ? '，下一段從 $to 讀' : '，這章讀完了';
    final reply =
        '# ${found.id}《${found.book.name}》第 ${chapter.number}／'
        '${chapter.total} 章${last ? '（最後一章）' : ''} ${chapter.title}'
        '（這章共 ${text.length} 字，'
        '這是 $from 到 $to$next）\n${slice.text}';
    s.log.note(_head(reply));
    return AgentToolResult(reply);
  }

  Future<AgentResult> _explore(AiFindExplore command) async {
    final sources = _exploreSources ??= await _library.exploreSources();
    final sourceId = command.source;
    if (sourceId == null) {
      _say('看發現頁');
      final text = _clipText(
        sources.isEmpty
            ? '# 搜尋範圍裡沒有書源有發現頁'
            : '# 有發現頁的書源\n${[for (final (i, source) in sources.indexed) 's${i + 1}｜${source.name}｜${_kindLabel(source.kind)}'].join('\n')}',
        aiFindExploreLength,
      );
      s.log.note(_head(text));
      return AgentToolResult(text);
    }
    final index = int.tryParse(sourceId.substring(1)) ?? 0;
    if (!sourceId.startsWith('s') || index < 1 || index > sources.length) {
      return AgentToolResult('# 沒有編號 $sourceId 的書源：先不帶參數呼叫 explore 列出書源');
    }
    final source = sources[index - 1];
    if (source.url.isEmpty) {
      return AgentToolResult('# $sourceId 的網址無法沿用，請換另一個書源');
    }
    final categories = _categories[source.url] ??= await _library
        .exploreCategories(source, _cancel);
    final category = command.category;
    if (category == null) {
      _say('看發現頁：${source.name}');
      final text = _clipText(
        categories.isEmpty
            ? '# $sourceId ${source.name} 的發現頁沒有分類'
            : '# $sourceId ${source.name} 的分類\n${[for (final (i, name) in categories.indexed) '$i｜$name'].join('\n')}',
        aiFindExploreLength,
      );
      s.log.note(_head(text));
      return AgentToolResult(text);
    }
    if (category >= categories.length) {
      return AgentToolResult(
        '# $sourceId 沒有第 $category 個分類，共 ${categories.length} 個（從 0 數）',
      );
    }
    _say('看發現頁：${source.name} ${categories[category]}');
    final books = await _library.exploreBooks(
      source,
      category,
      command.page,
      _cancel,
    );
    if (_shelving != null) await _shelfRegistered();
    final ids = [for (final book in books) _register(book).id];
    final text = _clipText(
      ids.isEmpty
          ? '# $sourceId ${source.name}「${categories[category]}」第 ${command.page} 頁沒有書'
          : '# $sourceId ${source.name}「${categories[category]}」第 ${command.page} 頁\n'
                '${ids.map((id) => _bookLine(_books[id]!)).join('\n')}',
      aiFindExploreLength,
    );
    s.log.note(_head(text));
    return AgentToolResult(text);
  }

  Future<AgentResult> _names(AiFindNames command) async {
    _say('查「${command.name}」的別名');
    final AiFindWorkNames? found;
    try {
      found = await _library.workNames(command.name, _cancel);
    } on AiFindUnreadable catch (error) {
      return AgentToolResult('# 查不到「${command.name}」的別名：${error.message}');
    }
    if (found == null) {
      return AgentToolResult('# 中文維基百科沒有「${command.name}」的條目');
    }
    final intro = found.intro.replaceAll(RegExp(r'\s+'), ' ');
    final text = [
      '# 「${command.name}」在中文維基百科：條目《${found.title}》',
      for (final MapEntry(:key, :value) in found.names.entries) '$key：$value',
      if (found.aliases.isNotEmpty) '別名（轉到這個條目的名稱）：${found.aliases.join('、')}',
      if (intro.isNotEmpty) '開頭：${_clip(intro, _wikiIntroLength)}',
      if (found.others.isNotEmpty)
        '同一個詞搜到的其他條目：${found.others.join('、')}（不是要找的作品時，用條目名再查一次）',
    ].join('\n');
    s.log.note(_head(text));
    return AgentToolResult(text);
  }

  /// 維基百科條目開頭給幾字：夠看出是不是那部作品、有沒有寫其他譯名。
  static const int _wikiIntroLength = 300;

  /// 正在一段一段登記書架上的書。
  Completer<void>? _shelving;

  /// 書架登記到一半時，別的工具找到的書等它登記完再登記。同一本由先登記的
  /// 決定書源：插隊的話，推薦點開的就不是書架上那本。
  Future<void> _shelfRegistered() async {
    while (_shelving != null) {
      await _shelving!.future;
    }
    _checkCancelled();
  }

  Future<AgentResult> _shelf() async {
    _say('看書架與閱讀紀錄');
    final entries = await _library.shelf();
    String line(AiFindShelfEntry e) {
      final category = aiFindPlainText(e.category ?? '')
          .replaceAll(RegExp(r'\s+'), ' ');
      final parts = [
        [
          if (e.book case final book?) _register(book).id,
          e.name,
          e.author.isEmpty ? '作者不明' : e.author,
          if (e.kind case final kind?)
            '${_kindLabel(kind)}${e.local ? '（手機上的檔案）' : ''}',
        ].join('｜'),
        if (e.readSeconds > 0) '讀了 ${_duration(e.readSeconds)}',
        if (e.chapterIndex != null && e.chapterTotal != null)
          '讀到第 ${e.chapterIndex}／${e.chapterTotal} 章'
        else if (e.chapter != null)
          '讀到 ${e.chapter}',
        if (category.isNotEmpty) '分類：$category',
        if (_introHead(e.intro) case final intro?) '簡介：$intro',
      ];
      return parts.join('｜');
    }

    final shelf = <String>[];
    final records = <String>[];
    if (_shelving != null) await _shelfRegistered();
    final registering = _shelving = Completer<void>();
    try {
      final slice = _Slice();
      for (final (lines, onShelf) in [(shelf, true), (records, false)]) {
        for (final e in entries) {
          if (e.onShelf != onShelf) continue;
          if (slice.isOver) {
            await slice.next();
            _checkCancelled();
          }
          lines.add(line(e));
        }
      }
    } finally {
      // 做完、停下或出錯都放行。
      _shelving = null;
      registering.complete();
    }
    final text = _clipText(
      [
        '# 書架（${shelf.length} 本）',
        if (shelf.isEmpty) '（空的）' else ...shelf,
        '',
        '# 已經移出書架、但讀過的（${records.length} 本）',
        if (records.isEmpty) '（沒有）' else ...records,
      ].join('\n'),
      aiFindShelfLength,
    );
    s.log.note(_head(text));
    return AgentToolResult(text);
  }

  AgentResult _submit(AiFindSubmit command) {
    _say('交出 ${command.books.length} 本');
    final extra = command.books.length - s.count;
    // 讀取額度到了就不能再讀：這時放寬深度的檢查，免得 AI 交不出也讀不了。
    final spent = s.readChars >= aiFindReadBudget;
    final problems = <String>[];
    final seen = <String>{};
    for (final pick in command.books) {
      final found = _books[pick.book];
      if (found == null) {
        problems.add('${pick.book}：沒有這個編號，只能交出工具回過的書');
        continue;
      }
      if (!seen.add(pick.book)) {
        problems.add('${pick.book}：重複了');
        continue;
      }
      if (!spent && s.depth != AiFindDepth.quick && !found.detailTried) {
        problems.add(
          '${pick.book}《${found.book.name}》：還沒看過詳情（深度 ${s.depth.label}）',
        );
        continue;
      }
      if (!spent &&
          s.depth == AiFindDepth.deep &&
          found.book.bookKind == BookSourceKind.novel) {
        if (!found.readTried) {
          problems.add('${pick.book}《${found.book.name}》：還沒讀過正文（深度 深入）');
        } else if (!found.lastTried) {
          problems.add(
            '${pick.book}《${found.book.name}》：還沒讀過最後一章'
            '（深度 深入，chapter 給 $aiFindLastChapter）',
          );
        }
      }
    }
    if (extra > 0 || problems.isNotEmpty) {
      _finishRound(
        '交出被退回：${[if (extra > 0) '多了 $extra 本', if (problems.isNotEmpty) '${problems.length} 本不合'].join('、')}',
        failed: true,
      );
      final text = [
        '# 交出被退回',
        if (extra > 0)
          '交了 ${command.books.length} 本，使用者要 ${s.count} 本：挑最合的 ${s.count} 本再交',
        if (problems.isNotEmpty) ...['這幾本不合：', ...problems],
      ].join('\n');
      s.log.both(text);
      return AgentRejected(text);
    }
    s.picks = [
      for (final pick in command.books)
        (book: _withDetail(_books[pick.book]!), reason: pick.reason),
    ];
    // 看過但沒推薦的書：編號不在這次工具回過的書、和推薦重複、passed 內
    // 重複的都丟掉，不退回；先過濾再取前 [aiFindMaxPassed] 本。不查深度：
    // 快速本來就沒看詳情。補封面與字數同推薦。
    final passed = <AiFindPick>[];
    for (final pick in command.passed) {
      if (passed.length >= aiFindMaxPassed) break;
      final found = _books[pick.book];
      if (found == null || !seen.add(pick.book)) continue;
      passed.add((book: _withDetail(found), reason: pick.reason));
    }
    s.passed = passed;
    s.summary = command.summary;
    _finishRound('交出 ${command.books.length} 本');
    return const AgentAccepted();
  }

  // ---------- 輔助 ----------

  /// 同一本（同類、同名、同作者，或同一個書源的同一個網址）拿同一個編號，
  /// 之後看過的詳情也算數。再遇到時把這次的書源補進去、簡介取長的：書架先
  /// 登記的那本只有一個書源，搜尋到的同一本常有幾十個（程式審查）。主要
  /// 書源不換，點開推薦還是先登記的那本（書架上的就是書架那本）。
  _Found _register(SearchBook book) {
    // 書名、作者照搜尋頁合併同一本的寫法正規化（繁簡、全半形、空白、大小寫）：
    // 不同搜尋各挑的代表來源寫法不一樣時，同一本才不會拿兩個編號、被推薦兩次
    // （程式審查）。書架的書有時沒寫作者，再照網址認。
    final existing = _idByIdentity[_identity(book)] ?? _sameAddress(book);
    if (existing != null) {
      final found = _books[existing]!;
      _absorb(found.book, book);
      _index(existing, book);
      return found;
    }
    final id = 'b${++_bookNumber}';
    final found = _Found(id, book);
    _books[id] = found;
    _index(id, book);
    return found;
  }

  /// 同一個書源同一個網址的那本。有些書源的書共用一個網址，書名和作者都不同
  /// 就是另一本，簡介與詳情不能混在一起；只差書名時多半是讀者改過名字。
  String? _sameAddress(SearchBook book) {
    final id = _idByUrl[_urlKey(book)];
    if (id == null) return null;
    final known = _books[id]!.book;
    final author = _identityText(book.author ?? '');
    final knownAuthor = _identityText(known.author ?? '');
    final another =
        author.isNotEmpty &&
        knownAuthor.isNotEmpty &&
        author != knownAuthor &&
        _identityText(book.name) != _identityText(known.name);
    return another ? null : id;
  }

  void _index(String id, SearchBook book) {
    _idByIdentity[_identity(book)] = id;
    if (book.bookUrl.isNotEmpty) _idByUrl[_urlKey(book)] = id;
  }

  static String _urlKey(SearchBook book) =>
      '${book.bookKind.name}\u0000${book.origin}\u0000${book.bookUrl}';

  /// [card] 補上同一本的 [other] 的書源，缺的欄位照它補，簡介取長的。
  static void _absorb(SearchBook card, SearchBook other) {
    if (identical(card, other)) return;
    final labels = other.sourceLabels;
    for (final (i, origin) in other.origins.indexed) {
      if (card.origins.contains(origin)) continue;
      card.addOrigin(origin, name: labels[i] == origin ? null : labels[i]);
    }
    card.author = filledOrNull(card.author) ?? other.author;
    card.kind = filledOrNull(card.kind) ?? other.kind;
    card.wordCount = filledOrNull(card.wordCount) ?? other.wordCount;
    card.cover ??= other.cover;
    if ((other.intro ?? '').trim().length > (card.intro ?? '').trim().length) {
      card.intro = other.intro;
    }
  }

  static String _identity(SearchBook book) =>
      '${book.bookKind.name}\u0000${_identityText(book.name)}'
      '\u0000${_identityText(book.author ?? '')}';

  static String _identityText(String text) => ChineseUtils.t2s(
    StringUtils.fullToHalf(text).replaceAll(RegExp(r'\s+'), '').toLowerCase(),
  );

  /// 推薦的那張卡補上詳情抓到的封面與簡介（點進去照卡片的來源）。
  SearchBook _withDetail(_Found found) {
    final book = found.book;
    final detail = found.detail;
    if (detail == null) return book;
    // 這本書自己的書源給的優先：找書紀錄只記一個書源，補來的存不進去。
    final cover = filledOrNull(detail.coverUrl);
    if (cover != null &&
        (book.cover == null ||
            (book.coverOrigin != null && detail.origin == book.origin))) {
      book.cover = (url: cover, origin: detail.origin);
    }
    if ((book.intro ?? '').isEmpty) book.intro = detail.intro;
    if ((book.wordCount ?? '').isEmpty) book.wordCount = detail.wordCount;
    if ((book.kind ?? '').isEmpty) book.kind = detail.kind;
    return book;
  }

  /// 搜尋頁的分段（[AiFindSearchResult.tiers]）；其他結果不給 AI。
  static const List<String> _tierLabels = ['完全相符', '部分相符'];

  /// [tiers] 給了時（搜尋），照搜尋頁在每段第一本前面標段名。
  String _bookPage(
    String heading,
    List<SearchBook> books,
    int page, {
    required String empty,
    List<int>? tiers,
  }) {
    if (books.isEmpty) return '$heading：$empty';
    final from = (page - 1) * aiFindSearchPageSize;
    if (from >= books.length) {
      return '$heading：共 ${books.length} 本，沒有第 $page 批';
    }
    final to = (from + aiFindSearchPageSize).clamp(0, books.length);
    final more = to < books.length ? '，還有，用 page ${page + 1} 接著拿' : '';
    final lines = <String>[];
    for (var i = from; i < to; i++) {
      final tier = tiers != null && i < tiers.length ? tiers[i] : null;
      if (tier != null &&
          (i == from || tier != tiers![i - 1]) &&
          tier >= 0 &&
          tier < _tierLabels.length) {
        lines.add('## ${_tierLabels[tier]}');
      }
      lines.add(_bookLine(_register(books[i])));
    }
    return '$heading：共 ${books.length} 本，這是第 ${from + 1} 到 $to 本$more\n'
        '${lines.join('\n')}';
  }

  String _bookLine(_Found found) {
    final b = found.book;
    // 欄位裡的換行與連續空白合成一個空格：書源規則抓到的字串有時帶換行，
    // 一本一行的格式就斷了（2026-11-15 實跑：「完结\n{{$..shortName」）。
    String? clean(String? value) {
      final text = (value ?? '').replaceAll(RegExp(r'\s+'), ' ').trim();
      return text.isEmpty ? null : text;
    }

    return [
      found.id,
      b.name,
      clean(b.author) ?? '作者不明',
      ?clean(b.wordCount),
      ?clean(b.kind),
      if (clean(b.latestChapterTitle) case final latest?) '最新：$latest',
      '${b.origins.length} 個書源',
      if (_introHead(b.intro) case final intro?) '簡介：$intro',
    ].join('｜');
  }

  /// 書卡上簡介的開頭：清成一行純文字，最多 [_introLength] 字。
  String? _introHead(String? intro) {
    final text = aiFindPlainText(redact(intro ?? ''))
        .replaceAll(RegExp(r'\s+'), ' ');
    return text.isEmpty ? null : _clip(text, _introLength);
  }

  /// 書卡上的簡介給幾字：夠看出故事是什麼，不用每本都點詳情（使用者
  /// 2026-11-15 同意加）。
  static const int _introLength = 60;

  AgentResult _unknownBook(String id) =>
      AgentToolResult('# 沒有編號 $id 的書：編號在搜尋、發現頁與書架的結果裡');

  static String _kindLabel(BookSourceKind kind) => switch (kind) {
    BookSourceKind.comic => '漫畫',
    BookSourceKind.audio => '有聲書',
    _ => '小說',
  };

  static String _duration(int seconds) {
    if (seconds < 3600) return '${(seconds / 60).ceil()} 分鐘';
    return '${(seconds / 3600).toStringAsFixed(1)} 小時';
  }

  /// 截短一律經過這裡：先遮秘密再截，截在秘密中間時，留下的半段認不出來。
  String _clip(String text, int max, [String more = '…']) {
    final shown = redact(text);
    return shown.length <= max ? shown : '${shown.substring(0, max)}$more';
  }

  String _head(String text) => _clip(text, 400);

  /// 一次工具輸出最多給 [max] 字：一個書源回一大段，不能一次把整次找書的
  /// 讀取額度吃光。
  String _clipText(String text, int max) =>
      _clip(text, max, '…\n（只給前 $max 字，其他沒放進來）');

  /// 這一輪在做的事寫進頁面的副標：同一輪的幾個呼叫用「；」接起來。
  ///
  /// [replacing] 是這個工具進行中的那句（結尾「…」）：換成做完的這句。同一輪
  /// 的幾個搜尋一起跑，做完的順序不一定，照那句找、不照位置。
  void _say(String text, {String? replacing}) {
    final round = _round;
    if (round == null) return;
    // 一句一項記著，不把接好的副標再切開：關鍵字裡可能就有「；」。
    final at = replacing == null ? -1 : _roundParts.indexOf(replacing);
    if (at >= 0) {
      _roundParts[at] = text;
    } else {
      _roundParts.add(text);
    }
    round.detail = _roundParts.join('；');
    s._notify();
  }

  void _finishRound(String text, {bool failed = false}) {
    final round = _round;
    if (round == null) return;
    _say(text);
    round.state = failed ? AiRepairStepState.failed : AiRepairStepState.done;
    s._notify();
  }
}

/// 一次搜尋記下的結果：書、搜尋頁的分段與那次實際的情況。
/// [others] 是書名與作者都不含關鍵字、不列給 AI 的那些（篩選時記進紀錄）。
typedef _Search = ({
  List<SearchBook> books,
  List<int> tiers,
  List<SearchBook> others,
  String facts,
});

/// 篩選那一刻的書卡文字（[_FindAgent._matching]）。
final class _MatchCard {
  _MatchCard(SearchBook book)
    : _fields = (book.name, book.author, book.kind, book.intro);

  final (String, String?, String?, String?) _fields;

  String get text {
    final (name, author, kind, intro) = _fields;
    return [
      name,
      author ?? '',
      kind ?? '',
      aiFindPlainText(intro ?? ''),
    ].join(' ');
  }
}

part of 'source_isolate.dart';

/// 規則 JS 裡要等的呼叫（`java.ajax`、`cache.get` 這類）：書源 isolate 整條
/// 停住，等網路 isolate（[SourceIo]）做完再繼續，規則 JS 拿到的就是結果
/// 本身，和 Legado 一樣（ADR 0034）。
///
/// 只有書源 isolate 能停住。主 isolate 停住畫面就卡死，網路 isolate 停住
/// 就沒有人替它做事；在這些地方呼叫 [run] 丟出 [BlockingCallUnavailable]。
abstract final class BlockingCall {
  static IsolateChannel? _channel;
  static Mailbox? _replies;

  static void _install(IsolateChannel channel, Mailbox replies) {
    _channel = channel;
    _replies = replies;
  }

  /// 這個 isolate 能不能停住等。
  static bool get available => _channel != null;

  /// 停住這個 isolate，交給網路 isolate 做 [task]，傳回它的結果：字串、
  /// 數字、布林、null，或由它們組成的 List 與 Map（照 JSON 的樣子），以及
  /// [Uint8List]。[task] 丟出的錯誤在這裡以 [BlockingCallError] 丟出。
  ///
  /// [task] 連同捕捉的變數會送到網路 isolate，要在只捕捉資料的頂層函式裡
  /// 建立。它在網路 isolate 裡不能再
  /// 呼叫 [run]，也不能跑規則 JS。
  ///
  /// 在規則裡（[RuleJsBudget.current]）時算一次規則要等的呼叫，最多等到規則
  /// 的時間用完：到了就取消 [task]、叫醒這個 isolate，丟出
  /// [RuleJsResourceLimitException]。[forUser] 是等使用者操作（登入、網頁
  /// 驗證、填驗證碼），不限時間、不算次數。
  static Object? run(Future<Object?> Function() task, {bool forUser = false}) {
    final channel = _channel;
    final replies = _replies;
    if (channel == null || replies == null) {
      throw const BlockingCallUnavailable();
    }
    final budget = RuleJsBudget.current;
    final timeLimit = budget?.beginWait(forUser: forUser);
    final log = currentRequestLog;
    // 收這份紀錄的人就是這個書源工作的（[SourceWorker.run] 的 onProgress）
    // 時，網路 isolate 記下的直接交給主 isolate 的它，停住時也拿得到；收的
    // 人在這個 isolate 裡（原地執行的工作自己收）時，接上時再交。
    final sink = currentRequestLogSink;
    final forwardsDirectly =
        sink != null && identical(sink, Zone.current[_taskProgressZoneKey]);
    final _Outcome outcome;
    try {
      channel.notify(
        _Block(
          Zone.current[_taskIdZoneKey] as int?,
          task,
          netPolicy: SourceNetPolicy.current,
          requestLog: log?.settingsFor(forwardsDirectly: forwardsDirectly),
          timeLimit: timeLimit,
        ),
      );
      outcome = _Outcome.decode(replies.take());
    } finally {
      budget?.endWait();
    }
    // 網路 isolate 那邊寫入或讀到的登入值與 Cookie：這裡截短前也要遮。
    noteSecrets(outcome.secrets);
    // 書源除錯與校驗要列出規則 JS 自己送的請求；它們在網路 isolate 送出，
    // 記下的網址（與回應）跟著結果回來，照順序接進這裡的紀錄。
    log?.merge(
      outcome.requestLines,
      outcome.transientResponses,
      otherPages: outcome.requestPages,
      forwarded: forwardsDirectly,
    );
    if (outcome.error case final error?) {
      if (error.overLimit) budget?.waitTimedOut();
      // 網路回應超過大小上限（#693）：還原型別讓呼叫端（書源校驗、下載）
      // 認得出是上限，不是網站連不上；記在規則的預算上，規則自己接住了也
      // 照樣失敗。
      if (error.resourceLimit) {
        final limit = ResourceLimitException(error.message);
        budget?.stopResponseLimit(limit);
        throw limit;
      }
      throw error;
    }
    return outcome.value;
  }

  /// 規則自己不能接住、要照丟的錯誤（同 Legado 失敗時先 `ensureActive()`）：
  /// 這裡不能停住、所在的工作被取消、規則碰到上限、網路回應太大，或等網站
  /// 等過了這一段的時限（[RuleJsBudget]）。`java.ajax` 這類把請求失敗改成
  /// 錯誤文字的呼叫照丟這些，不然停不下 JS 的平台（iOS）上規則會一直跑下去。
  static bool mustPropagate(Object error) =>
      error is BlockingCallUnavailable ||
      error is ResourceLimitException ||
      (error is BlockingCallError &&
          (error.cancelled || error.resourceLimit)) ||
      error is RuleJsResourceLimitException ||
      error is RuleJsStageTimeoutException;
}

/// 不能停住的 isolate（主 isolate、網路 isolate）呼叫了 [BlockingCall.run]。
final class BlockingCallUnavailable implements Exception {
  const BlockingCallUnavailable();

  @override
  String toString() => '規則 JS 要等的呼叫只能在書源 isolate 裡執行';
}

/// [BlockingCall.run] 交出去的工作失敗了。
final class BlockingCallError implements Exception {
  const BlockingCallError(
    this.message, {
    required this.cancelled,
    this.overLimit = false,
    this.resourceLimit = false,
  });

  final String message;

  /// 失敗是因為所在的書源工作被取消。
  final bool cancelled;

  /// 等到規則的時間用完（[BlockingCall.run]），被取消、叫醒。
  final bool overLimit;

  /// 網路回應超過夜讀的大小上限（[ResourceLimitException]）：規則要失敗，
  /// 不能改成錯誤文字接著跑（#693）。
  final bool resourceLimit;

  @override
  String toString() => message;
}

/// 停住的 worker 從信箱拿到的結果。信箱只能放位元組，結果在網路 isolate
/// 編好，在 worker 解開：第一個位元組是種類，接著四個位元組是請求紀錄
/// （[RequestLog] 的內容，JSON）的長度、紀錄，最後是內容。
final class _Outcome {
  const _Outcome(
    this.value,
    this.error,
    this.requestLines,
    this.transientResponses,
    this.requestPages,
    this.secrets,
  );

  final Object? value;
  final BlockingCallError? error;
  final List<String> requestLines;
  final int transientResponses;

  /// 完整的請求紀錄（`RequestLog.pages`）。
  final List<LoggedPage> requestPages;

  /// 做的時候寫入或讀到的登入值與 Cookie（[noteSecrets]）。
  final List<String> secrets;

  static const int _json = 0;
  static const int _bytes = 1;
  static const int _error = 2;

  static Uint8List success(
    Object? value,
    RequestLog? log,
    Set<String> secrets,
  ) => value is Uint8List
      ? _encode(_bytes, log, secrets, value)
      : _encode(_json, log, secrets, utf8.encode(jsonEncode(value)));

  static Uint8List failure(
    Object error,
    RequestLog? log, [
    Set<String> secrets = const {},
  ]) {
    final limit = responseLimitOf(error);
    return _encode(
      _error,
      log,
      secrets,
      utf8.encode(
        jsonEncode({
          'message': limit?.message ?? '$error',
          'cancelled':
              error is DioException && error.type == DioExceptionType.cancel,
          'overLimit': error is RuleJsResourceLimitException,
          'resourceLimit': limit != null,
        }),
      ),
    );
  }

  static _Outcome decode(Uint8List outcome) {
    final logLength = ByteData.sublistView(
      outcome,
      1,
      5,
    ).getUint32(0, Endian.little);
    final log = jsonDecode(
      utf8.decode(Uint8List.sublistView(outcome, 5, 5 + logLength)),
    ) as Map;
    final lines = (log['lines'] as List).cast<String>();
    final transient = log['transient'] as int;
    final pages = [
      for (final page in log['pages'] as List) loggedPageFromJson(page),
    ];
    final secrets = (log['secrets'] as List).cast<String>();
    final content = Uint8List.sublistView(outcome, 5 + logLength);
    switch (outcome[0]) {
      case _json:
        return _Outcome(
          jsonDecode(utf8.decode(content)),
          null,
          lines,
          transient,
          pages,
          secrets,
        );
      case _bytes:
        return _Outcome(content, null, lines, transient, pages, secrets);
      default:
        final error = jsonDecode(utf8.decode(content)) as Map;
        return _Outcome(
          null,
          BlockingCallError(
            '${error['message']}',
            cancelled: error['cancelled'] == true,
            overLimit: error['overLimit'] == true,
            resourceLimit: error['resourceLimit'] == true,
          ),
          lines,
          transient,
          pages,
          secrets,
        );
    }
  }

  static Uint8List _encode(
    int tag,
    RequestLog? log,
    Set<String> secrets,
    List<int> content,
  ) {
    final header = utf8.encode(
      jsonEncode({
        'lines': log?.lines ?? const <String>[],
        'transient': log?.transientResponses ?? 0,
        'pages': [...?log?.pages.map(loggedPageToJson)],
        'secrets': [...secrets],
      }),
    );
    final out = Uint8List(5 + header.length + content.length);
    out[0] = tag;
    ByteData.sublistView(out, 1, 5).setUint32(0, header.length, Endian.little);
    out.setRange(5, 5 + header.length, header);
    out.setRange(5 + header.length, out.length, content);
    return out;
  }
}

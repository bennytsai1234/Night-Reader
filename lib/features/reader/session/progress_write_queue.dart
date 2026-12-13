import 'dart:async';

import 'package:night_reader/core/diagnostics/app_log_service.dart';

/// 合併短時間內的進度變更，但持續移動時也定期存檔。
/// 同一個閱讀器的寫入依序完成。[saveImmediately] 與計時器只寫正在寫的那筆
/// 之後的最新一筆，寫入途中才排的位置交給計時器，不追著持續移動連寫；
/// [flush]（離開、退背景）一路寫到沒有待寫的位置為止。
class ProgressWriteQueue<T extends Object> {
  ProgressWriteQueue({
    required this.write,
    this.debounce = const Duration(milliseconds: 400),
    this.maxWait = const Duration(seconds: 2),
  });

  final Future<void> Function(T) write;
  final Duration debounce;
  final Duration maxWait;

  /// 還有排著、還沒開始寫的位置。
  bool get hasPending => _pending != null;

  Timer? _idleTimer;
  Timer? _deadlineTimer;
  T? _pending;
  Future<void>? _active;
  int _discardGeneration = 0;

  void schedule(T value) {
    _pending = value;
    _idleTimer?.cancel();
    _idleTimer = Timer(debounce, _checkpoint);
    _deadlineTimer ??= Timer(maxWait, _checkpoint);
  }

  Future<void> saveImmediately(T value) {
    _pending = value;
    return _flush(drain: false);
  }

  Future<void> flush() => _flush(drain: true);

  void flushInBackground() {
    _observe(flush());
  }

  void _checkpoint() {
    _observe(_flush(drain: false));
  }

  void _observe(Future<void> future) {
    unawaited(
      future.then<void>(
        (_) {},
        onError: (Object error, StackTrace stackTrace) {
          AppLog.e('存進度失敗', error: error, stackTrace: stackTrace);
        },
      ),
    );
  }

  Future<void> _flush({required bool drain}) {
    _cancelTimers();
    final active = _active;
    if (active != null) {
      // 正在寫的那筆失敗由它的呼叫端處理；這裡等它結束就接著寫較新的位置，
      // 不因為舊位置失敗就不寫（離開時正好碰上定期寫入失敗，最新位置也要試）。
      return active.then(
        (_) => _flush(drain: drain),
        onError: (Object _) => _flush(drain: drain),
      );
    }
    final pending = _pending;
    if (pending == null) return Future<void>.value();
    _pending = null;
    final generation = _discardGeneration;
    final saving = _writeOne(pending, generation).whenComplete(() {
      _active = null;
    });
    _active = saving;
    if (!drain) return saving;
    return saving.then(
      (_) => _flush(drain: true),
      onError: (Object error, StackTrace stackTrace) {
        // 寫入途中排了較新的位置：照樣寫它，寫成了就不必再寫失敗的舊位置。
        // 待寫的還是失敗的這筆時不重試，免得一直失敗一直寫。
        final next = _pending;
        if (next == null || identical(next, pending)) {
          Error.throwWithStackTrace(error, stackTrace);
        }
        return _flush(drain: true);
      },
    );
  }

  Future<void> _writeOne(T value, int generation) async {
    try {
      await write(value);
    } catch (_) {
      // 有較新的位置時不讓失敗的舊位置蓋過它。
      if (generation == _discardGeneration) _pending ??= value;
      rethrow;
    }
  }

  void discardPending() {
    _discardGeneration++;
    _cancelTimers();
    _pending = null;
  }

  void _cancelTimers() {
    _idleTimer?.cancel();
    _idleTimer = null;
    _deadlineTimer?.cancel();
    _deadlineTimer = null;
  }
}

import 'dart:async';

import 'package:flutter/foundation.dart';

/// 書籤與標註都從書庫監看。寫入已經生效、清單尚未交回的空檔，匯出要等清單，
/// 不能把畫面上的舊備忘交給分享。一般更新直接等原來的查詢。
abstract class ReaderMarks<T> extends ValueNotifier<List<T>> {
  ReaderMarks() : super([]);

  StreamSubscription<void>? _changes;
  StreamSubscription<List<T>>? _items;
  Completer<void>? _reading;
  Completer<void>? _writing;
  int _writes = 0;
  bool _checkAgain = false;
  int _updates = 0;
  Stream<List<T>> Function()? _load;

  /// 本書一開始編輯就讓先前的匯出失效，別本書的異動則等清單回來再比對。
  int _revision = 0;
  int get revision => _revision;

  @protected
  void watch(Stream<void> changes, Stream<List<T>> Function() load) {
    _load = load;
    _reading = Completer<void>();
    _changes = changes.listen((_) {
      _updates++;
      // 連續兩次變動只等到一份清單，無法確定這是第一次還是最後一次的結果。
      if (_reading != null) _checkAgain = true;
      _reading ??= Completer<void>();
    });
    _items = load().listen(
      _received,
      onError: (Object _) {
        _checkAgain = true;
        _finishRead();
      },
    );
  }

  void _received(List<T> items) {
    value = items;
    _finishRead();
  }

  void _finishRead() {
    _reading?.complete();
    _reading = null;
  }

  @protected
  Future<R> edit<R>(Future<R> Function() write) async {
    _revision++;
    _writes++;
    _writing ??= Completer<void>();
    try {
      return await write();
    } finally {
      if (--_writes == 0) {
        _writing!.complete();
        _writing = null;
      }
    }
  }

  /// 沒有待確認的異動就能直接使用目前清單。讀取曾失敗時，匯出前再試一次。
  Future<void>? pendingUpdate() {
    if (_writing != null) return _writing!.future;
    if (_reading != null) return _reading!.future;
    if (!_checkAgain) return null;
    return _retry();
  }

  Future<void> _retry() async {
    final updates = _updates;
    final items = await _load!().first;
    if (_load == null || updates != _updates) return;
    _checkAgain = false;
    _received(items);
  }

  @override
  void dispose() {
    _load = null;
    _finishRead();
    unawaited(_changes?.cancel());
    unawaited(_items?.cancel());
    super.dispose();
  }
}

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
  bool _readFailed = false;
  bool get readFailed => _readFailed;
  Future<void>? _retrying;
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
    _items = load().listen(_received, onError: (Object _) => _failed());
  }

  void _failed() {
    if (_load == null) return;
    _checkAgain = true;
    _finishRead();
    if (_readFailed) return;
    _readFailed = true;
    notifyListeners();
  }

  void _received(List<T> items) {
    final recovered = _readFailed && value == items;
    _readFailed = false;
    value = items;
    _finishRead();
    if (recovered) notifyListeners();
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
    if (_retrying != null) return _retrying;
    if (!_checkAgain || _load == null) return null;
    return _retry();
  }

  /// 切到過這份清單的分頁。記在這裡：目錄面板收著時可能拆掉重建。
  bool _visited = false;

  /// 切到這份清單的分頁：第一次照目前的樣子，讀不到時由讀者按重試；之後再切
  /// 來就自己再讀一次。
  void visit() {
    if (_visited) unawaited(retryRead());
    _visited = true;
  }

  /// 分頁與匯出共用一次重試。畫面讀不到時保留重試按鈕；匯出仍要收到錯誤，
  /// 不能拿上一次的資料繼續分享。
  Future<void> retryRead() async {
    if (!_readFailed || _load == null) return;
    try {
      await _retry();
    } catch (_) {
      // _reload 已經通知畫面。
    }
  }

  Future<void> _retry() =>
      _retrying ??= _reload().whenComplete(() => _retrying = null);

  Future<void> _reload() async {
    final updates = _updates;
    try {
      final items = await _load!().first;
      if (_load == null || updates != _updates) return;
      _checkAgain = false;
      _received(items);
    } catch (_) {
      if (updates == _updates) _failed();
      rethrow;
    }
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

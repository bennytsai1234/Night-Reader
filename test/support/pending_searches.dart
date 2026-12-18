/// 搜尋可能已交出部分結果，但仍有書源和資料庫寫入尚未完成。
class PendingSearches {
  final _searches = <Future<void>>[];

  void track(Future<void> settled) {
    // 錯誤可能早於收尾發生。先接住，再由 wait 一起回報。
    settled.ignore();
    _searches.add(settled);
  }

  Future<void> wait() async {
    await Future.wait(_searches);
  }
}

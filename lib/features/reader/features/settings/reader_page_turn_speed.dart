/// 點擊、音量鍵與選單翻頁時，翻頁動畫要播多久。
///
/// 預設慢是 280 毫秒：整屏快照翻頁在這段時間內看起來滑順，再慢就有等待感。
enum ReaderPageTurnSpeed {
  fast('快', Duration(milliseconds: 160)),
  normal('標準', Duration(milliseconds: 220)),
  slow('慢', Duration(milliseconds: 280));

  const ReaderPageTurnSpeed(this.label, this.duration);

  final String label;
  final Duration duration;

  /// 沒設定過或認不得時：慢（維護者自己讀書用的設定，2026-11-06）。
  static const ReaderPageTurnSpeed defaultSpeed = slow;

  static ReaderPageTurnSpeed parse(String? name) => values.firstWhere(
    (speed) => speed.name == name,
    orElse: () => defaultSpeed,
  );
}

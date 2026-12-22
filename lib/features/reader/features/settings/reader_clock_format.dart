/// 頁首頁尾時間的寫法。
enum ReaderClockFormat {
  phone('跟隨手機'),
  hour24('24 小時'),
  hour12('12 小時');

  const ReaderClockFormat(this.label);

  final String label;

  /// 要不要寫成 24 小時制；[phone24Hour] 是手機目前的設定。
  bool uses24Hour({required bool phone24Hour}) => switch (this) {
    phone => phone24Hour,
    hour24 => true,
    hour12 => false,
  };

  /// 存檔照舊是一個開關（24 小時制是 true），沒有值就是跟隨手機：舊版、
  /// 舊備份與還沒更新的另一台都讀得懂，沒動過這一項的人改成跟隨手機。
  static ReaderClockFormat fromStorage(bool? use24Hour) => switch (use24Hour) {
    null => phone,
    true => hour24,
    false => hour12,
  };

  bool? get storage => switch (this) {
    phone => null,
    hour24 => true,
    hour12 => false,
  };
}

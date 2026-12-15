/// 點擊、音量鍵與選單翻頁的視覺效果。
///
/// [simulated] 舊頁像紙張一樣捲走、露出新頁；[cover] 新頁從右邊蓋上舊頁。
enum ReaderPageTurnEffect {
  simulated('仿真'),
  cover('覆蓋');

  const ReaderPageTurnEffect(this.label);

  final String label;

  /// 沒設定過或認不得時：仿真。
  static const ReaderPageTurnEffect defaultEffect = simulated;

  static ReaderPageTurnEffect parse(String? name) => values.firstWhere(
    (effect) => effect.name == name,
    orElse: () => defaultEffect,
  );
}

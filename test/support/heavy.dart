import 'dart:io';

/// 發正式版前的完整範圍：環境變數 `HEAVY_TESTS=1`。發版流程驗證正式版時自動
/// 打開，平常要跑時：
///
///   HEAVY_TESTS=1 tool/flutter_test.sh [測試檔]
///
/// 日常只跑最容易出錯的那一種。放在完整範圍的是：同一件事換很多大小、內容或
/// 看法再驗一次，和要真的等十幾秒才驗得到的。其他行為日常就該擋住。
final heavyTests = Platform.environment['HEAVY_TESTS'] == '1';

/// 隨機測試的種子。日常固定，結果每次一樣；完整範圍每次換新的，失敗訊息要印
/// 出來，照著設 `HEAVY_SEED` 就能重跑同一次。
final int testSeed = switch (Platform.environment['HEAVY_SEED']) {
  final seed? => int.parse(seed),
  null => heavyTests ? DateTime.now().millisecondsSinceEpoch : 20261203,
};

/// 給 `skip:` 用：日常不跑的一項測試。
final Object? dailySkip = heavyTests ? null : '完整範圍才跑（HEAVY_TESTS=1）';

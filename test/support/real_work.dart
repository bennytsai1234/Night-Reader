// 元件測試裡等真的非同步工作（讀檔、解碼、拍圖、別的 isolate）。測試的時鐘是
// 假的，這些工作只在讓出真實時間時前進。固定睡一段時間，快的機器白等、忙的
// 機器不夠；這裡等到做完的條件成立就走。

import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

/// 等到 [done] 成立就走，最多等 [limit]（真實時間）；逾時照樣交回，由呼叫端的
/// 斷言判定。每輪把做完的通知交給測試的時鐘，不推進假時間、也不畫幀。
Future<void> waitForRealWork(
  WidgetTester tester,
  bool Function() done, {
  required Duration limit,
}) async {
  final waited = Stopwatch()..start();
  do {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 1)),
    );
    await tester.binding.delayed(Duration.zero);
  } while (!done() && waited.elapsed < limit);
}

/// 圖片快取裡沒有還在讀或解碼的圖（[Image]、`CachedNetworkImage`）。
bool noPendingImages() =>
    PaintingBinding.instance.imageCache.pendingImageCount == 0;

/// 讓圖真的讀完、解碼好再畫出來。載不到改試下一張、換一張圖的，前一張有結果
/// 才開始下一張，所以看好幾輪；每輪推進 [frame]。動圖顯示後仍算還在讀、先讀好
/// 檔案才建立圖片的還沒開始算，這兩種用 [shown] 說明怎樣算畫出來了。圖一直
/// 沒有結果時，全部加起來最多等 10 秒（真實時間），由呼叫端的斷言判定。
Future<void> settleImages(
  WidgetTester tester, {
  Duration frame = Duration.zero,
  bool Function()? shown,
}) async {
  const limit = Duration(seconds: 10);
  final waited = Stopwatch()..start();
  for (var rounds = 0; rounds < 20;) {
    await waitForRealWork(
      tester,
      noPendingImages,
      // [shown] 要畫一幀才看得出來，邊等邊畫。
      limit: shown == null
          ? limit - waited.elapsed
          : const Duration(milliseconds: 5),
    );
    await tester.pump(frame);
    if (shown == null || shown() || waited.elapsed >= limit) rounds++;
  }
}

/// 等目前為止要拍的圖（`toImage`）都交回。拍圖在同一條執行緒上照順序做，排在
/// 後面的這一張交回時，前面的都做完了；沒有東西在拍也不會誤等。
Future<void> finishSnapshots(WidgetTester tester) => tester.runAsync(() async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawColor(const ui.Color(0xFF000000), ui.BlendMode.src);
  final picture = recorder.endRecording();
  final image = await picture.toImage(1, 1);
  image.dispose();
  picture.dispose();
});

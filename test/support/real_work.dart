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

/// 讓排著的事件輪過 [turns] 次，不睡。資料庫在記憶體裡、跑在測試自己的
/// isolate 時，查詢只排在事件迴圈上，和機器快慢無關。
Future<void> turnEventLoop(WidgetTester tester, {int turns = 10}) =>
    tester.runAsync(() async {
      for (var i = 0; i < turns; i++) {
        await Future<void>.delayed(Duration.zero);
      }
    });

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

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/features/settings/reader_page_turn_effect.dart';
import 'package:night_reader/features/reader/text_view/view/reader_page_flip.dart';

// 用兩張純色圖量翻頁折線的位置：覆蓋的邊是直的，仿真的折線是彎的。
void main() {
  ui.Image solid(Color color) {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawColor(color, BlendMode.src);
    final picture = recorder.endRecording();
    final image = picture.toImageSync(200, 200);
    picture.dispose();
    return image;
  }

  Future<Uint8List> render(
    WidgetTester tester, {
    required ReaderPageTurnEffect effect,
    required bool forward,
    double progress = 0.5,
  }) async {
    final from = solid(const Color(0xFFFF0000));
    final to = solid(const Color(0xFF0000FF));
    addTearDown(from.dispose);
    addTearDown(to.dispose);
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    ReaderPageFlipPainter(
      from: from,
      to: to,
      progress: AlwaysStoppedAnimation<double>(progress),
      effect: effect,
      forward: forward,
      backgroundColor: Colors.white,
    ).paint(canvas, const Size(200, 200));
    final picture = recorder.endRecording();
    final image = picture.toImageSync(200, 200);
    picture.dispose();
    addTearDown(image.dispose);
    final data = await tester.runAsync(
      () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
    );
    return data!.buffer.asUint8List();
  }

  /// 這一列第一次從紅頁變成藍頁的 x；找不到回傳 -1。
  int boundaryAt(Uint8List pixels, int y) {
    for (var x = 0; x < 200; x++) {
      final i = (y * 200 + x) * 4;
      if (pixels[i + 2] > pixels[i] + 20) return x;
    }
    return -1;
  }

  /// 這一列最後一個藍頁的 x（往回翻時藍頁在左邊）。
  int lastBlueAt(Uint8List pixels, int y) {
    for (var x = 199; x >= 0; x--) {
      final i = (y * 200 + x) * 4;
      if (pixels[i + 2] > pixels[i] + 20) return x;
    }
    return -1;
  }

  testWidgets('cover has a straight edge; simulated folds along a curve', (
    tester,
  ) async {
    final cover = await render(
      tester,
      effect: ReaderPageTurnEffect.cover,
      forward: true,
    );
    final coverTop = boundaryAt(cover, 10);
    final coverMiddle = boundaryAt(cover, 100);
    final coverBottom = boundaryAt(cover, 190);
    expect(coverTop, greaterThan(0));
    expect((coverMiddle - coverTop).abs(), lessThanOrEqualTo(1));
    expect((coverBottom - coverTop).abs(), lessThanOrEqualTo(1));

    final curl = await render(
      tester,
      effect: ReaderPageTurnEffect.simulated,
      forward: true,
    );
    final curlTop = boundaryAt(curl, 10);
    final curlMiddle = boundaryAt(curl, 100);
    final curlBottom = boundaryAt(curl, 190);
    expect(curlTop, greaterThan(0));
    expect(curlMiddle - curlTop, greaterThan(5), reason: '仿真折線中段往右彎');
    expect(
      (curlBottom - curlTop).abs(),
      lessThanOrEqualTo(2),
      reason: '上下緣回到同一個位置',
    );
    expect(curlMiddle, isNot(coverMiddle));
  });

  testWidgets('backward turns reveal the previous page from the left', (
    tester,
  ) async {
    final cover = await render(
      tester,
      effect: ReaderPageTurnEffect.cover,
      forward: false,
    );
    expect(lastBlueAt(cover, 100), greaterThan(50));
    final curl = await render(
      tester,
      effect: ReaderPageTurnEffect.simulated,
      forward: false,
    );
    final top = lastBlueAt(curl, 10);
    final middle = lastBlueAt(curl, 100);
    expect(middle - top, lessThan(-5), reason: '往回時折線反向彎');
  });
}

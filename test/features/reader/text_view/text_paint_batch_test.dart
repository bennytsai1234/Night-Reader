import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/text_view/view/text_paint_batch.dart';

void main() {
  const box = Size(64, 32);
  late TextPaintBatch batch;
  late OffsetLayer root;
  late List<Completer<ui.Image>> jobs;
  late List<ui.Image> images;
  late List<SchedulerPhase> phases;

  setUp(() {
    jobs = [];
    images = [];
    phases = [];
    batch = TextPaintBatch.withRasterizer((picture, width, height) {
      // 測試刻意延後交圖，直到換字、捲走或離開後才完成。
      phases.add(SchedulerBinding.instance.schedulerPhase);
      final job = Completer<ui.Image>();
      jobs.add(job);
      images.add(picture.toImageSync(width, height));
      return job.future;
    });
    root = OffsetLayer()..attach(Object());
    final handle = LayerHandle<OffsetLayer>(root);
    addTearDown(() {
      root.detach();
      handle.layer = null;
      for (final image in images) {
        if (!image.debugDisposed) image.dispose();
      }
    });
  });

  Future<void> nextFrame(WidgetTester tester) async {
    tester.binding.scheduleFrame();
    await tester.pump();
  }

  void addText(String text, {double y = 0}) {
    final paragraph =
        (ui.ParagraphBuilder(ui.ParagraphStyle(fontSize: 18))
              ..pushStyle(ui.TextStyle(color: const Color(0xff173a63)))
              ..addText(text))
            .build()
          ..layout(ui.ParagraphConstraints(width: box.width));
    try {
      batch.paint(
        PaintingContext(root, Offset.zero & const Size(64, 64)),
        Offset(0, y),
        box,
        Offset(0, y),
        1,
        paragraph,
        0,
      );
    } finally {
      paragraph.dispose();
    }
  }

  Future<Uint8List> pixels(WidgetTester tester) async {
    final image = root.toImageSync(Offset.zero & const Size(64, 64));
    try {
      final data = await tester.runAsync(() => image.toByteData());
      return Uint8List.sublistView(data!);
    } finally {
      image.dispose();
    }
  }

  testWidgets('先交原字，兩塊只送一批，完成後畫面一致且不額外要求一幀', (tester) async {
    addText('A');
    addText('BB', y: 32);
    final direct = await pixels(tester);
    expect(direct.take(64 * 32 * 4).any((v) => v != 0), isTrue);
    expect(direct.skip(64 * 32 * 4).any((v) => v != 0), isTrue);
    expect(jobs, isEmpty);
    await nextFrame(tester);
    expect(jobs, hasLength(1));
    expect(images.single.height, 64);
    expect(phases.single, SchedulerPhase.idle);
    jobs.single.complete(images.single);
    await tester.idle();
    expect(images.single.debugDisposed, isTrue);
    expect(tester.binding.hasScheduledFrame, isFalse);
    expect(await pixels(tester), direct);
    await nextFrame(tester);
    expect(jobs, hasLength(1));
  });

  testWidgets('舊圖遲到不覆蓋新內容，未送出的中間頁離開就略過', (tester) async {
    addText('A');
    await nextFrame(tester);
    for (final text in ['BB', 'CCC']) {
      root.removeAllChildren();
      addText(text);
      await nextFrame(tester);
    }
    expect(jobs, hasLength(1));
    final latest = await pixels(tester);
    jobs.first.complete(images.first);
    await tester.idle();
    expect(images.first.debugDisposed, isTrue);
    expect(await pixels(tester), latest);
    await nextFrame(tester);
    expect(jobs, hasLength(2));
    expect(images.last.height, 32);
    root.removeAllChildren();
    jobs.last.complete(images.last);
    await tester.idle();
    expect(images.last.debugDisposed, isTrue);
    expect(tester.takeException(), isNull);
    await nextFrame(tester);
    expect(jobs, hasLength(2));
  });

  testWidgets('製圖失敗或裝置縮圖時仍用原字，不反覆重送', (tester) async {
    for (final shrink in [false, true]) {
      root.removeAllChildren();
      addText('AB');
      await nextFrame(tester);
      final direct = await pixels(tester);
      final unusedImage = images.last;
      if (shrink) {
        final picture = ui.PictureRecorder();
        Canvas(picture);
        final blank = picture.endRecording();
        final image = blank.toImageSync(1, 1);
        blank.dispose();
        jobs.last.complete(image);
        await tester.idle();
        expect(image.debugDisposed, isTrue);
      } else {
        jobs.last.completeError(Exception('無法配置影像'));
      }
      unusedImage.dispose();
      await nextFrame(tester);
      expect(await pixels(tester), direct);
    }
    expect(jobs, hasLength(2));
  });
}

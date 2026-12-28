// 全螢幕大圖（插圖、封面共用）：點一下、往下拖都關掉，放大時拖是移動圖。

import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/reader_image_decoder.dart';
import 'package:night_reader/shared/widgets/zoomable_image_viewer.dart';

import '../../features/comic_reader/comic_test_pages.dart';
import '../../support/opener.dart';
import '../../support/picture_bytes.dart';
import '../../support/real_work.dart';

final _pixel = MemoryImage(
  base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA'
    '60e6kgAAAABJRU5ErkJggg==',
  ),
);

Future<void> open(WidgetTester tester, {bool showBackButton = false}) async {
  await pumpOpener(
    tester,
    (context) => Navigator.of(
      context,
    ).push(ZoomableImageViewer.route(_pixel, showBackButton: showBackButton)),
    label: '開',
  );
  await tester.tap(find.text('開'));
  await tester.pumpAndSettle();
  expect(find.byType(ZoomableImageViewer), findsOneWidget);
}

void main() {
  test('收到零或負的原圖尺寸，在要求解碼前就擋下', () async {
    for (final (width, height) in [(0, 1), (1, 0), (-1, 1), (1, -1)]) {
      final buffer = await ui.ImmutableBuffer.fromUint8List(_pixel.bytes);
      await expectLater(
        ReaderImageDecoder.open(
          buffer,
          decode: (data, {getTargetSize}) async {
            try {
              getTargetSize!(width, height);
              fail('不應解碼 $width × $height');
            } finally {
              data.dispose();
            }
          },
        ),
        throwsA(isA<ResourceLimitException>()),
      );
    }
  });

  testWidgets('全螢幕遇到極寬圖片先縮小，普通圖片仍可用原畫質縮放', (tester) async {
    Future<RawImage> show(int width, int height) async {
      await tester.pumpWidget(
        MaterialApp(
          home: ZoomableImageViewer(
            image: MemoryImage(stripedPng(width, height, 0x112233, 0x445566)),
          ),
        ),
      );
      await waitForRealWork(
        tester,
        noPendingImages,
        limit: const Duration(seconds: 2),
      );
      await tester.pump();
      return tester.widget<RawImage>(find.byType(RawImage));
    }

    final wide = await show(32769, 17);
    expect(wide.image!.width, lessThanOrEqualTo(8192));
    expect(wide.image!.height, inInclusiveRange(1, 17));
    final normal = await show(1200, 600);
    expect(normal.image!.width, 1200);
    expect(normal.image!.height, 600);
    final first = await tester.startGesture(const Offset(350, 300));
    final second = await tester.startGesture(const Offset(450, 300));
    await first.moveTo(const Offset(250, 300));
    await second.moveTo(const Offset(550, 300));
    await tester.pump();
    await first.up();
    await second.up();
    await tester.pumpAndSettle();
    final viewer = tester.widget<InteractiveViewer>(
      find.byType(InteractiveViewer),
    );
    expect(
      viewer.transformationController!.value.getMaxScaleOnAxis(),
      greaterThan(1),
    );
    expect(viewer.panEnabled, isTrue);
  });

  testWidgets('全螢幕的 6000 × 4000 靜圖保留原圖細節', (tester) async {
    final data = await tester.runAsync(() => solidPng(6000, 4000));
    await tester.pumpWidget(
      MaterialApp(home: ZoomableImageViewer(image: MemoryImage(data!))),
    );
    await waitForRealWork(
      tester,
      noPendingImages,
      limit: const Duration(seconds: 3),
    );
    await tester.pump();
    final image = tester.widget<RawImage>(find.byType(RawImage)).image!;
    expect((image.width, image.height), (6000, 4000));
  });

  testWidgets('全螢幕的單格 GIF 保留原圖細節，不更動原檔', (tester) async {
    final dir = Directory.systemTemp.createTempSync('viewer-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final data = tinyGif(4096, 2304);
    final file = File('${dir.path}/cover.gif')..writeAsBytesSync(data);
    await tester.pumpWidget(
      MaterialApp(home: ZoomableImageViewer(image: FileImage(file))),
    );
    await waitForRealWork(
      tester,
      noPendingImages,
      limit: const Duration(seconds: 3),
    );
    await tester.pump();
    final image = tester.widget<RawImage>(find.byType(RawImage)).image!;
    expect((image.width, image.height), (4096, 2304));
    expect(image.width / image.height, closeTo(16 / 9, 0.001));
    expect(file.readAsBytesSync(), data);
  });

  testWidgets('無法安全縮小的圖會提示原因，關閉後還能開下一張', (tester) async {
    for (final data in [
      tinyGif(6000, 6000),
      tinyGif(16, 8193, frames: 2),
      tinyGif(6000, 4000, frames: 2),
    ]) {
      await pumpOpener(
        tester,
        (context) =>
            Navigator.of(context)
                .push(ZoomableImageViewer.route(MemoryImage(data))),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await waitForRealWork(
        tester,
        noPendingImages,
        limit: const Duration(seconds: 2),
      );
      await tester.pump();
      expect(find.text('圖片尺寸太大，無法顯示'), findsOneWidget);
      await tester.tapAt(const Offset(400, 300));
      await tester.pumpAndSettle();
      expect(find.byType(ZoomableImageViewer), findsNothing);
    }
    await open(tester);
    await waitForRealWork(
      tester,
      noPendingImages,
      limit: const Duration(seconds: 2),
    );
    await tester.pump();
    expect(tester.widget<RawImage>(find.byType(RawImage)).image!.width, 1);
  });

  testWidgets('a tap closes it', (tester) async {
    await open(tester);
    await tester.tapAt(const Offset(400, 300));
    await tester.pumpAndSettle();
    expect(find.byType(ZoomableImageViewer), findsNothing);
  });

  testWidgets('dragging down past a bit closes it, a short drag springs back', (
    tester,
  ) async {
    await open(tester);
    await tester.dragFrom(const Offset(400, 200), const Offset(0, 40));
    await tester.pumpAndSettle();
    expect(find.byType(ZoomableImageViewer), findsOneWidget, reason: '拖得不夠遠');

    await tester.dragFrom(const Offset(400, 200), const Offset(0, 300));
    await tester.pumpAndSettle();
    expect(find.byType(ZoomableImageViewer), findsNothing);
  });

  testWidgets('the back button is only there when asked for', (tester) async {
    await open(tester);
    expect(find.byType(GlassNavHeader), findsNothing);
    await tester.tapAt(const Offset(400, 300));
    await tester.pumpAndSettle();

    await open(tester, showBackButton: true);
    expect(find.byType(GlassNavHeader), findsOneWidget);
  });
}

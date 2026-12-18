import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// 直接讀取測試要比對的範圍。沒指定範圍時保留整張圖的逐像素檢查。
Future<Uint8List> readPixels(
  WidgetTester tester,
  GlobalKey boundary, {
  Rect? region,
  double pixelRatio = 1,
}) async {
  final box =
      boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  assert(!box.debugNeedsPaint);
  final layer = box.debugLayer! as OffsetLayer;
  return (await tester.runAsync(() async {
    final image = await layer.toImage(
      region ?? box.paintBounds,
      pixelRatio: pixelRatio,
    );
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      return bytes!.buffer.asUint8List(
        bytes.offsetInBytes,
        bytes.lengthInBytes,
      );
    } finally {
      image.dispose();
    }
  }))!;
}

Future<Uint8List> readPixelRows(
  WidgetTester tester,
  GlobalKey boundary,
  int y, {
  int count = 1,
}) async {
  final width = boundary.currentContext!.size!.width;
  // 直接把目標列移到第 0 列會改變漸層取整（可差一階），保留它在 8 列內的位置。
  final top = y - y % 8;
  final data = await readPixels(
    tester,
    boundary,
    region: Rect.fromLTWH(
      0,
      top.toDouble(),
      width,
      (y - top + count).toDouble(),
    ),
  );
  return Uint8List.sublistView(data, (y - top) * width.ceil() * 4);
}

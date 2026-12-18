import 'dart:typed_data';
import 'dart:ui' as ui;

/// 取得影像所有權，無論編碼是否成功都會釋放。
Future<Uint8List> imageBytesAndDispose(
  ui.Image image, {
  required ui.ImageByteFormat format,
}) async {
  try {
    final data = await image.toByteData(format: format);
    if (data == null) throw StateError('無法讀取影像');
    return Uint8List.sublistView(data);
  } finally {
    image.dispose();
  }
}

/// 結束錄製並讀出測試資料，回傳後不保留繪圖與影像資源。
Future<Uint8List> pictureBytes(
  ui.PictureRecorder recorder,
  int width,
  int height, {
  ui.ImageByteFormat format = ui.ImageByteFormat.png,
}) async {
  final picture = recorder.endRecording();
  try {
    return await imageBytesAndDispose(
      await picture.toImage(width, height),
      format: format,
    );
  } finally {
    picture.dispose();
  }
}

Future<Uint8List> solidPng(
  int width,
  int height, {
  ui.Color color = const ui.Color(0xFF336699),
}) {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawColor(color, ui.BlendMode.src);
  return pictureBytes(recorder, width, height);
}

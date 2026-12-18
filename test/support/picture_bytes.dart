import 'dart:typed_data';
import 'dart:ui' as ui;

/// 結束錄製並讀出測試資料，回傳後不保留繪圖與影像資源。
Future<Uint8List> pictureBytes(
  ui.PictureRecorder recorder,
  int width,
  int height, {
  ui.ImageByteFormat format = ui.ImageByteFormat.png,
}) async {
  final picture = recorder.endRecording();
  ui.Image? image;
  try {
    image = await picture.toImage(width, height);
    final data = await image.toByteData(format: format);
    return Uint8List.sublistView(data!);
  } finally {
    image?.dispose();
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

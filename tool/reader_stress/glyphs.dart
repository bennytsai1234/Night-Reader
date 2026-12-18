import 'dart:typed_data';

/// 從整數像素的起點向前捲，半像素向上取整。只比兩張圖共同入鏡的區域。
void checkGlyphs(
  Uint32List reference,
  Uint32List current, {
  required int width,
  required int firstRow,
  required int endRow,
  required double distance,
}) {
  final shift = distance.round();
  if (width <= 0 ||
      firstRow < 0 ||
      firstRow >= endRow ||
      shift < 0 ||
      reference.length != current.length ||
      reference.length % width != 0 ||
      (endRow + shift) * width > reference.length) {
    throw ArgumentError('筆畫取樣範圍無效');
  }
  final offset = shift * width;
  final end = endRow * width;
  for (var i = firstRow * width; i < end; i++) {
    if (reference[i + offset] != current[i]) {
      throw StateError(
        '位移 $distance 應移 $shift 列，首個不同像素在 (${i % width}, ${i ~/ width})',
      );
    }
  }
}

import 'dart:typed_data';

/// 從整數像素的起點向前捲，半像素向上取整。只比兩張圖共同入鏡的區域。
void checkGlyphs(
  Uint32List reference,
  Uint32List current, {
  required int width,
  required int firstRow,
  required int endRow,
  required double distance,
  int start = 0,
  String context = '',
}) {
  final absolute = start + distance;
  final lower = absolute.floor();
  final shift =
      ((absolute - lower - .5).abs() <= 1e-10 + absolute / (1 << 52)
          ? lower + 1
          : absolute.round()) -
      start;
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
      // 只有失敗時才找鄰近列，區分整頁移錯與局部筆畫差異。
      bool matches(int rows) {
        if (firstRow + rows < 0 || (endRow + rows) * width > reference.length) {
          return false;
        }
        for (var j = firstRow * width; j < end; j++) {
          if (reference[j + rows * width] != current[j]) return false;
        }
        return true;
      }

      final observed = [
        for (
          var rows = distance.floor() - 1;
          rows <= distance.ceil() + 1;
          rows++
        )
          if (rows != shift && matches(rows)) rows,
      ];
      throw StateError(
        '$context 相符位移 $observed，位移 $distance 應移 $shift 列，首個不同像素在 (${i % width}, ${i ~/ width})',
      );
    }
  }
}

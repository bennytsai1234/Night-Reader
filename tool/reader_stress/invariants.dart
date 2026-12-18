import 'package:night_reader/features/reader/session/reader_location.dart';

typedef Block = (int, int);
typedef Tops = Map<Block, double>;

/// 比對時扣掉繪製取整，避免不同原點重開書的一個實體像素誤報。
class ReadingSample {
  ReadingSample(
    this.position,
    this.location,
    this.tops, {
    this.line,
    this.reflowed = false,
  });

  final (int, int, int)? line;
  final bool reflowed;

  final double position;
  final ReaderLocation location;
  final Tops tops;

  static String? coverage(List<List<num>> blocks, double height) {
    if (blocks.isEmpty) return '空頁';
    if (!height.isFinite ||
        height <= 0 ||
        blocks.any(
          (b) =>
              b.length != 4 ||
              b[0] is! int ||
              b[1] is! int ||
              b[0] < 0 ||
              b[1] < 0 ||
              !b[2].isFinite ||
              !b[3].isFinite,
        )) {
      return '段落資料無效';
    }
    var edge = 0.0;
    (num, num)? previous;
    final seen = <(num, num)>{};
    for (final b in blocks.toList()..sort((a, b) => a[2].compareTo(b[2]))) {
      if (!seen.add((b[0], b[1]))) return '段落重複';
      if (previous != null) {
        final (chapter, block) = previous;
        if ((b[0], b[1]) != (chapter, block + 1) &&
            (b[0], b[1]) != (chapter + 1, 0)) {
          return '段落順序錯誤';
        }
      }
      previous = (b[0], b[1]);
      // 只擦到視窗邊緣、連一整列實體像素都沒有時，不推定缺字。
      if (b[2] > edge + .01 && (edge > 0 || b[2] >= 1)) return '段落缺口';
      if (b[3] <= b[2] || (edge > 0 && b[2] < edge - .01)) return '段落重疊';
      edge = b[3].toDouble();
    }
    return edge <= height - 1 ? '底部缺段' : null;
  }

  /// 螢幕倍率改變時，定位段落不動，其餘各段依原始量測高度逐段補到整數像素。
  Tops regrid(Tops heights, double anchor, double ratio) {
    final keys = tops.keys.toList()
      ..sort((a, b) => tops[a]!.compareTo(tops[b]!));
    final index = keys.lastIndexWhere((k) => tops[k]! <= anchor);
    if (index < 0) throw StateError('定位線前沒有可見段落');
    double extent(Block key) {
      final raw = heights[key];
      if (raw == null || !raw.isFinite || raw <= 0) {
        throw StateError('缺少段落原始高度 $key');
      }
      // 與文件索引相同，整數像素邊緣吸收 1/1024 格浮點誤差。
      return (raw * ratio - 1 / 1024).ceil().clamp(1, double.infinity) / ratio;
    }

    final expected = {keys[index]: tops[keys[index]]!};
    for (var i = index - 1; i >= 0; i--) {
      expected[keys[i]] = expected[keys[i + 1]]! - extent(keys[i]);
    }
    for (var i = index + 1; i < keys.length; i++) {
      expected[keys[i]] = expected[keys[i - 1]]! + extent(keys[i - 1]);
    }
    return expected;
  }

  String? movement(
    ReadingSample next, {
    double? expected,
    bool restored = false,
    Tops? regridded,
  }) {
    final delta = next.position - position;
    if (expected != null && (delta - expected).abs() > .001) return '未跟手';
    final common = tops.keys.where(next.tops.containsKey);
    if (restored && common.isEmpty) return '還原後沒有共同段落';
    for (final key in common) {
      final error =
          next.tops[key]! - (regridded ?? tops)[key]! + (restored ? 0 : delta);
      if (error.abs() > (restored && regridded == null ? .5 : .01)) {
        return '已顯示段落跳動';
      }
    }
    final a = location, b = next.location;
    final direction = a.chapterIndex == b.chapterIndex
        ? b.charOffset.compareTo(a.charOffset)
        : b.chapterIndex.compareTo(a.chapterIndex);
    if (restored) {
      if (line != next.line) return '定位線跳行';
      if (direction != 0 || (a.visualOffsetPx - b.visualOffsetPx).abs() > .5) {
        return '重開位置偏移';
      }
    } else if (delta * direction < -.001) {
      // 換行後沿用原字，第一次移動才改記行首。用實際行界確認仍在同一行。
      if (reflowed &&
          line != null &&
          line == next.line &&
          a.chapterIndex == b.chapterIndex &&
          (b.visualOffsetPx - a.visualOffsetPx - delta).abs() < .001) {
        return null;
      }
      return '進度反向';
    }
    return null;
  }

  Map<String, Object> toJson() => {
    'position': position,
    if (line case final l?) 'line': [l.$1, l.$2, l.$3],
    'location': [
      location.chapterIndex,
      location.charOffset,
      location.visualOffsetPx,
    ],
    'blocks': [
      for (final e in tops.entries) [e.key.$1, e.key.$2, e.value],
    ],
  };
}

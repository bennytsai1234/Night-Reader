import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show OffsetLayer;
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';
import 'package:night_reader/features/reader/session/reader_runtime.dart';
import 'package:night_reader/features/reader/text_view/view/cached_block_widget.dart';

import '../../test/support/reader_interaction.dart';

export 'stress_fonts.dart' show loadStressFonts, stressEnvironment;

final stressScale = double.parse(
  const String.fromEnvironment('STRESS_SCALE', defaultValue: '2.625'),
);

int stressInteger(String name, String raw, {int minimum = 0}) {
  final value = int.tryParse(raw, radix: 10);
  if (value == null || value < minimum || raw != value.toString()) {
    throw ArgumentError.value(raw, name, '須為至少 $minimum 的十進位整數');
  }
  return value;
}

final stressSeeds = seedRange(
  const String.fromEnvironment('SEED', defaultValue: '0'),
  const String.fromEnvironment('RUNS'),
);

({int start, int runs, Iterable<int> values}) seedRange(
  String seed,
  String count,
) {
  final start = stressInteger('SEED', seed);
  final runs = stressInteger('RUNS', count, minimum: 1);
  if (start > 0x7fffffffffffffff - (runs - 1)) {
    throw ArgumentError('SEED 與 RUNS 超出整數範圍');
  }
  return (
    start: start,
    runs: runs,
    values: Iterable.generate(runs, (n) => start + n),
  );
}

Size screen(WidgetTester tester) =>
    tester.view.physicalSize / tester.view.devicePixelRatio;

Offset touch(WidgetTester tester, {double fraction = .85}) {
  final size = screen(tester);
  return Offset(size.width * .4, size.height * fraction);
}

void checkFinger(WidgetTester tester, Offset finger) {
  if (!(Offset.zero & screen(tester)).contains(finger)) {
    throw StateError('手指超出畫面 $finger');
  }
}

Future<Uint8List> readerPixels(
  WidgetTester tester,
  RenderBox root,
  double scale,
) async {
  if (!root.isRepaintBoundary ||
      tester.view.devicePixelRatio != scale ||
      root.size != screen(tester)) {
    throw StateError('正文範圍或倍率與取樣不符');
  }
  final image = (root.debugLayer! as OffsetLayer).toImageSync(
    Offset.zero & root.size,
    pixelRatio: scale,
  );
  try {
    final data = await tester.runAsync(
      () => image.toByteData(format: ui.ImageByteFormat.png),
    );
    return data!.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  } finally {
    image.dispose();
  }
}

/// 畫面內每段的 [章, 段, 上緣, 下緣]，單位是實際像素。
List<List<num>> visibleBlocks(WidgetTester tester, double scale) {
  if (tester.view.devicePixelRatio != scale) throw StateError('段落倍率不符');
  final blocks = <List<num>>[];
  for (final e in find.byType(CachedBlockWidget).evaluate()) {
    final w = e.widget as CachedBlockWidget;
    final box = e.renderObject! as RenderBox;
    final y = box.localToGlobal(Offset.zero).dy * scale;
    final end = y + box.size.height * scale;
    if (y >= tester.view.physicalSize.height || end <= 0) continue;
    blocks.add([w.blockKey.chapterIndex, w.blockKey.blockIndex, y, end]);
  }
  return blocks;
}

// 長段落書：每段 12 句約 400 字、排成約 20 行，會分好幾批交給繪製，
// 用得到同一次量字分批交出的路徑。短段落書沿用互動測試的每段兩行。
const longParagraphs = bool.fromEnvironment('LONG_PARAGRAPHS');

String longChapter(int chapter) => [
  for (var p = 0; p < 12; p++)
    [
      for (var k = 0; k < 12; k++)
        '第 $chapter 章第 $p 段第 $k 句，夜深人靜時翻開書頁，字句在燈下慢慢展開。',
    ].join(),
].join('\n');

ReaderRuntime stressBook({required int start, ReaderLocation? at}) =>
    makeReaderRuntime(
      chapterCount: start == 0 ? 12 : 16,
      paragraphs: 80,
      initialLocation: at ?? ReaderLocation(chapterIndex: start, charOffset: 0),
      contentLoader: longParagraphs
          ? (_, chapter) => Future<String?>.value(longChapter(chapter.index))
          : null,
    );

Duration tickTime(int tick) =>
    Duration(microseconds: (tick * 1000000 / 120).round());

// 只有理想輪沒有推進畫面時可共用原圖，實際手勢每幀都取樣。
class ReaderFrames {
  ReaderFrames(this.directory);
  final Directory directory;
  int? _lastTick;
  int? _image;

  Future<void> save(
    WidgetTester tester,
    RenderBox root,
    double scale,
    Map<String, Object?> row, {
    int? idealTick,
  }) async {
    if (idealTick != null && idealTick == _lastTick) {
      row['image'] = _image!;
      return;
    }
    final index = row['frame'] as int;
    File('${directory.path}/$index.png')
        .writeAsBytesSync(await readerPixels(tester, root, scale));
    _lastTick = idealTick;
    _image = index;
  }
}

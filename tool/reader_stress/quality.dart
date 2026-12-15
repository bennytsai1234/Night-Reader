// 固定手勢路徑的逐幀畫面。測試時鐘只負責重播，實際停頓另讀 Android 追蹤。
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart' show OffsetLayer;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/text_view/view/cached_block_widget.dart';
import 'package:night_reader/features/reader/text_view/view/reader_scroll_view.dart';

import '../../test/support/reader_interaction.dart';
import '../../test/support/screenshot.dart' show loadScreenshotFonts;

void main() {
  setUpAll(loadScreenshotFonts);
  const scale = 2.625;
  const dark = bool.fromEnvironment('DARK');
  final reader = ReaderInteractionHarness(scale: scale, dark: dark);
  testWidgets('正文跨章長捲、原路反向、停穩逐幀取樣', (tester) async {
    final directory = Directory(const String.fromEnvironment('STRESS_OUTPUT'));
    savedReaderProgress = null;
    if (directory.path.isEmpty || directory.existsSync()) {
      throw ArgumentError('STRESS_OUTPUT 必須指定新目錄');
    }
    directory.createSync(recursive: true);
    final file = File('${directory.path}/frames.jsonl')
        .openSync(mode: FileMode.write);
    addTearDown(file.closeSync);
    await reader.pumpReader(
      tester,
      customRuntime: makeReaderRuntime(chapterCount: 12, paragraphs: 80),
    );
    await reader.settle(tester);
    final position = reader.scrollPosition(tester);
    // 整個正文（含標註、選字與遮罩），不含 Flutter 置頂的除錯標籤。
    final root = tester.renderObject<RenderReaderPixelAlignment>(
      find.byType(ReaderPixelAlignment),
    );
    final rect = Offset.zero & readerTestSize;
    final gesture = await tester.startGesture(const Offset(160, 510));
    var tick = 0;
    Duration time(int n) => Duration(microseconds: (n * 1000000 / 120).round());
    Future<void> advance(double dy) async {
      tick++;
      if (dy != 0) {
        await gesture.moveBy(Offset(0, -dy), timeStamp: time(tick));
      }
      await tester.pump(time(tick) - time(tick - 1));
    }

    final origin = position.pixels;
    var index = 0;
    Future<void> capture(double target) async {
      final blocks = <List<num>>[];
      for (final e in find.byType(CachedBlockWidget).evaluate()) {
        final w = e.widget as CachedBlockWidget;
        final box = e.renderObject! as RenderBox;
        final y = box.localToGlobal(Offset.zero).dy * scale;
        final end = y + box.size.height * scale;
        if (y >= tester.view.physicalSize.height || end <= 0) continue;
        blocks.add([w.blockKey.chapterIndex, w.blockKey.blockIndex, y, end]);
      }
      final image = (root.debugLayer! as OffsetLayer).toImageSync(
        rect,
        pixelRatio: scale,
      );
      try {
        final bytes = await tester.runAsync(
          () => image.toByteData(format: ui.ImageByteFormat.png),
        );
        File('${directory.path}/$index.png').writeAsBytesSync(
          bytes!.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
        );
      } finally {
        image.dispose();
      }
      final shift = root.child!.localToGlobal(Offset.zero, ancestor: root).dy;
      final record = {
        'frame': index,
        'target': (origin + target) * scale,
        'position': position.pixels * scale,
        'painted': (position.pixels - shift) * scale,
        'blocks': blocks,
      };
      file.writeStringSync('${jsonEncode(record)}\n');
      if (index % 50 == 0) {
        debugPrintSynchronously(
          '品質檢測 第 $index 幀，捲動 ${position.pixels.toStringAsFixed(2)}',
        );
      }
      index++;
    }

    // 以實際手勢累加目標。極慢、加速、大範圍急捲、反向時都保留相同畫面重疊。
    final path = <double>[0];
    for (final distance in [
      32.0,
      36.0,
      ...List.filled(16, 0.25 / scale),
      ...List.filled(12, 0.5),
      2.0,
      8.0,
      24.0,
      48.0,
      ...List.filled(160, 90.0),
      48.0,
      24.0,
      8.0,
      2.0,
    ]) {
      path.add(path.last + distance);
    }
    // 最遠處也取兩張，反向前剛露出的文字才有同一位置的對照。
    final targets = [...path, ...path.reversed];
    await capture(0);
    for (var i = 1; i < targets.length; i++) {
      await advance(targets[i] - targets[i - 1]);
      await capture(targets[i]);
    }
    // 手指停住再抬起，避免把正常慣性誤當成靜止後位移。
    for (var i = 0; i < 8; i++) {
      await advance(0);
      await capture(0);
    }
    await gesture.up(timeStamp: time(tick + 1));
    for (var i = 0; i < 12; i++) {
      await advance(0);
      await capture(0);
    }
    final stopped = !position.isScrollingNotifier.value;
    await reader.viewport.settleScroll!();
    await advance(0);
    await capture(0);
    final visible = reader.runtime.state.visibleLocation;
    final saved = savedReaderProgress;
    file.flushSync();
    File('${directory.path}/complete.json').writeAsStringSync(
      jsonEncode({
        'frames': index,
        'dark': dark,
        'scale': scale,
        'width': tester.view.physicalSize.width.toInt(),
        'height': tester.view.physicalSize.height.toInt(),
        'settled': stopped && !position.isScrollingNotifier.value,
        'visible': [visible.chapterIndex, visible.charOffset],
        'saved': [saved?.chapter, saved?.pos],
      }),
    );
  }, timeout: const Timeout(Duration(minutes: 8)));
}

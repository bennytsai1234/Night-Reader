// 用 tool/flutter_test.sh --no-pub tool/reader_stress/fling.dart --timeout=10m
// 加 --dart-define=LONG_PARAGRAPHS=true、READER_FIXED_LAYOUT_COST=2（或 20）、
// STRESS_OUTPUT=<新目錄>。理想輪另指定新目錄、IDEAL=true、REPLAY=<第一輪目錄>，
// 並加 QUALITY_START=3（理想輪用 quality.dart 的書，要和本檔一樣從第 3 章起）。
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show VelocityTracker;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show OffsetLayer;
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';
import 'package:night_reader/features/reader/session/reader_runtime.dart';
import 'package:night_reader/features/reader/text_view/view/cached_block_widget.dart';
import 'package:night_reader/features/reader/text_view/view/reader_scroll_view.dart';

import '../../test/support/reader_interaction.dart';
import '../../test/support/screenshot.dart' show loadScreenshotFonts;
import 'quality.dart' as quality;

// quality.dart 的取樣與測試書尚未公開，整併時改由該檔匯入。
Future<Uint8List> _pixels(
  WidgetTester tester,
  RenderReaderPixelAlignment root,
  double scale,
) async {
  final image = (root.debugLayer! as OffsetLayer).toImageSync(
    Offset.zero & readerTestSize,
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
List<List<num>> _blocks(WidgetTester tester, double scale) {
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
const _longParagraphs = bool.fromEnvironment('LONG_PARAGRAPHS');

String _longChapter(int chapter) => [
  for (var p = 0; p < 12; p++)
    [
      for (var k = 0; k < 12; k++)
        '第 $chapter 章第 $p 段第 $k 句，夜深人靜時翻開書頁，字句在燈下慢慢展開。',
    ].join(),
].join('\n');

// 從第 3 章開頭起捲。急捲落後時，回程仍有前幾章可捲，不會提早撞到書首。
ReaderRuntime _book({
  ReaderLocation at = const ReaderLocation(chapterIndex: 3, charOffset: 0),
}) => makeReaderRuntime(
  chapterCount: 16,
  paragraphs: 80,
  initialLocation: at,
  contentLoader: _longParagraphs
      ? (_, chapter) => Future<String?>.value(_longChapter(chapter.index))
      : null,
);

Duration _time(int tick) =>
    Duration(microseconds: (tick * 1000000 / 120).round());

void main() {
  const cost = int.fromEnvironment('READER_FIXED_LAYOUT_COST');
  if (!_longParagraphs ||
      const bool.fromEnvironment('DARK') ||
      (cost != 2 && cost != 20)) {
    throw ArgumentError('慣性重播限長段落、淺色、固定成本 2 或 20');
  }
  if (const bool.fromEnvironment('IDEAL')) {
    quality.main();
    return;
  }
  setUpAll(loadScreenshotFonts);
  testWidgets('手指拖動、放手到慣性結束，逐幀對照獨立軌跡', (tester) async {
    final directory = Directory(const String.fromEnvironment('STRESS_OUTPUT'));
    if (directory.path.isEmpty || directory.existsSync()) {
      throw ArgumentError('STRESS_OUTPUT 必須指定新目錄');
    }
    directory.createSync(recursive: true);
    final file = File('${directory.path}/frames.jsonl')
        .openSync(mode: FileMode.write);
    addTearDown(file.closeSync);
    savedReaderProgress = null;
    const scale = 2.625;
    final reader = ReaderInteractionHarness(scale: scale);
    await reader.pumpReader(tester, customRuntime: _book());
    await reader.settle(tester);
    final position = reader.scrollPosition(tester);
    final root = tester.renderObject<RenderReaderPixelAlignment>(
      find.byType(ReaderPixelAlignment),
    );
    // 每拍手指上移的邏輯像素。全程只按下一次，從 y=580 到 28.5。
    // 靜止取 1/4 秒，保留 30 次漂移檢查；緊接明顯位移來檢查重新起動。
    final path = <String, List<double>>{
      'jitter': [2, 2, -2, -2, -2, -2, 2, 2],
      'hold': List.filled(30, 0),
      'medium': List.filled(12, 4),
      'slow': [
        for (final dy in [0.125, 0.25, 0.5, 1.0]) ...List.filled(4, dy),
      ],
      // 按住往下 24、往上 24，連做兩次，中間不放手。
      'micro': [
        for (final dy in [-4.0, 4.0, -4.0, 4.0]) ...List.filled(6, dy),
      ],
      // 8 拍加速、8 拍維持，最後 12 拍涵蓋 Flutter 估速的 100 ms。
      'drag': [
        for (var dy = 1.0; dy <= 8; dy++) dy,
        ...List<double>.filled(8, 8),
        for (var dy = 11.0; dy <= 55; dy += 4) dy,
      ],
    };
    final origin = position.pixels;
    var finger = const Offset(160, 580);
    final tracker = VelocityTracker.withKind(ui.PointerDeviceKind.touch)
      ..addPosition(Duration.zero, finger);
    final gesture = await tester.startGesture(finger);
    var index = 0;
    Future<void> capture(String phase, double target) async {
      if (index > 0) await tester.pump(_time(index) - _time(index - 1));
      final blocks = _blocks(tester, scale);
      File('${directory.path}/$index.png')
          .writeAsBytesSync(await _pixels(tester, root, scale));
      final shift = root.child!.localToGlobal(Offset.zero, ancestor: root).dy;
      final at = reader.runtime.state.visibleLocation;
      final record = {
        'frame': index,
        'phase': phase,
        if (phase == 'down' || path.containsKey(phase))
          'finger': finger.dy * scale,
        'target': target * scale,
        'position': position.pixels * scale,
        'extent': [
          position.minScrollExtent * scale,
          position.maxScrollExtent * scale,
        ],
        'painted': (position.pixels - shift) * scale,
        'blocks': blocks,
        'location': [at.chapterIndex, at.charOffset, at.visualOffsetPx],
        'scrolling': position.isScrollingNotifier.value,
      };
      file.writeStringSync('${jsonEncode(record)}\n');
      if (index % 50 == 0 || phase == 'release') {
        debugPrintSynchronously(
          '$phase 第 $index 幀，標準 $target，實際 ${position.pixels}',
        );
      }
      index++;
    }

    await capture('down', origin);
    var distance = 0.0;
    for (final segment in path.entries) {
      for (final dy in segment.value) {
        distance += dy;
        if (dy != 0) {
          finger -= Offset(0, dy);
          tracker.addPosition(_time(index), finger);
          await gesture.moveTo(finger, timeStamp: _time(index));
        }
        await capture(segment.key, origin + distance);
      }
    }
    // 和 Flutter 的垂直手勢辨識器一樣，只用按下與移動事件估速，抬手不補零。
    const physics = ReaderScrollPhysics();
    final speed = -tracker.getVelocity().pixelsPerSecond.dy;
    expect(
      speed,
      inInclusiveRange(physics.minFlingVelocity, physics.maxFlingVelocity),
    );
    final release = position.copyWith();
    final standard = physics.createBallisticSimulation(release, speed)!;
    final up = _time(index);
    await gesture.up(timeStamp: up);
    // 第一次 ticker 回呼是 t=0，交棒這拍不得多跑或倒退。
    await capture('release', standard.x(0));
    debugPrintSynchronously('放手速度 $speed，放手時可捲 ${release.extentAfter}');
    // 即使正文提早停住，也要拍到標準軌跡結束。
    while (true) {
      final elapsed = _time(index) - up;
      final seconds = elapsed.inMicroseconds / Duration.microsecondsPerSecond;
      final target = standard.x(seconds);
      await capture('fling', target);
      if (standard.isDone(seconds)) {
        expect(
          target,
          greaterThan(release.maxScrollExtent),
          reason: '慣性距離未超過起點已排好的範圍',
        );
        break;
      }
    }
    file.flushSync();
    File('${directory.path}/complete.json').writeAsStringSync(
      jsonEncode({
        'frames': index,
        'dark': false,
        'ideal': false,
        'conditions': {
          'cost': cost,
          'long': true,
          // 理想輪沿用 quality.dart 的中繼資料，急捲參數不參與本輪手勢。
          'step':
              const int.fromEnvironment('QUALITY_STEP', defaultValue: 1500) *
              1.0,
          'fast': const int.fromEnvironment('QUALITY_FAST'),
        },
        'scale': scale,
        'width': tester.view.physicalSize.width.toInt(),
        'height': tester.view.physicalSize.height.toInt(),
        'settled': !position.isScrollingNotifier.value,
        'speed': speed,
        'chapters': reader.runtime.chapterCount,
        'releaseMax': release.maxScrollExtent * scale,
      }),
    );
  }, timeout: const Timeout(Duration(minutes: 10)));
}

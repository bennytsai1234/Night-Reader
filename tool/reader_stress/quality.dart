// 固定手勢路徑的逐幀畫面。排版時間用固定成本（READER_FIXED_LAYOUT_COST），
// 同一版本每次重播都相同。IDEAL 時照 REPLAY 那一輪每步實際停到的捲動位置
// 逐一拖過去，原地停到排完再拍，當作那個位置的理想畫面。
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart' show OffsetLayer;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';
import 'package:night_reader/features/reader/session/reader_runtime.dart';
import 'package:night_reader/features/reader/text_view/reader_text_view.dart';
import 'package:night_reader/features/reader/text_view/text/text_preprocessor.dart';
import 'package:night_reader/features/reader/text_view/view/cached_block_widget.dart';
import 'package:night_reader/features/reader/text_view/view/reader_scroll_view.dart';

import '../../test/support/reader_interaction.dart';
import '../../test/support/screenshot.dart' show loadScreenshotFonts;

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

// 起捲的章。run.sh 的 ideal-* 從第 3 章起（16 章的書），急捲落後時回程仍有
// 前幾章可捲，不會提早撞到書首；quality-* 照舊從 12 章的書開頭起捲。
const _start = int.fromEnvironment('QUALITY_START');

ReaderRuntime _book({
  ReaderLocation at = const ReaderLocation(chapterIndex: _start, charOffset: 0),
}) => makeReaderRuntime(
  chapterCount: _start == 0 ? 12 : 16,
  paragraphs: 80,
  initialLocation: at,
  contentLoader: _longParagraphs
      ? (_, chapter) => Future<String?>.value(_longChapter(chapter.index))
      : null,
);

void main() {
  setUpAll(loadScreenshotFonts);
  const scale = 2.625;
  const dark = bool.fromEnvironment('DARK');
  const ideal = bool.fromEnvironment('IDEAL');
  // 超出預排範圍的急捲：每幀位移與幀數，預設不加。run.sh 的 ideal-* 用每幀
  // 1500、24 幀：預排是前後各一個畫面高（600），1500 是 2.5 個畫面，每幀都露出
  // 上一幀還沒排的文字。
  const fastStep =
      int.fromEnvironment('QUALITY_STEP', defaultValue: 1500) * 1.0;
  const fastCount = int.fromEnvironment('QUALITY_FAST');
  final directory = Directory(const String.fromEnvironment('STRESS_OUTPUT'));
  final reader = ReaderInteractionHarness(scale: scale, dark: dark);
  testWidgets('正文跨章長捲、原路反向、停穩逐幀取樣', (tester) async {
    savedReaderProgress = null;
    if (directory.path.isEmpty || directory.existsSync()) {
      throw ArgumentError('STRESS_OUTPUT 必須指定新目錄');
    }
    if (const int.fromEnvironment('READER_FIXED_LAYOUT_COST') <= 0) {
      throw ArgumentError('READER_FIXED_LAYOUT_COST 未設定，重播結果會隨電腦快慢改變');
    }
    directory.createSync(recursive: true);
    final file = File('${directory.path}/frames.jsonl')
        .openSync(mode: FileMode.write);
    addTearDown(file.closeSync);
    await reader.pumpReader(tester, customRuntime: _book());
    await reader.settle(tester);
    final position = reader.scrollPosition(tester);
    // 整個正文（含標註、選字與遮罩），不含 Flutter 置頂的除錯標籤。
    final root = tester.renderObject<RenderReaderPixelAlignment>(
      find.byType(ReaderPixelAlignment),
    );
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

    // 理想畫面：手指不動，推進到沒有排版工作要求下一幀為止。
    Future<void> still() async {
      if (!ideal) return;
      for (var n = 0; tester.binding.hasScheduledFrame; n++) {
        if (n == 2400) throw StateError('等不到排版完成');
        await advance(0);
      }
    }

    final origin = position.pixels;
    var index = 0;
    // target 是實際像素的手勢目標。
    Future<void> save(double target) async {
      await still();
      final blocks = _blocks(tester, scale);
      File('${directory.path}/$index.png')
          .writeAsBytesSync(await _pixels(tester, root, scale));
      final shift = root.child!.localToGlobal(Offset.zero, ancestor: root).dy;
      final at = reader.runtime.state.visibleLocation;
      final record = {
        'frame': index,
        'target': target,
        'position': position.pixels * scale,
        'extent': [
          position.minScrollExtent * scale,
          position.maxScrollExtent * scale,
        ],
        'painted': (position.pixels - shift) * scale,
        'blocks': blocks,
        'location': [at.chapterIndex, at.charOffset, at.visualOffsetPx],
      };
      file.writeStringSync('${jsonEncode(record)}\n');
      if (index % 50 == 0) {
        debugPrintSynchronously(
          '品質檢測 第 $index 幀，捲動 ${position.pixels.toStringAsFixed(2)}',
        );
      }
      index++;
    }

    Future<void> capture(double target) => save((origin + target) * scale);

    if (ideal) {
      final replay = [
        for (final line in File(
          '${const String.fromEnvironment('REPLAY')}/frames.jsonl',
        ).readAsLinesSync())
          jsonDecode(line) as Map<String, dynamic>,
      ];
      for (final frame in replay) {
        final want = (frame['position'] as num) / scale;
        for (var n = 0; (position.pixels - want).abs() > 1e-6; n++) {
          if (n == 4) throw StateError('理想輪到不了第 ${frame['frame']} 幀的位置');
          await advance(want - position.pixels);
          await still();
        }
        await save((frame['target'] as num).toDouble());
      }
      await gesture.up(timeStamp: time(tick + 1));
      await still();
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
      ...List.filled(fastCount, fastStep),
      48.0,
      24.0,
      8.0,
      2.0,
    ]) {
      path.add(path.last + distance);
    }
    // 最遠處也取兩張，反向前剛露出的文字才有同一位置的對照。
    final targets = [...path, ...path.reversed];
    var stopped = true;
    if (!ideal) {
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
      stopped = !position.isScrollingNotifier.value;
      await reader.viewport.settleScroll!();
      await advance(0);
      await capture(0);
    }
    final visible = reader.runtime.state.visibleLocation;
    final saved = savedReaderProgress;
    file.flushSync();
    File('${directory.path}/complete.json').writeAsStringSync(
      jsonEncode({
        'frames': index,
        'dark': dark,
        'ideal': ideal,
        // 改前改後只在這些重播條件相同時互相比較。
        'conditions': {
          'cost': const int.fromEnvironment('READER_FIXED_LAYOUT_COST'),
          'long': _longParagraphs,
          'step': fastStep,
          'fast': fastCount,
        },
        'scale': scale,
        'width': tester.view.physicalSize.width.toInt(),
        'height': tester.view.physicalSize.height.toInt(),
        'settled': stopped && !position.isScrollingNotifier.value,
        'visible': [visible.chapterIndex, visible.charOffset],
        'saved': [saved?.chapter, saved?.pos],
      }),
    );
  }, timeout: const Timeout(Duration(minutes: 20)));

  // 理想畫面是原地停穩後拍的。抽幾步用記下的閱讀位置全新開書，核對同一個
  // 位置不論怎麼到達都排出同樣的畫面。
  testWidgets('理想畫面抽樣與全新開書一致', skip: !ideal, (tester) async {
    final records = [
      for (final line in File(
        '${directory.path}/frames.jsonl',
      ).readAsLinesSync())
        jsonDecode(line) as Map<String, dynamic>,
    ];
    final picked = <int>{};
    final seen = <int>{};
    for (final record in records) {
      final location = record['location'] as List<dynamic>;
      if (seen.add(location[0] as int) || picked.length < 2) {
        picked.add(record['frame'] as int);
      }
    }
    for (final index in picked.take(8)) {
      final location = records[index]['location'] as List<dynamic>;
      await tester.pumpWidget(const SizedBox.shrink());
      savedReaderProgress = null;
      final fresh = ReaderInteractionHarness(scale: scale, dark: dark);
      await fresh.pumpReader(
        tester,
        customRuntime: _book(
          at: ReaderLocation(
            chapterIndex: location[0] as int,
            charOffset: location[1] as int,
            visualOffsetPx: (location[2] as num).toDouble(),
          ),
        ),
      );
      await fresh.settle(tester);
      await tester.pumpAndSettle();
      final root = tester.renderObject<RenderReaderPixelAlignment>(
        find.byType(ReaderPixelAlignment),
      );
      File('${directory.path}/fresh-$index.png')
          .writeAsBytesSync(await _pixels(tester, root, scale));
      File('${directory.path}/fresh-$index.json')
          .writeAsStringSync(jsonEncode(_blocks(tester, scale)));
    }
  }, timeout: const Timeout(Duration(minutes: 5)));

  testWidgets('同一頁切換主題與螢幕解析度後重新繪製', skip: ideal, (tester) async {
    final page = ReaderInteractionHarness(scale: scale, dark: dark);
    await page.pumpReader(tester);
    await page.settle(tester);
    final finder = find.byType(ReaderPixelAlignment);
    final root = tester.renderObject<RenderReaderPixelAlignment>(finder);
    final original = await _pixels(tester, root, scale);
    Future<Uint8List> show(bool night, double ratio) async {
      tester.view.physicalSize = readerTestSize * ratio;
      tester.view.devicePixelRatio = ratio;
      await tester.pumpWidget(
        MaterialApp(
          home: ReaderRuntimeOwner(
            runtime: page.runtime,
            child: ReaderTextView(
              runtime: page.runtime,
              backgroundColor: night ? Colors.black : Colors.white,
              textColor: night ? Colors.white : Colors.black,
              style: readerTestStyle,
              viewportController: page.viewport,
              enableDiskCache: false,
              preprocessor: const TextPreprocessor(useIsolate: false),
            ),
          ),
        ),
      );
      await page.settle(tester);
      expect(tester.renderObject(finder), same(root));
      return _pixels(tester, root, ratio);
    }

    final opposite = await show(!dark, scale);
    expect(listEquals(original, opposite), isFalse);
    final denser = await show(!dark, 3);
    expect(listEquals(await show(!dark, scale), opposite), isTrue);
    expect(listEquals(await show(dark, scale), original), isTrue);

    // 和同一解析度、同一主題下重新開啟的正文比，避免只驗到畫面尺寸有變。
    for (final (ratio, changed) in [(scale, opposite), (3.0, denser)]) {
      await tester.pumpWidget(const SizedBox.shrink());
      final fresh = ReaderInteractionHarness(scale: ratio, dark: !dark);
      await fresh.pumpReader(tester);
      await fresh.settle(tester);
      final actual = await _pixels(tester, tester.renderObject(finder), ratio);
      expect(
        listEquals(actual, changed),
        isTrue,
        reason: '切換後與新開啟的正文應一致，倍率 $ratio',
      );
    }
  });
}

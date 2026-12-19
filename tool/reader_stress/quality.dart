// 固定手勢路徑的逐幀數值：捲動位置、繪製取整後的位置與畫面上每段的實體像素
// 範圍，不擷取畫面。排版時間用固定成本（READER_FIXED_LAYOUT_COST），同一版本
// 每次重播都相同。IDEAL 時照 REPLAY 那一輪每步實際停到的捲動位置逐一拖過去，
// 原地停到排完再記，當作那個位置的理想輪。
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';
import 'package:night_reader/features/reader/text_view/reader_text_view.dart';
import 'package:night_reader/features/reader/text_view/text/text_preprocessor.dart';
import 'package:night_reader/features/reader/text_view/view/reader_scroll_view.dart';

import '../../test/support/reader_interaction.dart';
import 'sampling.dart';

// 起捲的章。run.sh 的 ideal-* 從第 3 章起（16 章的書），急捲落後時回程仍有
// 前幾章可捲，不會提早撞到書首；quality-* 照舊從 12 章的書開頭起捲。
final _start = stressInteger(
  'QUALITY_START',
  const String.fromEnvironment('QUALITY_START', defaultValue: '0'),
);

void main() {
  setUpAll(loadStressFonts);
  final scale = stressScale;
  const dark = bool.fromEnvironment('DARK');
  const ideal = bool.fromEnvironment('IDEAL');
  // 超出預排範圍的急捲：每幀位移與幀數，預設不加。run.sh 的 ideal-* 用每幀
  // 1500、24 幀：這是合成手勢，連續跨過預排範圍。
  final fastStep = stressInteger(
    'QUALITY_STEP',
    const String.fromEnvironment('QUALITY_STEP', defaultValue: '1500'),
    minimum: 1,
  ).toDouble();
  final fastCount = stressInteger(
    'QUALITY_FAST',
    const String.fromEnvironment('QUALITY_FAST', defaultValue: '0'),
    minimum: const String.fromEnvironment('READER_STRESS').startsWith('ideal-')
        ? 1
        : 0,
  );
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
    await reader.pumpReader(tester, customRuntime: stressBook(start: _start));
    await reader.settle(tester);
    final position = reader.scrollPosition(tester);
    // 整頁正文的繪製取整位移，扣掉後是實際畫出的位置。
    final root = tester.renderObject<RenderReaderPixelAlignment>(
      find.byType(ReaderPixelAlignment),
    );
    final gesture = await tester.startGesture(touch(tester));
    var tick = 0;
    Future<void> advance(double dy) async {
      tick++;
      if (dy != 0) {
        await gesture.moveBy(Offset(0, -dy), timeStamp: tickTime(tick));
      }
      await tester.pump(tickTime(tick) - tickTime(tick - 1));
    }

    // 理想輪：手指不動，推進到沒有排版工作要求下一幀為止。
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
      final blocks = visibleBlocks(tester, scale);
      final shift = root.child!.localToGlobal(Offset.zero, ancestor: root).dy;
      final at = reader.runtime.state.visibleLocation;
      final record = <String, Object?>{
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
      await gesture.up(timeStamp: tickTime(tick + 1));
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
      await gesture.up(timeStamp: tickTime(tick + 1));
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
        'environment': stressEnvironment,
        'frames': index,
        'dark': dark,
        'ideal': ideal,
        // 改前改後只在這些重播條件相同時互相比較。
        'conditions': {
          'cost': const int.fromEnvironment('READER_FIXED_LAYOUT_COST'),
          'long': longParagraphs,
          'step': fastStep,
          'fast': fastCount,
        },
        'scale': scale,
        'width': tester.view.physicalSize.width.ceil(),
        'height': tester.view.physicalSize.height.ceil(),
        'settled': stopped && !position.isScrollingNotifier.value,
        'visible': [visible.chapterIndex, visible.charOffset],
        'saved': [saved?.chapter, saved?.pos],
      }),
    );
  }, timeout: const Timeout(Duration(minutes: 10)));

  // 重開後的絕對落點可能不同，只比共同段落的高度與相對位置。
  testWidgets('理想輪抽樣與全新開書一致', skip: !ideal, (tester) async {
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
    final manifest = File('${directory.path}/complete.json');
    final meta =
        jsonDecode(manifest.readAsStringSync()) as Map<String, dynamic>;
    meta['fresh'] = picked.take(8).toList();
    manifest.writeAsStringSync(jsonEncode(meta));
    for (final index in picked.take(8)) {
      final location = records[index]['location'] as List<dynamic>;
      await tester.pumpWidget(const SizedBox.shrink());
      savedReaderProgress = null;
      final fresh = ReaderInteractionHarness(scale: scale, dark: dark);
      await fresh.pumpReader(
        tester,
        customRuntime: stressBook(
          start: _start,
          at: ReaderLocation(
            chapterIndex: location[0] as int,
            charOffset: location[1] as int,
            visualOffsetPx: (location[2] as num).toDouble(),
          ),
        ),
      );
      await fresh.settle(tester);
      await tester.pumpAndSettle();
      File('${directory.path}/fresh-$index.json')
          .writeAsStringSync(jsonEncode(visibleBlocks(tester, scale)));
    }
  }, timeout: const Timeout(Duration(minutes: 5)));

  // 切回原主題與原倍率後，畫面上每段的實體像素位置要和切換前、也和同條件
  // 全新開書一致。書首、書尾都要量：邊界靠齊時位移被截斷就切不回原處。
  for (final end in [false, true]) {
    testWidgets('同一頁切換主題與螢幕解析度後，書${end ? '尾' : '首'}段落回到原位', skip: ideal, (
      tester,
    ) async {
      Future<List<List<num>>> settled(ReaderInteractionHarness page) async {
        await page.settle(tester);
        if (end) {
          final p = page.scrollPosition(tester);
          p.jumpTo(p.maxScrollExtent);
          await tester.pumpAndSettle();
          final again = page.scrollPosition(tester);
          expect(again.pixels, again.maxScrollExtent);
        }
        return visibleBlocks(tester, tester.view.devicePixelRatio);
      }

      final short = makeReaderRuntime(chapterCount: 1, paragraphs: 12);
      final page = ReaderInteractionHarness(scale: scale, dark: dark);
      await page.pumpReader(tester, customRuntime: short);
      final original = await settled(page);
      expect(original, isNotEmpty);
      Future<List<List<num>>> show(bool night, double ratio) async {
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
        return visibleBlocks(tester, ratio);
      }

      final opposite = await show(!dark, scale);
      expectSameBlocks(opposite, original, '只切主題，段落位置不應改變');
      final other = scale == 3 ? 2.625 : 3.0;
      final denser = await show(!dark, other);
      expectSameBlocks(await show(!dark, scale), original, '切倍率再切回後段落偏移');
      expectSameBlocks(await show(dark, scale), original, '切回原主題後段落偏移');

      // 和同一解析度、同一主題下重新開啟的正文比，避免只驗到畫面尺寸有變。
      for (final (ratio, changed) in [(scale, opposite), (other, denser)]) {
        await tester.pumpWidget(const SizedBox.shrink());
        final fresh = ReaderInteractionHarness(scale: ratio, dark: !dark);
        await fresh.pumpReader(
          tester,
          customRuntime: makeReaderRuntime(chapterCount: 1, paragraphs: 12),
        );
        expectSameBlocks(
          await settled(fresh),
          changed,
          '切換後與新開啟的正文應一致，倍率 $ratio',
        );
      }
    });
  }
}

/// 畫面上同一組段落，且每段上下緣的實體像素位置相差不到 0.01。失敗時列出各段位移。
void expectSameBlocks(
  List<List<num>> actual,
  List<List<num>> expected,
  String reason,
) {
  List<(num, num)> keys(List<List<num>> blocks) => [
    for (final b in blocks) (b[0], b[1]),
  ];
  expect(keys(actual), keys(expected), reason: '$reason：露出的段落不同');
  final shifts = [
    for (var i = 0; i < actual.length; i++)
      (actual[i][2] - expected[i][2], actual[i][3] - expected[i][3]),
  ];
  expect(
    shifts.every((s) => s.$1.abs() <= .01 && s.$2.abs() <= .01),
    isTrue,
    reason:
        '$reason：各段上下緣位移 ${[for (final (a, b) in shifts) '(${a.toStringAsFixed(3)}, ${b.toStringAsFixed(3)})']} 實體像素',
  );
}

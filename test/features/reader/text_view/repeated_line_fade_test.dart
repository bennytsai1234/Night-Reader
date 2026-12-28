import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/features/tts/reader_tts_highlight.dart';
import 'package:night_reader/features/reader/text_view/view/reader_scroll_controller.dart';
import 'package:night_reader/features/reader/text_view/view/reader_scroll_view.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';

import '../../../support/picture_bytes.dart';
import '../../../support/reader_interaction.dart';

Future<Uint8List> _pixels(WidgetTester tester) async {
  final view = tester.renderObject<RenderReaderPixelAlignment>(
    find.byType(ReaderPixelAlignment),
  );
  final layer = view.debugLayer! as OffsetLayer;
  final bytes = await tester.runAsync(
    () async => imageBytesAndDispose(
      await layer.toImage(view.paintBounds),
      format: ui.ImageByteFormat.rawRgba,
    ),
  );
  return bytes!;
}

void main() {
  final reader = ReaderInteractionHarness();
  const frame = Duration(milliseconds: 10);
  Future<void> land(WidgetTester tester) async {
    final position = reader.scrollPosition(tester) as ReaderScrollPosition;
    var started = false;
    for (var i = 0; i < 150; i++) {
      await tester.pump(frame);
      started |= position.isPageTurning;
      if (started && !position.isPageTurning) return;
    }
    fail('翻頁沒有停下');
  }

  testWidgets('往後和往前翻只淡完整重複行，逐幀回到靜止時的原色，不重排或移動正文', (tester) async {
    await reader.pumpReader(
      tester,
      pageTurnOverlap: 3,
      fadeRepeatedLines: true,
    );
    await reader.settle(tester);
    final position = reader.scrollPosition(tester);
    final generation = reader.runtime.state.layoutGeneration;
    final start = position.pixels;
    for (final forward in [true, false]) {
      final before = position.pixels;
      final turn = forward
          ? reader.viewport.moveToNextPage!()
          : reader.viewport.moveToPrevPage!();
      await land(tester);
      expect(await turn, isTrue);
      final at = position.pixels;
      final distance = (at - before).abs();
      final width = readerTestSize.width.toInt();
      final height = readerTestSize.height.toInt();
      final images = [await _pixels(tester)];
      for (
        var elapsed = Duration.zero;
        elapsed < AppMotion.pressDown + AppMotion.fade;
        elapsed += frame
      ) {
        await tester.pump(frame);
        images.add(await _pixels(tester));
        expect(position.pixels, at);
        expect(reader.runtime.state.layoutGeneration, generation);
      }
      await tester.pump(const Duration(seconds: 1));
      final still = await _pixels(tester);
      expect(listEquals(images.last, still), isTrue, reason: '最後一幀與靜止時逐像素相同');
      // 測試字型的每行都是實心字塊。從靜止畫面的筆畫找行，跨出交集的半行保持原色。
      // 正文圖層在背景之上，沒有筆畫的地方全透明。
      final ink = [
        for (var y = 0; y < height; y++)
          still.getRange(y * width * 4, (y + 1) * width * 4).any((p) => p != 0),
      ];
      final whole = <int>{};
      for (var y = 0; y < height;) {
        if (!ink[y]) {
          y++;
          continue;
        }
        final top = y;
        while (y < height && ink[y]) {
          y++;
        }
        if (top > 0 &&
            y < height &&
            (forward ? y <= height - distance : top >= distance)) {
          whole.addAll([for (var j = top; j < y; j++) j]);
        }
      }
      expect(whole, isNotEmpty);
      final faded = <int>[];
      for (final (index, pixels) in images.indexed) {
        var difference = 0;
        for (var i = 0; i < pixels.length; i++) {
          if (pixels[i] == still[i]) continue;
          if (!whole.contains(i ~/ (4 * width))) {
            fail('第 $index 幀，第 ${i ~/ (4 * width)} 排不該變色');
          }
          difference += still[i] - pixels[i];
        }
        faded.add(difference);
      }
      // 從原色暗下來再回去：停下那一格沒跳色，中途只有一個最暗的地方，
      // 相鄰兩格的差距不超過最暗時的四分之一。
      final darkest = faded.reduce(math.max);
      final turning = faded.indexOf(darkest);
      expect(faded.first, 0);
      expect(darkest, greaterThan(0));
      for (var i = 1; i < faded.length; i++) {
        final step = faded[i] - faded[i - 1];
        expect(i <= turning ? step : -step, greaterThanOrEqualTo(0));
        expect(step.abs(), lessThanOrEqualTo(darkest / 4));
      }
    }
    expect(position.pixels, closeTo(start, 0.01));
  });

  testWidgets('翻完立刻捲動，正文跟著捲、不再淡化', (tester) async {
    await reader.pumpReader(
      tester,
      pageTurnOverlap: 3,
      fadeRepeatedLines: true,
    );
    await reader.settle(tester);
    final first = reader.viewport.moveToNextPage!();
    await land(tester);
    expect(await first, isTrue);
    await tester.pump(frame);
    await tester.pump(AppMotion.pressDown);
    final position = reader.scrollPosition(tester);
    final before = position.pixels;
    final moved = reader.viewport.continuousScrollBy!(12);
    await tester.pump(frame);
    expect(await moved, isTrue);
    expect(position.pixels, closeTo(before + 12, 0.01));
    final scrolled = await _pixels(tester);
    await tester.pump(const Duration(seconds: 1));
    expect(listEquals(scrolled, await _pixels(tester)), isTrue);
  });

  for (final scenario in ['連點', '書尾不足一屏', '系統關閉動畫', '朗讀高亮', '保留零行']) {
    testWidgets('$scenario 時不淡化', (tester) async {
      if (scenario == '系統關閉動畫') {
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(disableAnimations: true);
        addTearDown(
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
        );
      }
      await reader.pumpReader(
        tester,
        pageTurnOverlap: scenario == '保留零行' ? 0 : 3,
        fadeRepeatedLines: true,
        customRuntime: makeReaderRuntime(chapterCount: 1, paragraphs: 30),
        ttsHighlight: scenario == '朗讀高亮'
            ? const ReaderTtsHighlight(
                chapterIndex: 0,
                sentenceStart: 280,
                sentenceEnd: 295,
              )
            : null,
      );
      await reader.settle(tester);
      final position = reader.scrollPosition(tester);
      if (scenario == '書尾不足一屏') {
        position.jumpTo(position.maxScrollExtent - 100);
        await reader.settle(tester);
      }
      final before = position.pixels;
      final first = reader.viewport.moveToNextPage!();
      if (scenario == '連點') {
        await tester.pump(frame);
        await tester.pump(const Duration(milliseconds: 100));
        unawaited(reader.viewport.moveToNextPage!());
      }
      await land(tester);
      expect(await first, isTrue);
      if (scenario == '書尾不足一屏') {
        expect(position.pixels - before, closeTo(100, 0.01));
      }
      // 會淡的話，這時最暗。
      await tester.pump(frame);
      await tester.pump(AppMotion.pressDown);
      final landed = await _pixels(tester);
      await tester.pump(const Duration(seconds: 1));
      expect(listEquals(landed, await _pixels(tester)), isTrue);
    });
  }
}

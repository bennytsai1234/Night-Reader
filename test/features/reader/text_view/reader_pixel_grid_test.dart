import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/layout/reader_layout_spec.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';
import 'package:night_reader/features/reader/text_view/anchor/anchor_manager.dart';
import 'package:night_reader/features/reader/session/reader_runtime.dart';
import 'package:night_reader/features/reader/text_view/core/text_view_types.dart';
import 'package:night_reader/features/reader/text_view/overlay/reader_text_selection_layer.dart';
import 'package:night_reader/features/reader/text_view/reader_text_view.dart';
import 'package:night_reader/features/reader/text_view/text/text_preprocessor.dart';
import 'package:night_reader/features/reader/text_view/view/cached_block_widget.dart';
import 'package:night_reader/features/reader/viewport/reader_viewport_controller.dart';

import '../../../support/reader_interaction.dart';

/// 手機常見的非整數像素倍率：段落高度乘上去幾乎都不是整數。
const double _ratio = 2.625;
const Duration _step = Duration(microseconds: 8333);

ReaderRuntime _runtime([
  ReaderLocation initialLocation = const ReaderLocation(
    chapterIndex: 0,
    charOffset: 0,
  ),
]) => makeReaderRuntime(paragraphs: 120, initialLocation: initialLocation);

/// 畫面上每個段落的上緣（實體像素，含整頁對齊）。
Map<BlockKey, double> _physicalTops() {
  final tops = <BlockKey, double>{};
  for (final element in find.byType(CachedBlockWidget).evaluate()) {
    final widget = element.widget as CachedBlockWidget;
    final box = element.renderObject! as RenderBox;
    final top = box.localToGlobal(Offset.zero).dy;
    if (top >= readerTestSize.height || top + box.size.height <= 0) continue;
    tops[widget.blockKey] = top * _ratio;
  }
  expect(tops, isNotEmpty);
  return tops;
}

/// 畫面上每個段落的上緣（邏輯像素）。
Map<BlockKey, double> _logicalTops() => {
  for (final entry in _physicalTops().entries) entry.key: entry.value / _ratio,
};

/// 畫面上每個段落的上緣（邏輯像素），不換算倍率。
Map<BlockKey, double> _screenTops() => {
  for (final element in find.byType(CachedBlockWidget).evaluate())
    if (element.renderObject case final RenderBox box
        when box.localToGlobal(Offset.zero).dy < readerTestSize.height &&
            box.localToGlobal(Offset.zero).dy + box.size.height > 0)
      (element.widget as CachedBlockWidget).blockKey: box
          .localToGlobal(Offset.zero)
          .dy,
};

/// 測試書版面照 [size] 這麼大的正文區排。
ReaderLayoutSpec _specFor(Size size) => ReaderLayoutSpec.fromViewport(
  viewportSize: size,
  style: ReaderLayoutStyle(
    fontSize: readerTestStyle.fontSize,
    lineHeight: readerTestStyle.lineHeight,
    letterSpacing: readerTestStyle.letterSpacing,
    paragraphSpacing: readerTestStyle.paragraphSpacing,
    paddingTop: readerTestStyle.paddingTop,
    paddingBottom: readerTestStyle.paddingBottom,
    paddingLeft: readerTestStyle.paddingLeft,
    paddingRight: readerTestStyle.paddingRight,
    textIndent: readerTestStyle.textIndent,
  ),
);

/// 在 [ratio] 倍、[size] 大的畫面開書，版面照這個大小排（同
/// [ReaderInteractionHarness.pumpReader]，只是畫面不是預設大小）。
Future<void> _openAt(
  WidgetTester tester,
  ReaderRuntime runtime, {
  required double ratio,
  required Size size,
}) async {
  tester.view.devicePixelRatio = ratio;
  tester.view.physicalSize = size * ratio;
  addTearDown(tester.view.reset);
  addTearDown(() => disposeReaderRuntime(runtime));
  await runtime.applyPresentation(spec: _specFor(size));
  await tester.pumpWidget(
    MaterialApp(
      home: ReaderRuntimeOwner(
        runtime: runtime,
        child: ReaderTextView(
          runtime: runtime,
          backgroundColor: Colors.white,
          textColor: Colors.black,
          style: readerTestStyle,
          viewportController: ReaderViewportController(),
          enableDiskCache: false,
          preprocessor: const TextPreprocessor(useIsolate: false),
        ),
      ),
    ),
  );
  unawaited(runtime.openBook());
  for (var frame = 0; frame < 2000 && !runtime.state.hasStableWorld; frame++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
  expect(runtime.state.hasStableWorld, isTrue);
  await pumpReaderUntilRevealing(tester);
}

/// 每兩個段落的距離都是整數個實體像素：取整只看捲動位置，所有字行落在
/// 同一組像素格上，不因文件從哪一段起算而換格。
void _expectOnOneGrid(Map<BlockKey, double> tops) {
  final first = tops.values.first;
  for (final entry in tops.entries) {
    final distance = entry.value - first;
    expect(
      (distance - distance.roundToDouble()).abs(),
      lessThan(1e-6),
      reason: '${entry.key} 和第一段差 $distance 實體像素',
    );
  }
}

/// 從書頭一屏一屏捲到第 1 章離章首超過開書預排範圍的地方。
Future<ReaderLocation> _scrollDeepIntoNextChapter(
  WidgetTester tester,
  ReaderInteractionHarness reader,
) async {
  final position = reader.scrollPosition(tester);
  for (var i = 0; i < 400; i++) {
    final location = reader.runtime.state.visibleLocation;
    if (location.chapterIndex == 1 && location.charOffset > 2600) {
      return location;
    }
    position.jumpTo(position.pixels + 257.3);
    await tester.pumpAndSettle(_step);
  }
  fail('捲不到第 1 章深處');
}

void main() {
  testWidgets('捲過章界時兩章所有段落落在同一組像素格上，每一步一起移動', (tester) async {
    final reader = ReaderInteractionHarness(scale: _ratio);
    await reader.pumpReader(tester, customRuntime: _runtime());
    await reader.settle(tester);
    final position = reader.scrollPosition(tester);
    while (reader.runtime.state.visibleLocation.chapterIndex == 0) {
      position.jumpTo(position.pixels + 311.7);
      await tester.pumpAndSettle(_step);
    }
    // 退回章界露在畫面中間，再一點一點捲過去。
    position.jumpTo(position.pixels - 400);
    await tester.pumpAndSettle(_step);
    var previous = _physicalTops();
    expect(previous.keys.map((key) => key.chapterIndex).toSet(), {0, 1});
    for (var i = 0; i < 120; i++) {
      position.jumpTo(position.pixels + 0.37);
      await tester.pump(_step);
      final current = _physicalTops();
      _expectOnOneGrid(current);
      final moved = <double>{
        for (final key in current.keys)
          if (previous.containsKey(key))
            ((current[key]! - previous[key]!) * 1024).roundToDouble() / 1024,
      };
      expect(moved, hasLength(1), reason: '第 $i 步各段位移 $moved');
      previous = current;
    }
  });

  testWidgets('在章中深處離開再開，每一段畫在原來的實體像素上', (tester) async {
    final reader = ReaderInteractionHarness(scale: _ratio);
    await reader.pumpReader(tester, customRuntime: _runtime());
    await reader.settle(tester);
    final location = await _scrollDeepIntoNextChapter(tester, reader);
    final before = _physicalTops();
    _expectOnOneGrid(before);

    for (var round = 0; round < 2; round++) {
      await tester.pumpWidget(const SizedBox.shrink());
      await reader.pumpReader(tester, customRuntime: _runtime(location));
      await reader.settle(tester);
      expect(
        reader.runtime.state.visibleLocation.charOffset,
        location.charOffset,
      );
      final after = _physicalTops();
      expect(after.keys, unorderedEquals(before.keys));
      for (final entry in before.entries) {
        expect(
          after[entry.key],
          closeTo(entry.value, 1e-6),
          reason: '第 ${round + 1} 次重開 ${entry.key}',
        );
      }
    }
  });

  for (final end in [false, true]) {
    testWidgets('換倍率再切回時仍停在書${end ? '尾' : '首'}', (tester) async {
      final reader = ReaderInteractionHarness(scale: _ratio);
      await reader.pumpReader(
        tester,
        customRuntime: makeReaderRuntime(chapterCount: 1, paragraphs: 12),
      );
      await reader.settle(tester);
      final position = reader.scrollPosition(tester);
      expect(position.maxScrollExtent, greaterThan(position.minScrollExtent));
      if (end) {
        position.jumpTo(position.maxScrollExtent);
        await tester.pumpAndSettle(_step);
      }
      final initial = _physicalTops();
      for (final ratio in [3.0, _ratio]) {
        tester.view.devicePixelRatio = ratio;
        tester.view.physicalSize = readerTestSize * ratio;
        await tester.pumpAndSettle(_step);
        final current = reader.scrollPosition(tester);
        expect(
          current.pixels,
          closeTo(
            end ? current.maxScrollExtent : current.minScrollExtent,
            1e-6,
          ),
        );
      }
      expect(_physicalTops(), initial);
    });
  }

  testWidgets('讀到深處時換螢幕像素倍率，畫面上的字不跟著移動', (tester) async {
    final reader = ReaderInteractionHarness(scale: _ratio);
    await reader.pumpReader(tester, customRuntime: _runtime());
    await reader.settle(tester);
    await _scrollDeepIntoNextChapter(tester, reader);
    final location = reader.runtime.captureVisibleLocation()!;
    // 錨線那一段的上緣（邏輯像素）。
    final anchorLine = AnchorManager.anchorOffsetInViewport(
      readerTestSize.height,
    );
    final tops = _logicalTops();
    final anchor = tops.entries
        .where((entry) => entry.value <= anchorLine)
        .reduce((a, b) => a.value >= b.value ? a : b);

    // 系統顯示大小變了：倍率換掉，邏輯尺寸不變，版面不重排。
    const ratio = 3.0;
    tester.view.devicePixelRatio = ratio;
    tester.view.physicalSize = readerTestSize * ratio;
    await tester.pumpAndSettle(_step);

    // 其他段照新的像素格各自補白，和錨線那段的距離會差幾分之一像素；
    // 錨線那段最多跟著整頁對齊差一個實體像素。
    expect(
      (_logicalTops()[anchor.key]! - anchor.value).abs(),
      lessThanOrEqualTo(1 / ratio + 1e-6),
      reason: '錨線上的 ${anchor.key}',
    );
    final now = reader.runtime.captureVisibleLocation()!;
    expect(now.chapterIndex, location.chapterIndex);
    expect(now.charOffset, location.charOffset);
  });

  testWidgets('改系統顯示大小（倍率和寬度一起變）後記的位置，重開回到同一個字、同一高度', (tester) async {
    final reader = ReaderInteractionHarness(scale: _ratio);
    await reader.pumpReader(tester, customRuntime: _runtime());
    await reader.settle(tester);
    await _scrollDeepIntoNextChapter(tester, reader);
    final reading = reader.runtime.captureVisibleLocation()!;

    // 倍率換掉，邏輯寬度跟著變，整頁照新寬度重排。高度維持原本的邏輯像素：
    // 錨線在畫面高度的固定比例，高度一變錨線就落在另一行，那是另一回事。
    // 倍率先到正文，版面照閱讀頁的排程等一幀才換（ReaderControllerHost）。
    const ratio = 3.0;
    final size = Size(
      readerTestSize.width * _ratio / ratio,
      readerTestSize.height,
    );
    tester.view.devicePixelRatio = ratio;
    tester.view.physicalSize = size * ratio;
    await tester.pump(_step);
    final relayout = reader.runtime.applyPresentation(spec: _specFor(size));
    await reader.settle(tester);
    await relayout;
    await reader.settle(tester);

    // 重新記位置：重排前錨線上的那個字，記到的還是那個字、那個高度。
    final saved = reader.runtime.captureVisibleLocation()!;
    expect(saved.chapterIndex, reading.chapterIndex);
    expect(saved.charOffset, reading.charOffset);
    expect(
      saved.visualOffsetPx,
      closeTo(reading.visualOffsetPx, 1 / ratio + 1e-6),
    );
    final before = _screenTops();

    await tester.pumpWidget(const SizedBox.shrink());
    final reopened = _runtime(saved);
    await _openAt(tester, reopened, ratio: ratio, size: size);
    await reader.settle(tester);
    expect(reopened.state.visibleLocation.chapterIndex, saved.chapterIndex);
    expect(reopened.state.visibleLocation.charOffset, saved.charOffset);
    expect(
      reopened.captureVisibleLocation()!.visualOffsetPx,
      closeTo(reading.visualOffsetPx, 1 / ratio + 1e-6),
    );
    final after = _screenTops();
    expect(after.keys, unorderedEquals(before.keys));
    for (final entry in before.entries) {
      expect(
        (after[entry.key]! - entry.value).abs(),
        lessThanOrEqualTo(1 / ratio + 1e-6),
        reason: '重開後 ${entry.key}',
      );
    }
  });

  testWidgets('重開後長按畫面上的字，選到的就是畫在那裡的那一行', (tester) async {
    final reader = ReaderInteractionHarness(scale: _ratio);
    await reader.pumpReader(tester, customRuntime: _runtime());
    await reader.settle(tester);
    final location = await _scrollDeepIntoNextChapter(tester, reader);
    await tester.pumpWidget(const SizedBox.shrink());
    await reader.pumpReader(
      tester,
      customRuntime: _runtime(location),
      textSelectionEnabled: true,
    );
    await reader.settle(tester);

    // 畫面中間那一段實際畫出來的一個字：段落排版的字框加上段落畫的位置。
    final middle = readerTestSize.height / 2;
    final element = find.byType(CachedBlockWidget).evaluate().firstWhere((e) {
      final box = e.renderObject! as RenderBox;
      final top = box.localToGlobal(Offset.zero).dy;
      return top <= middle && top + box.size.height > middle;
    });
    final widget = element.widget as CachedBlockWidget;
    final box = element.renderObject! as RenderBox;
    final entry = widget.paragraphCache.acquireEntry(
      widget.blockKey,
      widget.epoch,
    )!;
    final blockTop = box.localToGlobal(Offset.zero);
    final inParagraph = Offset(
      readerTestSize.width / 2 - blockTop.dx,
      middle - blockTop.dy + entry.localTop,
    );
    final at = entry.paragraph.getPositionForOffset(inParagraph).offset;
    final glyph = entry.paragraph
        .getBoxesForRange(at, at + 1)
        .single
        .toRect()
        .shift(blockTop - Offset(0, entry.localTop));
    expect(glyph.height, greaterThan(0));

    final layerFinder = find.byType(ReaderTextSelectionLayer);
    final layer = tester.widget<ReaderTextSelectionLayer>(layerFinder);
    final layerBox = tester.renderObject<RenderBox>(layerFinder);
    const held = Duration(milliseconds: 600);
    final press = await tester.startGesture(glyph.center);
    await tester.pump(held);
    await press.up(timeStamp: held);
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    final selected = layer.selection.selection;
    expect(selected, isNotNull);
    final paint = layer.paintFor(selected!, layerBox.size.height);
    final hit = paint.boxes
        .map(
          (line) => Rect.fromPoints(
            layerBox.localToGlobal(Offset(line.left, line.top)),
            layerBox.localToGlobal(Offset(line.right, line.bottom)),
          ),
        )
        .where((rect) => rect.contains(glyph.center))
        .toList();
    expect(hit, hasLength(1), reason: '反白蓋住長按的那個字');
    expect(hit.single.top * _ratio, closeTo(glyph.top * _ratio, 1e-6));
    expect(hit.single.bottom * _ratio, closeTo(glyph.bottom * _ratio, 1e-6));
  });
}

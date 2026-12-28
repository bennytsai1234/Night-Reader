// 朗讀高亮換句的動畫：相鄰的句子順著文字流過去，其他的淡入淡出。

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/features/tts/reader_tts_highlight.dart';
import 'package:night_reader/features/reader/text_view/core/text_view_types.dart';
import 'package:night_reader/features/reader/text_view/overlay/mark_shape.dart';
import 'package:night_reader/features/reader/text_view/overlay/tts_highlight_layer.dart';
import 'package:night_reader/features/reader/text_view/overlay/tts_highlight_overlay.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';

/// 每句十個字、每字 10 寬，句子排在同一行。
ReaderTtsHighlight sentence(int index, {int chapter = 0}) => ReaderTtsHighlight(
  chapterIndex: chapter,
  sentenceStart: index * 10,
  sentenceEnd: index * 10 + 10,
);

List<List<LineBox>> linesOf(List<ReaderTtsHighlight> sentences) => [
  for (final s in sentences)
    [
      LineBox(
        left: s.sentenceStart * 10,
        top: 100,
        right: s.sentenceEnd * 10,
        bottom: 122,
      ),
    ],
];

void main() {
  final scroll = ValueNotifier(0);
  const color = Color(0x80808080);

  Future<void> show(
    WidgetTester tester,
    ReaderTtsHighlight? highlight, {
    bool still = false,
  }) => tester.pumpWidget(
    MediaQuery(
      data: MediaQueryData(disableAnimations: still),
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: TtsHighlightLayer(
          highlight: highlight,
          linesOf: linesOf,
          scroll: scroll,
          color: color,
        ),
      ),
    ),
  );

  List<TtsHighlightOverlay> overlays(WidgetTester tester) => tester
      .widgetList<TtsHighlightOverlay>(find.byType(TtsHighlightOverlay))
      .toList();

  Rect row(WidgetTester tester) => overlays(tester).single.rows.single;

  Rect settled(int index) =>
      MarkShape.rowsOf(linesOf([sentence(index)]).single).single;

  const step = Duration(milliseconds: 8);

  testWidgets('念到下一句：前緣先走、後緣跟上，每一格都往前、不跳', (tester) async {
    await show(tester, sentence(0));
    expect(row(tester), settled(0));
    await show(tester, sentence(1));
    var previous = row(tester);
    expect(previous, settled(0), reason: '第一格還在舊句');
    var stretched = false;
    for (var t = Duration.zero; t < AppMotion.sentenceFlow; t += step) {
      await tester.pump(step);
      final now = row(tester);
      expect(now.right, greaterThanOrEqualTo(previous.right));
      expect(now.left, greaterThanOrEqualTo(previous.left));
      expect(now.right - previous.right, lessThan(15));
      expect(now.left - previous.left, lessThan(15));
      stretched |= now.width > settled(0).width * 1.3;
      previous = now;
    }
    expect(stretched, isTrue, reason: '途中兩句連在一起');
    await tester.pumpAndSettle();
    expect(row(tester), settled(1));
  });

  testWidgets('上一句反過來流', (tester) async {
    await show(tester, sentence(3));
    await show(tester, sentence(2));
    var previous = row(tester);
    for (var t = Duration.zero; t < AppMotion.sentenceFlow; t += step) {
      await tester.pump(step);
      final now = row(tester);
      expect(now.left, lessThanOrEqualTo(previous.left));
      expect(now.right, lessThanOrEqualTo(previous.right));
      previous = now;
    }
    await tester.pumpAndSettle();
    expect(row(tester), settled(2));
  });

  testWidgets('流到一半又換句，從當下的位置接著走', (tester) async {
    await show(tester, sentence(0));
    await show(tester, sentence(1));
    await tester.pump(AppMotion.sentenceFlow * 0.5);
    for (final next in [2, 1]) {
      final before = row(tester);
      await show(tester, sentence(next));
      expect(row(tester).left, closeTo(before.left, 0.01));
      expect(row(tester).right, closeTo(before.right, 0.01));
      await tester.pump(AppMotion.sentenceFlow * 0.5);
    }
    await tester.pumpAndSettle();
    expect(row(tester), settled(1));
  });

  testWidgets('跳到別處與換章：舊的淡出、新的淡入', (tester) async {
    await show(tester, sentence(0));
    for (final next in [sentence(5), sentence(6, chapter: 1)]) {
      await show(tester, next);
      await tester.pump(AppMotion.fade ~/ 2);
      final both = overlays(tester);
      expect(both, hasLength(2));
      expect(sameLineBoxes(both.last.sentence, linesOf([next]).single), isTrue);
      expect(both.first.color.a + both.last.color.a, closeTo(color.a, 0.01));
      await tester.pumpAndSettle();
      expect(overlays(tester).single.color, color);
    }
  });

  testWidgets('動畫到一半跳到別處，從當下的樣子淡出，不先跳回整句', (tester) async {
    await show(tester, sentence(0));
    await show(tester, sentence(1));
    await tester.pump(AppMotion.sentenceFlow * 0.5);
    final flowing = row(tester);
    expect(flowing.width, greaterThan(settled(0).width * 1.3));

    await show(tester, sentence(5));
    expect(overlays(tester).first.rows.single, flowing);
    expect(overlays(tester).first.color, color);
    expect(overlays(tester).last.color.a, 0);

    // 淡到一半又跳走、再念到下一句：深淺都接著走。
    for (final next in [sentence(9), sentence(10), null]) {
      await tester.pump(AppMotion.fade ~/ 2);
      final before = [
        for (final shape in overlays(tester))
          (shape.rows.single, shape.color.a),
      ];
      await show(tester, next);
      final after = [
        for (final shape in overlays(tester))
          (shape.rows.single, shape.color.a),
      ];
      for (final (index, (rect, alpha)) in before.indexed) {
        expect(after[index].$1.left, closeTo(rect.left, 0.01));
        expect(after[index].$1.right, closeTo(rect.right, 0.01));
        expect(after[index].$2, closeTo(alpha, 0.001));
      }
    }
    await tester.pumpAndSettle();
    expect(overlays(tester), isEmpty);
  });

  testWidgets('開始朗讀淡入、結束淡出，淡完不留東西', (tester) async {
    await show(tester, null);
    expect(overlays(tester), isEmpty);
    await show(tester, sentence(0));
    expect(overlays(tester).single.color.a, 0);
    await tester.pumpAndSettle();
    expect(overlays(tester).single.color, color);
    await show(tester, null);
    await tester.pump(AppMotion.fade ~/ 2);
    expect(overlays(tester).single.color.a, inExclusiveRange(0, color.a));
    await tester.pumpAndSettle();
    expect(overlays(tester), isEmpty);
  });

  testWidgets('系統關閉動畫時直接換', (tester) async {
    await show(tester, sentence(0), still: true);
    await show(tester, sentence(1), still: true);
    expect(row(tester), settled(1));
    expect(tester.hasRunningAnimations, isFalse);
  });
}

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/features/settings/evening_text.dart';
import 'package:night_reader/features/reader/features/tts/reader_tts_highlight.dart';
import 'package:night_reader/features/reader/text_view/reader_text_colors.dart';
import 'package:night_reader/shared/theme/app_layers.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/widgets/app_scroll_behavior.dart';

void main() {
  final dark = AppStyle.plain.dark;
  final start = DateTime.utc(2026, 12, 31, 20);
  final midnight = NightTextStyle.midnight.text;

  test('整晚跨年，每五分鐘一階，經牛皮和燭光到深夜，早上六點交回原配色', () {
    Color? at(int minutes) =>
        EveningText.colorAt(start.add(Duration(minutes: minutes)), dark);
    expect(at(-1), isNull);
    expect(at(0), dark.readerText);
    expect(at(4), at(0));
    expect(at(5), isNot(at(0)));
    expect(at(110), AppStyle.kraft.dark.readerText);
    expect(at(220), NightTextStyle.candle.text);
    expect(at(329), isNot(midnight));
    expect(at(330), const Color(0xffb0925a));
    expect(at(599), midnight);
    expect(at(600), isNull);
    expect(EveningText.colorAt(start, AppStyle.plain.light), isNull);
  });

  test('各種深色紙每階最多差三個色階，正文對紙不低於深夜對純黑', () {
    final floor = AppLayers.contrastRatio(midnight, Colors.black);
    for (final style in ReaderTextStyle.choicesFor(Brightness.dark)) {
      for (final black in [true, false]) {
        final palette = style.paletteFor(
          Brightness.dark,
          AppAccent.theme,
          pureBlack: black,
        );
        // 第一階就是讀者自己的字色，八點那一刻不跳色。
        var last = palette.readerText;
        for (var i = 0; i <= 330; i += 5) {
          final now = start.add(Duration(minutes: i));
          final color = EveningText.colorAt(now, palette)!;
          final reason = '${style.label} 純黑 $black $now';
          expect(
            AppLayers.contrastRatio(color, palette.readerBackground),
            greaterThanOrEqualTo(floor),
            reason: reason,
          );
          for (final shift in [0, 8, 16]) {
            int channel(Color c) => (c.toARGB32() >> shift) & 255;
            expect(
              (channel(color) - channel(last)).abs(),
              lessThanOrEqualTo(3),
              reason: reason,
            );
          }
          last = color;
        }
        if (black) expect(last, midnight);
      }
    }
  });

  testWidgets('時間往回調或換到另一時區，照當地鐘面重算，不追補中間各階', (tester) async {
    var now = start;
    var builds = 0;
    late Color shown;
    Future<void> show({bool enabled = true, StylePalette? palette}) =>
        tester.pumpWidget(
          ReaderTextColors(
            palette: palette ?? dark,
            enabled: enabled,
            manualNight: null,
            playing: false,
            sentence: null,
            now: () => now,
            builder: (color) {
              builds++;
              shown = color;
              return const SizedBox();
            },
          ),
        );
    await show();
    now = start.add(const Duration(minutes: 1));
    await tester.pump(const Duration(minutes: 1));
    expect(builds, 1);
    now = start.add(const Duration(hours: 4));
    await tester.pump(const Duration(minutes: 1));
    expect(shown, EveningText.colorAt(now, dark));
    expect(builds, 2);
    now = start.subtract(const Duration(minutes: 30));
    await tester.pump(const Duration(minutes: 1));
    expect(shown, dark.readerText);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    now = DateTime.utc(2027, 1, 1, 2);
    await tester.pump(const Duration(hours: 1));
    expect(builds, 3);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(shown, midnight);
    await show(enabled: false);
    expect(shown, dark.readerText);
    await show();
    expect(shown, midnight);
    await show(palette: AppStyle.kraft.light);
    expect(shown, AppStyle.kraft.light.readerText);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('按住、甩出、程式翻頁都等停穩才套最近的顏色，朗讀只在換句或停止時換', (tester) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    // 讓拖動到一半時剛好跨過整分。放手前仍有位移才能甩出慣性。
    var now = start.add(
      const Duration(minutes: 4, seconds: 59, milliseconds: 925),
    );
    late Color shown;
    Future<void> show([int? sentence]) => tester.pumpWidget(
      MaterialApp(
        scrollBehavior: const AppScrollBehavior(),
        home: ReaderTextColors(
          palette: dark,
          enabled: true,
          manualNight: null,
          playing: sentence != null,
          sentence: sentence == null
              ? null
              : ReaderTtsHighlight(
                  chapterIndex: 0,
                  sentenceStart: sentence,
                  sentenceEnd: sentence + 15,
                ),
          now: () => now,
          builder: (color) {
            shown = color;
            return ListView(
              controller: scroll,
              children: const [SizedBox(height: 9000)],
            );
          },
        ),
      ),
    );
    await show();
    final gesture = await tester.startGesture(const Offset(220, 500));
    for (var frame = 1; frame <= 10; frame++) {
      await gesture.moveBy(
        const Offset(0, -15),
        timeStamp: Duration(milliseconds: frame * 10),
      );
      if (frame == 8) {
        now = start.add(
          const Duration(minutes: 9, seconds: 59, milliseconds: 925),
        );
      }
      await tester.pump(const Duration(milliseconds: 10));
      expect(shown, dark.readerText);
    }
    await gesture.up(timeStamp: const Duration(milliseconds: 105));
    await tester.pump();
    expect(scroll.position.isScrollingNotifier.value, isTrue);
    now = start.add(
      const Duration(minutes: 10, seconds: 59, milliseconds: 950),
    );
    await tester.pump(const Duration(milliseconds: 80));
    expect(scroll.position.isScrollingNotifier.value, isTrue);
    expect(shown, dark.readerText);
    await tester.pumpAndSettle();
    expect(shown, EveningText.colorAt(now, dark));
    final previous = shown;
    unawaited(
      scroll.animateTo(
        2600,
        duration: const Duration(milliseconds: 600),
        curve: Curves.linear,
      ),
    );
    now = start.add(const Duration(minutes: 110));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(shown, previous);
    await tester.pumpAndSettle();
    expect(shown, AppStyle.kraft.dark.readerText);
    await show(0);
    now = start.add(const Duration(minutes: 220));
    await tester.pump(const Duration(minutes: 1));
    expect(shown, AppStyle.kraft.dark.readerText);
    await show(15);
    expect(shown, NightTextStyle.candle.text);
    now = start.add(const Duration(minutes: 330));
    await tester.pump(const Duration(minutes: 1));
    expect(shown, NightTextStyle.candle.text);
    await show();
    expect(shown, midnight);
    await tester.pumpWidget(const SizedBox());
  });
}

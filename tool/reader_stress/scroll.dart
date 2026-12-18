import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show OffsetLayer;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/chapter/reader_chapter_repository.dart';
import 'package:night_reader/core/models/reading/highlight.dart';
import 'package:night_reader/features/reader/text_view/overlay/highlight_marks.dart';
import 'package:night_reader/features/reader/features/auto_page/reader_auto_page_controller.dart';
import 'package:night_reader/features/reader/features/tts/reader_tts_highlight.dart';
import 'package:night_reader/features/reader/text_view/overlay/loading_veil.dart';
import 'package:night_reader/features/reader/text_view/overlay/tts_highlight_overlay.dart';
import 'package:night_reader/features/reader/text_view/view/cached_block_widget.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';

import '../../test/support/reader_interaction.dart';
import '../../test/support/screenshot.dart' show loadScreenshotFonts;
import 'sampling.dart';

void main() {
  const mode = String.fromEnvironment('READER_STRESS');
  const output = String.fromEnvironment(
    'STRESS_OUTPUT',
    defaultValue: '.local/reader-stress',
  );
  final reader = ReaderInteractionHarness(
    scale: mode == 'pixels' ? stressScale : 1,
    dark: mode == 'pixels' && const bool.fromEnvironment('DARK'),
  );
  final pumpReader = reader.pumpReader;
  final scrollPosition = reader.scrollPosition;
  final settle = reader.settle;
  setUpAll(() => Directory(output).createSync(recursive: true));
  switch (mode) {
    case 'fixed':
      const step = Duration(microseconds: 8333);
      const reps = int.fromEnvironment('RUNS', defaultValue: 100);
      Future<void> drain(WidgetTester t, [int limit = 180]) async {
        for (var k = 0; k < limit; k++) {
          await t.pump(const Duration(milliseconds: 16));
          if (k >= 3 &&
              !t.binding.hasScheduledFrame &&
              reader.runtime.pendingLocation == null &&
              find.byType(LoadingVeil).evaluate().isEmpty) {
            return;
          }
        }
        fail('等不到開書、跳章或捲動完成');
      }
      final list = find.byType(CustomScrollView);
      for (int round = 0; round < reps; round++) {
        final seed =
            round + const int.fromEnvironment('SEED', defaultValue: 45017);
        testWidgets('A 跨章急甩後反向 $seed', (t) async {
          final r = math.Random(seed);
          await pumpReader(
            t,
            customRuntime: makeReaderRuntime(
              paragraphs: 18 + r.nextInt(9),
              chapterCount: 18,
              initialLocation: const ReaderLocation(
                chapterIndex: 6,
                charOffset: 0,
              ),
            ),
          );
          await drain(t);
          final p = scrollPosition(t);
          final start = p.pixels;
          await t.fling(
            list,
            Offset(0, p.viewportDimension * 7 / 12),
            3500 + r.nextDouble() * 4200,
          );
          var blanks = 0;
          void scan() {
            var visible = 0;
            for (final e in find.byType(CachedBlockWidget).evaluate()) {
              final box = e.renderObject as RenderBox;
              final top = box.localToGlobal(Offset.zero).dy;
              if (top + box.size.height <= 0 || top >= screen(t).height) {
                continue;
              }
              final w = e.widget as CachedBlockWidget;
              visible++;
              if (!w.paragraphCache.contains(w.blockKey, w.epoch)) blanks++;
            }
            if (visible == 0) blanks++;
          }

          final n = 4 + r.nextInt(25);
          for (var k = 0; k < n; k++) {
            await t.pump(step);
            scan();
          }
          final low = p.pixels;
          final seen = reader.runtime.state.visibleLocation.chapterIndex;
          await t.fling(
            list,
            Offset(0, -p.viewportDimension * 41 / 60),
            4200 + r.nextDouble() * 3600,
          );
          for (var k = 0; k < 38; k++) {
            await t.pump(step);
            scan();
          }
          await drain(t);
          final loc = reader.runtime.state.visibleLocation;
          final ok =
              low < start &&
              seen < 6 &&
              p.pixels > low &&
              !p.isScrollingNotifier.value &&
              savedReaderProgress ==
                  (chapter: loc.chapterIndex, pos: loc.charOffset) &&
              blanks == 0;
          debugPrintSynchronously(
            'OBS A $seed $ok before=$start low=$low end=${p.pixels} seen=$seen chapter=${loc.chapterIndex} blanks=$blanks',
          );
          expect(ok, isTrue);
        });
        testWidgets('B 自動捲動等下一章 $seed', (t) async {
          final gate = Completer<String?>();
          final r = math.Random(seed);
          await pumpReader(
            t,
            customRuntime: makeReaderRuntime(
              chapterCount: 2,
              paragraphs: 76 + r.nextInt(8),
              contentLoader: (i, c) =>
                  i == 1 ? gate.future : Future.value(c.content),
            ),
          );
          await drain(t);
          final p = scrollPosition(t);
          for (var k = 0; k < 20; k++) {
            final x = p.maxScrollExtent;
            p.jumpTo(x);
            await drain(t);
            if (x == p.maxScrollExtent) break;
          }
          expect(p.extentAfter, closeTo(0, .01), reason: '未到等待下一章的下緣');
          final before = p.pixels;
          ReaderFrameCallback? tick;
          final auto = ReaderAutoPageController(
            runtime: reader.runtime,
            viewportController: reader.viewport,
            viewportExtent: () => p.viewportDimension,
            autoPageSpeed: () => 0.1,
            frameSource: (cb) {
              tick = cb;
              return () {
                tick = null;
              };
            },
          );
          addTearDown(auto.dispose);
          auto.start();
          tick!(Duration.zero);
          tick!(step);
          await t.pump(step);
          final pause = round.isOdd;
          await t.pump(Duration(milliseconds: 50 + r.nextInt(700)));
          if (pause) auto.setPaused(true);
          gate.complete(readerTestChapter(1).content);
          await drain(t);
          final motion = p.pixels - before;
          if (!pause) {
            tick!(step * 2);
            await t.pump(step);
          }
          final resumed = p.pixels - before - motion;
          final speed = p.viewportDimension * .1;
          final resumedStep = speed * step.inMicroseconds / 1e6;
          final ok =
              auto.isRunning &&
              motion.abs() <= (pause ? 0.01 : speed * .08 + .01) &&
              (resumed - (pause ? 0 : resumedStep)).abs() <= 0.01 &&
              p.maxScrollExtent > before;
          debugPrintSynchronously(
            'OBS B $seed $ok paused=$pause delta=$motion resumed=$resumed available=${p.maxScrollExtent - before}',
          );
          auto.stop();
          await t.pump();
          expect(ok, isTrue);
        });
        testWidgets('C 連翻兩頁後跳章 $seed', (t) async {
          final r = math.Random(seed);
          await pumpReader(
            t,
            customRuntime: makeReaderRuntime(chapterCount: 10, paragraphs: 42),
          );
          await drain(t);
          final first = reader.viewport.moveToNextPage!();
          await t.pump(step);
          await t.pump(step);
          final second = reader.viewport.moveToNextPage!();
          await t.pump(Duration(milliseconds: 8 + r.nextInt(90)));
          final target = 3 + r.nextInt(6);
          final jump = reader.runtime.jumpToChapter(target);
          await drain(t);
          await jump;
          await drain(t);
          final a = await first;
          final b = await second;
          final loc = reader.runtime.state.visibleLocation;
          final ok =
              !a &&
              !b &&
              loc.chapterIndex == target &&
              reader.runtime.pendingLocation == null &&
              find.byType(LoadingVeil).evaluate().isEmpty;
          debugPrintSynchronously(
            'OBS C $seed $ok turns=$a/$b chapter=${loc.chapterIndex} target=$target',
          );
          expect(ok, isTrue);
        });
        testWidgets('D 下一章失敗後重試 $seed', (t) async {
          var available = false;
          var requests = 0;
          await pumpReader(
            t,
            customRuntime: makeReaderRuntime(
              chapterCount: 2,
              paragraphs: 20 + round % 9,
              contentLoader: (i, c) async {
                if (i == 1) {
                  requests++;
                  if (!available) {
                    throw const ReaderContentUnavailableException('暫時取不到');
                  }
                }
                return c.content;
              },
            ),
          );
          await drain(t);
          final p = scrollPosition(t);
          final before = requests;
          await t.drag(list, Offset(0, -p.extentAfter - p.viewportDimension));
          await drain(t);
          final edge = p.maxScrollExtent;
          expect(p.extentAfter, closeTo(0, .01), reason: '重試前未到正文下緣');
          final note = reader.runtime.takeUserNotice();
          available = true;
          await t.drag(list, Offset(0, -p.viewportDimension / 8));
          await drain(t);
          final after = p.maxScrollExtent;
          await t.drag(list, Offset(0, -p.viewportDimension * 1.5));
          await drain(t);
          final ok =
              after > edge &&
              requests == before + 2 &&
              note?.chapterIndex == 1 &&
              reader.runtime.state.visibleLocation.chapterIndex == 1;
          debugPrintSynchronously(
            'OBS D $seed $ok requests=$requests before=$before chapter=${reader.runtime.state.visibleLocation.chapterIndex} edge=$edge after=$after notice=$note',
          );
          expect(ok, isTrue);
        });
        testWidgets('E 捲動中核對標註和朗讀位置 $seed', (t) async {
          final r = math.Random(seed);
          final marks = ValueNotifier<List<ReaderHighlightMark>>([
            for (int id = 0; id < 1000; id++)
              (
                id: id,
                location: ReaderLocation(chapterIndex: id, charOffset: 10),
                length: 1500,
                unanchoredQuote: null,
                color: HighlightColor.amber,
                style: HighlightStyle.fill,
              ),
          ]);
          addTearDown(marks.dispose);
          await pumpReader(
            t,
            highlights: marks,
            ttsHighlight: const ReaderTtsHighlight(
              chapterIndex: 0,
              sentenceStart: 120,
              sentenceEnd: 150,
            ),
          );
          await drain(t);
          final p = scrollPosition(t);
          final first = t
              .widget<TtsHighlightOverlay>(find.byType(TtsHighlightOverlay))
              .sentence
              .first
              .top;
          var lost = 0;
          double maxError = 0;
          for (int k = 0; k < 20; k++) {
            final distance = k * 2 + r.nextDouble() * 1.5;
            p.jumpTo(distance);
            await t.pump(step);
            final now = t
                .widget<TtsHighlightOverlay>(find.byType(TtsHighlightOverlay))
                .sentence;
            if (now.isEmpty ||
                !t
                    .widgetList<HighlightMarksOverlay>(
                      find.byType(HighlightMarksOverlay),
                    )
                    .any((w) => w.items.any((item) => item.boxes.isNotEmpty))) {
              lost++;
              continue;
            }
            maxError = math.max(
              maxError,
              (now.first.top + distance - first).abs(),
            );
          }
          final ok = lost == 0 && maxError < 0.01;
          debugPrintSynchronously('OBS E $seed $ok lost=$lost error=$maxError');
          expect(ok, isTrue);
        });
      }
      return;
    case 'edge':
      for (final pending in [true, false]) {
        testWidgets('反向接手 pending=$pending', (t) async {
          final gate = Completer<String?>();
          await pumpReader(
            t,
            customRuntime: makeReaderRuntime(
              chapterCount: 2,
              paragraphs: 80,
              contentLoader: (i, c) =>
                  i == 1 ? gate.future : Future.value(c.content),
            ),
          );
          final pos = scrollPosition(t);
          for (int n = 0; n < 16; n++) {
            final edge = pos.maxScrollExtent;
            pos.jumpTo(edge);
            await settle(t);
            if (edge == pos.maxScrollExtent) break;
          }
          expect(pos.extentAfter, closeTo(0, .01), reason: '反向接手前未到下緣');
          final edge = pos.pixels;
          bool? abandoned, reverse;
          if (pending) {
            unawaited(
              reader.viewport.moveToNextPage!().then((v) => abandoned = v),
            );
            await t.pump(const Duration(milliseconds: 32));
          }
          await t.drag(
            find.byType(CustomScrollView),
            Offset(0, pos.viewportDimension * 11 / 30),
          );
          await settle(t);
          final held = pos.pixels;
          unawaited(reader.viewport.moveToPrevPage!().then((v) => reverse = v));
          for (int n = 0; n < 120; n++) {
            await t.pump(const Duration(microseconds: 8333));
          }
          final lag = pos.pixels - held;
          final early = reverse;
          gate.complete(readerTestChapter(1).content);
          await settle(t);
          debugPrintSynchronously(
            'REVERSE pending=$pending edge=$edge held=$held lag_1s=$lag reverse_1s=$early abandoned=$abandoned final=${pos.pixels - held} reverse=$reverse',
          );
          expect(held, lessThan(edge));
          expect(early, isTrue, reason: '上一頁已排好，使用者接手後不必等下一章');
          expect(lag, lessThan(0));
          expect(pos.pixels - held, closeTo(lag, 0.01));
          if (pending) expect(abandoned, isFalse);
        });
      }
      for (final count in [20, 40, 60, 80]) {
        testWidgets('相鄰章未到 paragraphs=$count', (t) async {
          final gate = Completer<String?>();
          await pumpReader(
            t,
            waitForOpen: false,
            customRuntime: makeReaderRuntime(
              chapterCount: 2,
              paragraphs: count,
              contentLoader: (i, c) =>
                  i == 1 ? gate.future : Future.value(c.content),
            ),
          );
          for (int i = 0; i < 360; i++) {
            await t.pump(const Duration(microseconds: 8333));
          }
          final ready =
              reader.runtime.state.hasStableWorld &&
              find.byType(LoadingVeil).evaluate().isEmpty;
          final before = reader.runtime.state.visibleLocation;
          gate.complete(readerTestChapter(1).content);
          await settle(t);
          debugPrintSynchronously(
            'OPEN count=$count ready3s=$ready final=${reader.runtime.state.hasStableWorld} extent=${scrollPosition(t).maxScrollExtent}',
          );
          expect(ready, isTrue, reason: '當頁已排好，背景預載不應蓋住正文');
          expect(reader.runtime.state.hasStableWorld, isTrue);
          expect(reader.runtime.state.visibleLocation, before);
        });
      }
      testWidgets('捲動時標註數量成本', (t) async {
        final marks = ValueNotifier<List<ReaderHighlightMark>>([]);
        addTearDown(marks.dispose);
        await pumpReader(
          t,
          customRuntime: makeReaderRuntime(
            chapterCount: 5001,
            paragraphs: 18,
            initialLocation: const ReaderLocation(
              chapterIndex: 1,
              charOffset: 0,
            ),
          ),
          highlights: marks,
        );
        await settle(t);
        final pos = scrollPosition(t);
        final model = List<ReaderHighlightMark>.generate(
          5000,
          (id) => (
            id: id,
            location: ReaderLocation(chapterIndex: id, charOffset: 10),
            length: 45,
            unanchoredQuote: null,
            color: HighlightColor.amber,
            style: HighlightStyle.fill,
          ),
        );
        for (final n in [10, 1000, 5000, 10, 5000, 1000, 10]) {
          marks.value = model.take(n).toList();
          final times = <int>[];
          for (int i = 0; i < 140; i++) {
            final sw = Stopwatch()..start();
            pos.jumpTo(80 + 0.91 * i);
            await t.pump(const Duration(microseconds: 8333));
            sw.stop();
            if (i >= 20) times.add(sw.elapsedMicroseconds);
          }
          times.sort();
          debugPrintSynchronously(
            'MARKS n=$n med=${times[60]} p95=${times[113]} peak=${times.last} visible=${t.widget<HighlightMarksOverlay>(find.byType(HighlightMarksOverlay)).items.length}',
          );
        }
      });
      return;
    case 'soak':
      testWidgets('長時間交錯操作，抽查可見段落和停穩時的進度', (t) async {
        const seed = int.fromEnvironment('SEED', defaultValue: 15122026);
        final r = math.Random(seed);
        final marks = ValueNotifier<List<ReaderHighlightMark>>([
          for (var i = 0; i < 128; i++)
            (
              id: i,
              location: ReaderLocation(chapterIndex: i, charOffset: 10),
              length: 160,
              unanchoredQuote: null,
              color: HighlightColor.amber,
              style: HighlightStyle.fill,
            ),
        ]);
        addTearDown(marks.dispose);
        await pumpReader(
          t,
          customRuntime: makeReaderRuntime(
            chapterCount: 128,
            paragraphs: 36,
            initialLocation: const ReaderLocation(
              chapterIndex: 64,
              charOffset: 230,
            ),
            contentLoader: (i, c) async {
              await Future<void>.delayed(
                Duration(milliseconds: (i * 37) % 139),
              );
              if (i % 7 == 1) return '第 $i 章\n${"文字的邊緣能否保持清晰？夜深人靜，翻書。" * 180}';
              if (i % 7 == 2) return '第 $i 章\n只有這一小段。';
              return c.content;
            },
          ),
          highlights: marks,
        );
        await settle(t);
        final view = find.byType(CustomScrollView);
        final begin = t.binding.clock.now();
        var frames = 0,
            actions = 0,
            miss = 0,
            gaps = 0,
            checks = 0,
            badSaves = 0,
            rests = 0,
            turns = 0,
            flings = 0,
            jumps = 0,
            auto = 0;
        var next = 30;
        int ms() => t.binding.clock.now().difference(begin).inMilliseconds;
        const logPath = '$output/soak-actions.tsv';
        final actionLog = File(logPath).openSync(mode: FileMode.write);
        addTearDown(actionLog.closeSync);
        const maxSeconds = int.fromEnvironment('DURATION', defaultValue: 1800);
        final chapters = <int>{};
        while (ms() < maxSeconds * 1000) {
          if (ms() >= next * 1000) {
            debugPrintSynchronously(
              'SOAK seed=$seed sec=${ms() / 1000} actions=$actions frames=$frames visibleChecks=$checks missing=$miss empty=$gaps saves=$rests wrong=$badSaves chapters=${chapters.length} rss=${ProcessInfo.currentRss}',
            );
            next += 30;
          }
          final mode = r.nextInt(10), count = 40 + r.nextInt(126);
          final loc = reader.runtime.state.visibleLocation;
          final sign = loc.chapterIndex < 4
              ? 1
              : loc.chapterIndex > 122
              ? -1
              : r.nextBool()
              ? 1
              : -1;
          final speed = 2100 + r.nextDouble() * 5750;
          final target = r.nextInt(124) + 2;
          actionLog.writeStringSync(
            '$actions\t${ms()}\t$mode\t$count\t$sign\t$speed\t$target\t${loc.chapterIndex}\t${loc.charOffset}\n',
          );
          if (mode == 0) {
            jumps++;
            unawaited(reader.runtime.jumpToChapter(target));
          } else if (mode <= 3 &&
              view.evaluate().isNotEmpty &&
              reader.runtime.pendingLocation == null &&
              find.byType(LoadingVeil).evaluate().isEmpty) {
            flings++;
            await t.fling(
              view,
              Offset(0, -screen(t).height * 17 / 30 * sign),
              speed,
            );
          } else if (mode <= 5) {
            turns++;
            unawaited(
              sign > 0
                  ? reader.viewport.moveToNextPage!()
                  : reader.viewport.moveToPrevPage!(),
            );
          } else {
            auto++;
          }
          actions++;
          for (int k = 0; k < count; k++) {
            if (mode >= 6 && reader.runtime.pendingLocation == null) {
              unawaited(
                reader.viewport.continuousScrollBy!(
                  sign *
                      (mode == 6
                          ? 0.38
                          : mode == 7
                          ? 1.68
                          : mode == 8
                          ? 8.37
                          : 29.33),
                ),
              );
            }
            await t.pump(Duration(microseconds: frames % 3 == 2 ? 8334 : 8333));
            frames++;
            if (reader.runtime.pendingLocation != null ||
                !reader.runtime.state.hasStableWorld) {
              continue;
            }
            final chapter = reader.runtime.state.visibleLocation.chapterIndex;
            chapters.add(chapter);
            if (k % 5 == 0 && find.byType(LoadingVeil).evaluate().isEmpty) {
              int visible = 0;
              for (final e in find.byType(CachedBlockWidget).evaluate()) {
                final box = e.renderObject as RenderBox;
                final top = box.localToGlobal(Offset.zero).dy;
                if (top + box.size.height <= 0 || top >= screen(t).height) {
                  continue;
                }
                visible++;
                checks++;
                final w = e.widget as CachedBlockWidget;
                if (!w.paragraphCache.contains(w.blockKey, w.epoch)) {
                  if (miss < 10) {
                    debugPrintSynchronously(
                      'MISS $actions frame=$frames at=$top chapter=${w.blockKey.chapterIndex}',
                    );
                  }
                  miss++;
                }
              }
              if (visible == 0) gaps++;
            }
          }
          if (actions % 12 == 0 &&
              reader.runtime.pendingLocation == null &&
              view.evaluate().isNotEmpty) {
            final p = scrollPosition(t);
            if (!p.isScrollingNotifier.value &&
                find.byType(LoadingVeil).evaluate().isEmpty) {
              await reader.viewport.settleScroll!();
              await t.pump();
              final v = reader.runtime.state.visibleLocation;
              rests++;
              if (savedReaderProgress !=
                  (chapter: v.chapterIndex, pos: v.charOffset)) {
                badSaves++;
              }
            }
          }
        }
        await settle(t);
        debugPrintSynchronously(
          'SOAK DONE seed=$seed elapsed=${ms()} actions=$actions frames=$frames checked=$checks missing=$miss empty=$gaps saves=$rests wrong=$badSaves chapters=${chapters.length} rss=${ProcessInfo.currentRss} flings=$flings turns=$turns jumps=$jumps auto=$auto',
        );
        expect(checks, greaterThan(0));
        expect(rests, greaterThan(0));
        expect(miss + gaps + badSaves, 0);
        expect(chapters.length, greaterThan(20));
      }, timeout: const Timeout(Duration(minutes: 42)));
      return;
    case 'pixels':
      setUpAll(loadScreenshotFonts);
      testWidgets('實體像素下同一句文字的位移與字形', (t) async {
        const dark = bool.fromEnvironment('DARK');
        final ratio = stressScale;
        await pumpReader(
          t,
          customRuntime: makeReaderRuntime(chapterCount: 12, paragraphs: 96),
        );
        await settle(t);
        final p = scrollPosition(t);
        var root = t.renderObject(find.byType(View).first);
        while (!root.isRepaintBoundary) {
          root = root.parent!;
        }
        // 在同一塊文字內比對。保留最快一組 32 步的位移空間和兩端的搜尋餘量。
        final size = t.view.physicalSize;
        final crop = Rect.fromLTWH(
          (size.width * .03).floorToDouble(),
          (size.height * .12).floorToDouble(),
          (size.width * .93).floorToDouble(),
          (size.height * .7).floorToDouble(),
        );
        final start = (size.height * .25).roundToDouble();
        final speeds = [.25, .5 * ratio, 2.5 * ratio, size.height / 90];
        final reserved = (speeds.last * 32).ceil() + 2;
        final lastRow = crop.height.toInt() - reserved;
        expect(lastRow, greaterThan(4));
        Future<Uint8List> capture() async {
          final layer = root.debugLayer! as OffsetLayer;
          final image = layer.toImageSync(crop);
          final bytes = await t.runAsync(() => image.toByteData());
          image.dispose();
          return bytes!.buffer.asUint8List();
        }

        expect(t.view.devicePixelRatio, ratio);
        final stats = File(
          dark ? '$output/glyphs-dark.tsv' : '$output/glyphs.tsv',
        ).openSync(mode: FileMode.write);
        addTearDown(stats.closeSync);
        for (final speed in speeds) {
          for (final snap in [false, true]) {
            p.jumpTo(start / ratio);
            await t.pump();
            await t.pump();
            final reference = await capture();
            final w = crop.width.toInt(), h = crop.height.toInt();
            var ink = 0;
            for (var i = 0; i < reference.length; i += 4) {
              if (dark ? reference[i] > 75 : reference[i] < 180) ink++;
            }
            expect(ink, greaterThan(w * h * .009));
            var maxDiff = 0, changed = 0, steps = 0, fluctuate = 0;
            double worst = 0;
            int last = 0;
            final shifts = <int>[];
            for (int k = 1; k <= 32; k++) {
              final ideal = speed * k;
              final distance = snap ? ideal.roundToDouble() : ideal;
              p.jumpTo((start + distance) / ratio);
              await t.pump(Duration(microseconds: k % 3 == 0 ? 8334 : 8333));
              expect(
                p.pixels * ratio,
                closeTo(start + distance, .001),
                reason: '筆畫取樣未到指定位置',
              );
              final buf = await capture();
              int best = -1, delta = 1 << 30, unequal = 0;
              for (
                int shift = distance.floor() - 1;
                shift <= distance.ceil() + 1;
                shift++
              ) {
                int diff = 0, count = 0;
                for (int y = 4; y < lastRow; y++) {
                  for (int x = 0; x < w; x += 2) {
                    final i = (w * y + x) * 4;
                    final d = (reference[i + shift * w * 4] - buf[i]).abs();
                    if (d != 0) {
                      count++;
                      diff += d;
                    }
                  }
                }
                if (diff < delta) {
                  delta = diff;
                  best = shift;
                  unequal = count;
                }
              }
              if (unequal != 0) changed++;
              if (unequal > maxDiff) maxDiff = unequal;
              if (best == last) steps++;
              if (best < last) fluctuate++;
              shifts.add(best - last);
              last = best;
              worst = math.max(worst, (ideal - best).abs());
              stats.writeStringSync(
                '$speed\t$snap\t$k\t$ideal\t$best\t$unequal\t$delta\n',
              );
            }
            debugPrintSynchronously(
              'PIXELS px/frame=$speed snapped=$snap changed=$changed/32 maxMismatch=$maxDiff checked=${(lastRow - 4) * ((w + 1) ~/ 2)} still=$steps reverse=$fluctuate worst=$worst ink=$ink moves=$shifts',
            );
            expect(changed, 0, reason: '扣除位移後，字行和筆畫應與原圖相同');
            expect(fluctuate, 0);
            expect(worst, lessThanOrEqualTo(0.501));
          }
        }
      }, timeout: const Timeout(Duration(minutes: 5)));
      return;
    default:
      throw ArgumentError.value(mode, 'READER_STRESS');
  }
}

// 只讀固定時鐘、畫面與每幀計數，不取牆鐘時間。
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show VelocityTracker;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show debugPrintLayouts, RenderRepaintBoundary;
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/features/auto_page/reader_auto_page_controller.dart';
import 'package:night_reader/features/reader/text_view/overlay/loading_veil.dart';
import 'package:night_reader/features/reader/text_view/view/reader_scroll_view.dart';

import '../../test/support/reader_interaction.dart';
import '../../test/support/screenshot.dart' show loadScreenshotFonts;
import 'sampling.dart';

class _Work {
  int rebuilt = 0, laidOut = 0;
  // 同 test/support/frame_budget.dart，只掛計數，不開計時與 VM 取樣。
  VoidCallback start() {
    final previous = debugOnRebuildDirtyWidget;
    final print = debugPrint;
    final layouts = debugPrintLayouts;
    debugOnRebuildDirtyWidget = (element, built) {
      rebuilt++;
      previous?.call(element, built);
    };
    debugPrintLayouts = true;
    debugPrint = (message, {wrapWidth}) {
      if (message != null && message.startsWith('Laying out ')) {
        laidOut++;
      } else {
        print(message, wrapWidth: wrapWidth);
      }
    };
    return () {
      debugOnRebuildDirtyWidget = previous;
      debugPrintLayouts = layouts;
      debugPrint = print;
    };
  }

  Map<String, int> take() {
    final counts = {'rebuilt': rebuilt, 'laidOut': laidOut};
    rebuilt = laidOut = 0;
    return counts;
  }
}

// 紙層本身的上緣沒有文字。取整排平均透明度，橫向掃過時仍是連續值。
Future<(double, String?)> _paper(WidgetTester tester) async {
  final veil = find.byType(LoadingVeil);
  if (veil.evaluate().isEmpty) return (0.0, null);
  final root = tester.renderObject<RenderRepaintBoundary>(
    find.descendant(of: veil, matching: find.byType(RepaintBoundary)).first,
  );
  final image = root.toImageSync(pixelRatio: .25);
  try {
    final bytes = (await tester.runAsync(() => image.toByteData()))!;
    var alpha = 0;
    for (int i = 0; i < image.width; i++) {
      alpha += bytes.getUint8(i * 4 + 3);
    }
    // 紙完全不透明時骨架仍可能單幀閃動，另留整個紙層的像素摘要。
    final pixels = bytes.buffer.asUint8List(
      bytes.offsetInBytes,
      bytes.lengthInBytes,
    );
    return (alpha / (image.width * 255), sha256.convert(pixels).toString());
  } finally {
    image.dispose();
  }
}

void main() {
  const numeric = String.fromEnvironment('READER_STRESS') == 'rhythm';
  const start = int.fromEnvironment('SEED');
  const runs = int.fromEnvironment('RUNS');
  const cost = int.fromEnvironment('READER_FIXED_LAYOUT_COST');
  final output = Directory(const String.fromEnvironment('STRESS_OUTPUT'));
  if (!longParagraphs || runs < 1 || cost <= 0 || output.path.isEmpty) {
    throw ArgumentError('畫面品質需固定成本、長段落和種子數');
  }
  setUpAll(loadScreenshotFonts);
  for (int n = 0; n < runs; n++) {
    final seed = start + n;
    testWidgets('畫面品質 $seed', (tester) async {
      final directory = Directory('${output.path}/$seed')
        ..createSync(recursive: true);
      final random = Random(seed);
      final scale = stressScale;
      final reader = ReaderInteractionHarness(scale: scale);
      final book = stressBook(start: 3);
      savedReaderProgress = null;
      await reader.pumpReader(tester, customRuntime: book);
      await tester.pumpAndSettle(tickTime(1));
      final rows = <Map<String, Object?>>[];
      final analyzer = numeric
          ? null
          : await tester.runAsync(
              () => Process.start('python3', [
                '-I',
                '-X',
                'utf8',
                'tool/reader_stress/smooth.py',
                '--stream',
                directory.path,
              ], mode: ProcessStartMode.normal),
            );
      if (!numeric && analyzer == null) throw StateError('像素判讀未啟動');
      late Future<String> diagnostics;
      if (analyzer != null) {
        await tester.runAsync(() async {
          diagnostics = analyzer.stderr.transform(utf8.decoder).join();
        });
      }
      Future<void> sendPixels(Future<void> Function() send) async {
        final result = await tester.runAsync(() async {
          try {
            await send();
            return '';
          } on IOException catch (error) {
            analyzer!.kill();
            return '$error ${await diagnostics}';
          }
        });
        if (result != '') throw StateError('像素判讀失敗：$result');
      }

      final work = _Work();
      final restore = work.start();
      try {
        var tick = 0;
        Future<void> pump() async {
          tick++;
          await tester.pump(tickTime(tick) - tickTime(tick - 1));
        }

        Future<void> sample(String phase, {double? target}) async {
          final i = rows.length;
          final finder = find.byType(ReaderPixelAlignment);
          final root = finder.evaluate().isEmpty
              ? null
              : tester.renderObject<RenderReaderPixelAlignment>(finder);
          final p = root == null ? null : reader.scrollPosition(tester);
          final shift = root?.child!
              .localToGlobal(Offset.zero, ancestor: root)
              .dy;
          if (numeric) {
            rows.add({
              'frame': i,
              'phase': phase,
              'work': work.take(),
              'target': target! * scale,
              'position': p!.pixels * scale,
              'painted': (p.pixels - shift!) * scale,
            });
            return;
          }
          final paper = await _paper(tester);
          // 對齊層含淡入中的紙。只取它下面的正文捲動層，另量整頁繪製位移。
          String? text;
          if (phase == 'change' && paper.$1 < 1 && root != null) {
            final page = tester.renderObject<RenderBox>(
              find.descendant(
                of: find.byType(ReaderScrollView),
                matching: find.byType(Viewport),
              ),
            );
            text = sha256
                .convert(await readerPixels(tester, page, scale))
                .toString();
          }
          rows.add({
            'frame': i,
            'phase': phase,
            'work': work.take(),
            'target': target == null ? null : target * scale,
            'position': p == null ? null : p.pixels * scale,
            'painted': p == null ? null : (p.pixels - shift!) * scale,
            'blocks': visibleBlocks(tester, scale),
            'paper': paper.$1,
            'veil': paper.$2,
            'text': ?text,
          });
          if (phase != 'change') {
            final bytes = await readerPixels(tester, root!, scale);
            final header = jsonEncode({
              'row': rows.last,
              'length': bytes.length,
            });
            await sendPixels(() async {
              analyzer!.stdin
                ..writeln(header)
                ..add(bytes);
              await analyzer.stdin.flush();
            });
          }
        }

        // 以真手勢起動，用獨立物理模型走到結束後再拍三幀。
        var finger = touch(tester);
        final tracker = VelocityTracker.withKind(ui.PointerDeviceKind.touch)
          ..addPosition(Duration.zero, finger);
        final gesture = await tester.startGesture(finger);
        final dy = 8.0 + random.nextInt(7);
        for (int i = 0; i < 12; i++) {
          finger -= Offset(0, dy);
          checkFinger(tester, finger);
          tracker.addPosition(tickTime(tick + 1), finger);
          await gesture.moveTo(finger, timeStamp: tickTime(tick + 1));
          await pump();
        }
        final velocity = -tracker.getVelocity().pixelsPerSecond.dy;
        final physics = const ReaderScrollPhysics().createBallisticSimulation(
          reader.scrollPosition(tester).copyWith(),
          velocity,
        )!;
        final release = tickTime(tick + 1);
        await gesture.up(timeStamp: release);
        work.take();
        var tail = 0;
        while (tail < 4) {
          await pump();
          final time = (tickTime(tick) - release).inMicroseconds / 1e6;
          await sample('fling', target: physics.x(time));
          if (physics.isDone(time)) tail++;
        }
        expect(
          reader.scrollPosition(tester).isScrollingNotifier.value,
          isFalse,
        );
        // 每秒螢幕高度的 45% 緩降至 2%，低速維持數十幀再停止。
        double speed = .45;
        final auto = ReaderAutoPageController(
          runtime: book,
          viewportController: reader.viewport,
          viewportExtent: () => readerTestSize.height,
          autoPageSpeed: () => speed,
        );
        addTearDown(auto.dispose);
        var target = reader.scrollPosition(tester).pixels;
        auto.start();
        for (int i = 0; i < 81; i++) {
          speed = .45 - .43 * min(i / 48, 1.0);
          if (i == 77) auto.stop();
          final last = tickTime(tick);
          await pump();
          if (i > 0 && i < 77) {
            target +=
                speed *
                readerTestSize.height *
                (tickTime(tick) - last).inMicroseconds /
                1e6;
          }
          await sample('auto', target: target);
        }
        final chapter = 7 + random.nextInt(5);
        if (!numeric) {
          await sample('change');
          final jump = book.jumpToChapter(chapter);
          for (int i = 0; i < 1200; i++) {
            await pump();
            await sample('change');
            if (!tester.binding.hasScheduledFrame &&
                book.state.hasStableWorld &&
                find.byType(LoadingVeil).evaluate().isEmpty &&
                book.state.visibleLocation.chapterIndex == chapter) {
              break;
            }
          }
          expect(book.state.visibleLocation.chapterIndex, chapter);
          expect(find.byType(LoadingVeil), findsNothing);
          await jump;
        }
        if (analyzer != null) {
          await sendPixels(() async {
            await analyzer.stdin.close();
            final status = await analyzer.exitCode;
            if (status != 0) {
              throw ProcessException(
                'python3',
                const [],
                await diagnostics,
                status,
              );
            }
          });
        }
        File('${directory.path}/frames.json').writeAsStringSync(
          jsonEncode({
            'seed': seed,
            'scale': scale,
            'cost': cost,
            'environment': stressEnvironment,
            'velocity': velocity,
            if (!numeric) 'pixels': 'stream',
            'mode': numeric ? 'rhythm' : 'smooth',
            if (!numeric) 'chapter': chapter,
            'size': [
              tester.view.physicalSize.width.ceil(),
              tester.view.physicalSize.height.ceil(),
            ],
            'rows': rows,
          }),
        );
        debugPrintSynchronously('SMOOTH seed=$seed frames=${rows.length}');
      } finally {
        analyzer?.kill();
        restore();
      }
    }, timeout: const Timeout(Duration(minutes: 5)));
  }
}

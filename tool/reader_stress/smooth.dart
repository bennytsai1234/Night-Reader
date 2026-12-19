// 只讀固定時鐘、捲動位置、每段的實體像素範圍、紙的進度與每幀計數，不取牆鐘
// 時間，也不擷取畫面。
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show VelocityTracker;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show debugPrintLayouts;
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/features/auto_page/reader_auto_page_controller.dart';
import 'package:night_reader/features/reader/text_view/overlay/loading_veil.dart';
import 'package:night_reader/features/reader/text_view/view/reader_scroll_view.dart';

import '../../test/support/reader_interaction.dart';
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

// 紙的進度（不套曲線，0 是掀開、1 是蓋滿）與狀態，直接讀控制器和畫筆。
// 畫筆是 loading_veil.dart 的私有類別，進度是它公開的 cover 欄位。
(double, String) _paper(WidgetTester tester) {
  final veil = find.byType(LoadingVeil);
  if (veil.evaluate().isEmpty) return (0.0, 'none');
  final controller = tester.widget<LoadingVeil>(veil.first).controller;
  final painter = tester
      .widget<CustomPaint>(
        find.descendant(of: veil.first, matching: find.byType(CustomPaint)),
      )
      .painter;
  final cover = ((painter as dynamic).cover as Animation<double>).value;
  final state = !controller.isVisible
      ? 'none'
      : controller.isCovered
      ? 'covered'
      : controller.isRevealing
      ? 'reveal'
      : 'fade';
  return (cover, state);
}

void main() {
  // rhythm 只量慣性與自動捲動，smooth 另跑跳章換場。
  const rhythm = String.fromEnvironment('READER_STRESS') == 'rhythm';
  const cost = int.fromEnvironment('READER_FIXED_LAYOUT_COST');
  final output = Directory(const String.fromEnvironment('STRESS_OUTPUT'));
  if (!longParagraphs || cost <= 0 || output.path.isEmpty) {
    throw ArgumentError('畫面品質需固定成本、長段落和種子數');
  }
  setUpAll(loadStressFonts);
  for (final seed in stressSeeds.values) {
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
      final work = _Work();
      final restore = work.start();
      try {
        var tick = 0;
        Future<void> pump() async {
          tick++;
          await tester.pump(tickTime(tick) - tickTime(tick - 1));
        }

        void sample(String phase, {double? target}) {
          final finder = find.byType(ReaderPixelAlignment);
          final root = finder.evaluate().isEmpty
              ? null
              : tester.renderObject<RenderReaderPixelAlignment>(finder);
          final p = root == null ? null : reader.scrollPosition(tester);
          final shift = root?.child!
              .localToGlobal(Offset.zero, ancestor: root)
              .dy;
          final paper = _paper(tester);
          rows.add({
            'frame': rows.length,
            'phase': phase,
            'work': work.take(),
            'target': target == null ? null : target * scale,
            'position': p == null ? null : p.pixels * scale,
            'painted': p == null ? null : (p.pixels - shift!) * scale,
            'blocks': visibleBlocks(tester, scale),
            'paper': paper.$1,
            'cover': paper.$2,
          });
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
          sample('fling', target: physics.x(time));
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
          sample('auto', target: target);
        }
        final chapter = 7 + random.nextInt(5);
        if (!rhythm) {
          sample('change');
          final jump = book.jumpToChapter(chapter);
          for (int i = 0; i < 1200; i++) {
            await pump();
            sample('change');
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
        File('${directory.path}/frames.json').writeAsStringSync(
          jsonEncode({
            'seed': seed,
            'start': stressSeeds.start,
            'runs': stressSeeds.runs,
            'scale': scale,
            'cost': cost,
            'environment': stressEnvironment,
            'velocity': velocity,
            'mode': rhythm ? 'rhythm' : 'smooth',
            if (!rhythm) 'chapter': chapter,
            'size': [
              tester.view.physicalSize.width.ceil(),
              tester.view.physicalSize.height.ceil(),
            ],
            'rows': rows,
          }),
        );
        debugPrintSynchronously('SMOOTH seed=$seed frames=${rows.length}');
      } finally {
        restore();
      }
    }, timeout: const Timeout(Duration(minutes: 5)));
  }
}

import 'dart:io';
import 'dart:ui' show DartPerformanceMode;

import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/text_view/reader_text_view.dart';

import '../../test/support/app_harness.dart';
import '../../test/support/frame_budget.dart';
import '../../test/support/navigation_budget.dart';
import '../../test/support/screenshot.dart';

/// 連續拖動，直到慣性滑行結束後再取樣，觀察回收落在哪個階段。
void main() {
  setUpAll(loadScreenshotFonts);
  testWidgets('長拖，分開量捲動中與停穩後的回收時間', (tester) async {
    expect(frameGc, isTrue);
    setUpPhone(tester);
    await tester.runAsync(() async {
      await setUpApp(databaseInIsolate: true);
      await seedLibrary();
      await installFakeSite();
    });
    await pumpApp(tester);
    await rest(tester);
    await openReader(tester);
    await rest(tester);
    final scroll = find
        .descendant(
          of: find.byType(ReaderTextView),
          matching: find.byType(Scrollable),
        )
        .first;
    final position = tester.state<ScrollableState>(scroll).position;
    final start = position.pixels;
    final samples = <int, int>{};
    final transitions = <int, bool>{};
    const continuous = String.fromEnvironment('READER_STRESS') == 'continuous';
    const dragFrames = continuous ? 7201 : 375;
    const step = continuous
        ? Duration(microseconds: 8333)
        : Duration(milliseconds: 16);
    TestGesture? gesture;
    int? settled;
    bool active() =>
        SchedulerBinding.instance.debugGetRequestedPerformanceMode() ==
        DartPerformanceMode.latency;
    var previous = active();
    expect(previous, isFalse);
    final costs = await recordFrames(
      tester,
      realAsync: true,
      until: () => settled != null,
      frameDuration: step,
      maxFrames: dragFrames + 900,
      tailFrames: continuous ? 300 : 150,
      note: () => active() ? '延後回收' : '允許回收',
      onFrame: (index) async {
        final time = step * index;
        if (index == 0) {
          gesture = await tester.startGesture(
            const Alignment(0, .65).withinRect(tester.getRect(scroll)),
          );
        } else if (index <= dragFrames) {
          await gesture!.moveBy(
            const Offset(0, continuous ? -1 : -10),
            timeStamp: time,
          );
        } else if (index == dragFrames + 1) {
          await gesture!.up(timeStamp: time);
        }
      },
      afterFrame: (index) async {
        if (index > dragFrames && !position.isScrollingNotifier.value) {
          settled ??= index;
        }
        if (active() != previous) {
          previous = active();
          transitions[index] = previous;
        }
        if (index % (continuous ? 120 : 30) == 0 || index == settled) {
          samples[index] = ProcessInfo.currentRss;
        }
      },
    );
    expect(
      position.pixels - start,
      greaterThan(position.viewportDimension * 3),
    );
    expect(settled, isNotNull);
    expect(active(), isFalse);
    expect(transitions.values, contains(true));
    final idle = settled!;
    debugPrintSynchronously(
      'GC transitions=$transitions settled=$idle distance=${position.pixels - start} rssBytes=$samples',
    );
    for (final phase in ['drag', 'inertia', 'idle']) {
      final frames = costs.where(
        (f) => switch (phase) {
          'drag' => f.index <= dragFrames,
          'inertia' => f.index > dragFrames && f.index <= idle,
          _ => f.index > idle,
        },
      );
      final pauses = [
        for (final f in frames)
          if (f.oldCollections > 0) '${f.index}:${f.oldGcMicros}',
      ];
      final worst = frames.fold<int>(0, (v, f) => f.total > v ? f.total : v);
      debugPrintSynchronously(
        'GC phase=$phase frames=${frames.length} oldFrameMicros=$pauses worstMicros=$worst over8ms=${frames.where((f) => f.total > 8000).length}',
      );
    }
    await tearDownApp(tester);
    expect(transitions.values, [true, false]);
    expect(transitions.keys.last, greaterThan(idle));
  }, timeout: const Timeout(Duration(minutes: 5)));
}

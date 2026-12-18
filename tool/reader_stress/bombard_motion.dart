// 動作與理想輪分開開書，理想輪沒有網路等待、慣性或自動翻頁。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show VelocityTracker;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/features/auto_page/reader_auto_page_controller.dart';
import 'package:night_reader/features/reader/session/reader_runtime.dart';
import 'package:night_reader/features/reader/text_view/view/cached_block_widget.dart';
import 'package:night_reader/features/reader/text_view/view/reader_scroll_view.dart';

import '../../test/support/reader_interaction.dart';
import 'illustrated_book.dart';
import 'sampling.dart';

typedef Row = Map<String, Object?>;

final _scale = stressScale;
const _step = Duration(microseconds: 8333);

class _Track {
  _Track(this.tester, this.folder);
  final WidgetTester tester;
  final Directory folder;
  late final _images = ReaderFrames(folder);
  final reader = ReaderInteractionHarness(scale: _scale);
  final rows = <Row>[];
  ScrollPosition get position => reader.scrollPosition(tester);
  int tick = 0;
  Duration get now => tickTime(tick);
  Future<void> pump() async {
    final last = now;
    tick++;
    await tester.pump(now - last);
  }

  Future<void> open(ReaderRuntime book) async {
    folder.createSync();
    await tester.pumpWidget(const SizedBox.shrink());
    savedReaderProgress = null;
    await reader.pumpReader(tester, customRuntime: book);
    await reader.settle(tester);
    await tester.pumpAndSettle(_step);
  }

  Future<void> save(
    String phase, {
    double? step,
    double? target,
    double? finger,
    double? speed,
    bool? waiting,
  }) async {
    final root = tester.renderObject<RenderReaderPixelAlignment>(
      find.byType(ReaderPixelAlignment),
    );
    final shift = root.child!.localToGlobal(Offset.zero, ancestor: root).dy;
    final at = reader.runtime.state.visibleLocation;
    final p = position;
    final i = rows.length;
    rows.add({
      'frame': i,
      'tick': tick,
      'phase': phase,
      if (step != null) 'step': step * _scale,
      if (finger != null) 'finger': finger * _scale,
      'speed': ?speed,
      'waiting': ?waiting,
      'target': (target ?? p.pixels) * _scale,
      'position': p.pixels * _scale,
      'painted': (p.pixels - shift) * _scale,
      'extent': [p.minScrollExtent * _scale, p.maxScrollExtent * _scale],
      'blocks': visibleBlocks(tester, _scale),
      'location': [at.chapterIndex, at.charOffset, at.visualOffsetPx],
      'scrolling': p.isScrollingNotifier.value,
    });
    await _images.save(
      tester,
      root,
      _scale,
      rows.last,
      idealTick: phase == 'ideal' ? tick : null,
    );
  }

  void finish({bool ideal = false}) {
    File('${folder.path}/frames.jsonl')
        .writeAsStringSync("${rows.map(jsonEncode).join('\n')}\n");
    File('${folder.path}/complete.json').writeAsStringSync(
      jsonEncode({
        'environment': stressEnvironment,
        'frames': rows.length,
        'dark': false,
        'scale': _scale,
        'ideal': ideal,
        'cost': const int.fromEnvironment('READER_FIXED_LAYOUT_COST'),
        'width': tester.view.physicalSize.width.ceil(),
        'height': tester.view.physicalSize.height.ceil(),
        'chapters': reader.runtime.chapterCount,
        'settled': !position.isScrollingNotifier.value,
      }),
    );
  }

  Future<void> replay(List<Row> actual) async {
    final gesture = await tester.startGesture(touch(tester));
    for (final row in actual) {
      final goal = (row['position'] as double) / _scale;
      for (var tries = 0; (position.pixels - goal).abs() > 1e-6; tries++) {
        if (tries == 4) throw StateError('第 ${rows.length} 幀無法對齊理想位置');
        await gesture.moveBy(
          Offset(0, position.pixels - goal),
          timeStamp: tickTime(tick + 1),
        );
        await pump();
        await tester.pumpAndSettle(_step);
      }
      await save('ideal', target: (row['target'] as double) / _scale);
    }
    await gesture.cancel();
    await tester.pumpAndSettle(_step);
    finish(ideal: true);
  }
}

Future<void> _touch(_Track track, String name, Completer<String?> gate) async {
  final p = track.position;
  final delayed = name == 'late';
  if (delayed) {
    // 第一章短，下一章保持未送達。在章末還能走四步的位置開始。
    final lead = p.viewportDimension * .16;
    p.jumpTo(p.maxScrollExtent - lead);
    await track.tester.pumpAndSettle(_step);
    expect(p.extentAfter, closeTo(lead, 0.001));
  }
  await track.save('start');
  for (var round = 0; round < (name == 'catch' ? 3 : 1); round++) {
    final reverse = name == 'reverse';
    var finger = touch(track.tester, fraction: reverse ? .52 : .95);
    final gesture = await track.tester.createGesture();
    await gesture.down(finger, timeStamp: track.now);
    final tracker = VelocityTracker.withKind(ui.PointerDeviceKind.touch)
      ..addPosition(track.now, finger);
    await track.pump();
    await track.save('catch', step: 0, finger: finger.dy);
    final path = <double>[
      if (reverse)
        for (var n = 0; n < 5; n++) ...List.filled(5, n.isEven ? 48.0 : -48.0)
      else if (delayed)
        ...List.filled(21, p.viewportDimension * .04)
      else if (name == 'catch')
        for (var n = 11.0; n <= 55; n += 4) n
      else
        ...List.filled(10, 50.0),
    ];
    for (var i = 0; i < path.length; i++) {
      if (delayed && i == 7) gate.complete(readerTestChapter(1).content);
      finger -= Offset(0, path[i]);
      checkFinger(track.tester, finger);
      final stamp = tickTime(track.tick + 1);
      tracker.addPosition(stamp, finger);
      await gesture.moveTo(finger, timeStamp: stamp);
      await track.pump();
      await track.save(
        'drag',
        step: path[i],
        finger: finger.dy,
        waiting: delayed && !gate.isCompleted,
      );
    }
    if (name != 'catch') {
      for (var i = 0; i < 3; i++) {
        await track.pump();
        await track.save('hold', step: 0);
      }
      await gesture.cancel();
      break;
    }
    final speed = -tracker.getVelocity().pixelsPerSecond.dy;
    final standard = const ReaderScrollPhysics().createBallisticSimulation(
      p.copyWith(),
      speed,
    )!;
    final up = tickTime(track.tick + 1);
    await gesture.up(timeStamp: up);
    for (var k = 0; k < 9; k++) {
      await track.pump();
      final seconds = (track.now - up).inMicroseconds / 1000000;
      await track.save(
        k == 0 ? 'release' : 'fling',
        target: standard.x(seconds),
        speed: speed,
      );
    }
  }
  if (name == 'catch') {
    final stop = await track.tester.createGesture();
    await stop.down(touch(track.tester, fraction: .58), timeStamp: track.now);
    for (var i = 0; i < 5; i++) {
      await track.pump();
      await track.save('hold', step: 0);
    }
    await stop.cancel();
  }
}

Future<void> _auto(_Track track) async {
  const speed = .45;
  final start = track.position.pixels;
  final auto = ReaderAutoPageController(
    runtime: track.reader.runtime,
    viewportController: track.reader.viewport,
    viewportExtent: () => track.position.viewportDimension,
    autoPageSpeed: () => speed,
  );
  addTearDown(auto.dispose);
  auto.start();
  var active = Duration.zero;
  for (var i = 0; i < 40; i++) {
    if (i == 16) auto.setPaused(true);
    if (i == 22) auto.setPaused(false);
    final last = track.now;
    await track.pump();
    final paused = i >= 16 && i < 22;
    if (!paused && i != 0 && i != 22) active += track.now - last;
    await track.save(
      paused ? 'pause' : 'auto',
      target:
          start +
          active.inMicroseconds *
              speed *
              track.position.viewportDimension /
              1000000,
    );
  }
  auto.stop();
}

Future<void> _page(_Track track) async {
  final start = track.position.pixels;
  final commands = <Future<bool>>[];
  await track.save('start');
  for (var i = 0; i < 90; i++) {
    if (i == 0 || i == 6 || i == 12) {
      commands.add(track.reader.viewport.moveToNextPage!());
    }
    await track.pump();
    await track.save('page');
    if (i > 14 &&
        !track.position.isScrollingNotifier.value &&
        !track.tester.binding.hasScheduledFrame) {
      break;
    }
  }
  final result = await Future.wait(commands);
  // ADR 0006，正文高減一行，現有翻頁另保留 8 的餘裕。
  final style = track.reader.runtime.state.layoutSpec.style;
  final line = style.fontSize * style.effectiveLineHeight;
  await track.save(
    'land',
    target: start + 3 * (track.position.viewportDimension - line - 8),
  );
  track.rows.last['commands'] = result;
}

void motionTests(Directory out) {
  testWidgets(
    'image',
    (tester) => withDecodedImage(tester, (book) async {
      final actual = _Track(tester, Directory('${out.path}/image'));
      await actual.open(book);
      final images = tester
          .widgetList<CachedBlockWidget>(find.byType(CachedBlockWidget))
          .where(
            (w) =>
                w.paragraphCache
                    .acquireEntry(w.blockKey, w.epoch)
                    ?.illustration !=
                null,
          );
      expect(
        images.any(
          (w) => visibleBlocks(tester, _scale).any(
            (b) =>
                b[0] == w.blockKey.chapterIndex &&
                b[1] == w.blockKey.blockIndex,
          ),
        ),
        isTrue,
      );
      await _touch(actual, 'image', Completer<String?>());
      actual.finish();
      final ideal = _Track(tester, Directory('${out.path}/image-ideal'));
      await ideal.open(illustratedBook());
      await ideal.replay(actual.rows);
    }),
    timeout: const Timeout(Duration(minutes: 10)),
  );
  for (final name in [
    'catch',
    'reverse',
    'late',
    'long',
    'short',
    'auto',
    'page',
  ]) {
    testWidgets(name, (tester) async {
      debugPrint('轟炸 $name');
      final gate = Completer<String?>();
      var requested = false;
      ReaderRuntime book({bool ideal = false}) {
        if (name == 'late') {
          return makeReaderRuntime(
            chapterCount: 2,
            paragraphs: 15,
            contentLoader: (i, c) {
              if (i == 1) {
                requested = true;
                return ideal
                    ? Future.value(readerTestChapter(1).content)
                    : gate.future;
              }
              return Future.value(c.content);
            },
          );
        }
        if (name == 'long' || name == 'short') {
          return makeReaderRuntime(
            chapterCount: 4,
            contentLoader: (i, c) async => name == 'long'
                ? longChapter(i).replaceAll('\n', '')
                : [for (var j = 0; j < 150; j++) '夜。'].join('\n'),
          );
        }
        return stressBook(start: 3);
      }

      final actual = _Track(tester, Directory('${out.path}/$name'));
      await actual.open(book());
      if (name == 'late') expect(requested, isTrue);
      if (name == 'auto') {
        await _auto(actual);
      } else if (name == 'page') {
        await _page(actual);
      } else {
        await _touch(actual, name, gate);
      }
      actual.finish();
      final ideal = _Track(tester, Directory('${out.path}/$name-ideal'));
      await ideal.open(book(ideal: true));
      await ideal.replay(actual.rows);
    }, timeout: const Timeout(Duration(minutes: 10)));
  }
}

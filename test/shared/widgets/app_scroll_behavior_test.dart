import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/input/native_touch.dart';
import 'package:night_reader/features/comic_reader/comic_strip_model.dart';
import 'package:night_reader/features/comic_reader/comic_strip_view.dart';
import 'package:night_reader/features/reader/text_view/view/reader_scroll_view.dart';
import 'package:night_reader/shared/widgets/app_scroll_behavior.dart';

import '../../features/comic_reader/comic_test_pages.dart';
import '../../support/real_work.dart';

/// 引擎給的是這一格預計顯示的時刻，比開始畫的時刻晚一格。
final class _Binding extends AutomatedTestWidgetsFlutterBinding
    with NativeTouchBinding {
  @override
  void handleBeginFrame(Duration? rawTimeStamp) => super.handleBeginFrame(
    rawTimeStamp == null ? null : rawTimeStamp + _frame,
  );
}

const _frame = Duration(microseconds: 8333);

/// 觸控多久一筆。
const _touch = 8333;

/// 手指往上拖一段後離開，逐格記下捲到哪裡。
///
/// 觸控在螢幕的一格裡從哪個時刻開始，每次拖動都不一樣：[phase] 是把一格分成
/// 八份的第幾份。[still] 是停住多久才離開（微秒），[repeat] 是停住時系統照樣
/// 重複送同一個位置。
Future<List<double>> _drag(
  WidgetTester tester,
  double Function() offset, {
  int phase = 0,
  int still = 1000,
  bool repeat = false,
  Offset step = const Offset(0, -8),
  Offset from = const Offset(200, 500),
  int moves = 30,
  VoidCallback? beforeRelease,
}) async {
  final binding = tester.binding;
  final finger = TestPointer(tester.nextPointer);
  final timers = <Timer>[];
  final start = binding.clock.now().microsecondsSinceEpoch;
  // 觸控晚 3 毫秒送到。
  void at(int us, void Function(Duration stamp) send) => timers.add(
    Timer(
      Duration(microseconds: us + 3000),
      () => send(Duration(microseconds: start + us)),
    ),
  );
  var where = from;
  binding.handlePointerEvent(finger.addPointer(location: from));
  at(0, (t) => binding.handlePointerEvent(finger.down(from, timeStamp: t)));
  for (var i = 1; i <= moves; i++) {
    at(i * _touch, (t) {
      where += step;
      binding.handlePointerEvent(finger.move(where, timeStamp: t));
    });
  }
  for (var us = _touch; repeat && us < still; us += _touch) {
    at(moves * _touch + us, (t) {
      binding.handlePointerEvent(finger.move(where, timeStamp: t));
    });
  }
  at(moves * _touch + still, (t) {
    beforeRelease?.call();
    binding
      ..handlePointerEvent(finger.up(timeStamp: t))
      ..handlePointerEvent(finger.removePointer(timeStamp: t));
  });
  final path = <double>[];
  await tester.pump(Duration(microseconds: _touch * phase ~/ 8));
  for (var i = 0; i < moves + 40; i++) {
    await tester.pump(_frame);
    path.add(offset());
  }
  // 一次過完剩下的慣性。
  await tester.pump(const Duration(seconds: 5));
  await tester.pump(_frame);
  path.add(offset());
  return path;
}

/// 放手前後，走得最短的一格是前一格的幾成。
double _shortest(List<double> path) {
  var shortest = double.infinity;
  // 拖穩之後到滑了二十格為止，本來就只會慢慢變短。
  for (var i = 20; i < 50; i++) {
    final before = path[i - 1] - path[i - 2];
    shortest = shortest < (path[i] - path[i - 1]) / before
        ? shortest
        : (path[i] - path[i - 1]) / before;
  }
  return shortest;
}

void main() {
  _Binding();

  Future<ScrollController> open(
    WidgetTester tester, {
    ScrollBehavior behavior = const AppScrollBehavior(),
    ScrollPhysics? physics,
  }) async {
    tester.view.display.refreshRate = 120;
    addTearDown(tester.view.display.reset);
    final controller = ScrollController(initialScrollOffset: 2000);
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        scrollBehavior: behavior,
        home: ListView.builder(
          key: UniqueKey(),
          controller: controller,
          physics: physics,
          itemExtent: 50,
          itemBuilder: (_, i) => Text('$i'),
        ),
      ),
    );
    return controller;
  }

  Future<List<double>> fling(
    WidgetTester tester, {
    ScrollBehavior behavior = const AppScrollBehavior(),
    ScrollPhysics? physics,
    int phase = 0,
    int still = 1000,
    bool repeat = false,
  }) async {
    final list = await open(tester, behavior: behavior, physics: physics);
    return _drag(
      tester,
      () => list.offset,
      phase: phase,
      still: still,
      repeat: repeat,
    );
  }

  group('放手接著滑，不停一格', () {
    for (final (name, physics) in [
      ('一般清單', null),
      ('閱讀器', const ReaderScrollPhysics()),
      ('會回彈的清單', const ReleaseFlingPhysics(parent: BouncingScrollPhysics())),
    ]) {
      testWidgets(name, (tester) async {
        for (var phase = 0; phase < 8; phase++) {
          // 有的手機放開和最後一次移動同時，有的晚幾毫秒。
          for (final still in [0, 4000]) {
            final path = await fling(
              tester,
              physics: physics,
              phase: phase,
              still: still,
            );
            expect(
              _shortest(path),
              greaterThan(.8),
              reason: '相位 $phase，晚 $still 微秒放開',
            );
          }
        }
      }, variant: TargetPlatformVariant.mobile());
    }

    testWidgets('條漫', (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1;
      tester.view.display.refreshRate = 120;
      addTearDown(tester.view.reset);
      addTearDown(tester.view.display.reset);
      for (var phase = 0; phase < 8; phase++) {
        final model = ComicStripModel(
          source: FakeComicSource(),
          chapterCount: 5,
          chapterIndex: 1,
          pageIndex: 0,
        );
        await tester.pumpWidget(
          MaterialApp(
            scrollBehavior: const AppScrollBehavior(),
            home: ComicStripView(
              key: ObjectKey(model),
              model: model,
              controller: ComicStripController(),
              foreground: Colors.black,
              accent: Colors.orange,
              onLocation: (_) {},
              onTap: (_) {},
              titleOf: (i) => '$i',
              gapBetween: (a, b) => 0,
            ),
          ),
        );
        model.start();
        for (var i = 0; i < 4; i++) {
          await waitForRealWork(
            tester,
            comicImagesSettled,
            limit: const Duration(milliseconds: 30),
          );
          await tester.pump(const Duration(milliseconds: 300));
        }
        final position = tester
            .state<ScrollableState>(find.byType(Scrollable))
            .position;
        final path = await _drag(tester, () => position.pixels, phase: phase);
        expect(_shortest(path), greaterThan(.8), reason: '相位 $phase');
      }
    });
  });

  testWidgets('只補時間，滑到的終點不變', (tester) async {
    for (var phase = 0; phase < 8; phase++) {
      final path = await fling(tester, phase: phase);
      final plain = await fling(
        tester,
        behavior: const MaterialScrollBehavior(),
        phase: phase,
      );
      expect(path.last, closeTo(plain.last, .01));
    }
  }, variant: TargetPlatformVariant.mobile());

  testWidgets('停住才放開的，和原本一樣', (tester) async {
    for (final repeat in [false, true]) {
      for (final still in [20000, 40000, 80000]) {
        for (var phase = 0; phase < 8; phase += 2) {
          Future<List<double>> run(ScrollBehavior behavior) => fling(
            tester,
            behavior: behavior,
            phase: phase,
            still: still,
            repeat: repeat,
          );
          expect(
            await run(const AppScrollBehavior()),
            await run(const MaterialScrollBehavior()),
          );
        }
      }
    }
  });

  testWidgets('放慢動畫時一樣接得上，不跳一大步', (tester) async {
    addTearDown(() => timeDilation = 1);
    final list = await open(tester);
    timeDilation = 4;
    final path = await _drag(tester, () => list.offset);
    timeDilation = 1;
    final steps = [for (var i = 21; i < 50; i++) path[i] - path[i - 1]];
    expect(steps.reduce((a, b) => a > b ? a : b), lessThan(8.5));
  });

  testWidgets('放手時讓另一個清單也滑動，那一個不受影響', (tester) async {
    tester.view.display.refreshRate = 120;
    addTearDown(tester.view.display.reset);
    Future<List<double>> run(ScrollBehavior behavior) async {
      final dragged = ScrollController(initialScrollOffset: 2000);
      final other = ScrollController(initialScrollOffset: 2000);
      addTearDown(dragged.dispose);
      addTearDown(other.dispose);
      Widget list(ScrollController controller) => Expanded(
        child: ListView.builder(
          controller: controller,
          itemExtent: 50,
          itemBuilder: (_, i) => Text('$i'),
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          scrollBehavior: behavior,
          home: Listener(
            onPointerUp: (_) =>
                (other.position as ScrollActivityDelegate).goBallistic(900),
            child: Row(
              key: UniqueKey(),
              children: [list(dragged), list(other)],
            ),
          ),
        ),
      );
      return _drag(tester, () => other.offset);
    }

    expect(
      await run(const AppScrollBehavior()),
      await run(const MaterialScrollBehavior()),
    );
  });

  testWidgets('左右換頁的吸附不變', (tester) async {
    tester.view.display.refreshRate = 120;
    addTearDown(tester.view.display.reset);
    Future<List<double>> run(ScrollBehavior behavior) async {
      final controller = PageController(initialPage: 2);
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          scrollBehavior: behavior,
          home: PageView.builder(
            key: UniqueKey(),
            controller: controller,
            itemCount: 9,
            itemBuilder: (_, i) => Text('$i'),
          ),
        ),
      );
      return _drag(
        tester,
        () => controller.offset,
        from: const Offset(500, 300),
        step: const Offset(-8, 0),
      );
    }

    expect(
      await run(const AppScrollBehavior()),
      await run(const MaterialScrollBehavior()),
    );
  });

  testWidgets('離開 App 再回來才走完的放手，不補離開的那段時間', (tester) async {
    final list = await open(tester);
    late double left;
    final path = await _drag(
      tester,
      () => list.offset,
      phase: 4,
      beforeRelease: () {
        left = list.offset;
        tester.binding
          ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
          ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      },
    );
    final next = path.firstWhere((offset) => offset > left);
    expect(next - left, lessThan(8.5));
  });
}

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/input/native_touch.dart';
import 'package:night_reader/features/comic_reader/comic_strip_model.dart';
import 'package:night_reader/features/comic_reader/comic_strip_view.dart';
import 'package:night_reader/features/reader/text_view/view/reader_scroll_view.dart';
import 'package:night_reader/shared/widgets/app_scroll_behavior.dart';
import 'package:super_sliver_list/super_sliver_list.dart';

import '../../features/comic_reader/comic_test_pages.dart';
import '../../support/heavy.dart';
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
/// 重複送同一個位置。[release] 代替放開。[meanwhile] 是最後一次移動（有 [pause]
/// 時是停下前那一次）之後幾微秒做一件事。[coast] 是手指走完後再看幾格，不
/// [settle] 就停在那裡，留著慣性。
Future<List<double>> _drag(
  WidgetTester tester,
  double Function() offset, {
  int phase = 0,
  int still = 1000,
  bool repeat = false,
  Offset step = const Offset(0, -8),
  Offset from = const Offset(200, 500),
  int moves = 30,
  int interval = _touch,
  int pauseAt = 0,
  int pause = 0,
  int batch = 0,
  int skipAt = -1,
  List<double>? distances,
  bool cancel = false,
  VoidCallback? beforeRelease,
  void Function(int pointer)? release,
  (int, VoidCallback)? meanwhile,
  int coast = 40,
  bool settle = true,
}) async {
  final binding = tester.binding;
  final finger = TestPointer(tester.nextPointer);
  final timers = <Timer>[];
  final start = binding.clock.now().microsecondsSinceEpoch;
  // 觸控晚 3 毫秒送到。
  void at(int us, void Function(Duration stamp) send) => timers.add(
    Timer(
      Duration(
        microseconds: batch > 0 && us >= batch && us < batch + 42000
            ? batch + 45000
            : us + 3000,
      ),
      () => send(Duration(microseconds: start + us)),
    ),
  );
  var where = from;
  binding.handlePointerEvent(finger.addPointer(location: from));
  at(0, (t) => binding.handlePointerEvent(finger.down(from, timeStamp: t)));
  for (var i = 1; i <= moves; i++) {
    at(i * interval + (i > pauseAt ? pause : 0), (t) {
      where += step * (distances == null ? 1.0 : distances[i - 1]);
      binding.handlePointerEvent(finger.move(where, timeStamp: t));
    });
  }
  for (var us = interval; repeat && us < still; us += interval) {
    at(moves * interval + pause + us, (t) {
      binding.handlePointerEvent(finger.move(where, timeStamp: t));
    });
  }
  at(moves * interval + pause + still, (t) {
    if (release != null) return release(finger.pointer);
    beforeRelease?.call();
    binding
      ..handlePointerEvent(
        cancel ? finger.cancel(timeStamp: t) : finger.up(timeStamp: t),
      )
      ..handlePointerEvent(finger.removePointer(timeStamp: t));
  });
  if (meanwhile case (final us, final action)) {
    at((pause > 0 ? pauseAt : moves) * interval + us, (_) => action());
  }
  final path = <double>[];
  await tester.pump(Duration(microseconds: _touch * phase ~/ 8));
  for (var i = 0; i < (moves * interval + pause) ~/ _touch + coast; i++) {
    await tester.pump(i == skipAt ? _frame * 4 : _frame);
    path.add(offset());
  }
  if (!settle) return path;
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

/// 放手前後最慢的一格，是前後五格裡較慢那一側的幾成。
double _dip(List<double> path) {
  final steps = [for (var i = 1; i < path.length; i++) path[i] - path[i - 1]];
  var least = 1.0;
  for (var i = 22; i < 32; i++) {
    final side = math.min(
      steps.sublist(i - 5, i).reduce(math.max),
      steps.sublist(i + 1, i + 6).reduce(math.max),
    );
    least = math.min(least, steps[i] / side);
  }
  return least;
}

/// 穩穩滑一段再慢慢收尾，每一步是全速的幾成。真人晚二三十毫秒才放開的都這樣。
const _easing = <double>[
  ...[1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1],
  ...[.85, .7, .55, .45, .37, .3, .25],
];

void main() {
  _Binding();
  final eased = _easing.reduce((a, b) => a + b);

  Future<ScrollController> open(
    WidgetTester tester, {
    ScrollBehavior behavior = const AppScrollBehavior(),
    ScrollPhysics? physics,
    bool reverse = false,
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
          reverse: reverse,
          itemExtent: 50,
          itemBuilder: (_, i) => Text('$i'),
        ),
      ),
    );
    return controller;
  }

  Future<ScrollPosition> openComic(
    WidgetTester tester, {
    bool zoomed = false,
  }) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    tester.view.display.refreshRate = 120;
    addTearDown(tester.view.reset);
    addTearDown(tester.view.display.reset);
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
        limit: const Duration(seconds: 5),
      );
      await tester.pump(const Duration(milliseconds: 300));
    }
    expect(comicImagesSettled(), isTrue, reason: '滑動前圖片應已準備好');
    if (zoomed) {
      await tester.tapAt(const Offset(200, 400));
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(const Offset(200, 400));
      await tester.pumpAndSettle();
      final box = tester.renderObject<RenderBox>(find.byType(Scrollable));
      expect(box.getTransformTo(null).getMaxScaleOnAxis(), closeTo(2, .001));
    }
    return tester.state<ScrollableState>(find.byType(Scrollable)).position;
  }

  Future<PageController> openPages(
    WidgetTester tester, {
    ScrollBehavior behavior = const AppScrollBehavior(),
  }) async {
    tester.view.display.refreshRate = 120;
    addTearDown(tester.view.display.reset);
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

  // 短滑先快後慢，最後每秒仍走 120。拿整段曲線往後推，會推成停住或反向。
  const slowing = <double>[30, 26, 21, 16, 11, 7, 4, 2, 1, 1, 1, 1, 1];
  final slowed = slowing.reduce((a, b) => a + b);

  /// 照 [distances] 往 [sign] 的方向滑，回傳逐格捲了多少，往手指的方向為正。
  Future<List<double>> slide(
    WidgetTester tester,
    List<double> distances, {
    double sign = -1,
    int phase = 0,
    int still = 1000,
    bool repeat = false,
  }) async {
    final list = await open(tester, physics: const ReaderScrollPhysics());
    final path = await _drag(
      tester,
      () => list.offset,
      from: const Offset(200, 300),
      moves: distances.length,
      distances: distances,
      step: Offset(0, sign),
      phase: phase,
      still: still,
      repeat: repeat,
    );
    return [for (final offset in path) (offset - 2000) * -sign];
  }

  void expectForward(List<double> path, {String? reason}) {
    for (var i = 1; i < path.length; i++) {
      expect(
        path[i] - path[i - 1],
        greaterThanOrEqualTo(-.001),
        reason: '第 $i 幀倒滑 $reason',
      );
    }
  }

  for (final (label, sign) in [('向上', -1.0), ('向下', 1.0)]) {
    testWidgets('減速但還在移動時放開，接著往同一邊滑：$label', (tester) async {
      final ends = <double>[];
      for (var phase = 0; phase < 8; phase++) {
        // 畫面還在走完最後一段時放手，保留原速。
        for (final still in [0, 1000, 8000, 12000]) {
          final path = await slide(
            tester,
            slowing,
            sign: sign,
            phase: phase,
            still: still,
          );
          expectForward(path, reason: '相位 $phase，停 $still');
          ends.add(path.last);
        }
      }
      // 同一個動作，和放手落在一格的哪個時刻無關。
      expect(ends.first, greaterThan(slowed + 1));
      expect(ends, everyElement(closeTo(ends.first, .1)));
    });
  }

  testWidgets('慢慢收尾時放開通知晚到，文字接著走，一樣滑到原本的終點', (tester) async {
    final steps = [for (final share in _easing) 5 * share];
    for (final phase in [0, 4, 7]) {
      final direct = await slide(tester, steps, phase: phase);
      expect(direct.last, greaterThan(5 * eased + 5));
      for (final gap in [12000, 16000, 23000, 30000, 38000]) {
        final path = await slide(tester, steps, phase: phase, still: gap);
        final at = '相位 $phase，放手 $gap';
        expect(path.last, closeTo(direct.last, .1), reason: at);
        expect(_dip(path), greaterThan(.5), reason: at);
        // 只會少走，不會跑到原本的路徑前面。
        for (var i = 23; i < path.length; i++) {
          expect(path[i], lessThan(direct[i] + .15), reason: '$at，第 $i 格');
        }
      }
    }
  });

  // 書架、搜尋結果、分組清單和底部面板都是這樣：沒有自己的控制器，清單外面會
  // 多包一層物理。
  final plain = <String, Widget Function()>{
    '一般清單': () =>
        ListView.builder(itemExtent: 50, itemBuilder: (_, i) => Text('$i')),
    '網格': () => GridView.builder(
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        mainAxisExtent: 50,
      ),
      itemBuilder: (_, i) => Text('$i'),
    ),
    '底部面板': () => Builder(
      builder: (context) => TextButton(
        onPressed: () => showModalBottomSheet<void>(
          context: context,
          isScrollControlled: true,
          builder: (_) => ListView.builder(
            itemExtent: 50,
            itemBuilder: (_, i) => Text('$i'),
          ),
        ),
        child: const Text('打開'),
      ),
    ),
  };
  for (final MapEntry(key: name, value: build) in plain.entries) {
    testWidgets('沒有自己的控制器也一樣，先走過再接回手指或放開都不停格：$name', (tester) async {
      tester.view.display.refreshRate = 120;
      addTearDown(tester.view.display.reset);
      Future<List<double>> run({
        int still = 0,
        bool resume = false,
        int pause = 0,
        int phase = 0,
      }) async {
        await tester.pumpWidget(
          MaterialApp(
            key: UniqueKey(),
            scrollBehavior: const AppScrollBehavior(),
            home: Material(child: build()),
          ),
        );
        if (name == '底部面板') {
          await tester.tap(find.text('打開'));
          await tester.pumpAndSettle();
        }
        final list = tester
            .state<ScrollableState>(find.byType(Scrollable).last)
            .position;
        expect(list.physics, isA<AlwaysScrollableScrollPhysics>());
        list.jumpTo(2000);
        await tester.pump();
        return _drag(
          tester,
          () => list.pixels,
          step: const Offset(0, -6),
          // 接回手指時照收尾的速度再走一段。
          moves: resume ? 40 : 24,
          distances: [..._easing, ...List.filled(16, .25)],
          phase: phase,
          still: still,
          pauseAt: pause > 0 ? 24 : 0,
          pause: pause,
        );
      }

      for (final phase in [0, 4, 7]) {
        final direct = await run(phase: phase);
        for (final still in [16000, 24000, 38000]) {
          final path = await run(phase: phase, still: still);
          final at = '相位 $phase，晚 ${still ~/ 1000} 毫秒放開';
          expect(path.last, closeTo(direct.last, .1), reason: at);
          expect(_dip(path), greaterThan(.45), reason: at);
        }
        // 晚一點才有下一筆，手指還在：先走的要還給手指，不能多算。
        final whole = await run(phase: phase, resume: true);
        final path = await run(phase: phase, resume: true, pause: 17000);
        final at = '相位 $phase，接回手指';
        expect(path.last, closeTo(whole.last, .1), reason: at);
        for (var i = 13; i < 40; i++) {
          expect(path[i] - path[i - 1], greaterThan(.25), reason: '$at，第 $i 格');
        }
      }
    });
  }

  testWidgets('放手在一格的不同時刻，不會因為先畫到預走上限就沒了慣性', (tester) async {
    final steps = [for (final share in _easing) 6 * share];
    final direct = await slide(tester, steps);
    for (var phase = 0; phase < 8; phase++) {
      final path = await slide(tester, steps, phase: phase, still: 20000);
      expect(path.last, closeTo(direct.last, .1), reason: '相位 $phase');
    }
  });

  testWidgets('穩定滑動後放開通知晚到，文字照原本的慣性滑完，不跳也不倒退', (tester) async {
    final delays = heavyTests
        ? [for (var ms = 8; ms <= 40; ms += 2) ms]
        : const [8, 22, 30, 38, 40];
    final phases = heavyTests ? const [0, 2, 4, 6] : const [0, 5];
    final problems = <String>[];
    for (final hz in [60, 90, 120, 240, 480]) {
      for (final (speed, ease) in [
        (480, false),
        (1440, false),
        (480, true),
        (1440, true),
      ]) {
        for (final phase in phases) {
          Future<List<double>> run(int still) async {
            final list = await open(
              tester,
              physics: const ReaderScrollPhysics(),
            );
            return _drag(
              tester,
              () => list.offset,
              interval: (1000000 / hz).round(),
              moves: hz ~/ 5,
              step: Offset(0, -speed / hz),
              distances: [
                // 要收尾的，最後 58 毫秒慢到四分之一。
                for (var i = 1; i <= hz ~/ 5; i++)
                  ease ? 1 - .75 * math.max(0, (i / hz - .142) / .058) : 1,
              ],
              phase: phase,
              still: still,
            );
          }

          List<double> steps(List<double> path) => [
            for (var i = 13; i < 40; i++) path[i] - path[i - 1],
          ];
          final direct = await run(0);
          final longest = steps(direct).reduce(math.max);
          for (final ms in delays) {
            final path = await run(ms * 1000);
            final moved = steps(path);
            final at =
                '$hz Hz，每秒 $speed${ease ? '，收尾' : ''}，相位 $phase，晚 $ms 毫秒';
            final off = path.last - direct.last;
            if (off.abs() > .1) {
              problems.add('總距離差 ${off.toStringAsFixed(1)}：$at');
            }
            if (moved.reduce(math.max) > longest + .1) {
              problems.add('跳步 ${moved.reduce(math.max)}：$at');
            }
            // 慢慢收尾的不停格，只有每秒 60 次時，下一筆本來就隔兩格才到，
            // 確認中斷前會停一格。等速時突然沒有回報，分不出是不是按住了，
            // 和手機上的 Chrome 一樣先停著，最多四格。
            final still = [
              for (final (i, step) in moved.indexed)
                if (step < .25 && steps(direct)[i] > .5) i,
            ].length;
            if (still > (ease ? (hz == 60 ? 1 : 0) : 4) ||
                moved.any((step) => step < -.001)) {
              problems.add('停格或倒滑 ${moved.reduce(math.min)}：$at');
            }
          }
        }
      }
    }
    expect(problems, isEmpty, reason: problems.join('\n'));
  }, timeout: const Timeout(Duration(minutes: 10)));

  testWidgets('等速拖動突然按住，一點也不多走，放開或取消也不滑', (tester) async {
    for (final step in [2.0, 4.0, 12.0]) {
      for (final cancel in [true, false]) {
        final list = await open(tester);
        final path = await _drag(
          tester,
          () => list.offset,
          moves: 24,
          step: Offset(0, -step),
          still: 250000,
          cancel: cancel,
        );
        expect(path.last - 2000, closeTo(24 * step, .01));
        expectForward(path);
      }
    }
  });

  testWidgets('慢慢收尾才按住，最多多走一小段就停，取消也不重啟', (tester) async {
    for (final (step, most) in [(4.0, 3.51), (12.0, 3.51), (1.0, .01)]) {
      for (final cancel in [true, false]) {
        final list = await open(tester);
        final path = await _drag(
          tester,
          () => list.offset,
          moves: 24,
          step: Offset(0, -step),
          distances: _easing,
          still: 250000,
          cancel: cancel,
        );
        // 太慢的現在放開也不算甩，不先走。
        expect(
          path.last - 2000 - step * eased,
          inInclusiveRange(step > 1 ? .1 : -.01, most),
        );
        expect(path[30], closeTo(path.last, .01));
        expectForward(path);
      }
    }
  });

  testWidgets('已經先走時取消觸控，停在取消當下的位置', (tester) async {
    final list = await open(tester);
    late double atCancel;
    final path = await _drag(
      tester,
      () => list.offset,
      moves: 24,
      step: const Offset(0, -4),
      distances: _easing,
      still: 18000,
      cancel: true,
      beforeRelease: () => atCancel = list.offset,
    );
    expect(atCancel, greaterThan(2000 + 4 * eased));
    expect(path.last, closeTo(atCancel, .01));
  });

  testWidgets('已經先走時離開 App 再回來才放手，從目前的位置接著滑，不回跳', (tester) async {
    for (final sign in [-1.0, 1.0]) {
      final list = await open(tester);
      late double left;
      final path = await _drag(
        tester,
        () => list.offset * -sign,
        moves: 24,
        step: Offset(0, 8 * sign),
        distances: _easing,
        still: 30000,
        beforeRelease: () {
          left = list.offset * -sign;
          tester.binding
            ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
            ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        },
      );
      expect(left - 2000 * -sign, greaterThan(8 * eased));
      expectForward(path);
      expect(path.last, greaterThan(left + 10));
    }
  });

  // 上面的圖載完、列高和估的不同時，清單會自己改捲動位置，畫面上不動。
  group('先走之後清單自己補了位置，放手後補的那段還在', () {
    for (final reverse in [false, true]) {
      testWidgets(reverse ? '反向清單' : '一般清單', (tester) async {
        Future<double> run(int still, double shift) async {
          final list = await open(tester, reverse: reverse);
          final path = await _drag(
            tester,
            () => list.offset,
            moves: 24,
            step: const Offset(0, -6),
            distances: _easing,
            still: still,
            meanwhile: (15000, () => list.position.correctBy(shift)),
          );
          return path.last - 2000;
        }

        final direct = await run(1000, 0);
        for (final still in [20000, 30000, 40000]) {
          expect(await run(still, 300), closeTo(direct + 300, .1));
          expect(await run(still, -300), closeTo(direct - 300, .1));
        }
      });
    }

    testWidgets('條漫上面的圖載完', (tester) async {
      Future<double> run(int still) async {
        final position = await openComic(tester);
        final start = position.pixels;
        final path = await _drag(
          tester,
          () => position.pixels,
          moves: 24,
          step: const Offset(0, -6),
          distances: _easing,
          still: still,
          // 圖變高時條漫就是這樣補位。
          meanwhile: (15000, () => (position as dynamic).shiftBy(300.0)),
        );
        return path.last - start;
      }

      final direct = await run(1000);
      expect(direct, greaterThan(400));
      for (final still in [20000, 30000]) {
        expect(await run(still), closeTo(direct, .1), reason: '晚 $still');
      }
    });

    testWidgets('列高和估的不同，往回滑時邊排邊修正', (tester) async {
      tester.view.display.refreshRate = 120;
      addTearDown(tester.view.display.reset);
      double heightOf(int i) => 40 + (i * 37 % 61).toDouble();
      Future<(double, bool)> run(int row, int still) async {
        final list = ScrollController();
        final rows = ListController();
        addTearDown(list.dispose);
        addTearDown(rows.dispose);
        await tester.pumpWidget(
          MaterialApp(
            scrollBehavior: const AppScrollBehavior(),
            home: SuperListView.builder(
              key: UniqueKey(),
              controller: list,
              listController: rows,
              extentEstimation: (_, _) => 120,
              itemCount: 600,
              itemBuilder: (_, i) =>
                  SizedBox(height: heightOf(i), child: Text('$i')),
            ),
          ),
        );
        rows.jumpToItem(index: row, scrollController: list, alignment: 0);
        await tester.pump();
        await tester.pump();
        // 畫面最上面是第幾列的哪裡，不受估的高度影響。
        double top() {
          final (first, _) = rows.visibleRange!;
          var above = 0.0;
          for (var i = 0; i < first; i++) {
            above += heightOf(i);
          }
          return above - tester.getTopLeft(find.text('$first')).dy;
        }

        final corrected = <double>[];
        final path = await _drag(
          tester,
          () {
            corrected.add(top() - list.offset);
            return top();
          },
          from: const Offset(200, 200),
          moves: 24,
          step: const Offset(0, 6),
          distances: _easing,
          still: still,
        );
        // 先走的那兩格真的修正過位置。
        return (path.last, (corrected[26] - corrected[24]).abs() > 1);
      }

      var tried = 0;
      for (var row = 300; row < 340; row++) {
        final (end, corrected) = await run(row, 30000);
        if (!corrected) continue;
        tried++;
        final (direct, _) = await run(row, 1000);
        expect(end, closeTo(direct, .5), reason: '第 $row 列');
      }
      expect(tried, greaterThan(0), reason: '沒有一次在先走時修正位置');
    });

    testWidgets('接回手指途中補的也還在', (tester) async {
      Future<double> run(double shift) async {
        final list = await open(tester);
        final path = await _drag(
          tester,
          () => list.offset,
          moves: 48,
          step: const Offset(0, -4),
          distances: [..._easing, ...List.filled(24, 1)],
          pauseAt: 24,
          pause: 100000,
          cancel: true,
          // 停頓後第二次移動，正在還先走的距離。
          meanwhile: (118000, () => list.position.correctBy(shift)),
        );
        return path.last - 2000;
      }

      expect(await run(300), closeTo(await run(0) + 300, .01));
    });
  });

  testWidgets('慣性還沒停又快滑，晚放手也照樣累積速度', (tester) async {
    Future<double> run(int still) async {
      final list = await open(
        tester,
        physics: const ReleaseFlingPhysics(parent: BouncingScrollPhysics()),
      );
      Future<List<double>> flick(int still, {required bool settle}) => _drag(
        tester,
        () => list.offset,
        moves: 12,
        step: const Offset(0, -20),
        distances: const [1, 1, 1, 1, 1, 1, 1, 1, .8, .65, .5, .4],
        still: still,
        coast: settle ? 40 : 8,
        settle: settle,
      );
      final start = (await flick(1000, settle: false)).last;
      final path = await flick(still, settle: true);
      for (var i = 13; i < 40; i++) {
        final step = path[i] - path[i - 1];
        expect(step, greaterThan(0), reason: '晚 $still，第 $i 格停住');
        // 一格最多走累積後的速度，不會補跳。
        expect(step, lessThan(60), reason: '晚 $still，第 $i 格跳步');
      }
      return path.last - start;
    }

    final direct = await run(1000);
    for (final still in [14000, 20000, 30000, 40000]) {
      expect(await run(still), closeTo(direct, 1), reason: '晚 $still');
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('先走碰到邊界就停，不把清單拉出範圍', (tester) async {
    final list = await open(
      tester,
      physics: const ReleaseFlingPhysics(parent: BouncingScrollPhysics()),
    );
    Future<List<double>> drag({required bool repeat}) => _drag(
      tester,
      () => list.offset,
      moves: 24,
      step: const Offset(0, 4),
      distances: _easing,
      from: const Offset(200, 100),
      still: 100000,
      repeat: repeat,
    );
    // 回彈清單起步會吃掉一小段距離。先量手指實際拖了多遠，再預留一個像素。
    final start = list.offset;
    final control = await drag(repeat: true);
    list.jumpTo(start - control.last + 1);
    final path = await drag(repeat: false);
    expect(path, everyElement(greaterThanOrEqualTo(-.001)));
    expect(path.last, closeTo(0, .001));
  });

  testWidgets('按住半秒再拖，從原來的位置接手，不回跳也不累積偏移', (tester) async {
    final list = await open(tester, physics: const ReaderScrollPhysics());
    final path = await _drag(
      tester,
      () => list.offset,
      moves: 96,
      step: const Offset(0, -4),
      distances: [..._easing, ...List.filled(72, 1)],
      pauseAt: 24,
      pause: 500000,
      cancel: true,
    );
    expectForward(path);
    expect(path[32] - 2000 - 4 * eased, inInclusiveRange(.1, 3.51));
    expect(path[80], closeTo(path[32], .01));
    expect(path.last, closeTo(2000 + 4 * (eased + 72), .01));
  });

  testWidgets('漏畫數格或觸控成批晚到，不能把空檔當成手指離開', (tester) async {
    for (final late in [true, false]) {
      final list = await open(tester, physics: const ReaderScrollPhysics());
      final path = await _drag(
        tester,
        () => list.offset,
        moves: 24,
        step: const Offset(0, -4),
        distances: _easing,
        still: 100000,
        cancel: true,
        skipAt: late ? -1 : 24,
        batch: late ? _touch * 20 : 0,
      );
      expectForward(path);
      expect(path.last, closeTo(2000 + 4 * eased, .01));
    }
  });

  // 放手前後照同一套規則判斷算不算甩：清單跟著平台，條漫跟著自己的手勢。
  group('放手前後判斷一致', () {
    /// 先等速，再照 [ending] 一步步慢下來，單位是每秒多少邏輯像素。
    List<double> slowing(List<double> ending) => [
      for (final speed in [...List.filled(18, ending.first), ...ending])
        speed / 120,
    ];

    testWidgets('iOS 估的速度夠快、一般算法不夠快，放開晚到也接著滑', (tester) async {
      final steps = slowing([340, 320, 220, 150, 130, 100, 55]);
      Future<List<double>> run(int still) async {
        final list = await open(tester);
        return _drag(
          tester,
          () => list.offset,
          moves: steps.length,
          distances: steps,
          step: const Offset(0, -1),
          still: still,
        );
      }

      final direct = await run(1000);
      expect(
        direct.last - 2000,
        greaterThan(steps.reduce((a, b) => a + b) + 10),
      );
      for (final still in [16000, 23000, 30000]) {
        final path = await run(still);
        expect(path.last, closeTo(direct.last, .1), reason: '晚 $still');
        expect(_dip(path), greaterThan(.5), reason: '晚 $still');
      }
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

    testWidgets('iOS 放開也不算甩的慢拖，晚放開不多走', (tester) async {
      final steps = [...List.filled(19, 2.0), ...List.filled(3, 2 / 3)];
      Future<double> run(int still) async {
        final list = await open(tester);
        final path = await _drag(
          tester,
          () => list.offset,
          moves: steps.length,
          distances: steps,
          step: const Offset(0, -1),
          still: still,
        );
        return path.last;
      }

      final direct = await run(1000);
      // 起步要先走一小段才算拖動，不會比手指多。
      expect(direct - 2000, inInclusiveRange(30, 40.1));
      for (final still in [23000, 38000]) {
        expect(await run(still), closeTo(direct, .1), reason: '晚 $still');
      }
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

    testWidgets('放大的條漫，放開晚到也接著滑', (tester) async {
      for (final steps in [
        slowing([400, 290, 210, 160, 120, 90]),
        slowing([330, 260, 200, 150, 100, 70]),
      ]) {
        Future<List<double>> run(int still) async {
          final position = await openComic(tester, zoomed: true);
          final start = position.pixels;
          return _drag(
            tester,
            () => (position.pixels - start) * 2,
            moves: steps.length,
            distances: steps,
            step: const Offset(0, -1),
            still: still,
          );
        }

        final direct = await run(1000);
        for (final still in [23000, 30000, 38000]) {
          final path = await run(still);
          expect(path.last, closeTo(direct.last, .2), reason: '晚 $still');
          expect(_dip(path), greaterThan(.5), reason: '晚 $still');
        }
      }
    });
  });

  testWidgets('放大的條漫慢慢收尾才按住，畫面上多走的和沒放大一樣多', (tester) async {
    for (final zoomed in [false, true]) {
      Future<double> run({required bool repeat}) async {
        final position = await openComic(tester, zoomed: zoomed);
        final start = position.pixels;
        final path = await _drag(
          tester,
          () => (position.pixels - start) * (zoomed ? 2 : 1),
          moves: 24,
          step: const Offset(0, -12),
          distances: _easing,
          still: 250000,
          repeat: repeat,
        );
        return path.last;
      }

      final extra = await run(repeat: false) - await run(repeat: true);
      expect(extra, closeTo(3.5, .02), reason: zoomed ? '放大兩倍' : '原尺寸');
    }
  });

  testWidgets('觸控較疏時，正常間隔內放手仍保留慣性', (tester) async {
    for (final hz in [60, 90, 120, 240]) {
      final interval = (1000000 / hz).round();
      for (final speed in [480, 1440]) {
        final ends = <double>[];
        for (final delay in [0, interval ~/ 2, interval]) {
          final list = await open(tester);
          final path = await _drag(
            tester,
            () => list.offset,
            interval: interval,
            moves: hz ~/ 5,
            step: Offset(0, -speed / hz),
            still: delay,
          );
          ends.add(path.last - 2000);
        }
        expect(ends.first, greaterThan(speed / 5 + 30));
        expect(
          ends,
          everyElement(closeTo(ends.first, .1)),
          reason: '$hz Hz，每秒 $speed',
        );
      }
    }
  });

  for (final moves in [1, 2]) {
    testWidgets('間隔較長的短甩也有慣性，移動 $moves 次', (tester) async {
      final ends = <double>[];
      for (final delay in [0, 16667]) {
        final list = await open(tester);
        final path = await _drag(
          tester,
          () => list.offset,
          interval: 16667,
          moves: moves,
          step: const Offset(0, -40),
          still: delay,
        );
        ends.add(path.last - 2000);
      }
      expect(ends.first, greaterThan(100));
      expect(ends.last, closeTo(ends.first, .1));
    });
  }

  // 按著等一下才甩，等待時系統有沒有重送原地的位置，看各家手機。
  for (final moves in [2, 3]) {
    testWidgets('按著等一下再短甩，晚一點放開也有慣性，移動 $moves 次', (tester) async {
      for (final resent in [false, true]) {
        final ends = <double>[];
        for (final still in [0, 18000, 24000, 30000]) {
          final list = await open(tester);
          final path = await _drag(
            tester,
            () => list.offset,
            interval: 16667,
            // 前五次停在原地。
            moves: resent ? 5 + moves : moves,
            distances: resent
                ? [for (var i = 0; i < 5 + moves; i++) i < 5 ? 0 : 1]
                : null,
            pause: resent ? 0 : 83333,
            step: const Offset(0, -20),
            still: still,
          );
          ends.add(path.last - 2000);
        }
        expect(ends.first, greaterThan(20 * moves + 30));
        expect(ends, everyElement(closeTo(ends.first, .1)));
      }
    });
  }

  testWidgets('起步前等了一下，只移動一次就按停，不會再滑出去', (tester) async {
    final list = await open(tester);
    final path = await _drag(
      tester,
      () => list.offset,
      interval: 30000,
      moves: 1,
      step: const Offset(0, -40),
      still: 30000,
    );
    expect(path.last - 2000, closeTo(40, .1));
  });

  testWidgets('輕甩翻頁不受清單減速影響，按停後放開不換頁', (tester) async {
    for (final delay in [1000, 16000, 30000, 40000, 41000]) {
      for (final repeat in [false, true]) {
        final pg = await openPages(tester);
        await _drag(
          tester,
          () => pg.offset,
          from: const Offset(500, 300),
          step: const Offset(-4, 0),
          moves: 24,
          still: delay,
          repeat: repeat,
        );
        final flip = delay <= 16000 || (!repeat && delay <= 40000);
        expect(pg.page, flip ? 3 : 2, reason: '停留 $delay，重送 $repeat');
      }
    }
  });

  testWidgets('停住才放開，留在原處', (tester) async {
    for (var phase = 0; phase < 8; phase += 2) {
      for (final (label, distances, still, repeat) in [
        ('不再送觸控', slowing, 50000, false),
        ('緩慢停住後放手', [...slowing, .1, .1, .1], 23000, false),
        ('短暫按停並重送座標', List.filled(24, 8.0), 30000, true),
        ('重複送同一個位置', slowing, 34000, true),
        (
          '越走越慢到停',
          const <double>[30, 20, 9, 3, 1, .3, .1, .1, .1],
          1000,
          false,
        ),
        ('快速拖動後停住', List.filled(30, 8.0), 50000, false),
      ]) {
        final path = await slide(
          tester,
          distances,
          phase: phase,
          still: still,
          repeat: repeat,
        );
        expectForward(path, reason: label);
        final finger = distances.reduce((a, b) => a + b);
        final limit = repeat || distances.last < 1 ? 0 : 4.5;
        expect(
          path.last,
          lessThan(finger + limit + .001),
          reason: '$label，相位 $phase',
        );
        // 畫面走完手指的路之後沒有再動。
        final done = distances.length + still ~/ _touch + 4;
        expect(
          path.last,
          closeTo(path[done], .001),
          reason: '$label，相位 $phase',
        );
      }
    }
  });

  group('放手的速度', () {
    /// 每 8 毫秒走 [steps] 的一步，回傳放開時的速度。
    Future<Offset> release(
      WidgetTester tester,
      List<Offset> steps, {
      bool cancel = false,
      PointerDeviceKind kind = PointerDeviceKind.touch,
      Velocity estimated = Velocity.zero,
    }) async {
      Offset? speed;
      void read(PointerEvent _) =>
          speed = TouchRelease.velocityOr(estimated).pixelsPerSecond;
      await tester.pumpWidget(
        Listener(
          behavior: HitTestBehavior.opaque,
          onPointerUp: read,
          onPointerCancel: read,
        ),
      );
      final finger = TestPointer(tester.nextPointer, kind);
      final binding = tester.binding;
      var at = const Offset(300, 300);
      binding.handlePointerEvent(finger.down(at));
      for (var i = 0; i < steps.length; i++) {
        at += steps[i];
        binding.handlePointerEvent(
          finger.move(at, timeStamp: Duration(milliseconds: 8 * (i + 1))),
        );
      }
      final end = Duration(milliseconds: 8 * steps.length + 1);
      binding.handlePointerEvent(
        cancel ? finger.cancel(timeStamp: end) : finger.up(timeStamp: end),
      );
      await tester.pump(_frame);
      await tester.pump(_frame * 4);
      return speed!;
    }

    testWidgets('兩軸分開算，減速的不反向，等速的不變', (tester) async {
      for (final sign in [-1.0, 1.0]) {
        final speed = await release(tester, [
          for (final dx in slowing) Offset(sign * dx, 4),
        ]);
        expect(speed.dx * sign, closeTo(125, 1));
        expect(speed.dy, closeTo(500, 1));
        // 途中或最後微微偏回一點，不能因此整段倒滑。
        for (final i in [8, slowing.length - 1]) {
          final wobble = [...slowing]..[i] = -.1;
          final speed = await release(tester, [
            for (final dx in wobble) Offset(sign * dx, 4),
          ]);
          expect(speed.dx * sign, greaterThan(0));
        }
      }
    });

    testWidgets('最後真的往回拉，就往回滑', (tester) async {
      final speed = await release(tester, [
        for (final dx in [20, 20, 20, 20, 20, 20, 20, 10, 3, -4, -12, -20])
          Offset(dx.toDouble(), 0),
      ]);
      expect(speed.dx, lessThan(-1000));
    });

    testWidgets('還在加速時放開，保留甩出去的力道，但不超過一半', (tester) async {
      Future<double> push(List<double> steps) async =>
          (await release(tester, [for (final dx in steps) Offset(dx, 0)])).dx;
      final speeding = await push([1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]);
      expect(speeding, greaterThan(1400));
      expect(speeding, lessThan(1700));
      final jerk = await push([1, 1, 1, 1, 1, 1, 1, 1, 1, 6, 9, 12]);
      expect(jerk, greaterThan(1100));
      expect(jerk, lessThan(1125 * 1.5 + 1));
    });

    testWidgets('系統收走時沒有速度，不是觸控時照原本的', (tester) async {
      const other = Velocity(pixelsPerSecond: Offset(700, 0));
      final steps = List.filled(12, const Offset(8, 0));
      expect(
        await release(tester, steps, cancel: true, estimated: other),
        Offset.zero,
      );
      expect(
        await release(
          tester,
          steps,
          kind: PointerDeviceKind.stylus,
          estimated: other,
        ),
        other.pixelsPerSecond,
      );
    });
  });

  testWidgets('放在縮放過的畫面裡，照縮放後的距離滑', (tester) async {
    Future<double> run(ScrollBehavior behavior) async {
      tester.view.display.refreshRate = 120;
      addTearDown(tester.view.display.reset);
      final list = ScrollController(initialScrollOffset: 2000);
      addTearDown(list.dispose);
      await tester.pumpWidget(
        MaterialApp(
          key: UniqueKey(),
          scrollBehavior: behavior,
          home: Transform.scale(
            scale: 2,
            child: ListView.builder(
              controller: list,
              itemExtent: 50,
              itemBuilder: (_, i) => Text('$i'),
            ),
          ),
        ),
      );
      return (await _drag(tester, () => list.offset)).last;
    }

    expect(
      await run(const AppScrollBehavior()),
      closeTo(await run(const MaterialScrollBehavior()), .01),
    );
  });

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

    testWidgets('放開前系統又送了一次同樣的位置', (tester) async {
      for (var phase = 0; phase < 8; phase++) {
        final path = await fling(
          tester,
          phase: phase,
          still: 9000,
          repeat: true,
        );
        // 重複的位置讓滑行起步慢一點，但不能先短一格又變長。
        for (var i = 20; i < 50; i++) {
          final step = path[i] - path[i - 1];
          final next = path[i + 1] - path[i];
          expect(step, greaterThan(next * .98), reason: '相位 $phase，第 $i 格');
        }
      }
    });

    testWidgets('條漫', (tester) async {
      for (var phase = 0; phase < 8; phase++) {
        final position = await openComic(tester);
        final path = await _drag(tester, () => position.pixels, phase: phase);
        expect(_shortest(path), greaterThan(.8), reason: '相位 $phase');
      }
    });
  });

  testWidgets('條漫減速但還在移動時放開，接著往同一邊滑', (tester) async {
    final position = await openComic(tester);
    final start = position.pixels;
    final path = await _drag(
      tester,
      () => position.pixels,
      moves: slowing.length,
      distances: slowing,
      step: const Offset(0, -1),
    );
    expectForward(path);
    expect(path.last - start, greaterThan(slowed - kTouchSlop + 1));
  });

  group('觸控被系統收走，停在原地', () {
    /// 手指走過的路走完之後，又多捲了多少。
    double beyond(List<double> path) => path.last - path[32];

    for (final (name, physics) in [
      ('一般清單', null),
      ('閱讀器', const ReaderScrollPhysics()),
      ('會回彈的清單', const ReleaseFlingPhysics(parent: BouncingScrollPhysics())),
    ]) {
      testWidgets(name, (tester) async {
        final list = await open(tester, physics: physics);
        final path = await _drag(tester, () => list.offset, cancel: true);
        expect(path[32], greaterThan(2100));
        expect(beyond(path), 0);
      }, variant: TargetPlatformVariant.mobile());
    }

    testWidgets('條漫', (tester) async {
      final position = await openComic(tester);
      final path = await _drag(tester, () => position.pixels, cancel: true);
      expect(beyond(path), 0);
    });

    testWidgets('App 自己取消的也一樣', (tester) async {
      final list = await open(tester);
      final path = await _drag(
        tester,
        () => list.offset,
        release: tester.binding.cancelPointer,
      );
      expect(beyond(path), 0);
    });

    testWidgets('左右換頁還沒過半，回到原本那一頁', (tester) async {
      final controller = await openPages(tester);
      final start = controller.offset;
      await _drag(
        tester,
        () => controller.offset,
        from: const Offset(500, 300),
        step: const Offset(-8, 0),
        cancel: true,
      );
      expect(controller.offset, start);
    });

    testWidgets('拉過頭的照樣彈回來', (tester) async {
      final list = await open(
        tester,
        physics: const ReleaseFlingPhysics(parent: BouncingScrollPhysics()),
      );
      list.jumpTo(0);
      final path = await _drag(
        tester,
        () => list.offset,
        step: const Offset(0, 8),
        from: const Offset(200, 100),
        cancel: true,
      );
      expect(path[31], lessThan(-20));
      expect(path.last, 0);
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
    Future<List<double>> run(ScrollBehavior behavior) async {
      final controller = await openPages(tester, behavior: behavior);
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

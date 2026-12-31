import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/input/native_touch.dart';

final class _Binding extends AutomatedTestWidgetsFlutterBinding
    with NativeTouchBinding {
  int frames = 0;

  /// 畫面的時鐘比觸控的快多少（iPhone 睡眠過後）。
  Duration slept = Duration.zero;

  @override
  int touchTime(int start) {
    final now = clock.now().microsecondsSinceEpoch;
    return appleTouchTime(
      start,
      awake: now,
      sinceBoot: now + slept.inMicroseconds,
    );
  }

  @override
  void handleBeginFrame(Duration? rawTimeStamp) {
    frames++;
    super.handleBeginFrame(rawTimeStamp == null ? null : rawTimeStamp + slept);
  }
}

const _frame = Duration(microseconds: 8333);

TouchTrack _track() => TouchTrack(const PointerDownEvent());

PointerMoveEvent _at(int ms, double y) => PointerMoveEvent(
  timeStamp: Duration(milliseconds: ms),
  position: Offset(0, y),
);

double? _y(PointerMoveEvent? event) => event?.position.dy;

void main() {
  final binding = _Binding();

  group('一格開始時手指的位置', () {
    test('取開始畫之前 12 毫秒，在前後兩筆之間', () {
      final track = _track()
        ..add(_at(8, 8))
        ..add(_at(16, 16));
      final event = track.sample(24000)!;
      expect(event.position.dy, closeTo(12, 1e-9));
      expect(event.timeStamp, const Duration(milliseconds: 12));
      expect(event.delta.dy, closeTo(12, 1e-9));
      expect(track.hasLater, isTrue);
    });

    test('走到最新的座標為止，不往前猜', () {
      final track = _track()
        ..add(_at(8, 8))
        ..add(_at(16, 16));
      expect(_y(track.sample(40000)), 16);
      expect(track.hasLater, isFalse);
      expect(track.sample(48000), isNull);
      track
        ..add(_at(24, 8))
        ..add(_at(32, 0));
      expect(_y(track.sample(40000)), 4);
      expect(_y(track.sample(48000)), 0);
    });

    /// 每秒拖 [speed]，手指每筆最多晃 [shake]，每格走的距離平均偏離多少。
    double unevenness(double speed, {double shake = 0}) {
      final random = math.Random(3);
      final track = _track();
      double at(int us) => us * speed * 1e-6;
      var next = 1, last = 0.0, sum = 0.0, count = 0;
      for (var frame = 100000; frame < 3000000; frame += 8258) {
        // 每秒 120 筆，晚 3 毫秒送到，時間只記到整毫秒。
        while (next * 8333 + 3000 <= frame) {
          final us = next++ * 8333;
          final off = (random.nextDouble() * 2 - 1) * shake;
          track.add(_at(us ~/ 1000, at(us) + off));
        }
        final y = track.sample(frame)?.position.dy ?? last;
        if (frame > 100000) {
          sum += math.pow(y - last - at(8258), 2);
          count++;
        }
        last = y;
      }
      return math.sqrt(sum / count);
    }

    test('等速拖動時，觸控時間只記到整毫秒也走得均勻', () {
      // 只看前後兩筆是 0.156。
      expect(unevenness(480), lessThan(.135));
    });

    test('手指微微晃動，不會直接變成文字的抖動', () {
      // 只看前後兩筆是 0.111。
      expect(unevenness(0, shake: .2), lessThan(.1));
    });

    test('密集觸控中有一筆微抖，等速拖動仍照原本的時刻走，放手不丟最後一段', () {
      final track = _track()
        ..add(_at(4, 4))
        ..add(_at(8, 8))
        ..add(_at(12, 12.3))
        ..add(_at(16, 16));
      final move = track.sample(22000)!;
      expect(move.timeStamp, const Duration(milliseconds: 10));
      expect(move.position.dy, closeTo(10, 1e-9));
      expect(move.delta.dy + track.finish()!.delta.dy, closeTo(16, 1e-9));
      expect(track.hasLater, isFalse);
    });

    test('手指微微退回時，只在前後兩筆之間', () {
      final track = _track()
        ..add(_at(8, 1))
        ..add(_at(16, 2))
        ..add(_at(24, 1.8));
      expect(_y(track.sample(29000)), inInclusiveRange(1.8, 2));
    });

    test('突然轉向時，照前後兩筆走', () {
      final track = _track()
        ..add(_at(8, 20))
        ..add(_at(16, 40))
        ..add(_at(24, 20));
      expect(_y(track.sample(32000)), closeTo(30, 1e-9));
    });

    test('按下的同一毫秒就移動，也走得到', () {
      final track = _track()..add(_at(0, 3));
      expect(_y(track.sample(20000)), 3);
      expect(track.hasLater, isFalse);
    });

    test('放開前走到最後的位置，每段位移加起來等於手指走的距離', () {
      final track = _track();
      var sum = 0.0;
      for (var i = 1; i <= 20; i++) {
        track.add(_at(i * 4, i * 3.0));
        if (i.isEven) sum += track.sample(i * 4000 + 1000)?.delta.dy ?? 0;
      }
      track.add(_at(84, 70));
      sum += track.finish()!.delta.dy;
      expect(sum, closeTo(70, 1e-9));
    });

    test('觸控和畫面的時鐘對不起來時，直接用最新的位置', () {
      final track = _track()..add(_at(5000, 9));
      expect(_y(track.sample(16000)), 9);
    });
  });

  group('iPhone 的一格開始時刻換成觸控的時鐘', () {
    test('扣掉手機睡眠的時間', () {
      expect(appleTouchTime(9000500, awake: 1000, sinceBoot: 9001000), 500);
    });

    test('螢幕實際只有 60 Hz、回報 120 Hz 時，不超過現在', () {
      // 這一格從 1000000 開始，16.7 毫秒後顯示，剛開始畫 0.3 毫秒。
      const start = 1000000 + 16667 - 8333;
      expect(
        appleTouchTime(start, awake: 1000300, sinceBoot: 1000300),
        1000300,
      );
    });
  });

  group('接上捲動', () {
    late ScrollController controller;
    late TestPointer finger;
    var y = 0.0;

    Duration now() =>
        Duration(microseconds: binding.clock.now().microsecondsSinceEpoch);

    Future<void> open(WidgetTester tester) async {
      tester.view.display.refreshRate = 120;
      addTearDown(tester.view.display.reset);
      controller = ScrollController(initialScrollOffset: 2000);
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: ListView.builder(
            controller: controller,
            itemExtent: 50,
            itemBuilder: (_, i) => Text('$i'),
          ),
        ),
      );
      finger = TestPointer(tester.nextPointer);
      y = 300;
      binding
        ..handlePointerEvent(finger.addPointer(location: Offset(200, y)))
        ..handlePointerEvent(finger.down(Offset(200, y), timeStamp: now()));
    }

    /// 每格送一筆觸控。
    Future<void> drag(WidgetTester tester, int count, double step) async {
      for (var i = 0; i < count; i++) {
        y -= step;
        binding.handlePointerEvent(
          finger.move(Offset(200, y), timeStamp: now()),
        );
        await tester.pump(_frame);
      }
    }

    testWidgets('只有派送手指位移時才有這一格的開始時間', (tester) async {
      await open(tester);
      final starts = <int?>[];
      controller.addListener(
        () => starts.add(NativeTouchBinding.samplingStart),
      );
      await drag(tester, 12, 8);
      expect(starts, isNotEmpty);
      expect(starts, everyElement(isNotNull));
      expect(NativeTouchBinding.samplingStart, isNull);
      binding.handlePointerEvent(finger.cancel(timeStamp: now()));
      await tester.pumpAndSettle();
      controller.jumpTo(2000);
      expect(starts.last, isNull);
    });

    testWidgets('等速拖動時，和手指走一樣遠', (tester) async {
      await open(tester);
      await drag(tester, 30, 4);
      final start = controller.offset, from = y;
      await drag(tester, 30, 4);
      expect(controller.offset - start, closeTo(from - y, .5));
      // 開始拖動前的一小段用來分辨點按，不算落後。
      expect(controller.offset - 2000, greaterThan(300 - y - kTouchSlop - 12));
      binding.handlePointerEvent(finger.cancel(timeStamp: now()));
      await tester.pumpAndSettle();
    });

    testWidgets('手機睡眠過後，畫面與觸控的時鐘差很多也一樣跟手', (tester) async {
      Future<List<double>> run(Duration slept) async {
        binding.slept = slept;
        addTearDown(() => binding.slept = Duration.zero);
        await open(tester);
        final path = <double>[];
        // 快慢不一，取到不同時刻的結果才分得出來。
        for (var i = 0; i < 40; i++) {
          await drag(tester, 1, i % 5 + 2);
          path.add(controller.offset);
        }
        binding.handlePointerEvent(finger.cancel(timeStamp: now()));
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox());
        return path;
      }

      final awake = await run(Duration.zero);
      expect(await run(const Duration(hours: 9)), awake);
    }, variant: TargetPlatformVariant.mobile());

    testWidgets('停住再放開，不會自己滑出去', (tester) async {
      await open(tester);
      await drag(tester, 30, 8);
      // 手指停住後，系統不再送觸控。
      for (var i = 0; i < 30; i++) {
        await tester.pump(_frame);
      }
      final stopped = controller.offset;
      binding.handlePointerEvent(finger.up(timeStamp: now()));
      await tester.pumpAndSettle();
      expect(controller.offset, stopped);
    });

    testWidgets('甩出後繼續滑', (tester) async {
      await open(tester);
      await drag(tester, 30, 8);
      final left = controller.offset;
      binding.handlePointerEvent(finger.up(timeStamp: now()));
      await tester.pumpAndSettle();
      expect(controller.offset, greaterThan(left + 50));
    });

    testWidgets('快速拖動時放手，不會跳一大步', (tester) async {
      await open(tester);
      await drag(tester, 30, 20);
      final steps = <double>[];
      var last = controller.offset;
      binding
        ..handlePointerEvent(finger.up(timeStamp: now()))
        ..handlePointerEvent(finger.removePointer(timeStamp: now()));
      for (var i = 0; i < 12; i++) {
        await tester.pump(_frame);
        steps.add(controller.offset - last);
        last = controller.offset;
      }
      expect(steps.every((step) => step >= 0 && step < 21), isTrue);
      expect(steps.last, greaterThan(15));
      await tester.pumpAndSettle();
    });

    testWidgets('手指微微晃動，在長按門檻前放開，不算長按', (tester) async {
      var taps = 0, holds = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => taps++,
            onLongPress: () => holds++,
          ),
        ),
      );
      const at = Offset(200, 300);
      final finger = TestPointer(tester.nextPointer);
      binding
        ..handlePointerEvent(finger.addPointer(location: at))
        ..handlePointerEvent(finger.down(at, timeStamp: now()));
      await tester.pump(kLongPressTimeout - const Duration(milliseconds: 4));
      binding
        ..handlePointerEvent(
          finger.move(at + const Offset(0, 2), timeStamp: now()),
        )
        ..handlePointerEvent(finger.up(timeStamp: now()));
      await tester.pump(const Duration(milliseconds: 100));
      expect((taps, holds), (1, 0));
    });

    testWidgets('放手還沒走完就再按下，接得住', (tester) async {
      await open(tester);
      await drag(tester, 30, 20);
      final again = TestPointer(tester.nextPointer);
      binding
        ..handlePointerEvent(finger.up(timeStamp: now()))
        ..handlePointerEvent(finger.removePointer(timeStamp: now()))
        ..handlePointerEvent(again.addPointer(location: const Offset(200, 300)))
        ..handlePointerEvent(
          again.down(const Offset(200, 300), timeStamp: now()),
        );
      await tester.pump(_frame);
      final held = controller.offset;
      await tester.pump(const Duration(milliseconds: 100));
      expect(controller.offset, held);
      binding.handlePointerEvent(again.up(timeStamp: now()));
      await tester.pumpAndSettle();
    });

    testWidgets('手指按著不動時不要求畫面', (tester) async {
      await open(tester);
      await drag(tester, 20, 4);
      await drag(tester, 4, 0);
      final frames = binding.frames;
      await drag(tester, 60, 0);
      expect(binding.frames, frames);
      binding.handlePointerEvent(finger.cancel(timeStamp: now()));
      await tester.pumpAndSettle();
    });
  });
}

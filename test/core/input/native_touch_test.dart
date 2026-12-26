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
    test('後面還有座標時，取開始畫之前 5 毫秒', () {
      final track = _track()
        ..add(_at(8, 8))
        ..add(_at(16, 16));
      final event = track.sample(17000)!;
      expect(event.position.dy, closeTo(12, 1e-9));
      expect(event.timeStamp, const Duration(milliseconds: 12));
      expect(event.delta.dy, closeTo(12, 1e-9));
      expect(track.hasLater, isTrue);
    });

    test('還沒收到後面的座標時，最多往前推半個間隔，不超過 8 毫秒', () {
      final near = _track()
        ..add(_at(8, 8))
        ..add(_at(16, 16));
      expect(_y(near.sample(40000)), closeTo(20, 1e-9));
      final far = _track()
        ..add(_at(1, 1))
        ..add(_at(20, 20));
      expect(_y(far.sample(60000)), closeTo(28, 1e-9));
    });

    test('兩筆隔太近或太久時不往前推', () {
      final near = _track()
        ..add(_at(15, 15))
        ..add(_at(16, 16));
      expect(_y(near.sample(40000)), 16);
      final far = _track()..add(_at(30, 30));
      expect(_y(far.sample(60000)), 30);
    });

    test('沒有新的觸控就不再往前推', () {
      final track = _track()
        ..add(_at(8, 8))
        ..add(_at(16, 16));
      expect(track.sample(30000), isNotNull);
      expect(track.hasLater, isFalse);
      expect(track.sample(38000), isNull);
      expect(track.finish()?.delta ?? Offset.zero, Offset.zero);
    });

    test('往前推之後手指停住，不倒退', () {
      final track = _track()
        ..add(_at(8, 8))
        ..add(_at(16, 16));
      final shown = _y(track.sample(30000));
      track
        ..add(_at(24, 16))
        ..add(_at(32, 16));
      expect(track.hasLater, isFalse);
      expect(_y(track.sample(33000)) ?? shown, shown);
      expect(_y(track.sample(41000)) ?? shown, shown);
      expect(_y(track.finish()) ?? shown, shown);
    });

    test('往前推之後手指往回，跟著回來', () {
      final track = _track()
        ..add(_at(8, 8))
        ..add(_at(16, 16));
      track.sample(30000);
      track
        ..add(_at(24, 8))
        ..add(_at(32, 0));
      expect(_y(track.sample(37000)), 0);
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

    testWidgets('拖動時落後手指不到一格', (tester) async {
      await open(tester);
      await drag(tester, 30, 4);
      final start = controller.offset, from = y;
      await drag(tester, 30, 4);
      expect(controller.offset - start, closeTo(from - y, .5));
      // 開始拖動前的一小段用來分辨點按，不算落後。
      expect(controller.offset - 2000, greaterThan(300 - y - kTouchSlop - 8));
      binding.handlePointerEvent(finger.cancel(timeStamp: now()));
      await tester.pumpAndSettle();
    });

    testWidgets('手機睡眠過後，畫面與觸控的時鐘差很多也一樣跟手', (tester) async {
      Future<List<double>> run(Duration slept) async {
        binding.slept = slept;
        addTearDown(() => binding.slept = Duration.zero);
        await open(tester);
        final path = <double>[];
        // 快慢不一，往前推和照座標取的結果才分得出來。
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

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/navigation/still_work.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';

void main() {
  const frame = Duration(milliseconds: 16);
  final gap = AppMotion.stillGap + frame;

  /// 排 [count] 件，做了幾件記在回傳的清單。
  List<int> queue(int count, {bool settled = false, Duration? atMost}) {
    final done = <int>[];
    for (var i = 0; i < count; i++) {
      void job() {
        done.add(i);
        WidgetsBinding.instance.scheduleFrame();
      }

      StillWork.instance.add(job, settled: settled, atMost: atMost);
      addTearDown(() => StillWork.instance.remove(job));
    }
    return done;
  }

  testWidgets('靜止一段才開始，一幀做一件，照順序', (tester) async {
    await tester.pumpWidget(const SizedBox());
    final done = queue(3);
    expect(done, isEmpty);
    await tester.pump(gap);
    for (var i = 0; i < 6; i++) {
      final before = done.length;
      await tester.pump(frame);
      expect(done.length - before, lessThanOrEqualTo(1));
    }
    expect(done, [0, 1, 2]);
  });

  testWidgets('已知停住的不等；別的工作排在前面也一樣', (tester) async {
    await tester.pumpWidget(const SizedBox());
    final waiting = queue(1);
    final settled = queue(2, settled: true);
    for (var i = 0; i < 3; i++) {
      await tester.pump(frame);
    }
    expect(settled, [0, 1]);
    expect(waiting, isEmpty);
    await tester.pump(gap);
    await tester.pump(frame);
    expect(waiting, [0]);
  });

  testWidgets('手指按著不做，放開再靜止一段才接著做', (tester) async {
    await tester.pumpWidget(const SizedBox.expand());
    final done = queue(3, settled: true);
    final before = done.length;
    expect(before, lessThan(3));
    final gesture = await tester.startGesture(const Offset(50, 50));
    for (var i = 0; i < 60; i++) {
      await tester.pump(frame);
    }
    expect(done, hasLength(before));
    await gesture.up();
    await tester.pump(frame);
    expect(done, hasLength(before));
    await tester.pump(gap);
    for (var i = 0; i < 3; i++) {
      await tester.pump(frame);
    }
    expect(done, [0, 1, 2]);
  });

  testWidgets('動畫在播不做，播完才做', (tester) async {
    await tester.pumpWidget(
      TweenAnimationBuilder(
        tween: Tween(begin: 0.0, end: 1.0),
        duration: const Duration(milliseconds: 480),
        builder: (_, _, _) => const SizedBox(),
      ),
    );
    await tester.pump(frame);
    final done = queue(1);
    for (var i = 0; i < 25; i++) {
      await tester.pump(frame);
    }
    expect(done, isEmpty);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(gap);
    await tester.pump(gap);
    expect(done, [0]);
  });

  testWidgets('動畫一直在播：訂了最長等待的到期才做，一幀一件；沒訂的不做', (tester) async {
    await tester.pumpWidget(
      const Center(
        child: CircularProgressIndicator(
          color: Colors.black,
          backgroundColor: Colors.white,
        ),
      ),
    );
    await tester.pump(frame);
    const limit = Duration(milliseconds: 320);
    final endless = queue(1);
    final limited = queue(3, atMost: limit);
    for (var i = 0; i < limit.inMilliseconds ~/ frame.inMilliseconds; i++) {
      await tester.pump(frame);
      expect(limited, isEmpty, reason: '第 $i 幀還沒到期');
    }
    for (var i = 0; i < 6; i++) {
      final before = limited.length;
      await tester.pump(frame);
      expect(limited.length - before, lessThanOrEqualTo(1));
    }
    expect(limited, [0, 1, 2]);
    expect(endless, isEmpty);

    // 動畫沒了，沒訂的那一件照常輪到。
    await tester.pumpWidget(const SizedBox());
    await tester.pump(frame);
    await tester.pump(gap);
    expect(endless, [0]);
  });

  testWidgets('動畫一直在播時手指按著：到期也不做，放開後重新等滿', (tester) async {
    await tester.pumpWidget(
      const Center(
        child: CircularProgressIndicator(
          color: Colors.black,
          backgroundColor: Colors.white,
        ),
      ),
    );
    await tester.pump(frame);
    const limit = Duration(milliseconds: 320);
    final done = queue(1, atMost: limit);
    final gesture = await tester.startGesture(const Offset(50, 50));
    for (var i = 0; i < 60; i++) {
      await tester.pump(frame);
    }
    expect(done, isEmpty, reason: '手指按著');
    await gesture.up();
    for (var i = 0; i < limit.inMilliseconds ~/ frame.inMilliseconds; i++) {
      await tester.pump(frame);
      expect(done, isEmpty, reason: '放開後第 $i 幀');
    }
    await tester.pump(gap);
    await tester.pump(frame);
    expect(done, [0]);
  });

  testWidgets('拿掉的不做，也不留計時器', (tester) async {
    await tester.pumpWidget(const SizedBox());
    var ran = false;
    void job() => ran = true;
    StillWork.instance.add(job);
    StillWork.instance.remove(job);
    await tester.pump(gap);
    expect(ran, isFalse);
  });
}

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/input/native_touch.dart';
import 'package:night_reader/shared/widgets/app_scroll_behavior.dart';
import 'package:night_reader/shared/widgets/lists/list_swap.dart';

/// 引擎給的是這一格預計顯示的時刻，比開始畫的時刻晚一格。
final class _Binding extends AutomatedTestWidgetsFlutterBinding
    with NativeTouchBinding {
  @override
  void handleBeginFrame(Duration? rawTimeStamp) => super.handleBeginFrame(
    rawTimeStamp == null ? null : rawTimeStamp + _frame,
  );
}

const _frame = Duration(microseconds: 8333);

/// 手指拖到一半清單換了結果，放手後的手感和平常一樣（[AppScrollBehavior]）。
void main() {
  _Binding();

  /// 每一筆觸控走 [steps] 點，拖到一半換一份清單（[swap]），走完放開，逐格記下
  /// 捲到哪裡、第幾格換上。[phase] 是把一格分成八份的第幾份，[swapFrom] 是第幾
  /// 格起要換，[still] 是走完多久才放開（微秒）。
  Future<({List<double> path, int swappedAt, bool beforeLift})> drag(
    WidgetTester tester,
    List<double> steps, {
    required int phase,
    bool swap = true,
    int swapFrom = 6,
    int still = 1000,
  }) async {
    tester.view.display.refreshRate = 120;
    addTearDown(tester.view.display.reset);
    final view = ValueNotifier('甲');
    addTearDown(view.dispose);
    var swaps = 0;
    var swapped = 0;
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        scrollBehavior: const AppScrollBehavior(),
        home: ValueListenableBuilder(
          valueListenable: view,
          builder: (context, name, _) => ListSwap(
            view: name,
            onSwapped: () => swaps++,
            builder: (context, controller) => ListView.builder(
              controller: controller,
              itemExtent: 50,
              itemCount: 400,
              itemBuilder: (_, i) => ListSwapSlot(
                placeholderBuilder: (_) => const SizedBox.expand(),
                child: Text('$name$i'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    ScrollPosition position() =>
        PrimaryScrollController.of(tester.element(find.byType(ListSwap)))
            .position;
    position().jumpTo(5000);
    await tester.pumpAndSettle();

    final binding = tester.binding;
    final finger = TestPointer(tester.nextPointer);
    final start = binding.clock.now().microsecondsSinceEpoch;
    // 觸控晚 3 毫秒送到。
    void at(int us, void Function(Duration stamp) send) => Timer(
      Duration(microseconds: us + 3000),
      () => send(Duration(microseconds: start + us)),
    );
    var where = const Offset(200, 500);
    binding.handlePointerEvent(finger.addPointer(location: where));
    at(0, (t) => binding.handlePointerEvent(finger.down(where, timeStamp: t)));
    for (final (i, step) in steps.indexed) {
      at((i + 1) * _frame.inMicroseconds, (t) {
        where += Offset(0, -step);
        binding.handlePointerEvent(finger.move(where, timeStamp: t));
      });
    }
    at(steps.length * _frame.inMicroseconds + still, (t) {
      swapped = swaps;
      binding
        ..handlePointerEvent(finger.up(timeStamp: t))
        ..handlePointerEvent(finger.removePointer(timeStamp: t));
    });
    final path = <double>[];
    var swappedAt = -1;
    await tester.pump(_frame * phase ~/ 8);
    for (var i = 0; i < steps.length + 40; i++) {
      if (i == swapFrom && swap) view.value = '乙';
      await tester.pump(_frame);
      path.add(position().pixels);
      if (swaps == 1 && swappedAt < 0) swappedAt = i;
    }
    await tester.pumpAndSettle();
    return (
      path: path..add(position().pixels),
      swappedAt: swappedAt,
      beforeLift: swapped == 1,
    );
  }

  final steady = [for (var i = 0; i < 40; i++) 8.0];
  // 觸控在螢幕的一格裡從哪個時刻開始，每次拖動都不一樣。
  const phases = [0, 2, 5, 7];

  testWidgets('拖到一半換了清單，甩出去照樣接著滑，不先停一格', (tester) async {
    for (final phase in phases) {
      final (:path, :beforeLift, swappedAt: _) = await drag(
        tester,
        steady,
        phase: phase,
      );
      expect(beforeLift, isTrue, reason: '放手前已經換好');
      // 換上的那一格、放手的那一格都在這一段，本來就只會慢慢變短。
      for (var i = 10; i < 60; i++) {
        final before = path[i - 1] - path[i - 2];
        final step = path[i] - path[i - 1];
        expect(step, greaterThan(before * .8), reason: '相位 $phase，第 $i 幀');
      }
    }
  }, variant: TargetPlatformVariant.mobile());

  testWidgets('手指沒了回報、文字先走時換清單：每一格和沒換清單一樣', (tester) async {
    // 慢慢收尾，放開通知晚到。
    final steps = <double>[
      ...List.filled(17, 6),
      ...[5, 4.2, 3.3, 2.7, 2.2, 1.8, 1.5],
    ];
    var during = 0;
    for (final phase in phases) {
      final plain = await drag(
        tester,
        steps,
        phase: phase,
        still: 38000,
        swap: false,
      );
      // 新的清單一格備一列，叫它換之後十三格才換上。
      for (var from = 9; from < 18; from++) {
        final swapped = await drag(
          tester,
          steps,
          phase: phase,
          still: 38000,
          swapFrom: from,
        );
        // 最後一次移動在第 24 格，放開前都在先走。
        if (swapped.beforeLift && swapped.swappedAt > 25) during++;
        for (final (i, at) in plain.path.indexed) {
          expect(
            swapped.path[i],
            moreOrLessEquals(at, epsilon: .1),
            reason: '相位 $phase，第 ${swapped.swappedAt} 格換上，第 $i 幀',
          );
        }
      }
    }
    expect(during, greaterThan(4), reason: '有踩到先走途中換上的情況');
  }, variant: TargetPlatformVariant.mobile());

  testWidgets('放手剛好碰上換清單的那一格：每一格和沒換清單一樣', (tester) async {
    for (final phase in phases) {
      final (path: _, :swappedAt, beforeLift: _) = await drag(
        tester,
        steady,
        phase: phase,
      );
      for (var count = swappedAt - 3; count <= swappedAt + 2; count++) {
        final steps = steady.sublist(0, count);
        final plain = await drag(tester, steps, phase: phase, swap: false);
        final swapped = await drag(tester, steps, phase: phase);
        expect(swapped.swappedAt, greaterThan(0));
        for (final (i, at) in plain.path.indexed) {
          expect(
            swapped.path[i],
            moreOrLessEquals(at, epsilon: 1),
            reason: '相位 $phase，走 $count 格放手，第 $i 幀',
          );
        }
      }
    }
  }, variant: TargetPlatformVariant.mobile());
}

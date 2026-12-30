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

  /// 每一筆觸控走 [steps] 點，拖到一半換一份清單，走完放開，逐格記下捲到
  /// 哪裡。[phase] 是把一格分成八份的第幾份。
  Future<List<double>> drag(
    WidgetTester tester,
    List<double> steps, {
    required int phase,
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
    at(steps.length * _frame.inMicroseconds + 1000, (t) {
      swapped = swaps;
      binding
        ..handlePointerEvent(finger.up(timeStamp: t))
        ..handlePointerEvent(finger.removePointer(timeStamp: t));
    });
    final path = <double>[];
    await tester.pump(_frame * phase ~/ 8);
    for (var i = 0; i < steps.length + 40; i++) {
      if (i == 6) view.value = '乙';
      await tester.pump(_frame);
      path.add(position().pixels);
    }
    await tester.pumpAndSettle();
    expect(swapped, 1, reason: '放手前已經換好');
    return path..add(position().pixels);
  }

  final steady = [for (var i = 0; i < 40; i++) 8.0];
  // 觸控在螢幕的一格裡從哪個時刻開始，每次拖動都不一樣。
  const phases = [0, 2, 5, 7];

  testWidgets('拖到一半換了清單，甩出去照樣接著滑，不先停一格', (tester) async {
    for (final phase in phases) {
      final path = await drag(tester, steady, phase: phase);
      // 換上的那一格、放手的那一格都在這一段，本來就只會慢慢變短。
      for (var i = 10; i < 60; i++) {
        final before = path[i - 1] - path[i - 2];
        final step = path[i] - path[i - 1];
        expect(step, greaterThan(before * .8), reason: '相位 $phase，第 $i 幀');
      }
    }
  }, variant: TargetPlatformVariant.mobile());
}

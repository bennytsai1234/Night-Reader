import 'dart:ui' show DartPerformanceMode, PointerDeviceKind;

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/animation_latency.dart';

/// 一個由測試控制的動畫，包在 [AnimationLatency] 底下。
class _Host extends StatefulWidget {
  const _Host({required this.onController});

  final ValueChanged<AnimationController> onController;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> with SingleTickerProviderStateMixin {
  late final AnimationController controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 600),
  );

  @override
  void initState() {
    super.initState();
    widget.onController(controller);
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: controller,
    child: const SizedBox(width: 10, height: 10),
  );
}

DartPerformanceMode? _mode() =>
    SchedulerBinding.instance.debugGetRequestedPerformanceMode();

void main() {
  late AnimationController controller;

  Future<void> mount(WidgetTester tester) => tester.pumpWidget(
    AnimationLatency(child: _Host(onController: (c) => controller = c)),
  );

  testWidgets('動畫在播時開著，畫面靜止一段時間才放開', (tester) async {
    await mount(tester);
    expect(_mode(), isNull);

    controller.forward();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(_mode(), DartPerformanceMode.latency);

    await tester.pump(const Duration(milliseconds: 600));
    expect(controller.isCompleted, isTrue);
    // 兩段動畫之間的預留停頓比 settle 短：還開著，下一段接著用。
    await tester.pump(const Duration(milliseconds: 100));
    expect(_mode(), DartPerformanceMode.latency);
    controller.reverse();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 100));
    expect(_mode(), DartPerformanceMode.latency);

    await tester.pump(AppMotion.latencySettle * 2);
    expect(_mode(), isNull);
  });

  testWidgets('循環動畫持續一分鐘，停穩前不放開', (tester) async {
    await mount(tester);
    controller.repeat();
    await tester.pump();
    for (var i = 0; i < 240; i++) {
      await tester.pump(const Duration(milliseconds: 250));
      expect(AnimationLatency.debugHolding, isTrue);
      expect(_mode(), DartPerformanceMode.latency);
    }
    controller.stop();
    await tester.pump(AppMotion.latencySettle * 2);
    expect(_mode(), isNull);
  });

  testWidgets('記憶體不足時立即放開，動畫停穩前不再要求', (tester) async {
    await mount(tester);
    final finish = AnimationLatency.request()!;
    controller.repeat();
    await tester.pump();
    expect(_mode(), DartPerformanceMode.latency);
    tester.binding.handleMemoryPressure();
    expect(_mode(), isNull);
    finish();
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      expect(_mode(), isNull);
    }
    controller.stop();
    await tester.pump(AppMotion.latencySettle * 2);
    controller.forward(from: 0);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(_mode(), DartPerformanceMode.latency);
    controller.stop();
  });

  for (final hidden in [false, true]) {
    testWidgets(hidden ? '記憶體不足後切回仍在播放的畫面，停穩前不重新要求' : '尚未開始動畫時收到記憶體不足，先等停穩', (
      tester,
    ) async {
      await mount(tester);
      if (hidden) {
        controller.repeat();
        await tester.pump();
      }
      tester.binding.handleMemoryPressure();
      if (hidden) {
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        await tester.pump(AppMotion.latencySettle * 3);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
      } else {
        controller.repeat();
      }
      await tester.pump(const Duration(milliseconds: 16));
      expect(AnimationLatency.debugHolding, isFalse);
      controller.stop();
      await tester.pump(AppMotion.latencySettle * 2);
      controller.repeat();
      await tester.pump();
      expect(AnimationLatency.debugHolding, isTrue);
      controller.stop();
    });
  }

  testWidgets('背景收到壓力，回前景準備期間仍讓系統回收，靜止後可再次要求', (tester) async {
    await mount(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleMemoryPressure();
    await tester.pump(AppMotion.latencySettle * 3);
    final finish = AnimationLatency.request()!;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(AppMotion.latencySettle * 2);
    expect(AnimationLatency.debugHolding, isFalse);
    finish();
    await tester.pump(AppMotion.latencySettle);
    controller.repeat();
    await tester.pump();
    expect(AnimationLatency.debugHolding, isTrue);
    controller.stop();
  });

  testWidgets('閒置時重複收到壓力，從最後一次警告起算', (tester) async {
    await mount(tester);
    tester.binding.handleMemoryPressure();
    await tester.pump(AppMotion.latencySettle ~/ 2);
    tester.binding.handleMemoryPressure();
    await tester.pump(AppMotion.latencySettle ~/ 2);
    final finish = AnimationLatency.request()!;
    expect(AnimationLatency.debugHolding, isFalse);
    finish();
    await tester.pump(AppMotion.latencySettle);
    AnimationLatency.request()!();
    expect(AnimationLatency.debugHolding, isTrue);
  });

  testWidgets('退到背景即釋放，回前景仍有動畫再開啟', (tester) async {
    await mount(tester);
    controller.repeat();
    await tester.pump();
    expect(_mode(), DartPerformanceMode.latency);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    expect(_mode(), isNull);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 16));
    expect(_mode(), DartPerformanceMode.latency);
    controller.stop();
  });

  testWidgets('拆掉時放開', (tester) async {
    await mount(tester);
    controller.repeat();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(_mode(), DartPerformanceMode.latency);

    await tester.pumpWidget(const SizedBox());
    expect(_mode(), isNull);
  });

  testWidgets('滑鼠懸停移動不算手指拖著，按著的移動才算', (tester) async {
    await mount(tester);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(const Offset(5, 5));
    tester.binding.scheduleFrame();
    await tester.pump(const Duration(milliseconds: 16));
    await mouse.moveTo(const Offset(9, 9));
    tester.binding.scheduleFrame();
    await tester.pump(const Duration(milliseconds: 16));
    expect(_mode(), isNull);

    await mouse.down(const Offset(9, 9));
    await mouse.moveTo(const Offset(20, 20));
    // 這棵樹沒有東西跟著移動重畫，自己排一幀；真的拖動會讓畫面重畫。
    tester.binding.scheduleFrame();
    await tester.pump(const Duration(milliseconds: 16));
    expect(_mode(), DartPerformanceMode.latency);
    await mouse.up();
    await tester.pump(AppMotion.latencySettle * 2);
    expect(_mode(), isNull);
  });
}

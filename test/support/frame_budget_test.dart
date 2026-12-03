// `frame_budget.dart` 的每幀重建元件數怎麼算，以及 `recordFrames` 不蓋掉
// 測試自己掛的重建回呼（`settings_change_frame_budget_test.dart` 也掛了一個）。

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'frame_budget.dart';

void main() {
  test('摘要列出動畫中的重建元件數與最忙一幀（judged）', () {
    FrameCost frame(
      int index, {
      bool moving = true,
      int rebuilt = 0,
      int oldCollections = 0,
    }) => FrameCost(
      index: index,
      beforeFrame: 100,
      frame: 3000,
      afterFrame: 0,
      async: 0,
      top: const [],
      dirty: const {},
      moving: moving,
      rebuilt: rebuilt,
      oldCollections: oldCollections,
      oldGcMicros: oldCollections * 1000,
    );
    final text = describeFrames('測試', [
      frame(-1, moving: false),
      frame(0),
      frame(1, rebuilt: 201, oldCollections: 2),
      frame(2, rebuilt: 3),
    ]);
    expect(text, contains('最忙一幀（judged）'));
    expect(text, contains('重建元件合計 204 個、最多 201 個（第 1 幀）'));
  });

  testWidgets('整棵子樹每幀重建時，單幀重建數上百', (tester) async {
    final controller = _repeat();
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: AnimatedBuilder(
          animation: controller,
          builder: (context, child) => Transform.translate(
            offset: Offset(controller.value * 20, 0),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [for (var i = 0; i < 200; i++) _Leaf(i)],
            ),
          ),
        ),
      ),
    );
    final costs = await _record(tester, 5);
    controller.dispose();
    final animated = costs.where((c) => c.moving && c.index > 0);
    expect(animated, isNotEmpty);
    expect(animated.map((c) => c.rebuilt), everyElement(greaterThan(100)));
  });

  testWidgets('FadeTransition 包著 RepaintBoundary 的動畫不重建元件', (tester) async {
    final controller = _repeat();
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: FadeTransition(
          opacity: controller,
          child: const RepaintBoundary(
            child: SizedBox(
              width: 40,
              height: 40,
              child: ColoredBox(color: Color(0xff000000)),
            ),
          ),
        ),
      ),
    );
    final costs = await _record(tester, 5);
    controller.dispose();
    expect(costs.where((c) => c.moving && c.index > 0), isNotEmpty);
    expect(costs.map((c) => c.rebuilt), everyElement(0));
  });

  testWidgets('AnimatedBuilder 配 Transform 每幀重建 1 個元件', (tester) async {
    final controller = _repeat();
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: AnimatedBuilder(
          animation: controller,
          builder: (context, child) => Transform.translate(
            offset: Offset(controller.value * 30, 0),
            child: child,
          ),
          child: const SizedBox(
            width: 20,
            height: 20,
            child: ColoredBox(color: Color(0xff336699)),
          ),
        ),
      ),
    );
    final costs = await _record(tester, 5);
    controller.dispose();
    final animated = costs.where((c) => c.moving && c.index > 0);
    expect(animated, isNotEmpty);
    expect(animated.map((c) => c.rebuilt), everyElement(1));
  });

  testWidgets('recordFrames 期間與之後都照樣呼叫原本的重建回呼', (tester) async {
    final previous = debugOnRebuildDirtyWidget;
    addTearDown(() => debugOnRebuildDirtyWidget = previous);
    var calls = 0;
    void hook(Element element, bool builtOnce) => calls++;
    debugOnRebuildDirtyWidget = hook;
    final controller = _repeat();
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: AnimatedBuilder(
          animation: controller,
          builder: (context, child) => Transform.translate(
            offset: Offset(controller.value * 30, 0),
            child: child,
          ),
          child: const SizedBox(width: 20, height: 20),
        ),
      ),
    );
    final before = calls;
    final costs = await _record(tester, 3);
    final during = calls;
    expect(costs, isNotEmpty);
    expect(during, greaterThan(before));
    expect(debugOnRebuildDirtyWidget, same(hook));
    await tester.pump(const Duration(milliseconds: 16));
    expect(calls, greaterThan(during));
    controller.dispose();
  });
}

AnimationController _repeat() => AnimationController(
  vsync: const TestVSync(),
  duration: const Duration(seconds: 4),
)..repeat();

Future<List<FrameCost>> _record(WidgetTester tester, int frames) {
  var remaining = frames;
  return recordFrames(tester, until: () => --remaining <= 0);
}

class _Leaf extends StatelessWidget {
  const _Leaf(this.index);

  final int index;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 2,
    height: 2,
    child: ColoredBox(color: Color(0xff000000 + index)),
  );
}

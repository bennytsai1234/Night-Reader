// `frame_budget.dart` 的每幀重建元件數怎麼算，以及 `recordFrames` 不蓋掉
// 測試自己掛的重建回呼（`settings_change_frame_budget_test.dart` 也掛了一個）；
// 動畫中同步讀寫檔的記錄（`animation_io_guard.dart`）。

import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'animation_io_guard.dart';
import 'frame_budget.dart';
import 'navigation_budget.dart';
import 'progress_writes.dart';

void main() {
  testWidgets('換頁每幀只判斷一次，連續三幀後再觀察兩幀', (tester) async {
    await tester.pumpWidget(const SizedBox());
    var calls = 0;
    final samples = <(int, int)>[];
    final costs = await measureNavigation(
      tester,
      '連續停穩',
      action: () async {},
      settled: () => ++calls >= 3,
      afterFrame: (frame) async => samples.add((frame, calls)),
      tailFrames: 2,
    );
    expect(calls, 5);
    expect(samples, [(0, 1), (1, 2), (2, 3), (3, 4), (4, 5)]);
    expect(costs.map((c) => c.note), ['點下去', '換頁', '換頁', null, null, null]);
  });

  testWidgets('上限最後一幀可以完成，條件未達或尾段不足不能算完成', (tester) async {
    await tester.pumpWidget(const SizedBox());
    Future<List<FrameCost>> sample(int at) {
      var count = 0;
      return recordFrames(
        tester,
        until: () => ++count == at,
        maxFrames: 3,
        tailFrames: 1,
      );
    }

    expect(await sample(2), hasLength(3));
    await expectLater(() => sample(3), throwsA(isA<StateError>()));
    await expectLater(() => sample(4), throwsA(isA<StateError>()));
  });

  group('動畫中的同步讀寫檔', () {
    late String path;
    setUp(() {
      final dir = Directory.systemTemp.createTempSync('sync_io');
      path = '${dir.path}/a.txt';
      File(path).writeAsStringSync('x');
      addTearDown(() => dir.deleteSync(recursive: true));
    });

    testWidgets('記下每一幀的同步讀寫檔：點下去那一下記成 -1，動畫中與靜止時分開', (tester) async {
      final controller = AnimationController(
        vsync: const TestVSync(),
        duration: const Duration(milliseconds: 160),
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: AnimatedBuilder(
            animation: controller,
            builder: (context, child) {
              // 動畫走到一半那一幀讀一次。
              if (controller.value > 0.4 && controller.value < 0.6) {
                File(path).readAsStringSync();
              }
              return Transform.translate(
                offset: Offset(controller.value * 30, 0),
                child: child,
              );
            },
            child: const SizedBox(
              width: 20,
              height: 20,
              child: ColoredBox(color: Color(0xff336699)),
            ),
          ),
        ),
      );
      var remaining = 30;
      var tap = <SyncIoCall>[];
      // 和 measureNavigation、measureActivity 一樣：點下去那一下就在 zone 裡。
      final costs = await SyncIoGuard.run((guard) async {
        File(path).existsSync(); // 點下去那一下
        unawaited(controller.forward());
        tap = [...guard.calls];
        return recordFrames(
          tester,
          until: () => --remaining <= 0,
          onFrame: (frame) async {
            if (frame == 0 || frame == 25) File(path).lengthSync();
          },
        );
      });
      expect(tap.single.frame, -1);
      final io = [
        for (final cost in costs)
          for (final call in cost.syncIo)
            (cost.index, cost.moving, call.operation),
      ];
      expect(io.where((e) => e.$3 == 'existsSync'), isEmpty);
      expect(io, contains((0, true, 'lengthSync')));
      expect(io, contains((25, false, 'lengthSync')));
      final reads = io.where((e) => e.$3 == 'readAsStringSync').toList();
      expect(reads, isNotEmpty);
      expect(reads.every((e) => e.$1 > 0 && e.$2), isTrue);
      final described = [
        for (final cost in costs)
          for (final call in cost.syncIo)
            if (call.operation == 'readAsStringSync') call.describe(),
      ];
      expect(described, hasLength(reads.length));
      expect(described.first, contains('frame_budget_test.dart'));
      expect(
        describeFrames('讀檔', costs),
        contains('動畫中同步讀寫檔 ${reads.length} 次'),
      );
    });
  });

  FrameCost frame(
    int index, {
    bool moving = true,
    String? note,
    int rebuilt = 0,
    int oldCollections = 0,
  }) => FrameCost(
    index: index,
    note: note,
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

  test('書籍表更新沿用幀號，點擊不偏移，重疊的後兩幀只算一次', () {
    final frames = [
      frame(0, note: kProgressWriteNote),
      frame(1, note: '甩動、$kProgressWriteNote'),
      frame(2),
      frame(3),
      frame(4),
    ];
    for (final costs in [
      frames,
      [frame(-1, moving: false), ...frames],
    ]) {
      final summary = describeWriteFrames('測試', costs);
      expect(summary, contains('第 0、1 幀'));
      expect(summary, contains('畫面在動的 4 幀'));
    }
  });

  test('摘要列出動畫中的重建元件數與最忙一幀', () {
    final text = describeFrames('測試', [
      frame(-1, moving: false),
      frame(0),
      frame(1, rebuilt: 201, oldCollections: 2),
      frame(2, rebuilt: 3),
    ]);
    expect(text, contains('操作 3.100ms，第一格 3.100ms，合計 6.200ms'));
    expect(
      describeFrames('靜止', [frame(0, moving: false)]),
      contains('操作未量，第一格 3.100ms'),
    );
    expect(describeFrames('後段', [frame(2)]), isNot(contains('第一格')));
    expect(responseSummary(4000, 4000, frameLimit), isNot(contains('超限')));
    expect(responseSummary(4000, 4001, frameLimit), contains('8.001ms（超限）'));
    expect(responseSummary(0, 8001, frameLimit), contains('8.001ms（超限）'));
    expect(text, contains('靜止時 0 幀'));
    expect(text, contains('最大 3.1ms（第 1 幀）'));
    expect(text, contains('超過 8.0ms 的 0 幀'));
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

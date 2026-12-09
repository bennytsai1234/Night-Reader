// `frame_budget.dart` 的每幀重建元件數怎麼算，以及 `recordFrames` 不蓋掉
// 測試自己掛的重建回呼（`settings_change_frame_budget_test.dart` 也掛了一個）；
// 工作量上限檔（`work_limits.dart`）與動畫中同步讀寫檔的分類
// （`animation_io_guard.dart`）。

import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'animation_io_guard.dart';
import 'frame_budget.dart';
import 'work_limits.dart';

void main() {
  workGateTests();

  test('摘要列出動畫中的重建元件數與最忙一幀', () {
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

/// 上限檔的讀寫與比對（`work_limits.dart`）、動畫中同步讀寫檔的分類
/// （`animation_io_guard.dart`）。
void workGateTests() {
  FrameWork work(Map<String, int> peaks, {int frames = 10}) => FrameWork(
    frames: frames,
    peaks: {for (final e in peaks.entries) e.key: (e.value, 3)},
    totals: {for (final e in peaks.entries) e.key: e.value + 50},
  );

  group('工作量上限', () {
    test('超過上限時訊息寫出哪一段、哪一項、第幾幀、上限與實際', () {
      final failures = workFailures(
        '「t／換頁」',
        work({'rebuilt': 40, 'painted': 10}),
        {'rebuilt': 32, 'painted': 12},
      );
      expect(failures, ['「t／換頁」：動畫中第 3 幀重建 40 個，上限 32（$workLimitsPath）']);
    });

    test('上限檔缺這一段、缺一項、多一項都失敗並提示 update', () {
      expect(
        workFailures('w', work({'rebuilt': 1}), null).single,
        contains('FRAME_GATE=update'),
      );
      expect(
        workFailures('w', work({'rebuilt': 1, 'painted': 1}), {'rebuilt': 3}),
        [contains('沒有「重畫」')],
      );
      expect(
        workFailures('w', work({'rebuilt': 1}), {'rebuilt': 3, 'laidOut': 3}),
        [contains('多出「laidOut」')],
      );
    });

    test('測試結束時上限檔多出這次沒量到的段落、或沒有這個測試都失敗', () {
      expect(keyFailures('t', ['a'], null).single, contains('沒有這個測試'));
      expect(keyFailures('t', ['a'], {'a': {}, 'b': {}}), [
        contains('「t／b」：上限檔多出這一段'),
      ]);
      expect(keyFailures('t', ['a', 'b'], {'a': {}, 'b': {}}), isEmpty);
    });

    test('量不到時失敗：動畫中 0 幀、整個測試某一項都是 0', () {
      expect(workFailures('w', work({}, frames: 0), {}), [contains('動畫中 0 幀')]);
      // 動畫只改圖層，整段都沒排版：這一段照常比。
      final layerOnly = FrameWork(
        frames: 5,
        peaks: const {'laidOut': (0, 1)},
        totals: const {'laidOut': 0},
      );
      expect(workFailures('w', layerOnly, {'laidOut': 2}), isEmpty);
      final other = FrameWork(
        frames: 5,
        peaks: const {'laidOut': (4, 1)},
        totals: const {'laidOut': 30},
      );
      expect(hookFailures('t', [layerOnly, other]), isEmpty);
      // 整個測試每一段都是 0：勾子沒接上。
      expect(hookFailures('t', [layerOnly, layerOnly]), [contains('計數沒接上')]);
    });

    test('不擋的段落不比，update 與 widen 也不覆寫', () {
      const entry = {unguardedKey: '理由'};
      expect(workFailures('w', work({}, frames: 0), entry), isEmpty);
      final section = updatedSection(
        {
          'a': entry,
          'b': {'rebuilt': 50},
        },
        {
          'a': {'rebuilt': 9},
          'b': {'rebuilt': 10},
        },
        widen: false,
      );
      expect(section['a'], entry);
      // update：變少也照新的收緊。
      expect(section['b'], {'rebuilt': withMargin(10)});
    });

    test('沒有動畫的段落：一直沒有動畫才通過，update 時照舊', () {
      const entry = {staticKey: '理由'};
      expect(workFailures('w', work({}, frames: 0), entry), isEmpty);
      expect(workFailures('w', work({'rebuilt': 3}, frames: 4), entry), [
        contains('這次動畫中有 4 幀'),
      ]);
      final section = updatedSection(
        {'a': entry, 'b': entry},
        {
          'a': {},
          'b': {'rebuilt': 3},
        },
        widen: false,
      );
      expect(section['a'], entry);
      expect(section['b'], {'rebuilt': withMargin(3)});
    });

    test('上限檔照寫回的格式存著：update 不會多出無關的差異', () {
      final text = File(workLimitsPath).readAsStringSync();
      expect(formatWorkLimits(readWorkLimits()), text);
    });

    test('widen 和上限檔裡的取大的', () {
      final section = updatedSection(
        {
          'a': {'rebuilt': 40, 'painted': 5},
        },
        {
          'a': {'rebuilt': 10, 'painted': 100},
        },
        widen: true,
      );
      expect(section['a'], {'rebuilt': 40, 'painted': withMargin(100)});
      expect(withMargin(0), 10);
      expect(withMargin(112), 140);
    });

    test('寫回上限檔只換這個測試的段落，讀回一樣', () {
      final dir = Directory.systemTemp.createTempSync('work_limits');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}/limits.json';
      writeWorkSection('b', {
        '換頁': {'rebuilt': 3},
      }, path);
      writeWorkSection('a', {
        '開書': {'rebuilt': 5, 'painted': 9},
        '沒有動畫': {unguardedKey: '理由'},
      }, path);
      writeWorkSection('b', {
        '換頁': {'rebuilt': 4},
      }, path);
      final limits = readWorkLimits(path);
      expect(limits.keys, ['a', 'b']);
      expect(limits['b'], {
        '換頁': {'rebuilt': 4},
      });
      expect(
        File(path).readAsStringSync(),
        contains('"開書": {"rebuilt": 5, "painted": 9}'),
      );
    });

    test('上限檔裡每個測試都還在 test/frame_budget/', () {
      final names = <RegExp>[];
      for (final file in Directory('test/frame_budget').listSync()) {
        if (file is! File || !file.path.endsWith('_test.dart')) continue;
        for (final match in RegExp(
          r"testWidgets\(\s*'((?:[^'\\]|\\.)*)'",
        ).allMatches(file.readAsStringSync())) {
          // 名稱裡的 $變數、${…} 換成任意字。
          final pattern = match
              .group(1)!
              .split(RegExp(r'\$\{[^}]*\}|\$\w+'))
              .map(RegExp.escape)
              .join('.+');
          names.add(RegExp('^$pattern\$'));
        }
      }
      expect(names, isNotEmpty);
      final stale = [
        for (final test in readWorkLimits().keys)
          if (!names.any((name) => name.hasMatch(test))) test,
      ];
      expect(stale, isEmpty, reason: '上限檔裡這些測試已經不在，跑 FRAME_GATE=update 前先拿掉');
    });
  });

  group('動畫中的同步讀寫檔', () {
    late String path;
    setUp(() {
      final dir = Directory.systemTemp.createTempSync('sync_io');
      path = '${dir.path}/a.txt';
      File(path).writeAsStringSync('x');
      addTearDown(() => dir.deleteSync(recursive: true));
    });

    testWidgets('動畫中的算違規；點下去那一下、第 0 幀與靜止時不算', (tester) async {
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
      final failures = syncIoFailures('t', '讀檔', costs);
      expect(failures, hasLength(reads.length));
      expect(failures.first, contains('readAsStringSync'));
      expect(failures.first, contains('frame_budget_test.dart'));
    });

    testWidgets('明列放行的不算', (tester) async {
      syncIoExceptions['t／放行'] = (RegExp(r'a\.txt$'), '測試');
      addTearDown(() => syncIoExceptions.remove('t／放行'));
      final cost = FrameCost(
        index: 3,
        beforeFrame: 0,
        frame: 0,
        afterFrame: 0,
        async: 0,
        top: const [],
        dirty: const {},
        moving: true,
        syncIo: [SyncIoCall(3, 'readAsStringSync', path, StackTrace.current)],
      );
      expect(syncIoFailures('t', '放行', [cost]), isEmpty);
      expect(syncIoFailures('t', '別段', [cost]), hasLength(1));
    });
  });
}

// 去過的分頁一直留著：換分頁那一格不重畫、不重排，沒露出來時不進讀屏、
// 不接觸控與焦點、動畫與捲動停著。
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/home/main_page.dart';
import 'package:night_reader/features/home/tab_pages.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';

/// 一個分頁做了什麼。
class _Log {
  int builds = 0;
  int layouts = 0;
  int paints = 0;
  int ticks = 0;
  int taps = 0;
  final update = ValueNotifier(0);
  final scroll = ScrollController();
  final focus = FocusNode();

  void dispose() {
    update.dispose();
    scroll.dispose();
    focus.dispose();
  }
}

class _Tab extends StatefulWidget {
  const _Tab(this.name, this.log);

  final String name;
  final _Log log;

  @override
  State<_Tab> createState() => _TabState();
}

class _TabState extends State<_Tab> with SingleTickerProviderStateMixin {
  late final _spin = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 1),
  )..addListener(() => widget.log.ticks++);

  @override
  void initState() {
    super.initState();
    unawaited(_spin.repeat());
  }

  @override
  void dispose() {
    _spin.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final log = widget.log;
    log.builds++;
    return ColoredBox(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: ListView(
        controller: log.scroll,
        children: [
          // 有底色的方塊一拆下就要重畫。
          DecoratedBox(
            decoration: const BoxDecoration(color: Color(0xFF884422)),
            child: ValueListenableBuilder<int>(
              valueListenable: log.update,
              builder: (_, value, _) => CustomPaint(
                painter: _Painted(log, value),
                child: CustomSingleChildLayout(
                  delegate: _LaidOut(log, value),
                  child: Text('${widget.name}第$value版'),
                ),
              ),
            ),
          ),
          TextButton(
            focusNode: log.focus,
            onPressed: () => log.taps++,
            child: Text('${widget.name}按鈕'),
          ),
          for (var i = 0; i < 60; i++)
            SizedBox(height: 60, child: Text('${widget.name}$i')),
        ],
      ),
    );
  }
}

class _Painted extends CustomPainter {
  _Painted(this.log, this.value);

  final _Log log;
  final int value;

  @override
  void paint(Canvas canvas, Size size) => log.paints++;

  @override
  bool shouldRepaint(_Painted old) => value != old.value;
}

class _LaidOut extends SingleChildLayoutDelegate {
  _LaidOut(this.log, this.value);

  final _Log log;
  final int value;

  @override
  Size getSize(BoxConstraints constraints) => Size(constraints.maxWidth, 40);

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    log.layouts++;
    return constraints.loosen();
  }

  @override
  bool shouldRelayout(_LaidOut old) => value != old.value;
}

void main() {
  late List<_Log> logs;
  setUp(() => logs = [_Log(), _Log(), _Log()]);
  tearDown(() {
    for (final log in logs) {
      log.dispose();
    }
  });

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: MainPage(
          destinations: [
            for (final (i, name) in ['甲', '乙', '丙'].indexed)
              MainDestination(
                icon: Icons.book_outlined,
                label: '分頁${i + 1}',
                page: _Tab(name, logs[i]),
              ),
          ],
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
  }

  /// 動畫一直在轉，不能等它停。
  Future<void> play(WidgetTester tester, [int frames = 90]) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
  }

  Future<void> goTo(WidgetTester tester, int tab) async {
    await tester.tap(find.text('分頁$tab'));
    await play(tester);
  }

  testWidgets('沒去過的分頁不建，去過的一直留著', (tester) async {
    await open(tester);
    expect([for (final log in logs) log.builds], [1, 0, 0]);
    await goTo(tester, 2);
    expect([for (final log in logs) log.builds], [1, 1, 0]);
    // 滑到第三個會經過第二個。
    await goTo(tester, 3);
    expect([for (final log in logs) log.builds], [1, 1, 1]);
    await goTo(tester, 1);
    await goTo(tester, 3);
    expect([for (final log in logs) log.builds], [1, 1, 1]);
  });

  testWidgets('連點去過的分頁，兩頁都不重畫、不重排', (tester) async {
    await open(tester);
    await goTo(tester, 3);
    await goTo(tester, 2);
    await goTo(tester, 1);
    final before = [for (final log in logs) (log.paints, log.layouts)];
    for (final tab in [3, 2, 1]) {
      await tester.tap(find.text('分頁$tab'));
      await play(tester, 12);
    }
    await play(tester);
    expect([for (final log in logs) (log.paints, log.layouts)], before);
  });

  testWidgets('沒露出來的分頁不進讀屏，也拿不到觸控與焦點', (tester) async {
    final semantics = tester.ensureSemantics();
    await open(tester);
    expect(find.semantics.byLabel('甲按鈕'), findsOne);
    await goTo(tester, 2);
    expect(find.semantics.byLabel('甲按鈕'), findsNothing);
    expect(find.semantics.byLabel('乙按鈕'), findsOne);

    logs[0].focus.requestFocus();
    await tester.pump();
    expect(logs[0].focus.hasFocus, isFalse);
    await tester.tapAt(tester.getCenter(find.text('乙按鈕')));
    await tester.pump();
    expect([for (final log in logs) log.taps], [0, 1, 0]);

    await goTo(tester, 1);
    expect(find.semantics.byLabel('甲按鈕'), findsOne);
    expect(find.semantics.byLabel('乙按鈕'), findsNothing);
    semantics.dispose();
  });

  testWidgets('沒露出來的分頁動畫與捲動慣性停著，回來時捲動位置照舊', (tester) async {
    await open(tester);
    await tester.fling(find.text('甲3'), const Offset(0, -300), 3000);
    await play(tester, 3);
    await goTo(tester, 2);
    final ticks = logs[0].ticks;
    final offset = logs[0].scroll.offset;
    expect(offset, greaterThan(0));
    await play(tester);
    expect(logs[0].ticks, ticks);
    expect(logs[0].scroll.offset, offset);

    await tester.tap(find.text('分頁1'));
    await play(tester);
    expect(logs[0].ticks, greaterThan(ticks));
    expect(logs[0].scroll.offset, greaterThanOrEqualTo(offset));
  });

  testWidgets('資料在背景更新時，沒露出來的分頁不重畫；回來就是新的', (tester) async {
    await open(tester);
    await goTo(tester, 2);
    final paints = logs[0].paints;
    logs[0].update.value = 7;
    await play(tester, 3);
    expect(logs[0].paints, paints);
    await tester.tap(find.text('分頁1'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(find.text('甲第7版'), findsOneWidget, reason: '一露出來就是新的');
    await play(tester);
    expect(logs[0].paints, greaterThan(paints));
  });

  for (final visited in [false, true]) {
    testWidgets('手指拉出${visited ? '去過' : '沒去過'}的分頁，第一個拖動幀就看得到內容', (
      tester,
    ) async {
      await open(tester);
      if (visited) {
        await goTo(tester, 2);
        await goTo(tester, 1);
      }
      final gesture = await tester.startGesture(const Offset(400, 300));
      await gesture.moveBy(const Offset(-20, 0));
      await tester.pump();
      await gesture.moveBy(const Offset(-20, 0));
      await tester.pump();
      expect(tester.getTopLeft(find.text('乙第0版')).dx, lessThan(800));
      expect(logs[1].paints, 1);
      await gesture.up();
      await play(tester);
    });
  }

  testWidgets('手指左右滑可以換到隔壁，拖到一半兩頁都看得見', (tester) async {
    await open(tester);
    final drag = await tester.startGesture(
      tester.getCenter(find.byType(TabPages)),
    );
    await drag.moveBy(const Offset(-40, 0));
    await drag.moveBy(const Offset(-200, 0));
    await tester.pump();
    expect(find.text('甲按鈕'), findsOneWidget);
    expect(find.text('乙按鈕'), findsOneWidget);
    expect(logs[2].builds, 0);
    await drag.moveBy(const Offset(-300, 0));
    await drag.up();
    await play(tester);
    expect(find.text('甲按鈕'), findsNothing);
    expect(find.text('乙按鈕'), findsOneWidget);
  });

  group('按住分頁列拖著換頁', () {
    Offset at(WidgetTester tester, int tab) =>
        tester.getCenter(find.text('分頁$tab'));

    /// 三頁都去過，停在第一頁。
    Future<List<(int, int, int)>> visitAll(WidgetTester tester) async {
      await open(tester);
      await goTo(tester, 3);
      await goTo(tester, 2);
      await goTo(tester, 1);
      return [for (final log in logs) (log.builds, log.paints, log.layouts)];
    }

    List<(int, int, int)> work() => [
      for (final log in logs) (log.builds, log.paints, log.layouts),
    ];

    /// 一格送一步，走 [frames] 格到 [to]。
    Future<void> move(
      WidgetTester tester,
      TestGesture finger,
      Offset from,
      Offset to,
      int frames,
    ) async {
      for (var i = 1; i <= frames; i++) {
        await finger.moveTo(Offset.lerp(from, to, i / frames)!);
        await tester.pump(const Duration(milliseconds: 16));
      }
    }

    testWidgets('慢慢拖到底再放手：停在最後一頁，途中三頁都不重建、不重畫', (tester) async {
      final before = await visitAll(tester);
      final (from, to) = (at(tester, 1), at(tester, 3));
      final finger = await tester.startGesture(from);
      await move(tester, finger, from, to, 60);
      await finger.up();
      await play(tester);
      expect(find.text('丙按鈕'), findsOneWidget);
      expect(find.text('甲按鈕'), findsNothing);
      expect(work(), before);
      final ticks = (logs[0].ticks, logs[1].ticks);
      await play(tester, 3);
      expect((logs[0].ticks, logs[1].ticks), ticks);
    });

    testWidgets('拖到一半拖回來、快速來回，都停在原頁且不重建、不重畫', (tester) async {
      final before = await visitAll(tester);
      final (from, to) = (at(tester, 1), at(tester, 3));
      final half = Offset.lerp(from, at(tester, 2), 0.5)!;
      final finger = await tester.startGesture(from);
      await move(tester, finger, from, half, 20);
      expect(find.text('甲按鈕'), findsOneWidget);
      expect(find.text('乙按鈕'), findsOneWidget);
      await move(tester, finger, half, from, 20);
      for (var i = 0; i < 3; i++) {
        await move(tester, finger, from, to, 4);
        await move(tester, finger, to, from, 4);
      }
      await play(tester, 30);
      await finger.up();
      await play(tester);
      expect(find.text('甲按鈕'), findsOneWidget);
      expect(find.text('乙按鈕'), findsNothing);
      expect(work(), before);
      await tester.tap(find.text('甲按鈕'));
      await tester.pump();
      expect([for (final log in logs) log.taps], [1, 0, 0]);
    });
  });
}

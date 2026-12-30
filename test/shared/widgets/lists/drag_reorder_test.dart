import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/lists/drag_reorder.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';

import '../../../support/drag_reorder.dart';
import '../../../support/haptics.dart';

enum _Layout { list, section, grid }

const double _rowHeight = 60;
const Size _cell = Size(100, 120);

/// 一份 [all] 裡只顯示 [visible] 的清單；換順序照整份 [all] 存。
class _Host extends StatefulWidget {
  const _Host({super.key, required this.layout, required this.all});

  final _Layout layout;
  final List<String> all;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  late List<String> all = widget.all;
  bool Function(String id) visible = (_) => true;
  bool enabled = true;
  bool slides = false;
  int builds = 0;
  final Map<String, int> rowBuilds = {};
  final List<ReorderMove> moves = [];
  final List<String> held = [];
  final List<String> tapped = [];

  /// 換好順序後多久才寫完；null 是同步寫完。
  Future<void> Function()? write;

  void change(VoidCallback callback) => setState(callback);

  FutureOr<void> _reorder(ReorderMove move) {
    moves.add(move);
    if (write case final write?) return write();
    setState(() => all = move.applyTo(all, (id) => id));
  }

  Widget _item(String id) => DragReorderItem(
    key: ValueKey(id),
    id: id,
    onHold: (_) => held.add(id),
    child: Builder(
      builder: (context) {
        rowBuilds.update(id, (count) => count + 1, ifAbsent: () => 1);
        // 每一列自己也有長按，和書源列一樣。
        return InkWell(
          onTap: () => tapped.add(id),
          onLongPress: () => held.add('$id:own'),
          child: SizedBox(height: _rowHeight, child: Text(id)),
        );
      },
    ),
  );

  @override
  Widget build(BuildContext context) {
    builds++;
    final ids = [
      for (final id in all)
        if (visible(id)) id,
    ];
    final grid = widget.layout == _Layout.grid;
    return DragReorder(
      ids: ids,
      enabled: enabled,
      slidesChanges: slides,
      onReorder: _reorder,
      grid: grid
          ? DragReorderGrid(
              columns: 4,
              stride: Offset(_cell.width, _cell.height),
            )
          : null,
      look: widget.layout == _Layout.section
          ? const DragReorderLook.section()
          : const DragReorderLook.card(),
      child: switch (widget.layout) {
        _Layout.list => ListView.builder(
          itemCount: ids.length,
          findChildIndexCallback: DragReorder.indexFinder(ids),
          itemBuilder: (context, index) => _item(ids[index]),
        ),
        _Layout.section => GroupedListView(
          children: [
            GroupedSection(
              separatorIndent: DragReorderLook.sectionSeparator,
              children: [for (final id in ids) _item(id)],
            ),
          ],
        ),
        _Layout.grid => GridView.builder(
          itemCount: ids.length,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 4,
            mainAxisExtent: _cell.height,
          ),
          findChildIndexCallback: DragReorder.indexFinder(ids),
          itemBuilder: (context, index) => _item(ids[index]),
        ),
      },
    );
  }
}

void main() {
  Future<_HostState> pump(
    WidgetTester tester,
    _Layout layout, {
    int count = 5,
    bool still = false,
  }) async {
    tester.view.physicalSize = const Size(400, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final key = GlobalKey<_HostState>();
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: still),
          child: child!,
        ),
        home: Material(
          child: _Host(
            key: key,
            layout: layout,
            all: [for (var i = 0; i < count; i++) 'i$i'],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return key.currentState!;
  }

  Finder row(String id) => find.byKey(ValueKey(id));

  Future<TestGesture> lift(WidgetTester tester, String id) async {
    _finger = tester.getCenter(row(id));
    final gesture = await tester.startGesture(_finger);
    await tester.pump(kLongPressTimeout);
    await tester.pump(const Duration(milliseconds: 16));
    return gesture;
  }

  Future<void> dragTo(
    WidgetTester tester,
    TestGesture gesture,
    Offset target, {
    int steps = 6,
  }) async {
    final start = _finger;
    for (var i = 1; i <= steps; i++) {
      await gesture.moveTo(Offset.lerp(start, target, i / steps)!);
      await tester.pump(const Duration(milliseconds: 16));
    }
    _finger = target;
  }

  // 整張卡片由一列一列拼成時，拖的途中不能斷開露出後面的頁面。
  for (final (name, from, to) in [
    ('從頭拖到中間', 0, 2),
    ('從尾拖到頭', 4, 0),
    ('從中間拖到尾', 1, 4),
  ]) {
    testWidgets('一段一段拼成的卡片拖的途中不斷開：$name', (tester) async {
      tester.view.physicalSize = const Size(400, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      const page = Color(0xFFFF0000);
      // 不是整數的列高：每一列都停在半個像素上。
      const rowHeight = 60.4;
      var ids = [for (var i = 0; i < 5; i++) 'i$i'];
      await tester.pumpWidget(
        MaterialApp(
          home: RepaintBoundary(
            key: const ValueKey('page'),
            child: ColoredBox(
              color: page,
              child: StatefulBuilder(
                builder: (context, setState) => DragReorder(
                  ids: ids,
                  look: const DragReorderLook.slices(inset: EdgeInsets.zero),
                  onReorder: (move) =>
                      setState(() => ids = move.applyTo(ids, (id) => id)),
                  child: ListView.builder(
                    itemCount: ids.length,
                    findChildIndexCallback: DragReorder.indexFinder(ids),
                    itemBuilder: (context, index) => DragReorderItem(
                      key: ValueKey(ids[index]),
                      id: ids[index],
                      child: ColoredBox(
                        color: AppChrome.of(context).groupedSurface,
                        child: const SizedBox(height: rowHeight),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      Future<void> expectWhole(String step) async {
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(const ValueKey('page')),
        );
        final pixels = await tester.runAsync(() async {
          final image = await boundary.toImage();
          final bytes = await image.toByteData();
          image.dispose();
          return bytes!;
        });
        // 中間直直一條，避開圓角；最後一列的下緣停在 302。
        for (var y = 0; y < (rowHeight * 5).floor(); y++) {
          final at = (y * 400 + 200) * 4;
          final green = pixels!.getUint8(at + 1);
          expect(green, greaterThan(200), reason: '$step：第 $y 排露出頁面');
        }
      }

      final gesture = await lift(tester, 'i$from');
      final target = tester.getCenter(row('i$to'));
      await expectWhole('拿起');
      for (var step = 1; step <= 4; step++) {
        await dragTo(
          tester,
          gesture,
          Offset.lerp(_finger, target, step / 4)!,
          steps: 1,
        );
        await tester.pump(const Duration(milliseconds: 40));
        await expectWhole('移動 $step');
      }
      await gesture.up();
      for (var step = 1; step <= 4; step++) {
        await tester.pump(const Duration(milliseconds: 60));
        await expectWhole('放下 $step');
      }
      await tester.pumpAndSettle();
      expect(ids.indexOf('i$from'), to);
    });
  }

  // 不是拖的（選單的上移、刪除、清除已完成）：從原本的位置滑過去，途中卡片
  // 不斷開，頭尾的圓角也一直在。
  group('清單自己換了', () {
    const page = Color(0xFFFF0000);
    double heightOf(String id) => id == 'i1' ? 80.4 : 60.4;
    const all = ['i0', 'i1', 'i2', 'i3', 'i4'];

    Future<void Function(List<String> ids)> pumpCard(
      WidgetTester tester, {
      bool slides = true,
      bool still = false,
      double height = 600,
      double lead = 0,
      List<String> from = all,
    }) async {
      tester.view.physicalSize = Size(400, height);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      var ids = from;
      late StateSetter change;
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: still),
            child: child!,
          ),
          home: RepaintBoundary(
            key: const ValueKey('page'),
            child: ColoredBox(
              color: page,
              child: StatefulBuilder(
                builder: (context, setState) {
                  change = setState;
                  return DragReorder(
                    ids: ids,
                    look: const DragReorderLook.slices(inset: EdgeInsets.zero),
                    slidesChanges: slides,
                    onReorder: (_) {},
                    child: CustomScrollView(
                      slivers: [
                        SliverToBoxAdapter(child: SizedBox(height: lead)),
                        DragReorderSliverList.builder(
                          itemCount: ids.length,
                          findChildIndexCallback: DragReorder.indexFinder(ids),
                          itemBuilder: (context, index) => DragReorderItem(
                            key: ValueKey(ids[index]),
                            id: ids[index],
                            child: ClipRRect(
                              borderRadius: BorderRadius.vertical(
                                top: index == 0
                                    ? AppGrouped.cardRadius.topLeft
                                    : Radius.zero,
                                bottom: index == ids.length - 1
                                    ? AppGrouped.cardRadius.bottomLeft
                                    : Radius.zero,
                              ),
                              child: ColoredBox(
                                color: AppChrome.of(context).groupedSurface,
                                child: SizedBox(
                                  height: heightOf(ids[index]),
                                  width: double.infinity,
                                  child: Text(ids[index]),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      );
      return (next) => change(() => ids = next);
    }

    double top(WidgetTester tester, String id) =>
        tester.getTopLeft(find.text(id)).dy;

    Future<bool Function(int x, int y)> pageAt(WidgetTester tester) async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const ValueKey('page')),
      );
      final pixels = await tester.runAsync(() async {
        final image = await boundary.toImage();
        final bytes = await image.toByteData();
        image.dispose();
        return bytes!;
      });
      return (x, y) => pixels!.getUint8((y * 400 + x) * 4 + 1) < 100;
    }

    /// 卡片從頭連續畫到第幾排，不看圓角（下緣可能在畫面外）。
    Future<int> expectFilled(WidgetTester tester) async {
      final isPage = await pageAt(tester);
      var end = 0;
      while (end < 600 && !isPage(200, end)) {
        end++;
      }
      for (var y = end; y < 600; y++) {
        expect(isPage(200, y), isTrue, reason: '卡片在第 $end 排斷開');
      }
      return end;
    }

    /// 卡片從頭到尾沒有斷開、四個角是圓的；傳回卡片的下緣。
    Future<int> expectCard(WidgetTester tester, String step) async {
      final isPage = await pageAt(tester);
      var end = 0;
      while (end < 600 && !isPage(200, end)) {
        end++;
      }
      for (var y = end; y < 600; y++) {
        expect(isPage(200, y), isTrue, reason: '$step：卡片在第 $end 排斷開');
      }
      for (final x in [0, 399]) {
        expect(isPage(x, 0), isTrue, reason: '$step：上緣的角');
        expect(isPage(x, end - 2), isTrue, reason: '$step：下緣的角');
      }
      return end;
    }

    for (final (name, next) in [
      ('相鄰兩列對調', ['i1', 'i0', 'i2', 'i3', 'i4']),
      ('移到最前', ['i4', 'i0', 'i1', 'i2', 'i3']),
      ('移到最後', ['i1', 'i2', 'i3', 'i4', 'i0']),
    ]) {
      testWidgets('$name：從原本的位置滑過去', (tester) async {
        final change = await pumpCard(tester);
        final before = {for (final id in all) id: top(tester, id)};
        final whole = await expectCard(tester, '換之前');
        change(next);
        await tester.pump();
        for (final id in all) {
          expect(top(tester, id), moreOrLessEquals(before[id]!), reason: id);
        }
        for (var step = 0; step < 8; step++) {
          expect(await expectCard(tester, '第 $step 步'), whole);
          await tester.pump(const Duration(milliseconds: 40));
        }
        await tester.pumpAndSettle();
        var at = 0.0;
        for (final id in next) {
          expect(top(tester, id), moreOrLessEquals(at, epsilon: 0.01));
          at += heightOf(id);
        }
        expect(await expectCard(tester, '換好'), whole);
      });
    }

    for (final (name, gone) in [
      ('頭一列', ['i0']),
      ('中間兩列', ['i1', 'i2']),
      ('最後兩列', ['i3', 'i4']),
      ('頭尾和中間', ['i0', 'i2', 'i4']),
    ]) {
      testWidgets('少了$name：留下的滑過去，卡片跟著收上來', (tester) async {
        final change = await pumpCard(tester);
        final next = [
          for (final id in all)
            if (!gone.contains(id)) id,
        ];
        final before = {for (final id in next) id: top(tester, id)};
        var end = await expectCard(tester, '換之前');
        change(next);
        await tester.pump();
        for (final id in next) {
          expect(top(tester, id), moreOrLessEquals(before[id]!), reason: id);
        }
        expect(await expectCard(tester, '第一格'), closeTo(end, 1));
        for (var step = 0; step < 8; step++) {
          await tester.pump(const Duration(milliseconds: 40));
          final now = await expectCard(tester, '第 $step 步');
          expect(now, lessThanOrEqualTo(end + 1));
          end = now;
        }
        await tester.pumpAndSettle();
        final rest = next.fold(0.0, (sum, id) => sum + heightOf(id));
        expect(await expectCard(tester, '換好'), closeTo(rest, 1));
      });
    }

    testWidgets('滑到一半又換，從當下的位置接著滑', (tester) async {
      final change = await pumpCard(tester);
      change(['i1', 'i0', 'i2', 'i3', 'i4']);
      await tester.pump();
      // 第二格才開始走。
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      final before = {for (final id in all) id: top(tester, id)};
      expect(before['i0'], inExclusiveRange(1, 79), reason: '滑到一半');
      change(['i1', 'i2', 'i0', 'i3', 'i4']);
      await tester.pump();
      for (final id in all) {
        expect(top(tester, id), moreOrLessEquals(before[id]!, epsilon: 0.01));
      }
      await tester.pumpAndSettle();
      expect(top(tester, 'i1'), 0);
    });

    testWidgets('快滑到定位時按得到，按到的是手指下的那一列', (tester) async {
      final change = await pumpCard(tester);
      change(['i1', 'i2', 'i3', 'i4']);
      await tester.pump();
      // 第二格才開始走。
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 160));
      // 按在畫出來的那一列上緣：排版的位置在它上面一點。
      expect(top(tester, 'i2'), inExclusiveRange(80.4 + 2, 80.4 + 50));
      final at = tester.getTopLeft(find.text('i2')) + const Offset(20, 5);
      final hits = tester
          .hitTestOnBinding(at)
          .path
          .map((entry) => entry.target);
      expect(hits, contains(tester.renderObject(find.text('i2'))));
      await tester.pumpAndSettle();
    });

    testWidgets('最後很多列一次不見，尾端原本在畫面外：卡片下緣從畫面外收上來', (tester) async {
      final long = [for (var i = 0; i < 40; i++) 'n$i'];
      final change = await pumpCard(tester, from: long);
      expect(await expectFilled(tester), 600);
      change(long.take(5).toList());
      await tester.pump();
      expect(await expectFilled(tester), 600, reason: '第一格還沒收');
      var end = 600;
      for (var step = 0; step < 12; step++) {
        await tester.pump(const Duration(milliseconds: 40));
        final now = await expectFilled(tester);
        expect(now, lessThanOrEqualTo(end + 1), reason: '第 $step 步');
        end = now;
      }
      await tester.pumpAndSettle();
      expect(await expectFilled(tester), closeTo(60.4 * 5, 1));
    });

    testWidgets('兩列交錯時按重疊的地方，不會按到被蓋住的那一列', (tester) async {
      final change = await pumpCard(tester);
      change(['i1', 'i0', 'i2', 'i3', 'i4']);
      await tester.pump();
      await tester.pump();
      for (var step = 0; step < 6; step++) {
        await tester.pump(const Duration(milliseconds: 40));
        for (final y in [20.0, 55.0, 75.0, 110.0]) {
          final hits = tester.hitTestOnBinding(Offset(20, y)).path;
          for (final id in ['i0', 'i1']) {
            if (tester.getTopLeft(find.text(id)).dy ==
                (id == 'i0' ? 80.4 : 0)) {
              continue;
            }
            expect(
              hits.map((entry) => entry.target),
              isNot(contains(tester.renderObject(find.text(id)))),
              reason: '第 $step 步 y=$y：$id 還在滑',
            );
          }
        }
      }
      await tester.pumpAndSettle();
      final hits = tester.hitTestOnBinding(const Offset(20, 55)).path;
      expect(
        hits.map((entry) => entry.target),
        contains(tester.renderObject(find.text('i1'))),
      );
    });

    testWidgets('捲到底一次少很多列：從上面補進來的列跟著滑，各列不重疊', (tester) async {
      final long = [for (var i = 0; i < 60; i++) 'n$i'];
      final change = await pumpCard(tester, height: 300, from: long);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -9000));
      await tester.pumpAndSettle();
      final next = [...long.take(52), 'n58', 'n59'];
      final before = top(tester, 'n59');
      change(next);
      await tester.pump();
      expect(top(tester, 'n59'), moreOrLessEquals(before, epsilon: 0.01));
      for (var step = 0; step < 8; step++) {
        double? last;
        for (final id in next) {
          if (find.text(id).evaluate().isEmpty) continue;
          final at = top(tester, id);
          if (last != null) {
            expect(
              at,
              greaterThanOrEqualTo(last + 60.4 - 0.01),
              reason: '第 $step 步：$id 蓋到上一列',
            );
          }
          last = at;
        }
        await tester.pump(const Duration(milliseconds: 40));
      }
      await tester.pumpAndSettle();
    });

    testWidgets('捲到底時少一列：上面的列從原本的位置往下補滿，不跳', (tester) async {
      final change = await pumpCard(tester, height: 200);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -500));
      await tester.pumpAndSettle();
      const rest = ['i1', 'i2', 'i4'];
      final before = {for (final id in rest) id: top(tester, id)};
      change(['i0', 'i1', 'i2', 'i4']);
      await tester.pump();
      for (final id in rest) {
        expect(
          top(tester, id),
          moreOrLessEquals(before[id]!, epsilon: 0.01),
          reason: id,
        );
      }
      await tester.pumpAndSettle();
      expect(
        top(tester, 'i2'),
        moreOrLessEquals(before['i2']! + 60.4, epsilon: 0.01),
      );
      expect(top(tester, 'i4'), moreOrLessEquals(200 - 60.4, epsilon: 0.01));
    });

    testWidgets('少一列而第一列上面的內容看得到時，往下補滿的直接到位，不蓋住它', (tester) async {
      final change = await pumpCard(tester, height: 300, lead: 100);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -500));
      await tester.pumpAndSettle();
      change(['i0', 'i1', 'i4']);
      await tester.pump();
      expect(top(tester, 'i0'), moreOrLessEquals(98.8, epsilon: 0.01));
    });

    testWidgets('很長的清單捲到中間，把一列移到最前：看得到的往下滑一格', (tester) async {
      final long = [for (var i = 0; i < 200; i++) 'n$i'];
      final change = await pumpCard(tester, from: long);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -3000));
      await tester.pumpAndSettle();
      final shown = [
        for (final id in long)
          if (find.text(id).hitTestable().evaluate().isNotEmpty) id,
      ];
      final moved = shown[4];
      final before = {for (final id in shown.take(4)) id: top(tester, id)};
      change([
        moved,
        for (final id in long)
          if (id != moved) id,
      ]);
      await tester.pump();
      for (final MapEntry(key: id, value: at) in before.entries) {
        expect(
          top(tester, id),
          moreOrLessEquals(at, epsilon: 0.01),
          reason: id,
        );
      }
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    for (final (name, slides, still, next) in [
      ('系統關閉動畫', true, true, ['i1', 'i0', 'i2', 'i3', 'i4']),
      ('頁面自己播', false, false, ['i1', 'i0', 'i2', 'i3', 'i4']),
      ('一次換好幾項', true, false, ['i4', 'i3', 'i2', 'i1', 'i0']),
    ]) {
      testWidgets('$name時直接到位', (tester) async {
        final change = await pumpCard(tester, slides: slides, still: still);
        change(next);
        await tester.pump();
        expect(top(tester, next.first), 0);
        expect(tester.hasRunningAnimations, isFalse);
      });
    }
  });

  testWidgets('整組畫底色的卡片用選單換位置也滑過去；讀屏連按兩次都算', (tester) async {
    final semantics = tester.ensureSemantics();
    final host = await pump(tester, _Layout.section);
    host.change(() => host.slides = true);
    await tester.pump();
    double top(String id) => tester.getTopLeft(find.text(id)).dy;
    final before = {for (final id in host.all) id: top(id)};
    host.change(() => host.all = ['i1', 'i0', 'i2', 'i3', 'i4']);
    await tester.pump();
    for (final id in host.all) {
      expect(top(id), moreOrLessEquals(before[id]!, epsilon: 0.01));
    }
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(top('i0'), inExclusiveRange(before['i0']!, before['i1']!));
    moveDownBySemantics(tester, find.text('i0'));
    await tester.pumpAndSettle();
    expect(host.all, ['i1', 'i2', 'i0', 'i3', 'i4']);
    expect(top('i0'), moreOrLessEquals(before['i2']!, epsilon: 0.01));
    semantics.dispose();
  });

  // 放下後換好了、還沒寫完，重讀又帶回舊的順序：照放下後的位置畫的那一列
  // 不能蓋掉它跨過的列。
  for (final (from, to) in [(3, 0), (0, 3)]) {
    testWidgets('拼成的卡片落地後讀回舊的順序，每一列都還看得到：$from 到 $to', (tester) async {
      tester.view.physicalSize = const Size(400, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final before = [for (var i = 0; i < 5; i++) 'i$i'];
      var ids = before;
      late StateSetter update;
      final writing = Completer<void>();
      await tester.pumpWidget(
        MaterialApp(
          home: RepaintBoundary(
            key: const ValueKey('page'),
            child: StatefulBuilder(
              builder: (context, setState) {
                update = setState;
                return DragReorder(
                  ids: ids,
                  look: const DragReorderLook.slices(inset: EdgeInsets.zero),
                  onReorder: (move) {
                    setState(() => ids = move.applyTo(ids, (id) => id));
                    return writing.future;
                  },
                  child: ListView.builder(
                    itemCount: ids.length,
                    findChildIndexCallback: DragReorder.indexFinder(ids),
                    itemBuilder: (context, index) => DragReorderItem(
                      key: ValueKey(ids[index]),
                      id: ids[index],
                      child: ColoredBox(
                        // 每一列一個顏色，和補空格的卡片底色分得開。
                        color: Color.fromARGB(
                          255,
                          40 * int.parse(ids[index].substring(1)),
                          0,
                          0,
                        ),
                        child: const SizedBox(height: _rowHeight),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      );

      Future<List<String>> shown() async {
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(const ValueKey('page')),
        );
        final pixels = await tester.runAsync(() async {
          final image = await boundary.toImage();
          final bytes = await image.toByteData();
          image.dispose();
          return bytes!;
        });
        return [
          for (var slot = 0; slot < 5; slot++)
            switch (((slot + 0.5) * _rowHeight).toInt() * 400 * 4 + 800) {
              final at when pixels!.getUint8(at + 1) == 0 =>
                'i${pixels.getUint8(at) ~/ 40}',
              _ => '蓋住了',
            },
        ];
      }

      final gesture = await lift(tester, 'i$from');
      await dragTo(
        tester,
        gesture,
        tester.getCenter(row('i$to')) + Offset(0, from > to ? -8 : 8),
      );
      await tester.pump(AppMotion.spring);
      await gesture.up();
      await tester.pumpAndSettle();
      final after = [...before]
        ..removeAt(from)
        ..insert(to, 'i$from');
      expect(await shown(), after);

      update(() => ids = before);
      await tester.pumpAndSettle();
      expect(await shown(), after, reason: '還沒寫完，照放下後的順序');

      writing.complete();
      await tester.pumpAndSettle();
      expect(await shown(), before, reason: '沒寫成，回到原本的順序');
    });
  }

  for (final layout in _Layout.values) {
    group(layout.name, () {
      testWidgets('拖到後面、拖到前面', (tester) async {
        final host = await pump(tester, layout);
        final haptics = recordHaptics(tester);
        final last = tester.getCenter(row('i4'));
        final first = tester.getCenter(row('i0'));

        var gesture = await lift(tester, 'i1');
        await dragTo(tester, gesture, last + const Offset(0, 10));
        expect(host.moves, isEmpty, reason: '還沒放開');
        await gesture.up();
        await tester.pumpAndSettle();
        expect(host.all, ['i0', 'i2', 'i3', 'i4', 'i1']);
        expect(tester.getCenter(row('i1')), last);

        gesture = await lift(tester, 'i3');
        await dragTo(tester, gesture, first - const Offset(0, 10));
        await gesture.up();
        await tester.pumpAndSettle();
        expect(host.all, ['i3', 'i0', 'i2', 'i4', 'i1']);
        expect(tester.getCenter(row('i3')), first);
        expect(host.held, isEmpty);
        expect(haptics, [
          'HapticFeedbackType.mediumImpact',
          'HapticFeedbackType.lightImpact',
          'HapticFeedbackType.mediumImpact',
          'HapticFeedbackType.lightImpact',
        ]);
      });

      testWidgets('拿起來沒移動就放開是長按，順序不動', (tester) async {
        final host = await pump(tester, layout);
        final gesture = await lift(tester, 'i1');
        await gesture.moveBy(const Offset(0, 4));
        await gesture.up();
        await tester.pumpAndSettle();
        expect(host.held, ['i1']);
        expect(host.moves, isEmpty);
        await tester.tap(row('i1'));
        expect(host.tapped, ['i1']);
      });

      testWidgets('拿起來晃一下放回原位，順序不動、也不開選單', (tester) async {
        final host = await pump(tester, layout);
        final gesture = await lift(tester, 'i1');
        final home = tester.getCenter(row('i1'));
        await dragTo(tester, gesture, home + const Offset(24, 24));
        await dragTo(tester, gesture, home);
        await gesture.up();
        await tester.pumpAndSettle();
        expect(host.held, isEmpty);
        expect(host.moves, isEmpty);
      });

      testWidgets('直排的只上下動，網格跟著手指走', (tester) async {
        await pump(tester, layout);
        final gesture = await lift(tester, 'i1');
        await tester.pump(AppMotion.menu);
        await dragTo(tester, gesture, _finger + const Offset(40, 70));
        final lifted = tester.getCenter(find.text('i1').last);
        final dx = lifted.dx - tester.getCenter(find.text('i1').first).dx;
        if (layout == _Layout.grid) {
          expect(dx.abs(), greaterThan(20));
        } else {
          expect(dx.abs(), lessThan(8), reason: '只有放大的差');
        }
        await gesture.up();
        await tester.pumpAndSettle();
      });

      testWidgets('不能拖時照舊由項目自己接長按', (tester) async {
        final host = await pump(tester, layout);
        host.change(() => host.enabled = false);
        await tester.pump();
        await tester.longPress(row('i1'));
        await tester.pumpAndSettle();
        expect(host.held, ['i1:own']);
        expect(host.moves, isEmpty);
      });

      testWidgets('拖到畫面下緣會自動捲，放在一開始看不到的位置', (tester) async {
        final host = await pump(tester, layout, count: 60);
        final gesture = await lift(tester, 'i0');
        await dragTo(tester, gesture, const Offset(200, 590));
        for (var i = 0; i < 120; i++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
        await gesture.up();
        await tester.pumpAndSettle();
        expect(host.all.indexOf('i0'), greaterThan(15));
        expect(host.moves, hasLength(1));
        final position = tester
            .state<ScrollableState>(find.byType(Scrollable))
            .position;
        expect(position.pixels, greaterThan(100));
        final box = tester.getRect(row('i0'));
        expect(box.bottom, lessThanOrEqualTo(600 + box.height));
        expect(box.top, greaterThan(0));
      });

      testWidgets('只看到一部分時，換算成整份清單的順序', (tester) async {
        final host = await pump(tester, layout, count: 8);
        host.change(
          () => host.visible = (id) => int.parse(id.substring(1)).isEven,
        );
        await tester.pumpAndSettle();
        // 看到 0 2 4 6；6 拖到 2 前面。
        final gesture = await lift(tester, 'i6');
        final target = tester.getCenter(row('i2'));
        await dragTo(tester, gesture, target - const Offset(0, 10));
        await gesture.up();
        await tester.pumpAndSettle();
        expect(host.all, ['i0', 'i1', 'i6', 'i2', 'i3', 'i4', 'i5', 'i7']);
      });

      testWidgets('拖的途中不重建頁面和每一列', (tester) async {
        final host = await pump(tester, layout);
        final builds = host.builds;
        final gesture = await lift(tester, 'i0');
        await tester.pump(AppMotion.menu);
        final rows = Map.of(host.rowBuilds);
        final target = tester.getCenter(row('i4'));
        await dragTo(tester, gesture, target, steps: 20);
        expect(host.builds, builds);
        expect(host.rowBuilds, rows);
        await gesture.up();
        await tester.pumpAndSettle();
      });

      testWidgets('寫入途中重讀到舊順序，畫面不跳回去', (tester) async {
        final host = await pump(tester, layout);
        final written = Completer<void>();
        host.write = () async {
          final before = host.all;
          final after = host.moves.last.applyTo(before, (id) => id);
          host.change(() => host.all = after);
          await Future<void>.delayed(const Duration(milliseconds: 600));
          host.change(() => host.all = before);
          await written.future;
          host.change(() => host.all = after);
        };
        final slot = tester.getCenter(row('i3'));
        final gesture = await lift(tester, 'i1');
        await dragTo(tester, gesture, slot + const Offset(0, 10));
        await gesture.up();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 550));
        expect(_paintedCenter(tester, 'i1'), slot);
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump();
        expect(host.all, ['i0', 'i1', 'i2', 'i3', 'i4'], reason: '讀回舊的');
        expect(_paintedCenter(tester, 'i1'), slot, reason: '畫面照放下後的順序');
        written.complete();
        await tester.pumpAndSettle();
        expect(host.all, ['i0', 'i2', 'i3', 'i1', 'i4']);
        expect(_paintedCenter(tester, 'i1'), slot);
      });

      testWidgets('沒寫成就滑回原位', (tester) async {
        final host = await pump(tester, layout);
        host.write = () => Future.delayed(const Duration(milliseconds: 50));
        final home = tester.getCenter(row('i1'));
        final gesture = await lift(tester, 'i1');
        await dragTo(tester, gesture, tester.getCenter(row('i3')));
        await gesture.up();
        await tester.pump(const Duration(milliseconds: 60));
        await tester.pumpAndSettle();
        expect(host.moves, hasLength(1));
        expect(_paintedCenter(tester, 'i1'), home);
        await tester.tapAt(home);
        expect(host.tapped, ['i1']);
      });

      testWidgets('拖的途中清單多一項、少一項，照鄰居放', (tester) async {
        final host = await pump(tester, layout);
        final gesture = await lift(tester, 'i0');
        await dragTo(
          tester,
          gesture,
          tester.getCenter(row('i3')) - const Offset(0, 10),
        );
        host.change(() => host.all = ['new', 'i0', 'i2', 'i3', 'i4']);
        await tester.pump();
        await gesture.up();
        await tester.pumpAndSettle();
        expect(host.moves, hasLength(1));
        expect(host.all.toSet(), {'new', 'i0', 'i2', 'i3', 'i4'});
        expect(host.all.indexOf('i0'), greaterThan(host.all.indexOf('i2')));
        expect(tester.takeException(), isNull);
      });

      testWidgets('拖著的那一項被刪掉，放開不出錯也不開選單', (tester) async {
        final host = await pump(tester, layout);
        final gesture = await lift(tester, 'i1');
        host.change(() => host.all = ['i0', 'i2', 'i3', 'i4']);
        await tester.pumpAndSettle();
        expect(find.text('i1'), findsNothing);
        await gesture.moveBy(const Offset(0, 100));
        await gesture.up();
        await tester.pumpAndSettle();
        expect(host.moves, isEmpty);
        expect(host.held, isEmpty);
      });

      testWidgets('切到背景或轉螢幕就放回去', (tester) async {
        final host = await pump(tester, layout);
        var gesture = await lift(tester, 'i1');
        await dragTo(tester, gesture, tester.getCenter(row('i4')));
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        await gesture.up();
        await tester.pumpAndSettle();
        expect(host.moves, isEmpty);
        expect(host.held, isEmpty);

        gesture = await lift(tester, 'i1');
        await dragTo(tester, gesture, tester.getCenter(row('i4')));
        tester.view.physicalSize = const Size(600, 400);
        await tester.pumpAndSettle();
        expect(find.text('i1'), findsOneWidget);
        await gesture.up();
        await tester.pumpAndSettle();
        expect(host.moves, isEmpty);
      });

      testWidgets('系統關閉動畫時直接到位', (tester) async {
        final host = await pump(tester, layout, still: true);
        final slot = tester.getCenter(row('i3'));
        final vacated = tester.getCenter(row('i1'));
        final gesture = await lift(tester, 'i1');
        await dragTo(tester, gesture, slot + const Offset(0, 10));
        await gesture.up();
        await tester.pump();
        await tester.pump();
        expect(host.all, ['i0', 'i2', 'i3', 'i1', 'i4']);
        expect(_paintedCenter(tester, 'i1'), slot);
        expect(_paintedCenter(tester, 'i2'), vacated);
      });

      testWidgets('只有一項時拿得起來、放回原位', (tester) async {
        final host = await pump(tester, layout, count: 1);
        final gesture = await lift(tester, 'i0');
        await dragTo(tester, gesture, const Offset(300, 400));
        await gesture.up();
        await tester.pumpAndSettle();
        expect(host.moves, isEmpty);
        expect(find.text('i0'), findsOneWidget);
      });

      testWidgets('讀屏能往前、往後移', (tester) async {
        final semantics = tester.ensureSemantics();
        final host = await pump(tester, layout);
        final node = tester.getSemantics(find.text('i1'));
        final data = node.getSemanticsData();
        final labels = [
          for (final id in data.customSemanticsActionIds ?? const <int>[])
            CustomSemanticsAction.getAction(id)!.label,
        ];
        expect(labels, [
          'Move to the start',
          'Move up',
          'Move down',
          'Move to the end',
        ]);
        node.owner!.performAction(
          node.id,
          SemanticsAction.customAction,
          CustomSemanticsAction.getIdentifier(
            const CustomSemanticsAction(label: 'Move down'),
          ),
        );
        await tester.pumpAndSettle();
        expect(host.all, ['i0', 'i2', 'i1', 'i3', 'i4']);
        semantics.dispose();
      });
    });
  }

  test('照鄰居換算：後面的不在了就接在前面的後面，都不在就不動', () {
    String self(String id) => id;
    const all = ['a', 'b', 'c', 'd'];
    expect(
      const ReorderMove('a', next: 'd', previous: 'c').applyTo(all, self),
      ['b', 'c', 'a', 'd'],
    );
    expect(
      const ReorderMove('a', next: 'x', previous: 'c').applyTo(all, self),
      ['b', 'c', 'a', 'd'],
    );
    expect(const ReorderMove('a', previous: 'd').applyTo(all, self), [
      'b',
      'c',
      'd',
      'a',
    ]);
    expect(const ReorderMove('a', next: 'x').applyTo(all, self), all);
    expect(const ReorderMove('x', next: 'a').applyTo(all, self), all);
  });
}

/// 手指現在的位置。
Offset _finger = Offset.zero;

/// 畫在螢幕上的中心：讓位只動繪製，要量項目裡面的內容。
Offset _paintedCenter(WidgetTester tester, String id) {
  final box = tester.renderObject<RenderBox>(
    find.descendant(
      of: find.byKey(ValueKey(id)),
      matching: find.byType(InkWell),
    ),
  );
  return box.localToGlobal(box.size.center(Offset.zero));
}

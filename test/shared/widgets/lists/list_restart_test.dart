import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/widgets/lists/drag_reorder.dart';
import 'package:night_reader/shared/widgets/lists/list_swap.dart';

import '../../../support/painted_rows.dart';

/// 捲到深處換掉整份清單：只建看得到的那幾列，不從第一列一路建下來。
void main() {
  late ValueNotifier<List<int>> ids;
  late ScrollController controller;
  final built = <int>[];

  /// 每一列高度不同，和 App 的規則、書源一樣。
  double mixed(int id) => 56.0 + id % 5 * 12;

  /// 一段都矮、一段都高：照畫面上的平均推算差最多。
  double inRuns(int id) => id ~/ 30 % 2 == 0 ? 48 : 150;

  late double Function(int id) heightOf;
  setUp(() => heightOf = mixed);

  /// [keepFirst] 時第一次建的列捲走後留著，和進場先建好的列一樣。
  Future<void> pumpList(
    WidgetTester tester,
    List<int> first, {
    bool keepFirst = false,
  }) async {
    var entering = keepFirst;
    ids = ValueNotifier(first);
    addTearDown(ids.dispose);
    await tester.pumpWidget(
      MaterialApp(
        // 到頂時的拉長效果會讓每一列移動的距離不同，這裡只量清單排的位置。
        scrollBehavior: const MaterialScrollBehavior().copyWith(
          overscroll: false,
        ),
        home: Scaffold(
          body: ValueListenableBuilder(
            valueListenable: ids,
            builder: (context, list, _) => DragReorder(
              ids: list,
              slidesChanges: keepFirst,
              onReorder: (_) {},
              // 看法一直不變：每次都直接更新畫面上這一份。
              child: ListSwap(
                view: 0,
                builder: (_, scroll) => CustomScrollView(
                  controller: (controller = scroll),
                  slivers: [
                    const SliverPadding(padding: EdgeInsets.only(top: 80)),
                    SliverPadding(
                      padding: const EdgeInsets.only(bottom: 24),
                      sliver: DragReorderSliverList.builder(
                        itemCount: list.length,
                        findChildIndexCallback: DragReorder.indexFinder(list),
                        itemBuilder: (context, i) => DragReorderItem(
                          key: ValueKey(list[i]),
                          id: list[i],
                          child: _Keep(
                            keep: () => entering,
                            builder: (context) {
                              built.add(list[i]);
                              return SizedBox(
                                height: heightOf(list[i]),
                                child: Align(
                                  alignment: Alignment.topLeft,
                                  child: Text('列${list[i]}'),
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    entering = false;
  }

  List<int> range(int from, int count) => [
    for (var i = 0; i < count; i++) from + i,
  ];

  Future<int> swap(WidgetTester tester, List<int> next) async {
    built.clear();
    ids.value = next;
    await tester.pump();
    return built.length;
  }

  /// 看得到的列（畫面 600 高）各在哪裡。
  Map<int, double> shown(WidgetTester tester) => {
    for (final element in find.byType(Text).evaluate())
      int.parse((element.widget as Text).data!.substring(1)):
          (element.renderObject! as RenderBox).localToGlobal(Offset.zero).dy,
  };

  /// 一路捲回最上面，每一幀看得到的列一起動、動的距離沒有突然變大：校正位置
  /// 時畫面不跳。
  Future<void> backToTop(WidgetTester tester, {required bool fling}) async {
    var before = shown(tester);
    var last = double.infinity;
    var frames = 0;
    Future<void> check(double? step) async {
      await tester.pump(const Duration(milliseconds: 8));
      final now = shown(tester);
      final moved = [
        for (final MapEntry(:key, :value) in now.entries)
          if (before[key] case final from?) value - from,
      ];
      // 到頂的那一幀只動剩下的一點，還會拉長畫面。
      if (moved.isNotEmpty && controller.offset > 0) {
        for (final by in moved) {
          expect(by, moreOrLessEquals(moved.first, epsilon: 0.01));
        }
        if (step != null) {
          expect(moved.first, moreOrLessEquals(step, epsilon: 0.01));
        } else {
          expect(moved.first, lessThanOrEqualTo(last + 0.5), reason: '越滑越慢');
          expect(moved.first, greaterThanOrEqualTo(-0.01), reason: '不往回跳');
          // 甩出去的第一幀還沒動。
          if (moved.first > 0) last = moved.first;
        }
      }
      before = now;
    }

    if (fling) {
      while (controller.offset > 0 && frames++ < 60) {
        await tester.fling(
          find.byType(CustomScrollView),
          const Offset(0, 300),
          6000,
        );
        before = shown(tester);
        last = double.infinity;
        while (tester.binding.hasScheduledFrame) {
          await check(null);
        }
      }
    } else {
      final finger = await tester.startGesture(const Offset(400, 100));
      await finger.moveBy(const Offset(0, 30));
      await tester.pump();
      before = shown(tester);
      while (controller.offset > 0 && frames++ < 2000) {
        await finger.moveBy(const Offset(0, 45));
        await check(45);
      }
      await finger.up();
      await tester.pumpAndSettle();
    }
    expect(controller.offset, 0);
    expect(shown(tester)[ids.value.first], moreOrLessEquals(80));
  }

  /// 換好之後不再動：不往回滑、不彈。
  Future<void> expectStill(WidgetTester tester) async {
    final rest = controller.offset;
    final rows = shown(tester);
    expect(rows, isNotEmpty);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 8));
      expect(controller.offset, rest);
      expect(shown(tester), rows);
    }
  }

  final all = range(0, 300);
  List<int> starting(String digit) => [
    for (final i in all)
      if ('$i'.startsWith(digit)) i,
  ];

  testWidgets('結果變少、超過新的底：只建底部那幾列，同一幀就停在底', (tester) async {
    await pumpList(tester, all);
    controller.jumpTo(12000);
    await tester.pumpAndSettle();
    final found = starting('1');
    expect(await swap(tester, found), lessThan(40), reason: '一共 111 列');
    expect(tester.getBottomLeft(find.byKey(const ValueKey(199))).dy, 576);
    await expectStill(tester);
  });

  testWidgets('換成另一份、反轉、篩一半：位置照舊，只建附近的列', (tester) async {
    await pumpList(tester, all);
    controller.jumpTo(9000);
    await tester.pumpAndSettle();
    for (final next in [
      range(1000, 300),
      all,
      all.reversed.toList(),
      [
        for (final i in all)
          if (i.isEven) i,
      ],
      all,
    ]) {
      expect(await swap(tester, next), lessThan(40), reason: '${next.take(3)}');
      expect(controller.offset, 9000);
      expect(shown(tester), isNotEmpty);
    }
  });

  testWidgets('連續換兩次、換完馬上刪一列、換成沒有結果再換回來', (tester) async {
    await pumpList(tester, all);
    controller.jumpTo(12000);
    await tester.pumpAndSettle();
    ids.value = starting('1');
    ids.value = starting('2');
    built.clear();
    await tester.pump();
    expect(built.length, lessThan(40));
    expect(tester.getBottomLeft(find.byKey(const ValueKey(299))).dy, 576);
    expect(await swap(tester, starting('2')..remove(290)), lessThan(40));
    expect(find.text('列290'), findsNothing);
    expect(tester.getBottomLeft(find.byKey(const ValueKey(299))).dy, 576);
    await swap(tester, []);
    expect(controller.offset, 0);
    await swap(tester, all);
    expect(shown(tester)[0], 80);
    expect(tester.takeException(), isNull);
  });

  testWidgets('開頭的列還留著沒拆時，把看得到的列置頂：交錯滑過去，不出錯', (tester) async {
    heightOf = (id) => [56.0, 68.0, 80.0, 92.0, 104.0][Random(id).nextInt(5)];
    for (final by in [200.0, 330.0, 460.0, 700.0]) {
      await pumpList(tester, all, keepFirst: true);
      await tester.dragFrom(const Offset(400, 300), Offset(0, -by));
      await tester.pumpAndSettle();
      final visible = shown(tester).entries
          .where((row) => row.value > -40 && row.value < 600)
          .map((row) => row.key);
      for (final id in visible.toList()) {
        ids.value = [id, ...all.where((other) => other != id)];
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: '捲 $by，置頂 $id');
        ids.value = all;
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: '捲 $by，放回 $id');
      }
      await tester.pumpWidget(const SizedBox());
    }
  });

  for (final (tall, heights) in [('高矮相間', mixed), ('一段矮一段高', inRuns)]) {
    for (final depth in [150.0, 300.0, 400.0, 900.0, 2500.0, 9000.0]) {
      testWidgets('捲到 ${depth.toInt()} 一次刪到不滿一個畫面（$tall）：'
          '同一格就停好，不空白、不彈回', (tester) async {
        for (final left in [
          range(0, 5),
          range(2, 6),
          range(100, 6),
          range(295, 5),
          [for (var i = 7; i < 300; i += 60) i],
          [299],
        ]) {
          heightOf = heights;
          await pumpList(tester, all);
          for (var y = 0.0; y < depth; y += 300) {
            controller.jumpTo(y);
            await tester.pump();
          }
          controller.jumpTo(depth);
          await tester.pumpAndSettle();
          await swap(tester, left);
          final max = controller.position.maxScrollExtent;
          expect(controller.offset, lessThanOrEqualTo(max), reason: '$left');
          await expectStill(tester);
          controller.jumpTo(0);
          await tester.pump();
          var top = 80.0;
          for (final id in left) {
            if (top >= 600) break;
            expect(shown(tester)[id], moreOrLessEquals(top), reason: '$left');
            top += heightOf(id);
          }
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox());
        }
      });
    }
  }

  // 前面的列比推算的矮：到最上面時第一列還差一點，已經沒得往回捲。
  for (final (first, sign) in [('矮的', 1), ('高的', -1)]) {
    for (final step in [150.0, 400.0, 900.0]) {
      testWidgets('換成$first在前面，一格拖 ${step.toInt()} 到最上面：不空白，從第一列排起', (
        tester,
      ) async {
        for (final depth in [300.0, 700.0, 1500.0, 4000.0]) {
          heightOf = mixed;
          final next = [...all]
            ..sort((a, b) => sign * mixed(a).compareTo(mixed(b)));
          await pumpList(tester, all);
          for (var y = 0.0; y < depth; y += 300) {
            controller.jumpTo(y);
            await tester.pump();
          }
          controller.jumpTo(depth);
          await tester.pumpAndSettle();
          await swap(tester, next);
          final finger = await tester.startGesture(const Offset(400, 20));
          for (var i = 0; i < 80 && controller.offset > 0; i++) {
            await finger.moveBy(Offset(0, step));
            await tester.pump(const Duration(milliseconds: 50));
            expect(tester.takeException(), isNull, reason: '$depth 第 $i 格');
            expect(shown(tester), isNotEmpty, reason: '$depth 第 $i 格');
          }
          await finger.up();
          await tester.pumpAndSettle();
          expect(controller.offset, 0);
          var top = 80.0;
          for (final id in next) {
            if (top >= 600) break;
            expect(shown(tester)[id], moreOrLessEquals(top), reason: '$depth');
            top += heightOf(id);
          }
          await tester.pumpWidget(const SizedBox());
        }
      });
    }
  }

  testWidgets('換過清單後把鄰列捲進畫面（讀屏、拖到邊緣）：只挪那一點，看到的列不換掉', (tester) async {
    heightOf = inRuns;
    await pumpList(tester, all);
    controller.jumpTo(12000);
    await tester.pumpAndSettle();
    await swap(tester, starting('1'));
    for (final by in [-40.0, -40.0, 60.0, -300.0, 200.0]) {
      final before = shown(tester);
      controller.jumpTo(controller.offset + by);
      await tester.pump();
      final now = shown(tester);
      final moved = [
        for (final MapEntry(:key, :value) in now.entries)
          if (before[key] case final from?) value - from,
      ];
      expect(moved, isNotEmpty, reason: '挪 $by');
      for (final each in moved) {
        expect(each, moreOrLessEquals(-by, epsilon: 0.01));
      }
    }
  });

  for (final (name, to) in [
    ('反轉', all.reversed.toList()),
    (
      '換成另一份、每列都矮',
      [
        for (final i in range(1200, 900))
          if (inRuns(i) == 48) i,
      ],
    ),
    (
      '篩掉一半',
      [
        for (final i in all)
          if (i.isEven) i,
      ],
    ),
  ]) {
    testWidgets('手指拖著的那一格清單$name，接著拖回最上面：每一格跟著手指走', (tester) async {
      // 同一格換成別的列，高度差很多。
      heightOf = inRuns;
      await pumpList(tester, all);
      controller.jumpTo(5000);
      await tester.pumpAndSettle();
      final finger = await tester.startGesture(const Offset(400, 100));
      await finger.moveBy(const Offset(0, 30));
      await tester.pump();
      await finger.moveBy(const Offset(0, 45));
      expect(await swap(tester, to), lessThan(40), reason: '從附近的列重排');
      var before = shown(tester);
      expect(before, isNotEmpty);
      for (var i = 0; i < 2000 && controller.offset > 0; i++) {
        // 到頂的那一格只走剩下的一點：多走或少走就是那一格跳了一下。
        final by = min(45.0, controller.offset);
        await finger.moveBy(const Offset(0, 45));
        await tester.pump(const Duration(milliseconds: 8));
        final now = shown(tester);
        final moved = [
          for (final MapEntry(:key, :value) in now.entries)
            if (before[key] case final from?) value - from,
        ];
        expect(moved, isNotEmpty);
        for (final each in moved) {
          expect(each, moreOrLessEquals(by, epsilon: 0.01));
        }
        before = now;
      }
      await finger.up();
      await tester.pumpAndSettle();
      expect(controller.offset, 0);
      expect(shown(tester)[to.first], moreOrLessEquals(80));
    });
  }

  for (final (name, fling, by) in [
    ('手指拖著', false, -20.0),
    ('往下甩、還有慣性', true, -20.0),
    ('往回甩、還有慣性', true, 20.0),
  ]) {
    testWidgets('$name時資料變短：同一格停在新的底，不留白', (tester) async {
      await pumpList(tester, all);
      controller.jumpTo(12000);
      await tester.pumpAndSettle();
      final finger = await tester.startGesture(const Offset(400, 500));
      for (var i = 0; i < 6; i++) {
        await finger.moveBy(
          Offset(0, by),
          timeStamp: Duration(milliseconds: 8 * i),
        );
        await tester.pump(const Duration(milliseconds: 8));
      }
      if (fling) {
        await finger.up(timeStamp: const Duration(milliseconds: 41));
        await tester.pump(const Duration(milliseconds: 8));
        final from = controller.offset;
        await tester.pump(const Duration(milliseconds: 8));
        expect((from - controller.offset) * by, greaterThan(0), reason: '還在滑');
      } else {
        // 變短的那一格手指也在動：停著的話捲動本來就會自己收回底。
        await finger.moveBy(Offset(0, by));
      }
      await swap(tester, range(0, 20));
      expect(shown(tester), isNotEmpty);
      expect(tester.getBottomLeft(find.byKey(const ValueKey(19))).dy, 576);
      await expectStill(tester);
      if (!fling) {
        final before = controller.offset;
        await finger.moveBy(const Offset(0, 40));
        await tester.pump(const Duration(milliseconds: 8));
        expect(controller.offset, before - 40, reason: '手指照樣拖得動');
        await finger.up();
        await tester.pumpAndSettle();
      }
    });
  }

  for (final fling in [false, true]) {
    testWidgets('換過之後${fling ? '甩' : '拖'}回最上面，途中不跳', (tester) async {
      await pumpList(tester, all);
      controller.jumpTo(12000);
      await tester.pumpAndSettle();
      await swap(tester, starting('1'));
      await backToTop(tester, fling: fling);
    });

    final reversed = all.reversed.toList();
    final half = [
      for (final i in all)
        if (i.isEven) i,
    ];
    for (final (name, from, to) in [
      ('反轉', all, reversed),
      ('轉回來', reversed, all),
      ('篩一半', all, half),
      ('回到全部', half, all),
    ]) {
      testWidgets('$name之後${fling ? '甩' : '拖'}回最上面，途中不頓', (tester) async {
        // 同一格換成別的列，高度差很多。
        heightOf = inRuns;
        await pumpList(tester, from);
        controller.jumpTo(5000);
        await tester.pumpAndSettle();
        await swap(tester, to);
        await backToTop(tester, fling: fling);
      });
    }

    // 新的列比畫面上原本的矮很多、高很多：推出來的位置差最多。
    for (final (name, from, to) in [('高換矮', 4, 0), ('矮換高', 0, 4)]) {
      testWidgets('$name之後${fling ? '甩' : '拖'}回最上面，途中不跳', (tester) async {
        List<int> only(int kind, int count) => [
          for (var i = 0; i < count; i++) i * 5 + kind,
        ];
        await pumpList(tester, only(from, 300));
        controller.jumpTo(15000);
        await tester.pumpAndSettle();
        final next = only(to, 120);
        expect(await swap(tester, next), lessThan(60));
        expect(tester.getBottomLeft(find.byKey(ValueKey(next.last))).dy, 576);
        await expectStill(tester);
        await backToTop(tester, fling: fling);
      });
    }
  }

  testWidgets('換清單的同時指定位置：照實際的列高到那裡', (tester) async {
    await pumpList(tester, all);
    controller.jumpTo(12000);
    await tester.pumpAndSettle();
    final next = range(1000, 300);
    final double at =
        80 + next.take(100).fold(0.0, (sum, id) => sum + heightOf(id));
    ids.value = next;
    controller.jumpTo(at);
    await tester.pump();
    expect(shown(tester)[1100], 0);
  });

  testWidgets('新的列高很多、其實還沒到底：畫面照樣排滿，不再動，捲得回最上面', (tester) async {
    List<int> only(int kind, int count) => [
      for (var i = 0; i < count; i++) i * 5 + kind,
    ];
    await pumpList(tester, only(0, 300));
    controller.jumpTo(15000);
    await tester.pumpAndSettle();
    expect(await swap(tester, only(4, 200)), lessThan(40));
    await expectStill(tester);
    await backToTop(tester, fling: true);
  });

  /// 從第一列一路排下來時，看得到的列該在哪裡。
  void expectExact(WidgetTester tester, String reason) {
    final rows = shown(tester);
    expect(rows.length, greaterThan(3), reason: reason);
    var at = 80 - controller.offset;
    for (final id in ids.value) {
      if (rows[id] case final y?) {
        expect(y, moreOrLessEquals(at, epsilon: 0.01), reason: '$reason 列$id');
      }
      at += heightOf(id);
    }
  }

  for (final (name, height) in [('混合', mixed), ('成段差很多', inRuns)]) {
    testWidgets('列高$name，深處改一列：每一列的位置和從第一列排下來一樣', (tester) async {
      heightOf = height;
      await pumpList(tester, all);
      for (final offset in [9000.0, 9700.0, 12345.0]) {
        for (final upper in [true, false]) {
          for (final (what, change) in <(String, List<int> Function(int))>[
            ('置頂', (id) => [id, ...all.where((i) => i != id)]),
            ('刪除', (id) => [...all.where((i) => i != id)]),
            ('移到最後', (id) => [...all.where((i) => i != id), id]),
            ('插入', (id) => [...all]..insert(all.indexOf(id), 1004)),
            ('插在後面', (id) => [...all]..insert(all.indexOf(id) + 1, 1030)),
            (
              '和下一列對調',
              (id) => [...all]
                ..remove(id)
                ..insert(all.indexOf(id) + 1, id),
            ),
          ]) {
            await swap(tester, all);
            await tester.pumpAndSettle();
            controller.jumpTo(offset);
            await tester.pumpAndSettle();
            final where = '$what${upper ? '上' : '下'}半 $offset';
            expectExact(tester, '$where 之前');
            final rows = shown(tester).entries.where(
              (row) => upper
                  ? row.value > 0 && row.value < 250
                  : row.value > 330 && row.value < 560,
            );
            final built = await swap(tester, change(rows.first.key));
            expect(built, lessThan(40), reason: where);
            await tester.pumpAndSettle();
            expect(controller.offset, offset, reason: where);
            expectExact(tester, where);
          }
        }
      }
    });
  }

  /// 每一格往下走、不往回跳，走到最上面。
  Future<void> watchToTop(
    WidgetTester tester, {
    required int ms,
    int ignoring = -1,
  }) async {
    var before = shown(tester);
    for (var i = 0; i < 4000 && controller.offset > 0; i++) {
      await tester.pump(Duration(milliseconds: ms));
      final now = shown(tester);
      for (final MapEntry(:key, :value) in now.entries) {
        if (before[key] case final from? when key != ignoring) {
          expect(value, greaterThanOrEqualTo(from - 0.01), reason: '第 $i 格');
        }
      }
      before = now;
    }
    expect(controller.offset, 0);
  }

  /// 深處換掉整份，位置是推算的：真正的上面比推算的矮、高、或一段一段差很多。
  final guesses = <(String, double Function(int), List<int> Function())>[
    (
      '混合',
      mixed,
      () => [
        for (final i in all)
          if ('$i'.startsWith('1')) i,
      ],
    ),
    ('上面矮', (id) => id < 90 ? 48 : 150, () => range(0, 150)),
    ('上面高', (id) => id < 90 ? 150 : 48, () => range(0, 200)),
    ('成段', inRuns, () => all.reversed.toList()),
  ];
  Future<void> guess(
    WidgetTester tester,
    double Function(int) height,
    List<int> next,
  ) async {
    heightOf = height;
    await pumpList(tester, range(1000, 300));
    controller.jumpTo(12000);
    await tester.pumpAndSettle();
    expect(await swap(tester, next), lessThan(40));
    await tester.pumpAndSettle();
  }

  for (final (name, height, next) in guesses) {
    for (final ms in [8, 33, 120]) {
      testWidgets('換過之後點狀態列回最上面（$name，一格 $ms 毫秒）：不往回跳', (tester) async {
        await guess(tester, height, next());
        unawaited(
          controller.animateTo(
            0,
            duration: const Duration(milliseconds: 1000),
            curve: Curves.linearToEaseOut,
          ),
        );
        await watchToTop(tester, ms: ms);
        expectExact(tester, '回到最上面');
        await expectStill(tester);
      });
    }

    testWidgets('換過之後跳到別的位置（$name）：停在指定的地方', (tester) async {
      await guess(tester, height, next());
      controller.jumpTo(4000);
      await tester.pump();
      expect(controller.offset, 4000);
      await expectStill(tester);
      controller.jumpTo(100);
      await tester.pump();
      expect(controller.offset, 100);
      expectExact(tester, '跳到頂端附近');
      await expectStill(tester);
      await guess(tester, height, next());
      controller.jumpTo(0);
      await tester.pump();
      expect(controller.offset, 0);
      expectExact(tester, '跳到最上面');
      await expectStill(tester);
    });

    testWidgets('換過之後拖著一列到上緣，自動捲到最上面（$name）：不往回跳', (tester) async {
      await guess(tester, height, next());
      final held = shown(tester).entries.firstWhere((row) => row.value > 200);
      final finger = await tester.startGesture(Offset(8, held.value + 8));
      await tester.pump(const Duration(seconds: 1));
      await finger.moveTo(const Offset(8, 100));
      await tester.pump(const Duration(milliseconds: 8));
      await finger.moveTo(const Offset(8, 8));
      await tester.pump(const Duration(milliseconds: 8));
      expect(tester.binding.hasScheduledFrame, isTrue);
      await watchToTop(tester, ms: 8, ignoring: held.key);
      await finger.up();
      await tester.pumpAndSettle();
      expect(controller.offset, 0);
      expect(shown(tester)[ids.value.first], 80);
    });
  }

  testWidgets('隨機換清單、跳、甩混在一起：排得完，不出錯', (tester) async {
    // 有的列收合成 0 高。
    heightOf = (id) => id % 7 == 0 ? 0 : mixed(id);
    for (var seed = 0; seed < 40; seed++) {
      final random = Random(seed);
      await tester.pumpWidget(const SizedBox());
      await pumpList(tester, range(0, 120));
      for (var step = 0; step < 14; step++) {
        final list = [...ids.value];
        final near = min(
          list.length - 1,
          controller.offset ~/ 74 + random.nextInt(9),
        );
        switch (random.nextInt(9)) {
          case 0:
            controller.jumpTo(
              random.nextDouble() * controller.position.maxScrollExtent,
            );
          case 1 when list.length > 2:
            list.insert(0, list.removeAt(near));
          case 2 when list.length > 2:
            list.add(list.removeAt(near));
          case 3 when list.length > 2:
            list.removeAt(near);
          case 4:
            list.insert(max(near, 0), 1000 + seed * 20 + step);
          case 5:
            list.setAll(0, list.reversed.toList());
          case 6:
            list.removeWhere((i) => i.isOdd);
          case 7:
            await tester.fling(
              find.byType(CustomScrollView),
              Offset(0, random.nextBool() ? 300 : -300),
              4000,
            );
          case _:
            list.shuffle(random);
        }
        ids.value = list;
        for (var i = random.nextInt(4); i >= 0; i--) {
          await tester.pump(Duration(milliseconds: 8 + random.nextInt(60)));
          expect(tester.takeException(), isNull, reason: '第 $seed 組第 $step 步');
        }
      }
      await tester.pumpAndSettle();
    }
  });

  testWidgets('捲到深處換看法：還沒輪到的列照平均的高度佔位，不必先排出真正的高度', (tester) async {
    final view = ValueNotifier(0);
    addTearDown(view.dispose);
    late ScrollController controller;
    var measured = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ValueListenableBuilder(
            valueListenable: view,
            builder: (context, name, _) => DragReorder(
              ids: range(0, 300),
              onReorder: (_) {},
              child: ListSwap(
                view: name,
                builder: (_, scroll) => CustomScrollView(
                  controller: (controller = scroll),
                  slivers: [
                    DragReorderSliverList.builder(
                      itemCount: 300,
                      itemBuilder: (context, i) => ListSwapSlot(
                        placeholderBuilder: (_) {
                          measured++;
                          return SizedBox(height: mixed(i));
                        },
                        child: SizedBox(height: mixed(i), child: Text('$name')),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    controller.jumpTo(5000);
    await tester.pumpAndSettle();
    view.value = 1;
    await tester.pumpAndSettle();
    expect(find.text('1').hitTestable(), findsWidgets);
    expect(controller.offset, moreOrLessEquals(5000, epsilon: 150));
    expect(measured, 0);
  });

  /// 每四列有一列高的清單換成反過來的一份，記下途中每一格每一列離「從第一列照
  /// 真正的高度排下來」差多少。[scroll] 是換之前捲到哪裡；[during] 在備著的時候
  /// 每一格呼叫一次。
  Future<void> reverse(
    WidgetTester tester, {
    required int count,
    required double scroll,
    Future<void> Function(TestGesture finger)? during,
  }) async {
    double heightOf(int id) => id % 4 == 0 ? 104 : 64;
    final view = ValueNotifier(false);
    addTearDown(view.dispose);
    late ScrollController controller;
    await tester.pumpWidget(
      MaterialApp(
        scrollBehavior: const MaterialScrollBehavior().copyWith(
          overscroll: false,
        ),
        home: Scaffold(
          body: ValueListenableBuilder(
            valueListenable: view,
            builder: (context, reversed, _) {
              final list = reversed
                  ? range(0, count).reversed.toList()
                  : range(0, count);
              return DragReorder(
                ids: list,
                onReorder: (_) {},
                child: ListSwap(
                  view: reversed,
                  builder: (_, scroll) => CustomScrollView(
                    controller: (controller = scroll),
                    slivers: [
                      DragReorderSliverList.builder(
                        itemCount: count,
                        itemBuilder: (context, i) => ListSwapSlot(
                          key: ValueKey(list[i]),
                          placeholderBuilder: (_) =>
                              SizedBox(height: heightOf(list[i])),
                          child: SizedBox(
                            height: heightOf(list[i]),
                            child: Align(
                              alignment: Alignment.topLeft,
                              child: Text('${reversed ? '反' : '正'}${list[i]}'),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    controller.jumpTo(scroll);
    await tester.pumpAndSettle();
    Map<int, double> rows() => {
      for (final row in paintedRows(tester, find.byType(Text)))
        if ((row.widget as Text).data! case final text when text[0] == '反')
          int.parse(text.substring(1)): (row.renderObject! as RenderBox)
              .localToGlobal(Offset.zero)
              .dy,
    };

    final finger = await tester.startGesture(const Offset(400, 300));
    if (during == null) await finger.up();
    view.value = true;
    // 先開始備著，才往下拖。
    if (during != null) await tester.pump();
    for (var i = 0; i < 40 && rows().isEmpty; i++) {
      await during?.call(finger);
      await tester.pump(const Duration(milliseconds: 8));
    }
    if (during != null) await finger.up();
    await tester.pumpAndSettle();

    final position = PrimaryScrollController.of(
      tester.element(find.byType(ListSwap)),
    ).position;
    if (during == null) expect(position.pixels, scroll, reason: '換上時停在原處');
    void inPlace() {
      final now = rows();
      expect(now, isNotEmpty);
      for (final MapEntry(key: id, value: at) in now.entries) {
        var above = 0.0;
        for (var other = count - 1; other > id; other--) {
          above += heightOf(other);
        }
        expect(
          at + position.pixels,
          moreOrLessEquals(above, epsilon: 0.01),
          reason: '捲到 ${position.pixels}，列 $id',
        );
      }
    }

    inPlace();
    // 往回拖到最上面，每一格手指走多少列就走多少。
    final back = await tester.startGesture(const Offset(400, 100));
    await back.moveBy(const Offset(0, 20));
    await tester.pump(const Duration(milliseconds: 8));
    while (position.pixels > 20) {
      final before = rows();
      await back.moveBy(const Offset(0, 10));
      await tester.pump(const Duration(milliseconds: 8));
      for (final MapEntry(key: id, value: at) in rows().entries) {
        if (before[id] case final was?) {
          expect(at - was, moreOrLessEquals(10, epsilon: 0.01));
        }
      }
      inPlace();
    }
    await back.up();
    await tester.pumpAndSettle();
  }

  for (final (count, scroll) in [
    (300, 100.0),
    (300, 400.0),
    (300, 500.0),
    (20, 700.0),
  ]) {
    testWidgets('$count 列、高度不一致的清單捲到 ${scroll.toInt()} 整份反過來：'
        '位置和從第一列排下來一樣，往回拖不頓', (tester) async {
      await reverse(tester, count: count, scroll: scroll);
    });
  }

  testWidgets('停在最上面時整份反過來，備著的時候往下拖：位置照樣準，往回拖不頓', (tester) async {
    await reverse(
      tester,
      count: 300,
      scroll: 0,
      // 手機忙時一格就捲過好幾列，還沒輪到的列直接捲出去。
      during: (finger) => finger.moveBy(const Offset(0, -240)),
    );
  });
}

class _Keep extends StatefulWidget {
  const _Keep({required this.keep, required this.builder});

  final bool Function() keep;
  final WidgetBuilder builder;

  @override
  State<_Keep> createState() => _KeepState();
}

class _KeepState extends State<_Keep> with AutomaticKeepAliveClientMixin {
  @override
  late final bool wantKeepAlive = widget.keep();

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.builder(context);
  }
}

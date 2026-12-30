import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/widgets/lists/list_swap.dart';

import '../../../support/painted_rows.dart';

/// 清單換看法時先在底下排好再換上（ADR 0037 策略一）。
void main() {
  late ValueNotifier<String> view;

  /// 一次多進來幾筆，與加一就讓頁面自己重建一次的計數。
  late ValueNotifier<int> added;
  late ValueNotifier<int> rebuilds;

  var swaps = 0;

  /// 建了幾列。
  var built = 0;

  /// 每一種看法有幾列。
  int countOf(String name) => (name == '少' ? 20 : 300) + added.value;

  Future<void> pumpList(
    WidgetTester tester, {
    bool fromBlank = false,
    ValueChanged<String>? onTap,
    bool sameHeight = true,
  }) async {
    swaps = 0;
    view = ValueNotifier('甲');
    added = ValueNotifier(0);
    rebuilds = ValueNotifier(0);
    addTearDown(view.dispose);
    addTearDown(added.dispose);
    addTearDown(rebuilds.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListenableBuilder(
            listenable: Listenable.merge([view, added, rebuilds]),
            builder: (context, _) {
              // 每一份清單記著自己是哪一種看法、那時有幾列。
              final name = view.value;
              final count = countOf(name);
              return ListSwap(
                view: name,
                fromBlank: fromBlank,
                onSwapped: () => swaps++,
                builder: (context, controller) => ListView.builder(
                  controller: controller,
                  itemExtent: sameHeight ? 50 : null,
                  itemCount: count,
                  itemBuilder: (context, i) => ListSwapSlot(
                    placeholderBuilder: (_) => const SizedBox(height: 50),
                    child: onTap == null
                        ? Builder(
                            builder: (_) {
                              built++;
                              return SizedBox(
                                height: 50,
                                child: Text('$name$i'),
                              );
                            },
                          )
                        : GestureDetector(
                            key: ValueKey('$name$i'),
                            behavior: HitTestBehavior.opaque,
                            onTap: () => onTap('$name$i'),
                            child: Text('$name$i'),
                          ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
    if (!fromBlank) await tester.pumpAndSettle();
  }

  testWidgets('點狀態列捲回頂端的那個 controller 只帶動畫面上這一份', (tester) async {
    await pumpList(tester);
    final primary = PrimaryScrollController.of(
      tester.element(find.byType(ListSwap)),
    );
    await tester.drag(find.text('甲3'), const Offset(0, -500));
    await tester.pumpAndSettle();
    expect(primary.position.pixels, greaterThan(300));

    view.value = '乙';
    await tester.pump();
    expect(primary.positions, hasLength(1), reason: '底下還在建的那份不算');
    await tester.pumpAndSettle();
    expect(find.text('甲10'), findsNothing);
    expect(primary.positions, hasLength(1));
    expect(primary.position.pixels, greaterThan(300), reason: '捲到的位置照舊');

    primary.jumpTo(0);
    await tester.pumpAndSettle();
    expect(find.text('乙0').hitTestable(), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  ScrollPosition position(WidgetTester tester) =>
      PrimaryScrollController.of(tester.element(find.byType(ListSwap)))
          .position;

  /// 畫面上看得到的是哪一種看法；中間不能是空的，也不能兩份都在。
  String shownView(WidgetTester tester) {
    final names = {
      for (final element in paintedRows(tester, find.byType(Text)))
        (element.widget as Text).data!.replaceAll(RegExp(r'\d+$'), ''),
    };
    expect(names, hasLength(1), reason: '畫面上只有一份清單');
    return names.single;
  }

  /// 畫面上那份捲到哪裡，照看得到的列算。
  double shownOffset(WidgetTester tester) {
    final row = find.byType(Text).hitTestable().evaluate().first;
    final i = int.parse(
      RegExp(r'\d+$').firstMatch((row.widget as Text).data!)![0]!,
    );
    final box = row.renderObject! as RenderBox;
    return i * 50 - box.localToGlobal(Offset.zero).dy;
  }

  // 一幀多久：120Hz、60Hz，與手機忙的時候。
  for (final ms in [8, 16, 33, 50]) {
    final step = Duration(milliseconds: ms);
    for (final (where, from) in [('頂端', 0.0), ('深處', 10000.0)]) {
      testWidgets('在$where換看法（一幀 $ms 毫秒）：備好就換上，位置照舊', (tester) async {
        await pumpList(tester);
        position(tester).jumpTo(from);
        await tester.pumpAndSettle();
        final row = from ~/ 50 + 5;
        expect(find.text('甲$row').hitTestable(), findsOneWidget);
        view.value = '乙';
        await tester.pump();
        var waited = Duration.zero;
        while (shownView(tester) == '甲') {
          expect(shownOffset(tester), from);
          await tester.pump(step);
          waited += step;
        }
        expect(waited, lessThanOrEqualTo(ListSwap.longestWait + step * 3));
        for (var i = 0; i < 10; i++) {
          expect(shownView(tester), '乙');
          expect(find.text('乙$row').hitTestable(), findsOneWidget);
          expect(find.textContaining('甲', skipOffstage: false), findsNothing);
          expect(shownOffset(tester), from);
          await tester.pump(step);
        }
      });

      testWidgets('在$where一直打字（一幀 $ms 毫秒）：舊的清單不會一直留著', (tester) async {
        await pumpList(tester);
        position(tester).jumpTo(from);
        await tester.pumpAndSettle();
        var last = '甲';
        var stale = Duration.zero;
        var updates = 0;
        for (var key = 0; key < 10; key++) {
          view.value = '第${String.fromCharCode(97 + key)}字';
          for (var spent = Duration.zero; spent.inMilliseconds < 80;) {
            await tester.pump(step);
            spent += step;
            stale += step;
            final now = shownView(tester);
            if (now == last) continue;
            last = now;
            stale = Duration.zero;
            updates++;
            expect(shownOffset(tester), from);
          }
          expect(
            stale,
            lessThanOrEqualTo(
              ListSwap.longestWait +
                  const Duration(milliseconds: 80) +
                  step * 3,
            ),
          );
        }
        expect(updates, greaterThanOrEqualTo(3));
        await tester.pumpAndSettle();
        expect(shownView(tester), '第j字');
      });
    }
  }

  testWidgets('捲下去後結果變少：換上的那一幀就停在新的底，不往回滑', (tester) async {
    await pumpList(tester);
    position(tester).jumpTo(10000);
    await tester.pumpAndSettle();
    view.value = '少';
    final offsets = <double>[];
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      final at = shownOffset(tester);
      expect(at, shownView(tester) == '甲' ? 10000 : 20 * 50 - 600);
      if (offsets.lastOrNull != at) offsets.add(at);
    }
    // 途中只有原本的位置與新的底。
    expect(offsets, [10000, position(tester).maxScrollExtent]);
  });

  testWidgets('備著的時候手指在捲、甩出去還有慣性：換上那一幀不頓、不停下', (tester) async {
    await pumpList(tester);
    position(tester).jumpTo(5000);
    await tester.pumpAndSettle();
    final finger = await tester.startGesture(const Offset(400, 500));
    await finger.moveBy(const Offset(0, -30));
    await tester.pump(const Duration(milliseconds: 8));
    view.value = '乙';
    for (var i = 0; i < 30; i++) {
      final before = position(tester).pixels;
      await finger.moveBy(
        const Offset(0, -20),
        timeStamp: Duration(milliseconds: 8 * i),
      );
      await tester.pump(const Duration(milliseconds: 8));
      expect(position(tester).pixels - before, 20, reason: '第 $i 幀');
    }
    expect(shownView(tester), '乙');
    await finger.up(timeStamp: const Duration(milliseconds: 240));
    view.value = '丙';
    var speed = double.infinity;
    for (var i = 0; i < 40; i++) {
      final before = position(tester).pixels;
      await tester.pump(const Duration(milliseconds: 8));
      final moved = position(tester).pixels - before;
      if (i == 0) continue;
      expect(moved, greaterThan(0), reason: '第 $i 幀還在滑');
      expect(moved, lessThanOrEqualTo(speed + 0.5), reason: '第 $i 幀');
      speed = moved;
    }
    expect(find.textContaining('丙'), findsWidgets);
    expect(find.textContaining('乙'), findsNothing);
  });

  testWidgets('按住不動時換看法：直接更新畫面上這一份，接著照樣拖得動', (tester) async {
    // 列可以點：按住時清單還沒算是在捲，只有手指按著看得出來。
    await pumpList(tester, onTap: (_) {});
    position(tester).jumpTo(5000);
    await tester.pumpAndSettle();
    final shown = position(tester);
    final finger = await tester.startGesture(const Offset(400, 500));
    expect(shown.isScrollingNotifier.value, isFalse);
    view.value = '乙';
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 8));
    }
    expect(shownView(tester), '乙');
    expect(position(tester), same(shown), reason: '整份換掉的話手勢就斷了');
    await finger.moveBy(const Offset(0, -30));
    await finger.moveBy(const Offset(0, -40));
    await tester.pump(const Duration(milliseconds: 8));
    expect(position(tester).pixels, greaterThan(5000));
    await finger.up();
    await tester.pumpAndSettle();
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets('清單還在滑時換看法：一格只建幾列，速度接得上，停在原本會停的地方（'
        '${platform.name}）', (tester) async {
      debugDefaultTargetPlatformOverride = platform;

      /// 甩出去，第三格換成 [next]；傳回停在哪裡。
      Future<double> fling(String? next) async {
        await pumpList(tester);
        position(tester).jumpTo(5000);
        await tester.pumpAndSettle();
        await tester.fling(find.byType(ListSwap), const Offset(0, -200), 2000);
        await tester.pump(const Duration(milliseconds: 8));
        await tester.pump(const Duration(milliseconds: 8));
        if (next != null) view.value = next;
        var speed = double.infinity;
        var frames = 0;
        for (var i = 0; tester.binding.hasScheduledFrame; i++) {
          final before = position(tester).pixels;
          built = 0;
          await tester.pump(const Duration(milliseconds: 8));
          final moved = position(tester).pixels - before;
          if (next != null) {
            expect(built, lessThanOrEqualTo(4), reason: '第 $i 格');
          }
          if (frames == 0 && swaps > 0) frames = i;
          if (moved == 0) continue;
          expect(moved, greaterThan(0), reason: '第 $i 格');
          expect(moved, lessThanOrEqualTo(speed + 0.5), reason: '第 $i 格');
          expect(moved, greaterThan(speed.isFinite ? speed * 0.8 - 0.5 : 0));
          speed = moved;
        }
        if (next != null) expect(frames, inInclusiveRange(1, 21));
        final rest = position(tester).pixels;
        await tester.pumpWidget(const SizedBox());
        return rest;
      }

      final plain = await fling(null);
      expect(await fling('乙'), moreOrLessEquals(plain, epsilon: 5));
      debugDefaultTargetPlatformOverride = null;
    });
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets('手指正在拖時換看法：一格只建幾列，換上後同一根手指接著拖，放開照樣甩得出去（'
        '${platform.name}）', (tester) async {
      debugDefaultTargetPlatformOverride = platform;

      /// 每格拖 10 點，途中依序換成 [names]，拖完放開；傳回停在哪裡。
      Future<double> drag(List<String> names) async {
        await pumpList(tester);
        position(tester).jumpTo(5000);
        await tester.pumpAndSettle();
        final finger = await tester.startGesture(const Offset(400, 500));
        var time = Duration.zero;
        for (var i = 0; i < 80; i++) {
          final before = position(tester).pixels;
          if (i >= 5 && i % 35 == 5 && names.length > i ~/ 35) {
            view.value = names[i ~/ 35];
          }
          built = 0;
          time += const Duration(milliseconds: 8);
          await finger.moveBy(const Offset(0, -10), timeStamp: time);
          await tester.pump(const Duration(milliseconds: 8));
          if (i > 5) {
            expect(
              position(tester).pixels - before,
              moreOrLessEquals(10, epsilon: 0.01),
              reason: '第 $i 格',
            );
          }
          if (names.isNotEmpty) {
            expect(built, lessThanOrEqualTo(4), reason: '第 $i 格');
          }
        }
        expect(swaps, names.length);
        if (names.isNotEmpty) expect(shownView(tester), names.last);
        final released = position(tester).pixels;
        await finger.up(timeStamp: time);
        await tester.pumpAndSettle();
        final rest = position(tester).pixels;
        expect(rest, greaterThan(released + 100));
        if (names.isNotEmpty) {
          expect(
            find.textContaining('甲', skipOffstage: false),
            findsNothing,
            reason: '手指離開後舊的那份就拿掉',
          );
          expect(find.byType(ListView, skipOffstage: false), findsOneWidget);
        }
        // 之後照常拖得動。
        await tester.drag(find.byType(ListSwap), const Offset(0, 100));
        await tester.pumpAndSettle();
        expect(position(tester).pixels, lessThan(rest));
        await tester.pumpWidget(const SizedBox());
        return rest;
      }

      final plain = await drag([]);
      expect(await drag(['乙']), moreOrLessEquals(plain, epsilon: 1));
      expect(await drag(['乙', '丙']), moreOrLessEquals(plain, epsilon: 1));
      debugDefaultTargetPlatformOverride = null;
    });
  }

  /// 第二根手指做什麼，[i] 是它碰到畫面後第幾格；傳回兩根手指各走多少。
  final seconds = <String, (double, double) Function(int i)>{
    '碰一下就放開': (_) => (-10, 0),
    '一起拖': (_) => (-10, -6),
    '原本的手指先放開，停一會再接著拖': (i) => (i < 4 ? -10 : 0, i < 10 ? 0 : -8),
  };
  for (final MapEntry(key: what, value: moves) in seconds.entries) {
    testWidgets('拖到一半換了清單，第二根手指$what：每一格和沒換清單一樣', (tester) async {
      /// 第 6 格換看法、第 [touch] 格第二根手指碰到畫面。
      Future<List<double>> drag(int touch, {required bool swap}) async {
        await pumpList(tester);
        position(tester).jumpTo(5000);
        await tester.pumpAndSettle();
        final path = <double>[];
        var time = Duration.zero;
        final first = await tester.startGesture(const Offset(400, 500));
        TestGesture? second;
        var lifted = false;
        for (var i = 0; i < 60; i++) {
          if (i == 6 && swap) view.value = '乙';
          time += const Duration(milliseconds: 8);
          if (i == touch) {
            second = await tester.createGesture();
            await second.down(const Offset(200, 300), timeStamp: time);
          }
          final since = i - touch;
          final (one, two) = since < 0 ? (-10.0, 0.0) : moves(since);
          if (one != 0) {
            await first.moveBy(Offset(0, one), timeStamp: time);
          } else if (!lifted) {
            lifted = true;
            await first.up(timeStamp: time);
          }
          if (since > 0 && two != 0) {
            await second!.moveBy(Offset(0, two), timeStamp: time);
          }
          if (since == 3 && what.startsWith('碰')) {
            await second!.up(timeStamp: time);
            second = null;
          }
          await tester.pump(const Duration(milliseconds: 8));
          path.add(position(tester).pixels);
        }
        if (swap) {
          expect(swaps, 1);
          expect(shownView(tester), '乙');
        }
        await second?.up(timeStamp: time);
        if (!lifted) await first.up(timeStamp: time);
        await tester.pumpAndSettle();
        path.add(position(tester).pixels);
        // 都放開之後碰到的是新的這一份。
        await tester.drag(find.byType(ListSwap), const Offset(0, 100));
        await tester.pumpAndSettle();
        expect(position(tester).pixels, lessThan(path.last));
        await tester.pumpWidget(const SizedBox());
        return path;
      }

      // 換看法之前、備著的時候、換上前後、換好之後。
      for (final touch in [4, 8, 12, 16, 20, 30]) {
        final plain = await drag(touch, swap: false);
        final swapped = await drag(touch, swap: true);
        for (final (i, at) in plain.indexed) {
          expect(
            swapped[i],
            moreOrLessEquals(at, epsilon: i == 60 ? 1 : .01),
            reason: '第 $touch 格碰到，第 $i 格',
          );
        }
      }
    }, variant: TargetPlatformVariant.mobile());
  }

  testWidgets('手指正在拖時換成短很多的：停在新的底，往回拖馬上跟著動', (tester) async {
    await pumpList(tester);
    position(tester).jumpTo(5000);
    await tester.pumpAndSettle();
    final finger = await tester.startGesture(const Offset(400, 300));
    for (var i = 0; i < 5; i++) {
      await finger.moveBy(const Offset(0, -10));
      await tester.pump(const Duration(milliseconds: 8));
    }
    view.value = '少';
    for (var i = 0; i < 30; i++) {
      await finger.moveBy(const Offset(0, -3));
      await tester.pump(const Duration(milliseconds: 8));
    }
    expect(shownView(tester), '少');
    final end = position(tester).maxScrollExtent;
    expect(position(tester).pixels, end);
    await finger.moveBy(const Offset(0, 30));
    await tester.pump(const Duration(milliseconds: 8));
    expect(position(tester).pixels, end - 30);
    await finger.up();
    await tester.pumpAndSettle();
    expect(find.textContaining('甲', skipOffstage: false), findsNothing);
  });

  testWidgets('持續拖著、每一格都有新的列進來：時間到了照樣換上', (tester) async {
    const step = Duration(milliseconds: 8);
    await pumpList(tester);
    final finger = await tester.startGesture(const Offset(400, 500));
    for (var i = 0; i < 5; i++) {
      await finger.moveBy(const Offset(0, -10));
      await tester.pump(step);
    }
    view.value = '乙';
    var waited = Duration.zero;
    // 一格捲過兩列，比一格建的多。
    while (swaps == 0 && waited < ListSwap.longestWait * 3) {
      await finger.moveBy(const Offset(0, -100));
      await tester.pump(step);
      waited += step;
    }
    expect(waited, lessThanOrEqualTo(ListSwap.longestWait + step * 4));
    expect(shownView(tester), '乙');
    await finger.up();
    await tester.pumpAndSettle();
  });

  testWidgets('備著的時候按住某一列：放開時作用的還是那一列', (tester) async {
    final tapped = <String>[];
    await pumpList(tester, onTap: tapped.add);
    position(tester).jumpTo(5000);
    await tester.pumpAndSettle();
    view.value = '乙';
    await tester.pump();
    await tester.tap(find.text('甲105'));
    expect(tapped, ['甲105'], reason: '看到的是舊的，按到的就是舊的那一列');
    final finger = await tester.startGesture(
      tester.getCenter(find.text('甲105')),
    );
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 8));
    }
    await finger.up();
    await tester.pumpAndSettle();
    // 按著的時候清單換了：原本那一列已經不在，不能算到新的那一列頭上。
    expect(tapped, ['甲105']);
    expect(shownView(tester), '乙');
  });

  testWidgets('頂端換到一半就往下捲：手指照舊捲得動，換上後位置不跳回頂端', (tester) async {
    await pumpList(tester);
    view.value = '乙';
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 8));
    final finger = await tester.startGesture(const Offset(400, 500));
    for (var i = 0; i < 30; i++) {
      final before = position(tester).pixels;
      await finger.moveBy(const Offset(0, -20));
      await tester.pump(const Duration(milliseconds: 8));
      final moved = position(tester).pixels - before;
      expect(moved, inInclusiveRange(0, 20.001), reason: '第 $i 幀');
      if (i > 1) expect(moved, moreOrLessEquals(20), reason: '第 $i 幀');
    }
    await finger.up();
    await tester.pumpAndSettle();
    expect(position(tester).pixels, greaterThan(500));
    expect(find.textContaining('甲', skipOffstage: false), findsNothing);
  });

  testWidgets('第一份直接建；換看法時一幀一列', (tester) async {
    await pumpList(tester);
    expect(find.text('甲0'), findsOneWidget);
    view.value = '乙';
    var built = 0;
    while (true) {
      await tester.pump(const Duration(milliseconds: 8));
      final now = find.textContaining('乙', skipOffstage: false).evaluate();
      expect(now.length - built, lessThanOrEqualTo(1));
      built = now.length;
      if (!tester.binding.hasScheduledFrame) break;
    }
    expect(find.text('乙0').hitTestable(), findsOneWidget);
    expect(built, greaterThan(10));
  });

  testWidgets('換看法的那一格只更新頁面，新的清單下一格才掛', (tester) async {
    await pumpList(tester);
    final lists = find.byType(Scrollable, skipOffstage: false);
    expect(lists, findsOneWidget);
    view.value = '乙';
    await tester.pump(const Duration(milliseconds: 8));
    expect(lists, findsOneWidget);
    await tester.pump(const Duration(milliseconds: 8));
    expect(lists, findsNWidgets(2));
    // 已經在備的又換了一次：馬上重排，不再往後延。
    view.value = '丙';
    await tester.pump(const Duration(milliseconds: 8));
    expect(lists, findsNWidgets(2));
    expect(find.textContaining('乙', skipOffstage: false), findsNothing);
    await tester.pumpAndSettle();
    expect(find.text('丙0').hitTestable(), findsOneWidget);
  });

  testWidgets('頁面每一格都在重建時換看法：照樣在時間內換上', (tester) async {
    const step = Duration(milliseconds: 8);
    await pumpList(tester);
    view.value = '乙';
    await tester.pump();
    var waited = Duration.zero;
    while (shownView(tester) == '甲' && waited < ListSwap.longestWait * 3) {
      rebuilds.value++;
      await tester.pump(step);
      waited += step;
    }
    expect(shownView(tester), '乙');
    expect(waited, lessThanOrEqualTo(ListSwap.longestWait + step * 3));
  });

  // 換看法的同一格、等著備的那一格、備到一半，一次進來 250 筆。
  for (final ms in [8, 16, 33, 50]) {
    for (final arrival in [0, 1, 4]) {
      for (final (where, from, sameHeight) in [
        ('頂端', 0.0, true),
        ('深處', 10000.0, true),
        ('列高不固定的深處', 10000.0, false),
      ]) {
        testWidgets('在$where換看法，第 $arrival 格多 250 筆（一幀 $ms 毫秒）：'
            '沒有空白，位置照舊', (tester) async {
          final step = Duration(milliseconds: ms);
          await pumpList(tester, sameHeight: sameHeight);
          position(tester).jumpTo(from);
          await tester.pumpAndSettle();
          view.value = '乙';
          if (arrival == 0) added.value = 250;
          await tester.pump();
          var waited = Duration.zero;
          for (var frame = 1; shownView(tester) == '甲'; frame++) {
            expect(shownOffset(tester), from);
            if (frame == arrival) added.value = 250;
            await tester.pump(step);
            waited += step;
            expect(waited, lessThan(ListSwap.longestWait * 3));
          }
          expect(waited, lessThanOrEqualTo(ListSwap.longestWait + step * 3));
          for (var i = 0; i < 10; i++) {
            expect(shownView(tester), '乙');
            expect(shownOffset(tester), from);
            await tester.pump(step);
          }
          await tester.pumpAndSettle();
          // 看不到的列多了幾筆，捲動範圍捲了才重算：到底為止。
          for (var i = 0; i < 2; i++) {
            position(tester).jumpTo(position(tester).maxScrollExtent);
            await tester.pumpAndSettle();
          }
          expect(find.text('乙549').hitTestable(), findsOneWidget);
        });
      }
    }
  }

  testWidgets('清單還在滑時換看法，那一格就開始備，不延後', (tester) async {
    await pumpList(tester);
    final lists = find.byType(Scrollable, skipOffstage: false);
    await tester.fling(lists, const Offset(0, -300), 3000);
    await tester.pump(const Duration(milliseconds: 8));
    await tester.pump(const Duration(milliseconds: 8));
    view.value = '乙';
    await tester.pump(const Duration(milliseconds: 8));
    expect(lists, findsNWidgets(2));
    await tester.pumpAndSettle();
    expect(lists, findsOneWidget);
  });

  testWidgets('fromBlank：第一份也一幀一列，排好前留白', (tester) async {
    await pumpList(tester, fromBlank: true);
    var built = 0;
    while (tester.binding.hasScheduledFrame) {
      expect(find.byType(Text).hitTestable(), findsNothing);
      await tester.pump(const Duration(milliseconds: 8));
      final now = find.textContaining('甲', skipOffstage: false).evaluate();
      expect(now.length - built, lessThanOrEqualTo(1));
      built = now.length;
      if (swaps > 0) break;
    }
    await tester.pump();
    expect(swaps, 1);
    expect(find.text('甲0').hitTestable(), findsOneWidget);
    expect(
      PrimaryScrollController.of(tester.element(find.byType(ListSwap)))
          .positions,
      hasLength(1),
    );
  });
}

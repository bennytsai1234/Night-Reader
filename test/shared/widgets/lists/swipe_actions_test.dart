import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/lists/swipe_actions.dart';

void main() {
  late List<String> log;

  setUp(() => log = []);

  Widget row(String id, {bool enabled = true}) => SwipeActions(
    key: ValueKey(id),
    enabled: enabled,
    trailing: [
      SwipeAction(
        label: '置頂',
        icon: Icons.push_pin_outlined,
        color: Colors.blue,
        onPressed: () => log.add('$id:pin'),
      ),
      SwipeAction(
        label: '刪除',
        icon: Icons.delete_outline,
        color: Colors.red,
        destructive: true,
        onPressed: () => log.add('$id:delete'),
      ),
    ],
    child: ListTile(title: Text(id), onTap: () => log.add('$id:tap')),
  );

  // 測試視窗寬 800：兩個動作露出 148，完整滑動門檻 480。
  Future<void> pumpList(WidgetTester tester, {int count = 2}) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SwipeActionsGroup(
            child: ListView(
              children: [for (var i = 0; i < count; i++) row('row$i')],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> swipe(WidgetTester tester, String id, double dx) async {
    await tester.drag(find.text(id), Offset(dx, 0));
    await tester.pumpAndSettle();
  }

  testWidgets('拖動不到一半露出寬度時放開收回', (tester) async {
    await pumpList(tester);
    await swipe(tester, 'row0', -50);
    expect(find.text('刪除'), findsNothing);
    expect(log, isEmpty);
  });

  testWidgets('拖過一半露出寬度停在展開，點動作執行並收合', (tester) async {
    await pumpList(tester);
    await swipe(tester, 'row0', -120);
    expect(find.text('置頂'), findsOneWidget);
    expect(find.text('刪除'), findsOneWidget);

    await tester.tap(find.text('置頂'));
    await tester.pumpAndSettle();
    expect(log, ['row0:pin']);
    expect(find.text('置頂'), findsNothing);
  });

  testWidgets('讀屏點兩下露出的動作，照樣執行並收合', (tester) async {
    final semantics = tester.ensureSemantics();
    await pumpList(tester);
    await swipe(tester, 'row0', -120);
    final node = tester.getSemantics(find.bySemanticsLabel('置頂'));
    expect(node.getSemanticsData().hasAction(ui.SemanticsAction.tap), isTrue);
    node.owner!.performAction(node.id, ui.SemanticsAction.tap);
    await tester.pumpAndSettle();
    expect(log, ['row0:pin']);
    expect(find.text('置頂'), findsNothing);
    semantics.dispose();
  });

  testWidgets('展開時點列本身只收合，不觸發列的點擊', (tester) async {
    await pumpList(tester);
    await swipe(tester, 'row0', -120);
    // 展開時列上蓋著收合用的點擊層，點擊不會落到列本身。
    await tester.tap(find.text('row0'), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(log, isEmpty);
    expect(find.text('刪除'), findsNothing);

    await tester.tap(find.text('row0'));
    await tester.pumpAndSettle();
    expect(log, ['row0:tap']);
  });

  group('點旁邊收回', () {
    // 頁首在清單外面，點它也要收：列表外的地方都算旁邊。
    Future<void> pumpPage(WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: Scaffold(
            appBar: AppBar(
              title: const Text('標題'),
              actions: [
                IconButton(
                  onPressed: () => log.add('header:tap'),
                  icon: const Icon(Icons.more_horiz),
                ),
              ],
            ),
            body: SwipeActionsGroup(
              child: ListView(
                children: [for (var i = 0; i < 2; i++) row('row$i')],
              ),
            ),
          ),
        ),
      );
    }

    testWidgets('點清單下方的空白收回，展開的動作不再接得到點擊', (tester) async {
      await pumpPage(tester);
      await swipe(tester, 'row0', -120);
      expect(find.text('刪除'), findsOneWidget);

      await tester.tapAt(const Offset(400, 500));
      await tester.pumpAndSettle();
      expect(find.text('刪除'), findsNothing);
      expect(log, isEmpty);
    });

    testWidgets('點頁首收回，而且頁首的按鈕照樣收到這一下點擊', (tester) async {
      await pumpPage(tester);
      await swipe(tester, 'row0', -120);

      await tester.tap(find.byIcon(Icons.more_horiz));
      await tester.pumpAndSettle();
      expect(find.text('刪除'), findsNothing);
      expect(log, ['header:tap']);
    });

    testWidgets('點另一列收回，那一列照樣收到點擊', (tester) async {
      await pumpPage(tester);
      await swipe(tester, 'row0', -120);

      await tester.tap(find.text('row1'));
      await tester.pumpAndSettle();
      expect(find.text('刪除'), findsNothing);
      expect(log, ['row1:tap']);
    });

    testWidgets('點展開的動作仍然執行，不被當成點旁邊', (tester) async {
      await pumpPage(tester);
      await swipe(tester, 'row0', -120);

      await tester.tap(find.text('刪除'));
      await tester.pumpAndSettle();
      expect(log, ['row0:delete']);
    });

    testWidgets('沒有展開的列，點旁邊什麼也不發生', (tester) async {
      await pumpPage(tester);
      await tester.tapAt(const Offset(400, 500));
      await tester.pumpAndSettle();
      expect(log, isEmpty);
    });

    testWidgets('提示框打開、關掉都不重建底下的列，按提示框也不收回', (tester) async {
      await pumpPage(tester);
      await swipe(tester, 'row0', -120);

      var rebuilt = 0;
      debugOnRebuildDirtyWidget = (element, builtOnce) {
        if (element.findAncestorWidgetOfExactType<SwipeActions>() != null) {
          rebuilt++;
        }
      };
      addTearDown(() => debugOnRebuildDirtyWidget = null);
      final page = tester.element(find.byType(Scaffold));
      unawaited(
        showDialog<void>(
          context: page,
          builder: (_) => const Center(child: Text('提示框')),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('提示框'));
      await tester.pumpAndSettle();
      Navigator.of(page).pop();
      await tester.pumpAndSettle();
      debugOnRebuildDirtyWidget = null;

      expect(find.text('提示框'), findsNothing);
      expect(rebuilt, 0);
      expect(find.text('刪除'), findsOneWidget);
    });

    testWidgets('進出多選只換能不能滑，列本身不重建；之後照樣滑得開', (tester) async {
      final enabled = ValueNotifier(true);
      addTearDown(enabled.dispose);
      var built = 0;
      final row = Builder(
        builder: (context) {
          built++;
          return const SizedBox(height: 60, child: Text('那一列'));
        },
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ValueListenableBuilder(
              valueListenable: enabled,
              builder: (context, on, child) => SwipeActions(
                enabled: on,
                trailing: [
                  SwipeAction(
                    label: '刪除',
                    icon: Icons.delete,
                    color: Colors.red,
                    onPressed: () {},
                  ),
                ],
                child: child!,
              ),
              child: row,
            ),
          ),
        ),
      );
      final layers = <Type, int>{};
      debugOnRebuildDirtyWidget = (element, _) {
        final type = element.widget.runtimeType;
        layers[type] = (layers[type] ?? 0) + 1;
      };
      addTearDown(() => debugOnRebuildDirtyWidget = null);
      for (final on in [false, true]) {
        enabled.value = on;
        await tester.pumpAndSettle();
      }
      debugOnRebuildDirtyWidget = null;
      expect(built, 1);
      expect(layers[AnimatedBuilder] ?? 0, 0, reason: '$layers');

      await tester.drag(find.text('那一列'), const Offset(-120, 0));
      await tester.pumpAndSettle();
      expect(find.text('刪除'), findsOneWidget);
      enabled.value = false;
      await tester.pumpAndSettle();
      expect(find.text('刪除'), findsNothing);
      expect(tester.getTopLeft(find.text('那一列')).dx, 0);
    });

    /// 清單上面開一個提示框，跟按鈕無關（例如通知點進來）。
    Future<void> openDialog(WidgetTester tester) async {
      showDialog<void>(
        context: tester.element(find.byType(ListView)),
        builder: (_) => const AlertDialog(content: Text('提示')),
      ).ignore();
      await tester.pumpAndSettle();
      expect(find.text('提示'), findsOneWidget);
    }

    testWidgets('在提示框裡點，底下滑開的列不收；返回後按外面才收', (tester) async {
      await pumpPage(tester);
      await swipe(tester, 'row0', -120);
      await openDialog(tester);
      await tester.tap(find.text('提示'));
      await tester.pumpAndSettle();
      expect(find.text('刪除'), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('提示'), findsNothing);
      expect(find.text('刪除'), findsOneWidget);
      await tester.tapAt(const Offset(400, 500));
      await tester.pumpAndSettle();
      expect(find.text('刪除'), findsNothing);
    });

    testWidgets('面板開關過之後才滑開的列，照樣按外面就收', (tester) async {
      await pumpPage(tester);
      await openDialog(tester);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await swipe(tester, 'row1', -120);
      expect(find.text('刪除'), findsOneWidget);
      await tester.tapAt(const Offset(400, 500));
      await tester.pumpAndSettle();
      expect(find.text('刪除'), findsNothing);
      expect(log, isEmpty);
    });

    testWidgets('不在 SwipeActionsGroup 裡的列一樣點旁邊收回', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: Align(child: row('row0'))),
        ),
      );
      await swipe(tester, 'row0', -120);
      expect(find.text('刪除'), findsOneWidget);
      await tester.tapAt(const Offset(400, 20));
      await tester.pumpAndSettle();
      expect(find.text('刪除'), findsNothing);
    });
  });

  testWidgets('完整滑動觸發最外側動作', (tester) async {
    await pumpList(tester);
    await swipe(tester, 'row0', -600);
    expect(log, ['row0:delete']);
    // 列仍存在時彈回原位。
    expect(find.text('刪除'), findsNothing);
    expect(tester.getTopLeft(find.text('row0')).dx, lessThan(100));
  });

  testWidgets('同一組只會有一列展開', (tester) async {
    await pumpList(tester);
    await swipe(tester, 'row0', -120);
    await swipe(tester, 'row1', -120);
    expect(find.text('刪除'), findsOneWidget);
    final row1 = tester.getRect(find.byKey(const ValueKey('row1')));
    expect(row1.contains(tester.getCenter(find.text('刪除'))), isTrue);
  });

  testWidgets('不影響清單的垂直捲動，捲動時收合', (tester) async {
    await pumpList(tester, count: 40);
    await swipe(tester, 'row0', -120);
    expect(find.text('刪除'), findsOneWidget);

    final before = tester.getTopLeft(find.text('row3')).dy;
    await tester.drag(find.byType(ListView), const Offset(0, -100));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('row3')).dy, lessThan(before));
    expect(find.text('刪除'), findsNothing);
  });

  testWidgets('停用時無法滑出動作', (tester) async {
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: row('row0', enabled: false))),
    );
    await swipe(tester, 'row0', -300);
    expect(find.text('刪除'), findsNothing);
  });

  testWidgets('收合動畫期間再點一次不會重複執行動作', (tester) async {
    await pumpList(tester);
    await swipe(tester, 'row0', -120);

    await tester.tap(find.text('置頂'));
    await tester.pump(const Duration(milliseconds: 120));
    await tester.tap(find.text('置頂'), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(log, ['row0:pin']);
    // 第二次點擊沒有變成拖動，不會把收合中的列彈回展開。
    expect(find.text('置頂'), findsNothing);

    // 下一次滑開後照常可以再執行。
    await swipe(tester, 'row0', -120);
    await tester.tap(find.text('置頂'));
    await tester.pumpAndSettle();
    expect(log, ['row0:pin', 'row0:pin']);
  });

  // 測試環境的觸控門檻預設和 Flutter 的 kTouchSlop 一樣是 18；手機上清單捲動
  // 與 PageView 用的是裝置的（Android 約 8）。列的滑動要用同一個門檻，斜著拖
  // 時才由先越過門檻的方向勝出。
  group('照裝置的觸控門檻', () {
    void useDeviceTouchSlop(WidgetTester tester) {
      tester.view.gestureSettings = ui.GestureSettings(
        physicalTouchSlop: 8 * tester.view.devicePixelRatio,
      );
      addTearDown(tester.view.reset);
    }

    /// 從 [start] 以每格 [step] 慢慢拖 [steps] 格（每格一個移動事件）。
    Future<void> slowDrag(
      WidgetTester tester,
      Offset start,
      Offset step,
      int steps,
    ) async {
      final gesture = await tester.startGesture(start);
      for (var i = 0; i < steps; i++) {
        await gesture.moveBy(step);
        await tester.pump(const Duration(milliseconds: 16));
      }
      await gesture.up();
      await tester.pumpAndSettle();
    }

    // 快快拖時第一個移動事件就兩軸都越過門檻（橫 12、直 18），同時越過時列
    // 先處理；偏直向的拖動仍要交給清單。
    for (final (name, step, steps) in [
      ('慢慢拖', const Offset(-1, -2), 50),
      ('快快拖', const Offset(-12, -18), 6),
    ]) {
      testWidgets('$name：偏垂直的拖動捲動清單，不滑出動作', (tester) async {
        useDeviceTouchSlop(tester);
        await pumpList(tester, count: 40);
        final before = tester.getTopLeft(find.text('row3')).dy;
        await slowDrag(
          tester,
          tester.getCenter(find.text('row1')),
          step,
          steps,
        );
        expect(tester.getTopLeft(find.text('row3')).dy, lessThan(before - 50));
        expect(find.text('刪除'), findsNothing);
      });
    }

    testWidgets('偏水平的拖動滑出動作，清單不捲動', (tester) async {
      useDeviceTouchSlop(tester);
      await pumpList(tester, count: 40);
      final before = tester.getTopLeft(find.text('row3')).dy;
      // 每格橫 2、直 1.2：橫向先越過 8，直向這時才 6。
      await slowDrag(
        tester,
        tester.getCenter(find.text('row1')),
        const Offset(-2, -1.2),
        60,
      );
      expect(find.text('刪除'), findsOneWidget);
      expect(tester.getTopLeft(find.text('row3')).dy, before);
    });

    group('放在左右滑動的 PageView 裡', () {
      late PageController pages;

      Future<void> pumpPages(WidgetTester tester) async {
        pages = PageController();
        addTearDown(pages.dispose);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: PageView(
                controller: pages,
                children: [
                  SwipeActionsGroup(
                    child: ListView(
                      children: [for (var i = 0; i < 3; i++) row('row$i')],
                    ),
                  ),
                  const Center(child: Text('第二頁')),
                ],
              ),
            ),
          ),
        );
      }

      // 原本列用 18、PageView 用 8：慢慢拖時 PageView 先越過門檻換頁，拖得快時
      // 第一個移動事件同時越過兩者、由列接走，結果看手速。
      for (final (name, step, steps) in [
        ('慢慢拖', const Offset(-3, 0), 40),
        ('快快拖', const Offset(-40, 0), 3),
      ]) {
        testWidgets('$name：在列上橫拖一律滑出動作，不換頁', (tester) async {
          useDeviceTouchSlop(tester);
          await pumpPages(tester);
          await slowDrag(
            tester,
            tester.getCenter(find.text('row0')),
            step,
            steps,
          );
          expect(find.text('刪除'), findsOneWidget);
          expect(pages.page, 0);
        });
      }

      testWidgets('在列以外的地方橫拖照常換頁', (tester) async {
        useDeviceTouchSlop(tester);
        await pumpPages(tester);
        await slowDrag(
          tester,
          const Offset(400, 500),
          const Offset(-20, 0),
          30,
        );
        expect(pages.page, 1);
        expect(find.text('第二頁'), findsOneWidget);
      });
    });
  });
}

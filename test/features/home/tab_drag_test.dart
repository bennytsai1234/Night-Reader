// 按住切換島拖著切換：用固定時鐘一格一格送觸控，每一格核對膠囊與頁面畫在哪。
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/home/main_page.dart';
import 'package:night_reader/features/home/tab_pages.dart';
import 'package:night_reader/features/home/tab_scrub.dart';
import 'package:night_reader/shared/navigation/app_transition_switch.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/glass/floating_tab_bar.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/glass/tab_bar_look.dart';

import '../../support/haptics.dart';
import '../../support/lens.dart';

class _Tab extends StatelessWidget {
  const _Tab(this.name, this.builds);

  final String name;
  final List<String> builds;

  @override
  Widget build(BuildContext context) {
    builds.add(name);
    return Scaffold(
      body: ListView(
        children: [
          for (var i = 0; i < 20; i++)
            SizedBox(height: 60, child: Text('$name$i')),
        ],
      ),
    );
  }
}

const _frame = Duration(microseconds: 16667);

void main() {
  late List<String> builds;
  late List<int> doubleTaps;
  setUp(() {
    builds = [];
    doubleTaps = [];
  });
  tearDown(() => TabBarLook.current.value = TabBarLook.defaultLook);

  Future<void> pump(
    WidgetTester tester, {
    int count = 3,
    double width = 393,
    double textScale = 1,
    bool still = false,
    TextDirection direction = TextDirection.ltr,
  }) async {
    tester.view
      ..physicalSize = Size(width, 852)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        debugShowCheckedModeBanner: false,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            disableAnimations: still,
            textScaler: TextScaler.linear(textScale),
          ),
          child: Directionality(textDirection: direction, child: child!),
        ),
        home: MainPage(
          onDestinationDoubleTap: (_, index) => doubleTaps.add(index),
          destinations: [
            for (final (label, name) in const [
              ('一', '甲'),
              ('二', '乙'),
              ('三', '丙'),
              ('四', '丁'),
              ('五', '戊'),
            ].take(count))
              MainDestination(
                icon: Icons.book_outlined,
                label: label,
                page: _Tab(name, builds),
              ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  final bar = find.byType(FloatingTabBar);
  Rect lens(WidgetTester tester) => lensRect(tester, bar);
  Rect island(WidgetTester tester) => tester.getRect(
    find.descendant(of: bar, matching: find.byType(GlassSurface)).first,
  );
  double page(WidgetTester tester) =>
      tester.widget<TabPages>(find.byType(TabPages)).controller.page!;
  int selected(WidgetTester tester) =>
      tester.widget<FloatingTabBar>(bar).currentIndex;
  bool switching(WidgetTester tester) =>
      tester
          .widget<AppTransitionSwitch>(find.byType(AppTransitionSwitch))
          .outgoing !=
      null;
  Offset tab(WidgetTester tester, String label) =>
      tester.getCenter(find.descendant(of: bar, matching: find.text(label)));

  /// 每一格畫完記下膠囊與頁面的位置；[check] 核對沒有跳動。
  late List<({double lens, double page})> seen;
  setUp(() => seen = []);
  Future<void> step(WidgetTester tester) async {
    await tester.pump(_frame);
    final rect = lens(tester);
    final around = island(tester);
    expect(rect.left, greaterThanOrEqualTo(around.left + 0.99));
    expect(rect.right, lessThanOrEqualTo(around.right - 0.99));
    expect(rect.top, greaterThanOrEqualTo(around.top + 0.99));
    expect(rect.bottom, lessThanOrEqualTo(around.bottom - 0.99));
    seen.add((lens: rect.center.dx, page: page(tester)));
  }

  Future<void> steps(WidgetTester tester, int count) async {
    for (var i = 0; i < count; i++) {
      await step(tester);
    }
  }

  /// 相鄰兩格的步幅變化：膠囊在 [lens] 像素內、頁面在 [page] 頁內，就是連續的。
  void expectSmooth({double lens = 24, double page = 0.09}) {
    for (var i = 2; i < seen.length; i++) {
      double bend(double Function(int) at) =>
          ((at(i) - at(i - 1)) - (at(i - 1) - at(i - 2))).abs();
      expect(bend((i) => seen[i].lens), lessThan(lens), reason: '膠囊第 $i 格跳動');
      expect(bend((i) => seen[i].page), lessThan(page), reason: '頁面第 $i 格跳動');
    }
  }

  /// 手指從 [from] 走到 [to]，每格一筆觸控。
  Future<void> glide(
    WidgetTester tester,
    TestGesture finger,
    Offset from,
    Offset to, {
    required int frames,
  }) async {
    for (var i = 1; i <= frames; i++) {
      final t = (1 - math.cos(math.pi * i / frames)) / 2;
      await finger.moveTo(
        Offset.lerp(from, to, t)!,
        timeStamp: _frame * seen.length,
      );
      await step(tester);
    }
  }

  testWidgets('一碰到島膠囊就浮起、滑向手指下的分頁；快點放開是點擊', (tester) async {
    await pump(tester);
    final rest = lens(tester);
    final finger = await tester.startGesture(tab(tester, '三'));
    await steps(tester, 6);
    expect(lens(tester).height, greaterThan(rest.height + 2));
    expect(lens(tester).center.dx, greaterThan(rest.center.dx + 60));
    expect(page(tester), 0, reason: '還沒放開，頁面不動');
    await finger.up();
    await steps(tester, 2);
    expect(selected(tester), 2);
    await steps(tester, 60);
    expect(page(tester), 2);
    expect(lens(tester).size, within(distance: 1e-6, from: rest.size));
    expect(find.text('丙0'), findsOneWidget);
  });

  testWidgets('點一下和按住是同一套動作：膠囊浮著滑過去才落下，頁面一路跟著、走得一樣快', (tester) async {
    await pump(tester);
    // 先去過每一頁，兩種都從畫過的分頁出發。
    for (final label in ['三', '一']) {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }
    final rest = lens(tester);

    /// 頁面從起步到走完九成五花了幾格。
    int travel() {
      final start = seen.indexWhere((at) => at.page > 0.001);
      return seen.indexWhere((at) => at.page > 1.9) - start;
    }

    final held = await tester.startGesture(tab(tester, '三'));
    await steps(tester, 60);
    await held.up();
    await steps(tester, 40);
    expectSmooth();
    final heldTravel = travel();
    await tester.tap(find.text('一'));
    await tester.pumpAndSettle();
    seen.clear();

    final haptics = recordHaptics(tester);
    await tester.tapAt(tab(tester, '三'));
    var (highest, top) = (0.0, 0.0);
    for (var i = 0; i < 90; i++) {
      await step(tester);
      expect(switching(tester), isFalse);
      final now = lens(tester);
      top = math.max(top, now.height);
      if (tab(tester, '三').dx - now.center.dx > rest.width / 2) {
        highest = math.max(highest, now.height);
      }
      if (i > 0) {
        expect(seen[i].page, greaterThanOrEqualTo(seen[i - 1].page));
      }
    }
    expect(highest, greaterThan(rest.height + 2), reason: '還在路上時浮著');
    expect(top, greaterThan(rest.height + 4), reason: '到了才落下');
    expect(haptics, hasLength(1));
    expectSmooth();
    expect(travel(), closeTo(heldTravel, 1));
    expect(page(tester), 2);
    expect(lens(tester).size, within(distance: 1e-6, from: rest.size));
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('滑到一半點別的分頁：從當下的位置與速度轉回去，不跳', (tester) async {
    await pump(tester);
    for (final label in ['三', '一']) {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }
    await tester.tapAt(tab(tester, '三'));
    await steps(tester, 6);
    expect(page(tester), inExclusiveRange(0.2, 1.8));
    await tester.tapAt(tab(tester, '一'));
    await steps(tester, 90);
    expect(selected(tester), 0);
    expect(page(tester), 0);
    expectSmooth(lens: 40, page: 0.12);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('按住不動 0.2 秒頁面就滑過去，不播換頁動畫', (tester) async {
    await pump(tester);
    final haptics = recordHaptics(tester);
    final finger = await tester.startGesture(tab(tester, '三'));
    await steps(tester, 11);
    expect(page(tester), 0);
    await steps(tester, 50);
    expect(page(tester), 2);
    expect(haptics, hasLength(1));
    expect(selected(tester), 0, reason: '放手才算選了');
    await finger.up();
    await steps(tester, 40);
    expect(selected(tester), 2);
    expectSmooth();
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('慢慢從最右拖到最左再原路拖回，頁面一路連著走，分頁不重建', (tester) async {
    await pump(tester);
    await tester.tap(find.text('二'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('三'));
    await tester.pumpAndSettle();
    final haptics = recordHaptics(tester);
    final (first, last) = (tab(tester, '一'), tab(tester, '三'));
    builds.clear();
    final finger = await tester.startGesture(last);
    await glide(tester, finger, last, first, frames: 90);
    await steps(tester, 30);
    expect(page(tester), 0);
    for (var i = 1; i < seen.length; i++) {
      expect(seen[i].page, lessThanOrEqualTo(seen[i - 1].page + 1e-9));
    }
    expect(switching(tester), isFalse);
    await glide(tester, finger, first, last, frames: 90);
    await finger.up(timeStamp: _frame * seen.length);
    await steps(tester, 60);
    expect(page(tester), 2);
    expect(selected(tester), 2);
    expect(haptics, hasLength(4));
    expect(builds, isEmpty);
    expectSmooth(lens: 8, page: 0.04);
  });

  testWidgets('停在分頁上時手指微動，頁面不動；中線附近抖動只震一次', (tester) async {
    await pump(tester);
    final haptics = recordHaptics(tester);
    final start = tab(tester, '二');
    final finger = await tester.startGesture(start);
    await steps(tester, 60);
    expect(page(tester), 1);
    for (var i = 0; i < 20; i++) {
      await finger.moveTo(start + Offset(i.isEven ? 6 : -6, 0));
      await step(tester);
      expect(page(tester), closeTo(1, 1e-6));
    }
    final cell = (tab(tester, '三') - start).dx;
    haptics.clear();
    for (var i = 0; i < 20; i++) {
      await finger.moveTo(start + Offset(cell * (i.isEven ? 0.58 : 0.46), 0));
      await step(tester);
    }
    expect(haptics, hasLength(1));
    await finger.cancel();
    await steps(tester, 60);
  });

  testWidgets('來回快掃三趟再放手，停在手指那一格', (tester) async {
    await pump(tester);
    final (first, last) = (tab(tester, '一'), tab(tester, '三'));
    final finger = await tester.startGesture(first);
    for (var i = 0; i < 3; i++) {
      await glide(tester, finger, first, last, frames: 14);
      await glide(tester, finger, last, first, frames: 14);
    }
    await steps(tester, 8);
    await finger.up(timeStamp: _frame * seen.length);
    await steps(tester, 60);
    expect(selected(tester), 0);
    expect(page(tester), 0);
    expect(switching(tester), isFalse);
    expectSmooth(lens: 24, page: 0.12);
  });

  testWidgets('往右甩：過了半格前就放手也到下一個分頁，不多跳', (tester) async {
    await pump(tester);
    final (first, middle) = (tab(tester, '一'), tab(tester, '二'));
    final finger = await tester.startGesture(first);
    final cell = middle.dx - first.dx;
    for (var i = 1; i <= 4; i++) {
      await finger.moveTo(
        first + Offset(cell * 0.11 * i, 0),
        timeStamp: _frame * i,
      );
      await step(tester);
    }
    await finger.up(timeStamp: _frame * 4);
    await steps(tester, 60);
    expect(selected(tester), 1);
    expect(page(tester), 1);
    expectSmooth();
  });

  testWidgets('手指移出島、拉過最左邊：膠囊貼著邊壓扁，不穿出去', (tester) async {
    await pump(tester);
    final rest = lens(tester);
    final first = tab(tester, '一');
    final finger = await tester.startGesture(first);
    await steps(tester, 20);
    final lifted = lens(tester);
    await glide(
      tester,
      finger,
      first,
      first + const Offset(-40, -200),
      frames: 20,
    );
    await steps(tester, 40);
    final pulled = lens(tester);
    expect(pulled.left, closeTo(lifted.left, 0.01));
    expect(pulled.width, lessThan(lifted.width - 1));
    expect(page(tester), 0);
    // 還按著，移回來照樣跟手。
    await glide(
      tester,
      finger,
      first + const Offset(-40, -200),
      tab(tester, '二') + const Offset(0, -200),
      frames: 30,
    );
    await steps(tester, 30);
    expect(page(tester), 1);
    await finger.moveTo(first + const Offset(0, -200));
    await steps(tester, 30);
    await finger.up(timeStamp: _frame * seen.length);
    await steps(tester, 40);
    expect(lens(tester), rest);
  });

  testWidgets('觸控被系統收走時停到最近的分頁，不當成甩出', (tester) async {
    await pump(tester);
    final (first, middle) = (tab(tester, '一'), tab(tester, '二'));
    final cell = middle.dx - first.dx;
    final finger = await tester.startGesture(first);
    for (var i = 1; i <= 4; i++) {
      await finger.moveTo(
        first + Offset(cell * 0.11 * i, 0),
        timeStamp: _frame * i,
      );
      await step(tester);
    }
    await finger.cancel();
    await steps(tester, 60);
    expect(selected(tester), 0);
    expect(page(tester), 0);
    expectSmooth();
  });

  testWidgets('換頁動畫播到一半按住：膠囊馬上跟手，頁面播完才接上', (tester) async {
    await pump(tester);
    await tester.tap(find.text('三'));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await steps(tester, 14);
    expect(switching(tester), isTrue);
    final (first, last) = (tab(tester, '一'), tab(tester, '三'));
    seen.clear();
    final finger = await tester.startGesture(first);
    await glide(tester, finger, first, last, frames: 12);
    expect(switching(tester), isTrue);
    expect(page(tester), 0, reason: '這段還沒播完');
    expect(lens(tester).center.dx, greaterThan(tab(tester, '二').dx));
    await steps(tester, 70);
    expect(switching(tester), isFalse);
    expect(page(tester), 2);
    await finger.up(timeStamp: _frame * seen.length);
    await steps(tester, 40);
    expect(selected(tester), 2);
    expectSmooth();
  });

  testWidgets('換頁還沒播完就拖完放手：從畫面當下接著換過去', (tester) async {
    await pump(tester);
    await tester.tap(find.text('三'));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await steps(tester, 12);
    final (first, last) = (tab(tester, '一'), tab(tester, '三'));
    final finger = await tester.startGesture(first);
    await glide(tester, finger, first, last, frames: 8);
    expect(switching(tester), isTrue);
    await finger.up(timeStamp: _frame * seen.length);
    await tester.pumpAndSettle();
    expect(switching(tester), isFalse);
    expect(selected(tester), 2);
    expect(find.text('丙0'), findsOneWidget);
  });

  testWidgets('放手後頁面還在滑：手指可以直接接走，分頁照頁面停的地方算', (tester) async {
    await pump(tester);
    final (first, middle) = (tab(tester, '一'), tab(tester, '二'));
    final finger = await tester.startGesture(first);
    await glide(tester, finger, first, middle, frames: 10);
    await finger.up(timeStamp: _frame * seen.length);
    await steps(tester, 3);
    expect(page(tester), inExclusiveRange(0, 1));
    final swipe = await tester.startGesture(const Offset(100, 300));
    await swipe.moveBy(const Offset(40, 0));
    await swipe.moveBy(const Offset(260, 0));
    await tester.pump();
    await swipe.up();
    await tester.pumpAndSettle();
    expect(page(tester), 0);
    expect(selected(tester), 0);
    expect(find.text('甲0'), findsOneWidget);
  });

  testWidgets('放手後頁面還在滑就又按住：從當下接著走，仍只認這一根手指', (tester) async {
    await pump(tester);
    final (first, middle, last) = (
      tab(tester, '一'),
      tab(tester, '二'),
      tab(tester, '三'),
    );
    var finger = await tester.startGesture(first);
    await glide(tester, finger, first, middle, frames: 10);
    await finger.up(timeStamp: _frame * seen.length);
    await steps(tester, 3);
    expect(page(tester), inExclusiveRange(0, 1));
    finger = await tester.startGesture(middle);
    await glide(tester, finger, middle, last, frames: 12);
    final swipe = await tester.startGesture(const Offset(200, 300));
    await swipe.moveBy(const Offset(40, 0));
    await swipe.moveBy(const Offset(160, 0));
    await steps(tester, 40);
    expect(page(tester), closeTo(2, 1e-6));
    await swipe.up();
    await finger.up(timeStamp: _frame * seen.length);
    await steps(tester, 40);
    expect(selected(tester), 2);
    expectSmooth(page: 0.12);
  });

  testWidgets('放手後頁面還在滑就點別的分頁、按返回鍵，都到得了', (tester) async {
    await pump(tester);
    Future<void> flickToSecond() async {
      final (first, middle) = (tab(tester, '一'), tab(tester, '二'));
      final finger = await tester.startGesture(first);
      await glide(tester, finger, first, middle, frames: 10);
      // 手指還按著時返回鍵不作用。
      await tester.binding.handlePopRoute();
      await step(tester);
      expect(switching(tester), isFalse);
      await finger.up(timeStamp: _frame * seen.length);
      await steps(tester, 3);
      expect(page(tester), isNot(1));
    }

    await flickToSecond();
    await tester.tap(find.text('三'));
    await tester.pumpAndSettle();
    expect(selected(tester), 2);
    expect(page(tester), 2);
    await tester.tap(find.text('一'));
    await tester.pumpAndSettle();
    await flickToSecond();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(selected(tester), 0);
    expect(page(tester), 0);
  });

  testWidgets('按住目前的分頁再放開不算點擊；連點兩下照舊回頂端', (tester) async {
    await pump(tester);
    final here = tab(tester, '一');
    for (var i = 0; i < 2; i++) {
      final finger = await tester.startGesture(here);
      await steps(tester, 14);
      await finger.up();
      await step(tester);
    }
    expect(doubleTaps, isEmpty);
    await tester.pumpAndSettle();
    await tester.tapAt(here);
    await tester.tapAt(here);
    expect(doubleTaps, [0]);
    await tester.pumpAndSettle();
  });

  for (final (name, frames) in [('馬上', 4), ('停一下才', 30)]) {
    testWidgets('按下後往上滑開，$name放手，不換分頁，膠囊回原位', (tester) async {
      await pump(tester);
      final rest = lens(tester);
      final at = tab(tester, '三');
      final finger = await tester.startGesture(at);
      await step(tester);
      await finger.moveTo(at + const Offset(0, -80));
      await steps(tester, frames);
      expect(page(tester), 0);
      await finger.up();
      await tester.pumpAndSettle();
      expect(selected(tester), 0);
      expect(lens(tester), rest);
    });
  }

  testWidgets('往上滑開後再橫移，仍然拖著切換', (tester) async {
    await pump(tester);
    final (first, middle) = (tab(tester, '一'), tab(tester, '二'));
    const up = Offset(0, -80);
    final finger = await tester.startGesture(first);
    await finger.moveTo(first + up);
    await steps(tester, 30);
    await glide(tester, finger, first + up, middle + up, frames: 20);
    await steps(tester, 20);
    expect(page(tester), closeTo(1, 1e-6));
    await finger.up(timeStamp: _frame * seen.length);
    await tester.pumpAndSettle();
    expect(selected(tester), 1);
  });

  testWidgets('只認第一根手指；拖著時頁面不接別根手指', (tester) async {
    await pump(tester);
    final (first, middle) = (tab(tester, '一'), tab(tester, '二'));
    final finger = await tester.startGesture(first);
    await glide(tester, finger, first, middle, frames: 20);
    final other = await tester.startGesture(tab(tester, '三'));
    await steps(tester, 20);
    expect(page(tester), closeTo(1, 1e-6));
    await other.up();
    await steps(tester, 20);
    expect(selected(tester), 0);
    final swipe = await tester.startGesture(const Offset(200, 300));
    await swipe.moveBy(const Offset(-40, 0));
    await swipe.moveBy(const Offset(-160, 0));
    await steps(tester, 5);
    expect(page(tester), closeTo(1, 1e-6));
    await swipe.up();
    await finger.up(timeStamp: _frame * seen.length);
    await tester.pumpAndSettle();
    expect(selected(tester), 1);
  });

  testWidgets('系統關閉動畫時不浮起、不形變，跨過中線直接換', (tester) async {
    await pump(tester, still: true);
    final rest = lens(tester);
    final (first, middle) = (tab(tester, '一'), tab(tester, '二'));
    final finger = await tester.startGesture(first);
    await finger.moveTo(Offset.lerp(first, middle, 0.4)!);
    await tester.pump();
    expect(lens(tester).size, within(distance: 1e-6, from: rest.size));
    expect(page(tester), 0);
    await finger.moveTo(Offset.lerp(first, middle, 0.7)!);
    await tester.pump();
    expect(page(tester), 1);
    expect(switching(tester), isFalse);
    await finger.up();
    await tester.pump();
    await tester.pump();
    expect(selected(tester), 1);
    expect(lens(tester).center.dx, closeTo(middle.dx, 0.5));
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('從右到左排版時方向相反，照樣跟手', (tester) async {
    await pump(tester, direction: TextDirection.rtl);
    final (first, last) = (tab(tester, '一'), tab(tester, '三'));
    expect(first.dx, greaterThan(last.dx));
    expect(lens(tester).center.dx, closeTo(first.dx, 0.5));
    final finger = await tester.startGesture(first);
    await glide(tester, finger, first, last, frames: 40);
    await steps(tester, 40);
    expect(page(tester), 2);
    expect(lens(tester).center.dx, closeTo(last.dx, 0.5));
    await finger.up(timeStamp: _frame * seen.length);
    await tester.pumpAndSettle();
    expect(selected(tester), 2);
  });

  for (final (name, count, width, scale) in [
    ('只有兩個分頁', 2, 393.0, 1.0),
    ('五個分頁', 5, 393.0, 1.0),
    ('平板寬度', 3, 1024.0, 1.0),
    ('字級 200%', 3, 393.0, 2.0),
    ('分割視窗很窄', 3, 240.0, 1.0),
  ]) {
    for (final look in TabBarLook.values) {
      testWidgets('$name、${look.label}：從頭拖到尾，停妥後和點過去的畫面逐像素相同', (tester) async {
        TabBarLook.current.value = look;
        await pump(tester, count: count, width: width, textScale: scale);
        final last = ['一', '二', '三', '四', '五'][count - 1];
        Future<ui.Image> picture() async =>
            (tester.renderObject(find.byType(View).first).debugLayer!
                    as OffsetLayer)
                .toImage(Offset.zero & Size(width, 852));
        await tester.tap(find.text(last));
        await tester.pumpAndSettle();
        final tapped = (await tester.runAsync(picture))!;
        await tester.tap(find.text('一'));
        await tester.pumpAndSettle();
        final (from, to) = (tab(tester, '一'), tab(tester, last));
        final finger = await tester.startGesture(from);
        await glide(tester, finger, from, to, frames: 30);
        await finger.up(timeStamp: _frame * seen.length);
        await steps(tester, 60);
        expect(tester.takeException(), isNull);
        expect(tester.binding.hasScheduledFrame, isFalse);
        final dragged = (await tester.runAsync(picture))!;
        await expectLater(dragged, matchesReferenceImage(tapped));
        tapped.dispose();
        dragged.dispose();
      });
    }
  }

  test('頁面在分頁中央附近定住，兩個分頁之間一路往前', () {
    for (final i in [0, 1, 2]) {
      expect(TabScrub.pageUnder(i.toDouble()), i);
      expect(TabScrub.pageUnder(i + AppMotion.lensPageRest * 0.99), i);
    }
    expect(TabScrub.pageUnder(1 - AppMotion.lensPageRest * 0.99), 1);
    expect(TabScrub.pageUnder(0.5), closeTo(0.5, 1e-9));
    var before = 0.0;
    for (var i = 0; i <= 200; i++) {
      final at = TabScrub.pageUnder(i / 100);
      expect(at - before, inInclusiveRange(0, 0.02));
      before = at;
    }
  });
}

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/home/main_page.dart';
import 'package:night_reader/features/home/tab_pages.dart';
import 'package:night_reader/shared/navigation/app_transition_switch.dart';
import 'package:night_reader/shared/navigation/open_book_routes.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/glass/floating_tab_bar.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';

import '../../support/lens.dart';
import '../../support/real_work.dart';

const _firstBackground = Color(0xFFEEDDCC);
const _secondBackground = Color(0xFF223344);

Color _first(BuildContext _) => _firstBackground;
Color _second(BuildContext _) => _secondBackground;

class _ListPage extends StatelessWidget {
  const _ListPage(this.name, this.background);

  final String name;
  final Color background;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: background,
      body: ListView.builder(
        itemCount: 80,
        itemBuilder: (_, i) => SizedBox(height: 60, child: Text('$name$i')),
      ),
    );
  }
}

void main() {
  Widget app() => MaterialApp(
    theme: buildAppTheme(AppStyle.paper, Brightness.light),
    home: const MainPage(
      destinations: [
        MainDestination(
          icon: Icons.book_outlined,
          label: '一',
          page: _ListPage('甲', _firstBackground),
          background: _first,
        ),
        MainDestination(
          icon: Icons.explore_outlined,
          label: '二',
          page: _ListPage('乙', _secondBackground),
          background: _second,
        ),
      ],
    ),
  );

  bool tabBarHidden(WidgetTester tester) =>
      tester.widget<FloatingTabBar>(find.byType(FloatingTabBar)).hidden;

  /// 正在播換頁：換頁前的畫面是一張快照。
  bool switching(WidgetTester tester) =>
      tester
          .widget<AppTransitionSwitch>(find.byType(AppTransitionSwitch))
          .outgoing !=
      null;

  int selectedTab(WidgetTester tester) =>
      tester.widget<FloatingTabBar>(find.byType(FloatingTabBar)).currentIndex;

  double pageOf(WidgetTester tester) =>
      tester.widget<TabPages>(find.byType(TabPages)).controller.page!;

  /// 頁面還在滑向選取的分頁。
  bool sliding(WidgetTester tester) => pageOf(tester) != selectedTab(tester);

  /// 一幀一幀播到頁面剛停妥（或換頁收掉快照）的那一幀。
  Future<void> finishSwitch(WidgetTester tester) async {
    var frames = 0;
    while (switching(tester) || sliding(tester)) {
      await tester.pump(const Duration(milliseconds: 16));
      frames++;
      expect(frames, lessThan(200));
    }
  }

  FloatingTabBarFade fade(WidgetTester tester) =>
      tester.widget<FloatingTabBarFade>(find.byType(FloatingTabBarFade));

  testWidgets('scrolling never sinks the tab bar or its fade', (tester) async {
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();

    await tester.drag(find.text('甲3'), const Offset(0, -400));
    await tester.pumpAndSettle();
    expect(tabBarHidden(tester), isFalse);
    expect(fade(tester).hidden, isFalse);
  });

  testWidgets('the fade takes the colour of the page being shown', (
    tester,
  ) async {
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    expect(fade(tester).color, _firstBackground);

    // 拖到一半：顏色在兩頁之間。
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(TabPages)),
    );
    await gesture.moveBy(const Offset(-100, 0));
    await gesture.moveBy(const Offset(-100, 0));
    await tester.pump();
    final between = fade(tester).color;
    expect(between, isNot(_firstBackground));
    expect(between, isNot(_secondBackground));

    // 測試畫面寬 800，拖過一半才會停在下一頁。
    await gesture.moveBy(const Offset(-400, 0));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(fade(tester).color, _secondBackground);
  });

  Widget threeTabs({
    bool disableAnimations = false,
    MainDestinationDoubleTapCallback? onDestinationDoubleTap,
  }) => MaterialApp(
    theme: buildAppTheme(AppStyle.paper, Brightness.light),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context)
          .copyWith(disableAnimations: disableAnimations),
      child: child!,
    ),
    home: MainPage(
      onDestinationDoubleTap: onDestinationDoubleTap,
      destinations: const [
        MainDestination(
          icon: Icons.book_outlined,
          label: '一',
          page: _ListPage('甲', _firstBackground),
        ),
        MainDestination(
          icon: Icons.explore_outlined,
          label: '二',
          page: _ListPage('乙', _secondBackground),
        ),
        MainDestination(
          icon: Icons.person_outline,
          label: '三',
          page: _ListPage('丙', _firstBackground),
          scrollsToTopWhenLeft: true,
        ),
      ],
    ),
  );

  testWidgets('分頁停穩在畫面上才算看得到：換頁、滑動、被蓋住與背景都不算', (tester) async {
    final seen = <String>[];
    void Function(BuildContext, bool) report(String name) =>
        (_, inView) => seen.add('$name${inView ? '看得到' : '看不到'}');
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        // 和 App 一樣（`main.dart`）。
        navigatorObservers: [openBookRoutes],
        home: MainPage(
          destinations: [
            const MainDestination(
              icon: Icons.book_outlined,
              label: '一',
              page: _ListPage('甲', _firstBackground),
            ),
            MainDestination(
              icon: Icons.explore_outlined,
              label: '二',
              page: const _ListPage('乙', _secondBackground),
              // 預先建的那一幀不算看得到。
              prebuild: (_) async {},
              onInView: report('二'),
            ),
          ],
        ),
      ),
    );
    // 等「二」預先建好、畫過一幀。
    final second = find.text('乙0', skipOffstage: false);
    for (var i = 0; i < 60 && second.evaluate().isEmpty; i++) {
      await finishSnapshots(tester);
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.pumpAndSettle();
    expect(second, findsOneWidget);
    expect(seen, isEmpty);

    await tester.tap(find.text('二'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(sliding(tester), isTrue);
    expect(seen, isEmpty, reason: '換頁還在播');
    await tester.pumpAndSettle();
    expect(seen, ['二看得到']);

    // 滑出一點又放回來。
    seen.clear();
    final finger = await tester.startGesture(
      tester.getCenter(find.byType(TabPages)),
    );
    await finger.moveBy(const Offset(60, 0));
    await finger.moveBy(const Offset(60, 0));
    await tester.pump();
    expect(seen, ['二看不到']);
    await finger.up();
    await tester.pumpAndSettle();
    expect(seen, ['二看不到', '二看得到']);

    // 蓋上一頁，返回的轉場播完才算。
    seen.clear();
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    unawaited(
      navigator.push(MaterialPageRoute<void>(builder: (_) => const Scaffold())),
    );
    await tester.pumpAndSettle();
    expect(seen, ['二看不到']);
    navigator.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(seen, ['二看不到'], reason: '返回的轉場還在播');
    await tester.pumpAndSettle();
    expect(seen, ['二看不到', '二看得到']);

    // 面板自己收起，整個拿掉了才算；收起途中又開一個，要等後面那個也拿掉。
    final here = tester.element(find.byType(TabPages));
    void open(String name) => unawaited(
      AppBottomSheet.showCustom<void>(
        context: here,
        builder: (_) => SizedBox(height: 260, child: Text(name)),
      ),
    );
    for (final again in [false, true]) {
      seen.clear();
      open('面板');
      await tester.pumpAndSettle();
      expect(seen, ['二看不到']);
      navigator.pop();
      if (again) open('下一個面板');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 30));
      expect(find.text('面板'), findsOneWidget, reason: '還在收起');
      expect(seen, ['二看不到']);
      await tester.pumpAndSettle();
      if (again) {
        expect(find.text('面板'), findsNothing);
        expect(seen, ['二看不到'], reason: '後面那個還蓋著');
        navigator.pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 30));
        expect(seen, ['二看不到']);
        await tester.pumpAndSettle();
      }
      expect(seen, ['二看不到', '二看得到']);
    }

    // 沒有動畫、直接拿掉的也接得回來。
    seen.clear();
    final direct = MaterialPageRoute<void>(builder: (_) => const Scaffold());
    unawaited(navigator.push(direct));
    await tester.pumpAndSettle();
    navigator.removeRoute(direct);
    await tester.pumpAndSettle();
    expect(seen, ['二看不到', '二看得到']);

    // 被別的 App 分走焦點還看得到，進到背景才不算。
    seen.clear();
    final binding = tester.binding;
    addTearDown(
      () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
    );
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    expect(seen, isEmpty);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    expect(seen, ['二看不到']);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(seen, ['二看不到', '二看得到']);

    seen.clear();
    await tester.tap(find.text('一'));
    await tester.pumpAndSettle();
    expect(seen, ['二看不到']);
  });

  testWidgets('返回書架後隱藏分頁不再收字，開書再返回也不叫出鍵盤', (tester) async {
    final focus = FocusNode();
    addTearDown(focus.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: MainPage(
          destinations: [
            const MainDestination(
              icon: Icons.book_outlined,
              label: '書架',
              page: _ListPage('甲', _firstBackground),
            ),
            MainDestination(
              icon: Icons.explore_outlined,
              label: '發現',
              page: Scaffold(body: TextField(focusNode: focus)),
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('發現'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '書源');
    tester.testTextInput.hide();
    expect(focus.hasFocus, isTrue);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('甲0'), findsOneWidget);
    expect(focus.hasFocus, isFalse);
    expect(focus.canRequestFocus, isFalse);

    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    navigator.push<void>(
      MaterialPageRoute(builder: (_) => const Scaffold(body: Text('正文'))),
    );
    await tester.pumpAndSettle();
    navigator.pop();
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isFalse);
    await tester.tap(find.text('發現'));
    await tester.pumpAndSettle();
    expect(find.text('書源'), findsOneWidget);
    expect(focus.hasFocus, isFalse);
    await tester.tap(find.byType(TextField));
    await tester.pump();
    expect(tester.testTextInput.isVisible, isTrue);
  });

  testWidgets('切換分頁及途中改選不重建主頁外框', (tester) async {
    await tester.pumpWidget(threeTabs());
    await tester.pumpAndSettle();
    final shell = tester.widget<Scaffold>(find.byType(Scaffold).first);
    for (final label in ['三', '二']) {
      await tester.tap(find.text(label));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      expect(tester.widget<Scaffold>(find.byType(Scaffold).first), same(shell));
    }
    await tester.pumpAndSettle();
    expect(find.text('乙0'), findsOneWidget);
  });

  group('tapping a tab', () {
    testWidgets('頁面和按住拖過去一樣，一路滑過中間的分頁，不播換頁動畫', (tester) async {
      await tester.pumpWidget(threeTabs());
      await tester.pumpAndSettle();
      await tester.tap(find.text('三'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('一'));
      var before = 2.0;
      var middle = false;
      for (var i = 0; i < 90; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(selectedTab(tester), 0);
        expect(switching(tester), isFalse);
        expect(pageOf(tester), lessThanOrEqualTo(before));
        before = pageOf(tester);
        middle |= find.text('乙0').evaluate().isNotEmpty;
      }
      expect(middle, isTrue);
      expect(before, 0);
      expect(tester.binding.hasScheduledFrame, isFalse);
    });

    testWidgets('返回鍵回書架照播選定的換頁動畫，不經過中間的分頁', (tester) async {
      await tester.pumpWidget(threeTabs());
      await tester.pumpAndSettle();
      await tester.tap(find.text('三'));
      await tester.pumpAndSettle();

      await tester.binding.handlePopRoute();
      await tester.pump();
      // 換頁前的畫面是快照，書架已經到位；中間的分頁沒有出現。
      expect(switching(tester), isTrue);
      expect(find.byType(RawImage), findsOneWidget);
      expect(find.text('甲0'), findsOneWidget);
      expect(find.text('乙0'), findsNothing);

      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('乙0'), findsNothing);

      await tester.pumpAndSettle();
      expect(switching(tester), isFalse);
      expect(find.byType(RawImage), findsNothing);
      expect(find.text('甲0'), findsOneWidget);
    });

    testWidgets('keeps each tab where it was scrolled', (tester) async {
      await tester.pumpWidget(threeTabs());
      await tester.pumpAndSettle();

      await tester.drag(find.text('甲3'), const Offset(0, -600));
      await tester.pumpAndSettle();
      await tester.tap(find.text('二'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('一'));
      await tester.pumpAndSettle();
      expect(find.text('甲0'), findsNothing);
    });

    testWidgets('tabs are not rebuilt when a switch starts or ends', (
      tester,
    ) async {
      var builds = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: MainPage(
            destinations: [
              MainDestination(
                icon: Icons.book_outlined,
                label: '一',
                page: Builder(
                  builder: (context) {
                    builds++;
                    // 和真的分頁一樣依賴主題：被搬動時會跟著重建。
                    return ColoredBox(
                      color: Theme.of(context).scaffoldBackgroundColor,
                      child: const Center(child: Text('甲')),
                    );
                  },
                ),
              ),
              const MainDestination(
                icon: Icons.explore_outlined,
                label: '二',
                page: _ListPage('乙', _secondBackground),
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();
      final before = builds;

      await tester.tap(find.text('二'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('一'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(sliding(tester), isTrue);
      await tester.pumpAndSettle();

      // 返回鍵播換頁動畫的那一趟也一樣。
      await tester.tap(find.text('二'));
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(switching(tester), isTrue);
      await tester.pumpAndSettle();

      expect(switching(tester), isFalse);
      expect(find.text('甲'), findsOneWidget);
      expect(builds, before);
    });

    AppTransitionSwitch transition(WidgetTester tester) =>
        tester.widget<AppTransitionSwitch>(find.byType(AppTransitionSwitch));
    double left(WidgetTester tester) =>
        tester.getRect(find.byType(RawImage)).left;

    testWidgets('the frame a switch finishes rebuilds only the switch layer', (
      tester,
    ) async {
      await tester.pumpWidget(threeTabs());
      await tester.pumpAndSettle();
      await tester.tap(find.text('三'));
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pump();

      final previous = debugOnRebuildDirtyWidget;
      addTearDown(() => debugOnRebuildDirtyWidget = previous);
      var mainPage = 0;
      var rebuilt = 0;
      debugOnRebuildDirtyWidget = (element, _) {
        rebuilt++;
        if (element.widget is MainPage) mainPage++;
      };
      // 逐幀播到收掉快照的那一幀（[switching] 變 false 的那一次 pump）。
      var frames = 0;
      var finished = false;
      while (!finished) {
        rebuilt = 0;
        mainPage = 0;
        await tester.pump(const Duration(milliseconds: 16));
        frames++;
        expect(frames, lessThan(200));
        finished = !switching(tester);
      }
      debugOnRebuildDirtyWidget = previous;

      // 拿掉舊頁快照只重建換頁疊層：主頁 0 次，疊層與漸隱帶加起來不到
      // 30 個元件。
      expect(mainPage, 0);
      expect(rebuilt, lessThan(30));
    });

    testWidgets('膠囊點下去就走；路上有沒畫過的分頁才先蓋著畫好再滑', (tester) async {
      await tester.pumpWidget(threeTabs());
      await tester.pumpAndSettle();

      await tester.tap(find.text('三'));
      // 「二」「三」都沒畫過：蓋著「一」各畫一幀，再停 [AppMotion.stillGap]
      // 才滑；螢幕上一直是「一」，膠囊不等、已經往「三」。
      for (final name in ['乙', '丙']) {
        await tester.pump();
        expect(selectedTab(tester), 2);
        expect(left(tester), 0);
        // 原樣畫在快照底下：字先上過螢幕。
        expect(tester.getRect(find.text('${name}0')).left, 0);
      }
      await tester.pump(AppMotion.stillGap - const Duration(milliseconds: 10));
      expect(left(tester), 0);
      await tester.pump(const Duration(milliseconds: 10));
      expect(switching(tester), isFalse);
      expect(pageOf(tester), lessThan(0.1), reason: '從「一」開始滑');
      await tester.pump(const Duration(milliseconds: 32));
      expect(pageOf(tester), inExclusiveRange(0, 1));
      await tester.pumpAndSettle();
      expect(pageOf(tester), 2);

      // 都畫過了：點下去馬上滑，不蓋圖也不停。
      await tester.tap(find.text('一'));
      await tester.pump();
      expect(selectedTab(tester), 0);
      expect(switching(tester), isFalse);
      await tester.pump(const Duration(milliseconds: 16));
      expect(pageOf(tester), lessThan(2));
      await tester.pumpAndSettle();
      expect(pageOf(tester), 0);
    });

    testWidgets('滑著經過或用手指滑到的分頁也算畫過', (tester) async {
      await tester.pumpWidget(threeTabs());
      await tester.pumpAndSettle();
      for (var i = 0; i < 2; i++) {
        await tester.fling(find.byType(TabPages), const Offset(-600, 0), 2000);
        await tester.pumpAndSettle();
      }
      expect(selectedTab(tester), 2);
      await tester.tap(find.text('一'));
      await tester.pump();
      expect(switching(tester), isFalse);
      await tester.pump(const Duration(milliseconds: 16));
      expect(sliding(tester), isTrue);
      await tester.pumpAndSettle();
      expect(pageOf(tester), 0);
    });

    testWidgets('a tap during a switch carries on from where the screen is', (
      tester,
    ) async {
      await tester.pumpWidget(threeTabs());
      await tester.pumpAndSettle();

      await tester.tap(find.text('三'));
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 60));
      final trip = transition(tester).trip as int;
      expect(left(tester), greaterThan(0));

      // 播到一半點「二」：換到一半的畫面拍成新一趟的舊頁，整張蓋著、從原處
      // 接著換到「二」，不等這段播完、不跳到「一」；膠囊馬上往「二」。
      await tester.tap(find.text('二'));
      await tester.pump();
      expect(transition(tester).trip, trip + 1);
      expect(transition(tester).held, isTrue);
      expect(left(tester), 0);
      expect(selectedTab(tester), 1);
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 16));
      expect(left(tester), isNot(0));

      await tester.pumpAndSettle();
      expect(transition(tester).trip, trip + 1);
      expect(switching(tester), isFalse);
      expect(find.text('乙0'), findsOneWidget);
      expect(selectedTab(tester), 1);
    });

    testWidgets('taps while a switch still rests only change where it goes', (
      tester,
    ) async {
      await tester.pumpWidget(threeTabs());
      await tester.pumpAndSettle();

      // 還停在起點時點「二」又點「三」：螢幕上一直是換頁前的畫面，最後換到
      // 「三」。
      await tester.tap(find.text('三'));
      await tester.pump();
      await tester.tap(find.text('二'));
      await tester.pump();
      expect(left(tester), 0);
      await tester.tap(find.text('三'));
      await tester.pump();
      expect(left(tester), 0);
      expect(selectedTab(tester), 2);

      await tester.pumpAndSettle();
      expect(switching(tester), isFalse);
      expect(find.text('丙0'), findsOneWidget);
    });

    testWidgets('tapping the tab a switch is going to changes nothing', (
      tester,
    ) async {
      await tester.pumpWidget(threeTabs());
      await tester.pumpAndSettle();

      await tester.tap(find.text('三'));
      await tester.pump();
      final trip = transition(tester).trip as int;
      await tester.tap(find.text('三'));
      await tester.pumpAndSettle();

      expect(transition(tester).trip, trip);
      expect(find.text('丙0'), findsOneWidget);
    });

    testWidgets('the back key while going back to the first tab goes there', (
      tester,
    ) async {
      await tester.pumpWidget(threeTabs());
      await tester.pumpAndSettle();
      await tester.tap(find.text('三'));
      await tester.pumpAndSettle();

      // 正在回「一」時點「二」、又按返回鍵：返回鍵也是回「一」，接著換回
      // 「一」，不跳「再按一次退出」。
      await tester.tap(find.text('一'));
      await tester.pump();
      await tester.tap(find.text('二'));
      await tester.pump();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      expect(find.text('甲0'), findsOneWidget);
      expect(selectedTab(tester), 0);
      expect(find.text('再按一次退出'), findsNothing);
    });

    testWidgets('拖到最後一格正中放手，下次滑頁時膠囊仍跟手', (tester) async {
      await tester.pumpWidget(threeTabs());
      await tester.pumpAndSettle();
      final first = tester.getCenter(find.text('一'));
      final last = tester.getCenter(find.text('三'));
      final drag = await tester.startGesture(first);
      await drag.moveBy(const Offset(30, 0));
      await tester.pump();
      await drag.moveTo(last + const Offset(20, 0));
      await tester.pumpAndSettle();
      await drag.up();
      await tester.pumpAndSettle();
      double lens() => lensRect(tester, find.byType(FloatingTabBar)).center.dx;
      final start = lens();
      final page = find.byType(TabPages);
      final swipe = await tester.startGesture(tester.getCenter(page));
      await swipe.moveBy(const Offset(40, 0));
      await tester.pump();
      await swipe.moveBy(const Offset(160, 0));
      await tester.pump();
      final position = tester.widget<TabPages>(page).controller.page!;
      expect(position, lessThan(2));
      expect(
        lens(),
        closeTo(start - (2 - position) * (last.dx - first.dx) / 2, 1),
      );
      await swipe.up();
      await tester.pumpAndSettle();
    });

    testWidgets('dragging over a tab and back within one frame ends where '
        'the finger is', (tester) async {
      await tester.pumpWidget(threeTabs());
      await tester.pumpAndSettle();
      final from = tester.getCenter(find.text('一'));
      final middle = tester.getCenter(find.text('二'));

      // 同一幀收到兩筆移動：跨進「二」又拖回「一」，主頁還沒重建。
      final gesture = await tester.startGesture(from);
      await gesture.moveTo(Offset.lerp(from, middle, 0.2)!);
      await tester.pump();
      await gesture.moveTo(middle);
      await gesture.moveTo(from);
      await gesture.up();
      await tester.pumpAndSettle();

      expect(switching(tester), isFalse);
      expect(selectedTab(tester), 0);
      expect(find.text('甲0'), findsOneWidget);
    });

    testWidgets('switches at once when animations are off', (tester) async {
      await tester.pumpWidget(threeTabs(disableAnimations: true));
      await tester.pumpAndSettle();

      await tester.tap(find.text('三'));
      await tester.pump();
      expect(switching(tester), isFalse);
      expect(find.text('丙0'), findsOneWidget);
    });

    testWidgets('a tab tapped right after a switch ends goes there', (
      tester,
    ) async {
      await tester.pumpWidget(threeTabs());
      await tester.pumpAndSettle();
      await tester.tap(find.text('三'));
      await tester.pump();
      await finishSwitch(tester);

      await tester.tap(find.text('一'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(sliding(tester), isTrue);
      await tester.pumpAndSettle();
      expect(find.text('甲0'), findsOneWidget);
      expect(selectedTab(tester), 0);
    });

    testWidgets('the page takes touches right after a switch ends', (
      tester,
    ) async {
      await tester.pumpWidget(threeTabs());
      await tester.pumpAndSettle();
      await tester.tap(find.text('三'));
      await tester.pump();
      await finishSwitch(tester);

      // 收尾那一幀把擋點擊的那一層放開：分頁馬上能捲動。
      await tester.drag(find.text('丙0'), const Offset(0, -300));
      await tester.pumpAndSettle();
      expect(find.text('丙0'), findsNothing);
    });

    testWidgets('double tapping the current tab right after a switch ends '
        'still counts as a double tap', (tester) async {
      final doubleTaps = <int>[];
      await tester.pumpWidget(
        threeTabs(onDestinationDoubleTap: (_, index) => doubleTaps.add(index)),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('三'));
      await tester.pump();
      await finishSwitch(tester);

      await tester.tap(find.text('三'));
      await tester.pump();
      await tester.tap(find.text('三'));
      await tester.pump();
      expect(doubleTaps, [2]);
      expect(switching(tester), isFalse);
    });
  });

  group('Android predictive back on another tab', () {
    Future<void> send(
      WidgetTester tester,
      String method, [
      Map<String, Object?>? arguments,
    ]) => tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      SystemChannels.backGesture.name,
      SystemChannels.backGesture.codec.encodeMethodCall(
        MethodCall(method, arguments),
      ),
      (_) {},
    );

    Map<String, Object?> event(double x, double progress) => {
      'touchOffset': [x, 300.0],
      'progress': progress,
      'swipeEdge': 0,
    };

    Future<void> openThirdTab(WidgetTester tester) async {
      await tester.pumpWidget(threeTabs());
      await tester.pumpAndSettle();
      await tester.tap(find.text('三'));
      await tester.pumpAndSettle();
      await tester.drag(find.text('丙3'), const Offset(0, -600));
      await tester.pumpAndSettle();
    }

    testWidgets('the shelf comes back as far as the gesture goes', (
      tester,
    ) async {
      await openThirdTab(tester);
      await send(tester, 'startBackGesture', event(0, 0));
      await send(tester, 'updateBackGestureProgress', event(200, 0.5));
      // 進度照觸控重新取樣晚 38ms 才畫到（同一般頁面的預測返回）。
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));

      // 預設的平移：這一頁的快照跟著進度往右移一半，底下露出書架。
      expect(switching(tester), isTrue);
      expect(tester.getRect(find.byType(RawImage)).left, closeTo(400, 1));
      expect(find.text('甲0'), findsOneWidget);
      expect(find.text('乙0'), findsNothing);
      // 還沒確定返回，膠囊留在原本的分頁。
      expect(selectedTab(tester), 2);

      await send(tester, 'commitBackGesture');
      await tester.pumpAndSettle();
      expect(switching(tester), isFalse);
      expect(selectedTab(tester), 0);
      expect(find.text('甲0'), findsOneWidget);
      expect(find.text('丙0'), findsNothing);
    });

    testWidgets('頁面還在滑向剛點的分頁時不接手勢，剛點的分頁不會丟掉', (tester) async {
      await openThirdTab(tester);
      await tester.tap(find.text('二'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(sliding(tester), isTrue);
      await send(tester, 'startBackGesture', event(0, 0));
      await send(tester, 'updateBackGestureProgress', event(60, 0.3));
      await tester.pump(const Duration(milliseconds: 16));
      expect(switching(tester), isFalse);
      expect(selectedTab(tester), 1);
      await send(tester, 'cancelBackGesture');
      await tester.pumpAndSettle();
      expect(selectedTab(tester), 1);
      expect(pageOf(tester), 1);
    });

    testWidgets('a cancelled gesture stays on the tab where it was', (
      tester,
    ) async {
      await openThirdTab(tester);
      await send(tester, 'startBackGesture', event(0, 0));
      await send(tester, 'updateBackGestureProgress', event(100, 0.3));
      await tester.pump();
      await send(tester, 'cancelBackGesture');
      await tester.pumpAndSettle();

      expect(switching(tester), isFalse);
      expect(selectedTab(tester), 2);
      // 捲動位置還在，沒有因為途中露出書架而捲回頂端。
      expect(find.text('丙0'), findsNothing);
      expect(find.text('丙10'), findsOneWidget);
    });

    testWidgets('removing the main page while a cancelled gesture springs '
        'back does not touch the removed tabs', (tester) async {
      await openThirdTab(tester);
      await send(tester, 'startBackGesture', event(0, 0));
      await send(tester, 'updateBackGestureProgress', event(100, 0.3));
      await tester.pump();
      await send(tester, 'cancelBackGesture');
      await tester.pump(const Duration(milliseconds: 16));

      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('after a gesture the main page is not rebuilt when a page is '
        'pushed over it or comes back', (tester) async {
      await openThirdTab(tester);
      // 開始手勢時要看主頁是不是最上層；看的方式不能讓主頁從此依賴路由狀態。
      await send(tester, 'startBackGesture', event(0, 0));
      await tester.pump();
      await send(tester, 'cancelBackGesture');
      await tester.pumpAndSettle();

      var builds = 0;
      debugOnRebuildDirtyWidget = (element, _) {
        if (element.widget is MainPage) builds++;
      };
      try {
        Navigator.push(
          tester.element(find.text('丙10')),
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('上面那頁')),
          ),
        );
        await tester.pumpAndSettle();
        Navigator.pop(tester.element(find.text('上面那頁')));
        await tester.pumpAndSettle();
      } finally {
        debugOnRebuildDirtyWidget = null;
      }
      expect(builds, 0);
    });

    testWidgets('on the shelf the gesture is left to the system', (
      tester,
    ) async {
      await tester.pumpWidget(threeTabs());
      await tester.pumpAndSettle();
      await send(tester, 'startBackGesture', event(0, 0));
      await send(tester, 'updateBackGestureProgress', event(100, 0.3));
      await tester.pump();
      expect(switching(tester), isFalse);
      await send(tester, 'cancelBackGesture');
      await tester.pumpAndSettle();
    });

    testWidgets('a tab tapped right after a committed gesture goes there', (
      tester,
    ) async {
      await openThirdTab(tester);
      await send(tester, 'startBackGesture', event(0, 0));
      await send(tester, 'updateBackGestureProgress', event(200, 0.5));
      await tester.pump();
      await send(tester, 'commitBackGesture');
      await tester.pump();
      await finishSwitch(tester);

      await tester.tap(find.text('二'));
      await tester.pumpAndSettle();
      expect(find.text('乙0'), findsOneWidget);
      expect(selectedTab(tester), 1);
      expect(switching(tester), isFalse);
    });

    testWidgets('a tab tapped right after a cancelled gesture goes there', (
      tester,
    ) async {
      await openThirdTab(tester);
      await send(tester, 'startBackGesture', event(0, 0));
      await send(tester, 'updateBackGestureProgress', event(100, 0.3));
      await tester.pump();
      await send(tester, 'cancelBackGesture');
      await tester.pump();
      await finishSwitch(tester);

      await tester.tap(find.text('二'));
      await tester.pumpAndSettle();
      expect(find.text('乙0'), findsOneWidget);
      expect(selectedTab(tester), 1);
      expect(switching(tester), isFalse);
    });

    testWidgets('removing the main page right after a switch ends is clean', (
      tester,
    ) async {
      await openThirdTab(tester);
      await tester.tap(find.text('一'));
      await tester.pump();
      await finishSwitch(tester);

      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'during a switch taps on the page are blocked while semantics stays '
      'readable',
      (tester) async {
        final semantics = tester.ensureSemantics();
        var tapped = 0;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(AppStyle.paper, Brightness.light),
            home: MainPage(
              destinations: [
                MainDestination(
                  icon: Icons.book_outlined,
                  label: '一',
                  page: const Center(child: Text('甲頁')),
                ),
                MainDestination(
                  icon: Icons.explore_outlined,
                  label: '二',
                  page: Center(
                    child: TextButton(
                      onPressed: () => tapped++,
                      child: const Text('乙頁按鈕'),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('二'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        expect(switching(tester), isTrue);

        // 換頁途中擋下點擊，但讀屏仍讀得到目標分頁，不觸發整頁讀屏重算。
        await tester.tap(find.text('乙頁按鈕'), warnIfMissed: false);
        expect(tapped, 0);
        expect(find.bySemanticsLabel('乙頁按鈕'), findsOneWidget);

        await tester.pumpAndSettle();
        await tester.tap(find.text('乙頁按鈕'));
        expect(tapped, 1);
        semantics.dispose();
      },
    );
  });

  testWidgets('a tab that scrolls to top when left starts at the top again', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: const MainPage(
          destinations: [
            MainDestination(
              icon: Icons.book_outlined,
              label: '一',
              page: _ListPage('甲', _firstBackground),
            ),
            MainDestination(
              icon: Icons.person_outline,
              label: '二',
              page: _ListPage('乙', _secondBackground),
              scrollsToTopWhenLeft: true,
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    Future<void> swipePage(double dx) async {
      await tester.fling(find.byType(TabPages), Offset(dx, 0), 2000);
      await tester.pumpAndSettle();
    }

    // 第一頁沒有設定，捲動位置照舊保留。
    await tester.drag(find.text('甲3'), const Offset(0, -600));
    await tester.pumpAndSettle();
    await swipePage(-600);
    await tester.drag(find.text('乙3'), const Offset(0, -600));
    await tester.pumpAndSettle();
    expect(find.text('乙0'), findsNothing);

    await swipePage(600);
    expect(find.text('甲0'), findsNothing);

    await swipePage(-600);
    expect(find.text('乙0'), findsOneWidget);
  });

  group('a tab built ahead', () {
    Widget prebuilt(Future<void> Function(BuildContext) ready) => MaterialApp(
      theme: buildAppTheme(AppStyle.paper, Brightness.light),
      home: MainPage(
        destinations: [
          const MainDestination(
            icon: Icons.book_outlined,
            label: '一',
            page: _ListPage('甲', _firstBackground),
          ),
          MainDestination(
            icon: Icons.explore_outlined,
            label: '二',
            page: const _ListPage('乙', _secondBackground),
            prebuild: ready,
          ),
          const MainDestination(
            icon: Icons.person_outline,
            label: '三',
            page: _ListPage('丙', _firstBackground),
            scrollsToTopWhenLeft: true,
          ),
        ],
      ),
    );

    AppTransitionSwitch transition(WidgetTester tester) =>
        tester.widget<AppTransitionSwitch>(find.byType(AppTransitionSwitch));
    double left(WidgetTester tester) =>
        tester.getRect(find.byType(RawImage)).left;
    bool ticking(WidgetTester tester) => TickerMode.valuesOf(
      tester.element(find.text('乙0', skipOffstage: false)),
    ).enabled;

    double? page(WidgetTester tester) =>
        tester.widget<TabPages>(find.byType(TabPages)).controller.page;

    /// 推到頁面剛借去「二」、那一幀還沒畫的時候。蓋上去的圖照一般的畫法
    /// 拍，要真的等一下才拿得到。
    Future<void> pumpToPrebuild(WidgetTester tester) async {
      for (var i = 0; i < 60 && page(tester) != 1; i++) {
        await finishSnapshots(tester);
        if (page(tester) == 1) break;
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(page(tester), 1);
    }

    testWidgets('is drawn once under the shown tab without moving anything, '
        'and the first switch to it does not rest', (tester) async {
      await tester.pumpWidget(prebuilt((_) async {}));
      await pumpToPrebuild(tester);
      await tester.pump();
      // 「二」原樣畫在「一」的快照底下：建好、排好、字上過螢幕；膠囊不動。
      expect(switching(tester), isTrue);
      expect(transition(tester).held, isTrue);
      expect(find.text('乙0'), findsOneWidget);
      expect(left(tester), 0);
      expect(selectedTab(tester), 0);

      // 畫完這一幀就換回「一」，「二」留著、不在畫面上，動畫停著。
      await tester.pump();
      expect(switching(tester), isFalse);
      expect(find.text('甲0'), findsOneWidget);
      expect(find.text('乙0'), findsNothing);
      expect(find.text('乙0', skipOffstage: false), findsOneWidget);
      expect(selectedTab(tester), 0);
      expect(ticking(tester), isFalse);
      await tester.pumpAndSettle();

      // 第一次切到「二」和畫過的分頁一樣：馬上開始滑，不停
      // [AppMotion.stillGap]。
      await tester.tap(find.text('二'));
      await tester.pump();
      expect(switching(tester), isFalse);
      await tester.pump(const Duration(milliseconds: 16));
      expect(sliding(tester), isTrue);
      expect(ticking(tester), isTrue);
      await tester.pumpAndSettle();
      expect(switching(tester), isFalse);
      expect(find.text('乙0'), findsOneWidget);
    });

    testWidgets('a switch before it is built rests like any first visit', (
      tester,
    ) async {
      final ready = Completer<void>();
      await tester.pumpWidget(prebuilt((_) => ready.future));
      await tester.pumpAndSettle();
      expect(find.text('乙0', skipOffstage: false), findsNothing);

      await tester.tap(find.text('二'));
      await tester.pump();
      await tester.pump(AppMotion.stillGap - const Duration(milliseconds: 10));
      expect(left(tester), 0);
      await tester.pumpAndSettle();
      expect(find.text('乙0'), findsOneWidget);

      // 資料這時才讀好：已經畫過了，不再借頁面。
      ready.complete();
      await tester.pump();
      await tester.pump();
      expect(switching(tester), isFalse);
      expect(selectedTab(tester), 1);
    });

    testWidgets('a tap while it is being built switches from there', (
      tester,
    ) async {
      await tester.pumpWidget(prebuilt((_) async {}));
      await pumpToPrebuild(tester);

      // 「二」畫完接著畫「三」，都還蓋著「一」，畫好才一起滑過去。
      await tester.tap(find.text('三'));
      for (final name in ['乙', '丙']) {
        await tester.pump();
        expect(transition(tester).held, isTrue);
        expect(left(tester), 0);
        expect(selectedTab(tester), 2);
        expect(find.text('${name}0'), findsOneWidget);
      }
      await tester.pumpAndSettle();
      expect(switching(tester), isFalse);
      expect(find.text('丙0'), findsOneWidget);
      expect(selectedTab(tester), 2);
      expect(pageOf(tester), 2);
    });

    RawImage coverImage(WidgetTester tester) =>
        tester.widget<RawImage>(find.byType(RawImage));

    testWidgets('停著等時再點另一個沒畫過的分頁：一直蓋著同一張圖，畫好才滑', (tester) async {
      await tester.pumpWidget(threeTabs());
      await tester.pumpAndSettle();
      await tester.tap(find.text('二'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      final image = coverImage(tester).image;
      final trip = transition(tester).trip;
      await tester.tap(find.text('三'));
      var covered = 0;
      while (switching(tester)) {
        expect(coverImage(tester).image, same(image));
        expect(transition(tester).trip, trip);
        expect(left(tester), 0);
        await tester.pump(const Duration(milliseconds: 16));
        expect(covered++, lessThan(30));
      }
      expect(pageOf(tester), lessThan(0.1), reason: '從「一」開始滑');
      await tester.pumpAndSettle();
      expect(pageOf(tester), 2);
      expect(selectedTab(tester), 2);
    });

    testWidgets('蓋著時畫面變寬，拿掉圖後仍從原本的分頁開始滑', (tester) async {
      tester.view
        ..physicalSize = const Size(400, 800)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(threeTabs());
      await tester.pumpAndSettle();
      await tester.tap(find.text('二'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('三'));
      await tester.pump();
      expect(switching(tester), isTrue);
      tester.view.physicalSize = const Size(800, 400);
      while (switching(tester)) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      for (var i = 0; i < 60; i++) {
        expect(pageOf(tester), inInclusiveRange(1, 2));
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(pageOf(tester), 2);
    });

    testWidgets('蓋著時按返回鍵：從原本的分頁播換頁動畫回書架', (tester) async {
      await tester.pumpWidget(threeTabs());
      await tester.pumpAndSettle();
      await tester.tap(find.text('二'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('三'));
      await tester.pump();
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(selectedTab(tester), 0);
      expect(pageOf(tester), 0);
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(switching(tester), isTrue);
      expect(left(tester), greaterThan(0));
      await tester.pumpAndSettle();
      expect(switching(tester), isFalse);
      expect(find.text('甲0'), findsOneWidget);
    });

    testWidgets('停在書架按返回鍵出現提示後，正蓋著畫時再按，提示還在', (tester) async {
      final ready = Completer<void>();
      await tester.pumpWidget(prebuilt((_) => ready.future));
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('再按一次退出'), findsOneWidget);
      ready.complete();
      await pumpToPrebuild(tester);
      await tester.binding.handlePopRoute();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('再按一次退出'), findsOneWidget);
      await tester.pumpAndSettle(const Duration(seconds: 1));
    });

    testWidgets('關閉動畫時，正蓋著畫也不滑，拿掉圖就在點的分頁上', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: child!,
          ),
          home: (prebuilt((_) async {}) as MaterialApp).home,
        ),
      );
      await pumpToPrebuild(tester);
      await tester.tap(find.text('三'));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        if (!switching(tester)) expect(pageOf(tester), 2);
      }
      expect(switching(tester), isFalse);
      expect(selectedTab(tester), 2);
    });

    testWidgets('正蓋著畫時點了又點回原本的分頁，畫面留在原處', (tester) async {
      await tester.pumpWidget(prebuilt((_) async {}));
      await pumpToPrebuild(tester);
      await tester.tap(find.text('三'));
      await tester.pump();
      await tester.tap(find.text('一'));
      await tester.pumpAndSettle();
      expect(switching(tester), isFalse);
      expect(selectedTab(tester), 0);
      expect(pageOf(tester), 0);
      expect(find.text('甲0'), findsOneWidget);
    });

    testWidgets('正蓋著畫時就按住島拖過去，拿掉圖之後接上手指', (tester) async {
      await tester.pumpWidget(prebuilt((_) async {}));
      await pumpToPrebuild(tester);
      final finger = await tester.startGesture(
        tester.getCenter(find.text('一')),
      );
      await finger.moveBy(const Offset(30, 0));
      await finger.moveTo(tester.getCenter(find.text('二')));
      await tester.pumpAndSettle();
      expect(switching(tester), isFalse);
      expect(pageOf(tester), 1);
      await finger.up();
      await tester.pumpAndSettle();
      expect(selectedTab(tester), 1);
    });

    testWidgets('a tap on the tab while it is being built goes there at once', (
      tester,
    ) async {
      await tester.pumpWidget(prebuilt((_) async {}));
      await pumpToPrebuild(tester);

      await tester.tap(find.text('二'));
      await tester.pump();
      expect(selectedTab(tester), 1, reason: '膠囊當下就換過去');
      expect(transition(tester).held, isTrue);
      expect(left(tester), 0);
      await tester.pumpAndSettle();
      expect(switching(tester), isFalse);
      expect(find.text('乙0'), findsOneWidget);
      expect(find.text('甲0'), findsNothing);
      expect(selectedTab(tester), 1);
    });

    testWidgets('waits while another page covers the tabs, without drawing, '
        'and builds it once that page is gone', (tester) async {
      final ready = Completer<void>();
      await tester.pumpWidget(prebuilt((_) => ready.future));
      await tester.pumpAndSettle();
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      unawaited(
        navigator.push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('蓋著')),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 蓋著時資料讀好：等著，但不為了等而一直畫（畫面會停下來）。
      ready.complete();
      await tester.pumpAndSettle();
      // 只讓時間過去、不畫：過了好幾次重看的間隔都沒有要畫的幀。
      await tester.binding.delayed(const Duration(seconds: 1));
      expect(tester.binding.hasScheduledFrame, isFalse);
      expect(find.text('乙0', skipOffstage: false), findsNothing);

      // 返回的轉場播著時不建，播完才建。
      navigator.pop();
      var transitionFrames = 0;
      while (find.text('蓋著').evaluate().isNotEmpty) {
        await finishSnapshots(tester);
        await tester.pump(const Duration(milliseconds: 16));
        expect(find.text('乙0', skipOffstage: false), findsNothing);
        transitionFrames++;
      }
      expect(transitionFrames, greaterThan(10));
      await tester.pumpAndSettle();
      for (var i = 0; i < 40; i++) {
        await finishSnapshots(tester);
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pumpAndSettle();
      expect(find.text('乙0', skipOffstage: false), findsOneWidget);
      expect(find.text('甲0'), findsOneWidget);
    });

    testWidgets('building it while on a tab that scrolls to top when left '
        'keeps that tab where it was', (tester) async {
      final ready = Completer<void>();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: MainPage(
            destinations: [
              const MainDestination(
                icon: Icons.person_outline,
                label: '一',
                page: _ListPage('甲', _firstBackground),
                scrollsToTopWhenLeft: true,
              ),
              MainDestination(
                icon: Icons.explore_outlined,
                label: '二',
                page: const _ListPage('乙', _secondBackground),
                prebuild: (_) => ready.future,
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.drag(find.text('甲3'), const Offset(0, -600));
      await tester.pumpAndSettle();
      expect(find.text('甲0'), findsNothing);

      ready.complete();
      await pumpToPrebuild(tester);
      await tester.pump();
      await tester.pumpAndSettle();
      expect(selectedTab(tester), 0);
      expect(find.text('乙0', skipOffstage: false), findsOneWidget);
      expect(find.text('甲0'), findsNothing, reason: '「一」沒有被捲回頂端');
    });

    const step = Duration(milliseconds: 10);

    /// 時間過去 [duration]，只畫 App 自己排的幀，傳回畫了幾幀。預先建分頁要先
    /// 拍目前的畫面；每一步都等拍好的圖交回，不該建的時候誤拍了也看得到。
    Future<int> pass(
      WidgetTester tester,
      Duration duration, {
      bool Function()? until,
    }) async {
      var frames = 0;
      for (
        var t = Duration.zero;
        t < duration && !(until?.call() ?? false);
        t += step
      ) {
        await finishSnapshots(tester);
        if (tester.binding.hasScheduledFrame) {
          frames++;
          await tester.pump(step);
        } else {
          await tester.binding.delayed(step);
        }
      }
      return frames;
    }

    bool built(String text) =>
        find.text(text, skipOffstage: false).evaluate().isNotEmpty;

    NavigatorState navigatorOf(WidgetTester tester) =>
        tester.state<NavigatorState>(find.byType(Navigator));

    Future<void> cover(WidgetTester tester) async {
      unawaited(
        navigatorOf(tester).push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('蓋著')),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('covered for a long time, it waits for the page to leave '
        'without a timer or a frame, then builds on its own', (tester) async {
      final ready = Completer<void>();
      await tester.pumpWidget(prebuilt((_) => ready.future));
      // 資料讀好前就開了別的頁（例如開 App 後馬上開書）。
      await cover(tester);
      ready.complete();
      final timers = <Duration>[];
      final frames = await runZoned(
        () => pass(tester, const Duration(seconds: 5)),
        zoneSpecification: ZoneSpecification(
          createTimer: (self, parent, zone, duration, callback) {
            timers.add(duration);
            return parent.createTimer(zone, duration, callback);
          },
        ),
      );
      expect(timers, isEmpty, reason: '等待期間沒有定時喚醒');
      expect(frames, 0, reason: '等待期間沒有多畫幀');
      expect(built('乙0'), isFalse);

      navigatorOf(tester).pop();
      await pass(
        tester,
        const Duration(seconds: 2),
        until: () => find.text('蓋著').evaluate().isEmpty,
      );
      expect(built('乙0'), isFalse, reason: '返回的轉場播著時不建');
      await pass(tester, const Duration(milliseconds: 150));
      expect(built('乙0'), isTrue, reason: '露出來就建，不等下一次輪到');
      expect(find.text('甲0'), findsOneWidget);
      expect(switching(tester), isFalse);
      expect(selectedTab(tester), 0);
      expect(await pass(tester, const Duration(seconds: 1)), 0);
    });

    testWidgets('two tabs waiting at the same time are both built', (
      tester,
    ) async {
      final ready = [Completer<void>(), Completer<void>()];
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: MainPage(
            destinations: [
              const MainDestination(
                icon: Icons.book_outlined,
                label: '一',
                page: _ListPage('甲', _firstBackground),
              ),
              MainDestination(
                icon: Icons.explore_outlined,
                label: '二',
                page: const _ListPage('乙', _secondBackground),
                prebuild: (_) => ready[0].future,
              ),
              MainDestination(
                icon: Icons.person_outline,
                label: '三',
                page: const _ListPage('丙', _firstBackground),
                prebuild: (_) => ready[1].future,
              ),
            ],
          ),
        ),
      );
      await cover(tester);
      ready[0].complete();
      await pass(tester, const Duration(milliseconds: 100));
      ready[1].complete();
      await pass(tester, const Duration(milliseconds: 100));
      navigatorOf(tester).pop();
      await pass(tester, const Duration(seconds: 3));
      expect(built('乙0'), isTrue);
      expect(built('丙0'), isTrue);
      expect(find.text('甲0'), findsOneWidget);
      expect(switching(tester), isFalse);
    });

    testWidgets('waits for a sheet over the tabs to finish closing', (
      tester,
    ) async {
      final ready = Completer<void>();
      await tester.pumpWidget(prebuilt((_) => ready.future));
      await tester.pumpAndSettle();
      unawaited(
        showModalBottomSheet<void>(
          context: tester.element(find.text('甲0')),
          builder: (_) => const Text('面板'),
        ),
      );
      await tester.pumpAndSettle();
      ready.complete();
      expect(await pass(tester, const Duration(seconds: 1)), 0);
      expect(built('乙0'), isFalse);

      navigatorOf(tester).pop();
      await pass(
        tester,
        const Duration(seconds: 2),
        until: () {
          final closed = find.text('面板').evaluate().isEmpty;
          if (!closed) expect(built('乙0'), isFalse, reason: '面板還在收起');
          return closed;
        },
      );
      await pass(tester, const Duration(milliseconds: 150));
      expect(built('乙0'), isTrue);
    });

    testWidgets('a dialog taken away without a pop lets it build', (
      tester,
    ) async {
      final ready = Completer<void>();
      await tester.pumpWidget(prebuilt((_) => ready.future));
      await tester.pumpAndSettle();
      final dialog = DialogRoute<void>(
        context: tester.element(find.text('甲0')),
        builder: (_) => const Text('對話框'),
      );
      unawaited(navigatorOf(tester).push(dialog));
      await tester.pumpAndSettle();
      ready.complete();
      expect(await pass(tester, const Duration(seconds: 1)), 0);
      expect(built('乙0'), isFalse);

      navigatorOf(tester).removeRoute(dialog);
      await pass(tester, const Duration(milliseconds: 150));
      expect(built('乙0'), isTrue);
      expect(find.text('甲0'), findsOneWidget);
    });

    testWidgets('waits for whole-page editing and a finger on the pages', (
      tester,
    ) async {
      final ready = Completer<void>();
      await tester.pumpWidget(prebuilt((_) => ready.future));
      await tester.pumpAndSettle();
      final editing = FloatingTabBarScope.maybeOf(
        tester.element(find.text('甲0')),
      )!;
      editing.value = true;
      await tester.pumpAndSettle();
      ready.complete();
      expect(await pass(tester, const Duration(seconds: 1)), 0);
      expect(built('乙0'), isFalse);

      // 離開編輯的下一刻手指就按著往右拉：拉不動也算在捲。
      editing.value = false;
      await tester.pump();
      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(TabPages)),
      );
      await gesture.moveBy(const Offset(60, 0));
      await gesture.moveBy(const Offset(60, 0));
      await pass(tester, const Duration(seconds: 1));
      expect(built('乙0'), isFalse, reason: '手指還在左右滑');
      await gesture.up();
      await pass(tester, const Duration(milliseconds: 800));
      expect(built('乙0'), isTrue);
      expect(find.text('甲0'), findsOneWidget);
    });

    testWidgets('waits for a switch between other tabs to end', (tester) async {
      final ready = Completer<void>();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: MainPage(
            destinations: [
              for (final (label, name) in const [('一', '甲'), ('二', '乙')])
                MainDestination(
                  icon: Icons.book_outlined,
                  label: label,
                  page: _ListPage(name, _firstBackground),
                ),
              MainDestination(
                icon: Icons.person_outline,
                label: '三',
                page: const _ListPage('丙', _secondBackground),
                prebuild: (_) => ready.future,
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('二'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('一'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(sliding(tester), isTrue);
      ready.complete();
      await pass(
        tester,
        const Duration(seconds: 3),
        until: () {
          final done = !sliding(tester);
          if (!done) expect(built('丙0'), isFalse);
          return done;
        },
      );
      await pass(tester, const Duration(milliseconds: 800));
      expect(built('丙0'), isTrue);
      expect(find.text('甲0'), findsOneWidget);
      expect(selectedTab(tester), 0);
    });

    testWidgets('an animation that never ends on the shown tab does not hold '
        'it back', (tester) async {
      final ready = Completer<void>();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: MainPage(
            destinations: [
              const MainDestination(
                icon: Icons.book_outlined,
                label: '一',
                page: Center(child: CircularProgressIndicator()),
              ),
              MainDestination(
                icon: Icons.explore_outlined,
                label: '二',
                page: const _ListPage('乙', _secondBackground),
                prebuild: (_) => ready.future,
              ),
            ],
          ),
        ),
      );
      unawaited(
        navigatorOf(tester).push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('蓋著')),
          ),
        ),
      );
      await pass(tester, const Duration(seconds: 1));
      ready.complete();
      await pass(tester, const Duration(seconds: 1));
      expect(built('乙0'), isFalse);
      navigatorOf(tester).pop();
      await pass(tester, const Duration(seconds: 3));
      expect(built('乙0'), isTrue);
    });

    testWidgets('waits through the background and lets go when removed', (
      tester,
    ) async {
      final ready = Completer<void>();
      await tester.pumpWidget(prebuilt((_) => ready.future));
      await cover(tester);
      ready.complete();
      await pass(tester, const Duration(milliseconds: 50));
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
        await pass(tester, const Duration(milliseconds: 50));
      }
      expect(built('乙0'), isFalse);
      navigatorOf(tester).pop();
      // 返回的轉場播到一半，整個 App 拆掉：之後才到的通知不能再動它。
      await pass(tester, const Duration(milliseconds: 100));
      expect(built('乙0'), isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
      await pass(tester, const Duration(seconds: 1));
      expect(tester.takeException(), isNull);
    });
  });
}

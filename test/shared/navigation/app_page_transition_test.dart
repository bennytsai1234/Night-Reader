import 'dart:math' as math;
import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/shared/navigation/app_page_transition.dart';
import 'package:night_reader/shared/navigation/transition_origin.dart';
import 'package:night_reader/shared/navigation/book_open_route.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';

/// 換頁轉場：返回不是開啟倒著播；往右拖返回照選的那一種跟著拖曳走、放開
/// 照 Telegram 的門檻與時長；Android 系統的預測返回跟手；「展開」從按下的
/// 卡片長出來。
void main() {
  late BuildContext home;

  /// 可以按、會開新頁的卡片範圍。
  const card = Rect.fromLTWH(600, 400, 120, 160);

  Future<void> pumpApp(WidgetTester tester, AppPageTransition transition) =>
      tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(
            AppStyle.paper,
            Brightness.light,
            pageTransition: transition,
          ),
          builder: (context, child) => TransitionOriginRecorder(child: child!),
          home: Builder(
            builder: (context) {
              home = context;
              return Scaffold(
                body: Stack(
                  children: [
                    const Center(child: Text('主頁')),
                    Positioned.fromRect(
                      rect: card,
                      child: const TransitionSource(
                        radius: 8,
                        child: ColoredBox(color: Colors.brown),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      );

  Future<void> push(WidgetTester tester) async {
    Navigator.push(
      home,
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Center(child: Text('新頁'))),
      ),
    );
    await tester.pumpAndSettle();
  }

  // 開 App 時 runApp 在第一幀之前就同步建好第一頁（第一次 attachRootWidget
  // 當場建），這時沒有幀的時間戳。pumpWidget 都在幀裡建，碰不到這個時刻：
  // 這裡掛上後在幀外直接建。
  for (final transition in AppPageTransition.values) {
    testWidgets('${transition.name}: the first page builds before the first '
        'frame', (tester) async {
      final binding = tester.binding;
      binding.attachRootWidget(
        binding.wrapWithDefaultView(
          MaterialApp(
            theme: buildAppTheme(
              AppStyle.paper,
              Brightness.light,
              pageTransition: transition,
            ),
            home: const Scaffold(body: Center(child: Text('主頁'))),
          ),
        ),
      );
      expect(binding.schedulerPhase, SchedulerPhase.idle);
      binding.buildOwner!.buildScope(binding.rootElement!);
      expect(tester.takeException(), isNull);
      await tester.pump();
      expect(find.text('主頁'), findsOneWidget);
    });
  }

  // 換頁途中也可能在幀外建（同上）：推入後下一幀之前新頁在 offstage、這一
  // 趟停在起點，之後是記下第一幀、追上路由的那幾段。
  for (final transition in AppPageTransition.values) {
    testWidgets('${transition.name}: rebuilding outside a frame while a page '
        'opens', (tester) async {
      await pumpApp(tester, transition);
      void rebuildOutsideFrame() {
        void mark(Element element) {
          element.markNeedsBuild();
          element.visitChildren(mark);
        }

        final binding = tester.binding;
        expect(binding.schedulerPhase, SchedulerPhase.idle);
        binding.rootElement!.visitChildren(mark);
        binding.buildOwner!.buildScope(binding.rootElement!);
      }

      unawaited(
        Navigator.push(
          home,
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Center(child: Text('新頁'))),
          ),
        ),
      );
      rebuildOutsideFrame();
      expect(tester.takeException(), isNull);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 16));
      rebuildOutsideFrame();
      expect(tester.takeException(), isNull);
      await tester.pumpAndSettle();
      expect(find.text('新頁'), findsOneWidget);
    });
  }

  testWidgets('sliding pages move by whole physical pixels and the screen '
      'reader boxes follow', (tester) async {
    // 不整除的像素密度：一個實體像素不是整數個邏輯像素。
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    final semantics = tester.ensureSemantics();
    await pumpApp(tester, AppPageTransition.slide);
    unawaited(
      Navigator.push(
        home,
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Center(child: Text('新頁'))),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    Rect globalSemanticsRect(Finder finder) {
      final node = tester.getSemantics(finder);
      var rect = node.rect;
      for (SemanticsNode? n = node; n != null; n = n.parent) {
        if (n.transform case final transform?) {
          rect = MatrixUtils.transformRect(transform, rect);
        }
      }
      // 最外層把邏輯像素放大成實體像素。
      return Rect.fromLTRB(
        rect.left / 2.625,
        rect.top / 2.625,
        rect.right / 2.625,
        rect.bottom / 2.625,
      );
    }

    bool onPixel(double logical) {
      final physical = logical * 2.625;
      return (physical - physical.roundToDouble()).abs() < 0.01;
    }

    final moving = <double>[];
    for (var frame = 0; frame < 4; frame++) {
      await tester.pump(const Duration(milliseconds: 40));
      final page = tester.getRect(find.text('新頁'));
      moving.add(page.left);
      // 讀屏的框和畫面上的字在同一個位置。
      final box = globalSemanticsRect(find.text('新頁'));
      expect(box.left, moreOrLessEquals(page.left, epsilon: 0.01));
      expect(box.top, moreOrLessEquals(page.top, epsilon: 0.01));
    }
    await tester.pumpAndSettle();
    final rest = tester.getTopLeft(find.text('新頁')).dx;
    for (final left in moving) {
      expect(left, isNot(rest));
      expect(onPixel(left - rest), isTrue, reason: '新頁位移 ${left - rest}');
    }
    semantics.dispose();
  });

  /// 寫著 [text] 的那一頁此刻的樣子：外層透明度（百分比）、裁切範圍與文字
  /// 位置，攤成一串長度固定的數字。
  List<double> poseOf(WidgetTester tester, String text) {
    final page = find.text(text);
    final opacity = tester
        .widgetList<Opacity>(
          find.ancestor(of: page, matching: find.bySubtype<Opacity>()),
        )
        .fold(1.0, (product, w) => product * w.opacity);
    final clip =
        tester
            .widgetList<ClipRRect>(
              find.ancestor(of: page, matching: find.byType(ClipRRect)),
            )
            .map((w) => w.clipper?.getClip(const Size(800, 600)).outerRect)
            .nonNulls
            .firstOrNull ??
        const Rect.fromLTWH(0, 0, 800, 600);
    final rect = tester.getRect(page);
    return [
      100 * opacity,
      clip.left,
      clip.top,
      clip.width,
      rect.left,
      rect.top,
      rect.width,
    ];
  }

  /// 新頁此刻的樣子，同 [poseOf]。
  List<double> pose(WidgetTester tester) => poseOf(tester, '新頁');

  /// 換頁的第一、二幀停在起點（第一幀花掉的時間不算進動畫），之後才照時間
  /// 走；量某個時間點的樣子前先推過這兩幀，第二幀只隔 1ms。
  Future<void> startTrip(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));
  }

  double distance(List<double> a, List<double> b) =>
      [for (var i = 0; i < a.length; i++) (a[i] - b[i]).abs()]
          .fold(0.0, (sum, d) => sum + d);

  bool samePose(List<double> a, List<double> b) =>
      a.length == b.length &&
      [for (var i = 0; i < a.length; i++) (a[i] - b[i]).abs() < 0.5]
          .every((same) => same);

  for (final transition in AppPageTransition.values) {
    testWidgets('${transition.name}: closing is not opening played backwards', (
      tester,
    ) async {
      await pumpApp(tester, transition);
      await tester.tapAt(card.center);
      Navigator.push(
        home,
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Center(child: Text('新頁'))),
        ),
      );
      await startTrip(tester);
      final total = transition.duration;
      await tester.pump(total * 0.3);
      final opening = pose(tester);

      await tester.pumpAndSettle();
      // 開完不留轉場的痕跡。
      expect(tester.getCenter(find.text('新頁')), const Offset(400, 300));
      final settled = pose(tester);

      Navigator.pop(tester.element(find.text('新頁')));
      await startTrip(tester);
      await tester.pump(total * 0.7);
      final closing = pose(tester);

      // 倒著播的話，返回走到 70% 的樣子會跟開啟走到 30% 一模一樣。
      expect(samePose(opening, closing), isFalse);
      expect(samePose(closing, settled), isFalse);

      await tester.pumpAndSettle();
      expect(find.text('新頁'), findsNothing);
      expect(find.text('主頁'), findsOneWidget);
    });

    testWidgets('${transition.name}: closing moves most at the start', (
      tester,
    ) async {
      await pumpApp(tester, transition);
      await tester.tapAt(card.center);
      await push(tester);

      Navigator.pop(tester.element(find.text('新頁')));
      await startTrip(tester);
      final start = pose(tester);
      // 先快後慢：第一段時間變得比下一段多。
      final step = transition.duration * 0.1;
      await tester.pump(step);
      final first = pose(tester);
      await tester.pump(step);
      final second = pose(tester);

      expect(distance(start, first), greaterThan(distance(first, second)));
      await tester.pumpAndSettle();
    });
  }

  for (final transition in AppPageTransition.values) {
    testWidgets('${transition.name}: neither page is rebuilt while moving', (
      tester,
    ) async {
      var homeBuilds = 0;
      var pageBuilds = 0;
      // 兩頁都依賴主題，和真的頁面一樣：被搬到別的位置時會跟著重建。
      Widget counted(String text, void Function() count) => Builder(
        builder: (context) {
          count();
          return ColoredBox(
            color: Theme.of(context).scaffoldBackgroundColor,
            child: Center(child: Text(text)),
          );
        },
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(
            AppStyle.paper,
            Brightness.light,
            pageTransition: transition,
          ),
          home: Builder(
            builder: (context) {
              home = context;
              return counted('主頁', () => homeBuilds++);
            },
          ),
        ),
      );
      final homeBefore = homeBuilds;

      Navigator.push(
        home,
        MaterialPageRoute<void>(
          builder: (_) => counted('新頁', () => pageBuilds++),
        ),
      );
      await tester.pumpAndSettle();
      // 新頁只在推入時建一次；換頁的第一幀、途中與最後一幀都不重建。
      expect(pageBuilds, 1);

      Navigator.pop(tester.element(find.text('新頁')));
      await tester.pumpAndSettle();
      expect(pageBuilds, 1);
      expect(homeBuilds, homeBefore);
    });
  }

  for (final transition in AppPageTransition.values) {
    testWidgets('${transition.name}: going back mid-opening turns around '
        'without a jump', (tester) async {
      await pumpApp(tester, transition);
      await tester.tapAt(card.center);
      Navigator.push(
        home,
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Center(child: Text('新頁'))),
        ),
      );
      await startTrip(tester);
      // 每 8ms 一格記下新頁的樣子；開到 40% 時返回。
      const frame = Duration(milliseconds: 8);
      final opening = <List<double>>[pose(tester)];
      while (frame * opening.length < transition.duration * 0.4) {
        await tester.pump(frame);
        opening.add(pose(tester));
      }
      Navigator.pop(tester.element(find.text('新頁')));
      final closing = <List<double>>[];
      for (var i = 0; i < 4; i++) {
        await tester.pump(frame);
        closing.add(pose(tester));
      }
      // 轉向的那幾格每一步都不比開啟途中最大的一步大：不跳回起點或終點。
      var widest = 0.0;
      for (var i = 1; i < opening.length; i++) {
        final step = distance(opening[i - 1], opening[i]);
        if (step > widest) widest = step;
      }
      var previous = opening.last;
      for (final now in closing) {
        expect(distance(previous, now), lessThanOrEqualTo(widest + 1));
        previous = now;
      }
      await tester.pumpAndSettle();
      expect(find.text('新頁'), findsNothing);
      expect(find.text('主頁'), findsOneWidget);
    });
  }

  testWidgets('a slow first frame does not make the page jump', (tester) async {
    await pumpApp(tester, AppPageTransition.slide);
    Navigator.push(
      home,
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Center(child: Text('新頁'))),
      ),
    );
    await tester.pump();
    // 第一幀很重（新頁第一次建立）：下一幀晚了 100ms 才到。
    await tester.pump(const Duration(milliseconds: 100));
    double left() => tester.getRect(find.byType(Scaffold).last).left;
    // 還停在起點，那 100ms 不算進動畫；原本直接跳到 100ms 的位置（過半）。
    expect(left(), closeTo(800, 1));
    await tester.pump(const Duration(milliseconds: 16));
    final step = 800 - left();
    expect(step, greaterThan(0));
    expect(step, lessThan(200));
    // 和路由同時到位。
    await tester.pump(const Duration(milliseconds: 400));
    expect(left(), closeTo(0, 0.5));
    expect(ModalRoute.of(tester.element(find.text('新頁')))!.isCurrent, isTrue);
    await tester.pumpAndSettle();
    expect(left(), 0);

    // 返回也一樣：第一幀晚到的時間不算。
    Navigator.pop(tester.element(find.text('新頁')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(left(), closeTo(0, 1));
    await tester.pumpAndSettle();
    expect(find.text('新頁'), findsNothing);
  });

  for (final postFrame in [false, true]) {
    testWidgets('a slow first frame does not make the page jump when the page '
        'is pushed ${postFrame ? 'after a frame' : 'from an animation'}', (
      tester,
    ) async {
      await pumpApp(tester, AppPageTransition.slide);
      void open() => Navigator.push(
        home,
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Center(child: Text('新頁'))),
        ),
      );
      // 在一幀的動畫階段裡推入（例如等別的動畫播完才開頁），或在一幀畫完
      // 之後才推入。
      if (postFrame) {
        SchedulerBinding.instance.addPostFrameCallback((_) => open());
        await tester.pump();
      } else {
        SchedulerBinding.instance.scheduleFrameCallback((_) => open());
      }
      double left() => tester.getRect(find.byType(Scaffold).last).left;
      final xs = <double>[];
      await tester.pump();
      // 第一幀很重（新頁第一次建立）：下一幀晚了 100ms 才到；之後每 16ms 一幀。
      await tester.pump(const Duration(milliseconds: 100));
      if (find.text('新頁').evaluate().isNotEmpty) xs.add(left());
      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        xs.add(left());
      }
      // 那 100ms 不算進動畫：頭幾幀從起點一小步一小步走。
      expect(xs.first, greaterThan(800 - 200));
      await tester.pumpAndSettle();
      expect(left(), 0);
    });
  }

  testWidgets('slide closes fast first, then eases into place', (tester) async {
    await pumpApp(tester, AppPageTransition.slide);
    await push(tester);

    Navigator.pop(tester.element(find.text('新頁')));
    await startTrip(tester);
    await tester.pump(AppPageTransition.slide.duration * 0.2);
    // 時間才走 20%，頁面已經移出一半以上；倒著播的話還不到一成。
    expect(tester.getCenter(find.text('新頁')).dx, greaterThan(400 + 400 * 0.5));
  });

  testWidgets('routes take the duration of the chosen transition', (
    tester,
  ) async {
    await pumpApp(tester, AppPageTransition.glide);
    Navigator.push(
      home,
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Center(child: Text('新頁'))),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));
    final route = ModalRoute.of(tester.element(find.text('新頁')))!;
    expect(route.transitionDuration, AppPageTransition.glide.duration);
    expect(route.reverseTransitionDuration, AppPageTransition.glide.duration);
  });

  testWidgets('expand grows out of the card that was pressed', (tester) async {
    await pumpApp(tester, AppPageTransition.expand);
    await tester.tapAt(card.center);
    Navigator.push(
      home,
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Center(child: Text('新頁'))),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));

    // 彈簧起步很快，第一毫秒已經往整頁撐開約 1%。
    final clip = tester
        .widget<ClipRRect>(
          find.ancestor(of: find.text('新頁'), matching: find.byType(ClipRRect)),
        )
        .clipper!
        .getClip(const Size(800, 600));
    expect(clip.outerRect.left, closeTo(card.left, 12));
    expect(clip.outerRect.top, closeTo(card.top, 12));
    expect(clip.outerRect.width, closeTo(card.width, 24));
    expect(clip.tlRadius.x, lessThan(12));
  });

  testWidgets('a card can grow out of just part of itself', (tester) async {
    const tile = Rect.fromLTWH(100, 100, 120, 240);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(
          AppStyle.paper,
          Brightness.light,
          pageTransition: AppPageTransition.expand,
        ),
        builder: (context, child) => TransitionOriginRecorder(child: child!),
        home: Builder(
          builder: (context) {
            home = context;
            return Stack(
              children: [
                Positioned.fromRect(
                  rect: tile,
                  child: TransitionSource(
                    // 像書架網格：上半是封面，下半是書名。
                    area: (card) => Rect.fromLTWH(
                      card.left,
                      card.top,
                      card.width,
                      card.height / 2,
                    ),
                    child: const ColoredBox(color: Colors.brown),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
    await tester.tapAt(const Offset(160, 300)); // 點在下半的書名。
    Navigator.push(
      home,
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Center(child: Text('新頁'))),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));

    final clip = tester
        .widget<ClipRRect>(
          find.ancestor(of: find.text('新頁'), matching: find.byType(ClipRRect)),
        )
        .clipper!
        .getClip(const Size(800, 600));
    expect(clip.outerRect.top, closeTo(tile.top, 12));
    expect(clip.outerRect.width, closeTo(tile.width, 24));
  });

  group('swiping back from the left edge', () {
    /// 從左緣慢慢往右拖 [distance]，每 100ms 移一小段（約 200px/s）。
    Future<void> slowDrag(WidgetTester tester, double distance) async {
      final gesture = await tester.startGesture(const Offset(5, 300));
      var moved = 0.0;
      while (moved < distance) {
        final step = (distance - moved).clamp(0.0, 20.0);
        await gesture.moveBy(Offset(step, 0));
        await tester.pump(const Duration(milliseconds: 100));
        moved += step;
      }
      await gesture.up();
    }

    /// 從左緣往右拖 220（頁寬 800 的 27.5%），手指不放。
    Future<TestGesture> holdDrag(WidgetTester tester) async {
      final gesture = await tester.startGesture(const Offset(5, 300));
      await gesture.moveBy(const Offset(20, 0));
      await tester.pump();
      await gesture.moveBy(const Offset(200, 0));
      await tester.pump();
      return gesture;
    }

    testWidgets('slide follows the finger', (tester) async {
      await pumpApp(tester, AppPageTransition.slide);
      await push(tester);
      final gesture = await holdDrag(tester);
      expect(tester.getCenter(find.text('新頁')).dx, closeTo(620, 1));
      expect(find.text('主頁'), findsOneWidget);
      await gesture.up();
      await tester.pumpAndSettle();
    });

    testWidgets('paper sinks and fades as far as the drag goes', (
      tester,
    ) async {
      await pumpApp(tester, AppPageTransition.paper);
      await push(tester);
      final gesture = await holdDrag(tester);
      // 照上浮的返回：不橫移，往下沉 4% × 27.5%，透明度剩 72.5%。
      final [opacity, ..., left, top, _] = pose(tester);
      expect(opacity, closeTo(72.5, 0.5));
      final settledTop = 300 - tester.getSize(find.text('新頁')).height / 2;
      expect(top - settledTop, closeTo(600 * 0.04 * 0.275, 0.5));
      expect(
        left + tester.getSize(find.text('新頁')).width / 2,
        closeTo(400, 0.5),
      );
      await gesture.up();
      await tester.pumpAndSettle();
    });

    for (final transition in AppPageTransition.values.where(
      (t) => t != AppPageTransition.slide,
    )) {
      testWidgets('${transition.name}: dragging back looks like its return', (
        tester,
      ) async {
        await pumpApp(tester, transition);
        await tester.tapAt(card.center);
        await push(tester);
        final settled = pose(tester);
        final gesture = await holdDrag(tester);
        final dragged = pose(tester);
        // 不是平移（中心跟著手指到 620），但頁面確實跟著拖曳變了。
        expect(tester.getCenter(find.text('新頁')).dx, lessThan(600));
        expect(samePose(dragged, settled), isFalse);
        expect(find.text('主頁'), findsOneWidget);

        // 放回原處就回到整頁。
        await gesture.moveBy(const Offset(-220, 0));
        await tester.pump();
        expect(samePose(pose(tester), settled), isTrue);
        await gesture.up();
        await tester.pumpAndSettle();
      });
    }

    for (final transition in AppPageTransition.values) {
      testWidgets('${transition.name}: let go short of a fifth the page comes '
          'back whole, past it the page goes back', (tester) async {
        await pumpApp(tester, transition);
        final homeAtRest = poseOf(tester, '主頁');
        await tester.tapAt(card.center);
        await push(tester);
        final settled = pose(tester);
        final route = ModalRoute.of(tester.element(find.text('新頁')))!;

        await slowDrag(tester, 800 * 0.15);
        await tester.pumpAndSettle();
        expect(samePose(pose(tester), settled), isTrue);
        expect(route.animation!.value, 1);
        expect(Navigator.of(home).userGestureInProgress, isFalse);

        await slowDrag(tester, 800 * 0.25);
        await tester.pumpAndSettle();
        expect(find.text('新頁'), findsNothing);
        expect(samePose(poseOf(tester, '主頁'), homeAtRest), isTrue);
        expect(Navigator.of(home).userGestureInProgress, isFalse);
      });
    }

    for (final goesBack in [false, true]) {
      testWidgets('touching the edge again while it '
          '${goesBack ? 'goes back' : 'springs back'} does not take it over', (
        tester,
      ) async {
        await pumpApp(tester, AppPageTransition.slide);
        await push(tester);
        await slowDrag(tester, 800 * (goesBack ? 0.25 : 0.15));
        await tester.pump(const Duration(milliseconds: 16));
        // 收尾途中又從左緣往右拖一大段。
        final again = await tester.startGesture(const Offset(5, 300));
        for (var i = 0; i < 10; i++) {
          await again.moveBy(const Offset(30, 0));
          await tester.pump(const Duration(milliseconds: 16));
        }
        await again.up();
        await tester.pumpAndSettle();
        if (goesBack) {
          expect(find.text('新頁'), findsNothing);
        } else {
          expect(tester.getCenter(find.text('新頁')), const Offset(400, 300));
        }
        expect(Navigator.of(home).userGestureInProgress, isFalse);
        expect(tester.takeException(), isNull);
      });
    }

    /// 回到這一頁時是整頁、手勢已經結束，也還能再拖曳返回。
    Future<void> expectWholeAndSwipeable(
      WidgetTester tester,
      ModalRoute<Object?> route,
    ) async {
      expect(tester.getCenter(find.text('新頁')), const Offset(400, 300));
      expect(route.animation!.value, 1);
      expect(route.popGestureEnabled, isTrue);
      expect(Navigator.of(home).userGestureInProgress, isFalse);
      await slowDrag(tester, 800 * 0.25);
      await tester.pumpAndSettle();
      expect(find.text('新頁'), findsNothing);
    }

    Future<void> pushThird(BuildContext page) => Navigator.push(
      page,
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Center(child: Text('第三頁'))),
      ),
    );

    for (final transition in AppPageTransition.values) {
      // 推入新頁時 Navigator 取消正在按的手指，拖曳跟著取消。
      testWidgets('${transition.name}: a page pushed mid-drag cancels the drag '
          'and leaves the page whole', (tester) async {
        await pumpApp(tester, transition);
        await push(tester);
        final page = tester.element(find.text('新頁'));
        final route = ModalRoute.of(page)!;
        final gesture = await holdDrag(tester);
        unawaited(pushThird(page));
        await tester.pump();
        await gesture.up();
        await tester.pumpAndSettle();
        Navigator.pop(tester.element(find.text('第三頁')));
        await tester.pumpAndSettle();
        await expectWholeAndSwipeable(tester, route);
      });
    }

    for (final (transition, goesBack) in [
      for (final transition in AppPageTransition.values)
        for (final goesBack in [false, true]) (transition, goesBack),
    ]) {
      testWidgets('${transition.name}: let go, then a page pushed while it '
          '${goesBack ? 'goes back' : 'springs back'} leaves the page whole', (
        tester,
      ) async {
        await pumpApp(tester, transition);
        await push(tester);
        final page = tester.element(find.text('新頁'));
        final route = ModalRoute.of(page)!;
        final gesture = await holdDrag(tester);
        // 往回拖到不滿五分之一再放，或直接放開（已經拖過四分之一）。
        if (!goesBack) await gesture.moveBy(const Offset(-150, 0));
        await gesture.up();
        await tester.pump(const Duration(milliseconds: 16));
        unawaited(pushThird(page));
        await tester.pumpAndSettle();
        // 被蓋住時不返回。
        expect(find.text('新頁', skipOffstage: false), findsOneWidget);
        Navigator.pop(tester.element(find.text('第三頁')));
        await tester.pumpAndSettle();
        await expectWholeAndSwipeable(tester, route);
      });
    }

    for (final transition in AppPageTransition.values) {
      testWidgets('${transition.name}: a page pushed mid-drag makes no page '
          'jump until this page is whole again', (tester) async {
        await pumpApp(tester, transition);
        await tester.tapAt(card.center);
        await push(tester);
        final page = tester.element(find.text('新頁'));
        final gesture = await holdDrag(tester);
        const frame = Duration(milliseconds: 8);
        // 每一格記下看得到的每一頁的樣子。
        final frames = <Map<String, List<double>>>[];
        void record() => frames.add({
          for (final text in ['主頁', '新頁', '第三頁'])
            if (find.text(text).evaluate().isNotEmpty)
              text: poseOf(tester, text),
        });
        Future<void> pumpFrames(int count) async {
          for (var i = 0; i < count; i++) {
            await tester.pump(frame);
            record();
          }
        }

        Navigator.push(
          page,
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Center(child: Text('第三頁'))),
          ),
        );
        await pumpFrames(6);
        // 第三頁還在推入時放開：被蓋住，停在半途。
        await gesture.up();
        await pumpFrames(80);
        Navigator.pop(tester.element(find.text('第三頁')));
        await pumpFrames(140);
        expect(tester.getCenter(find.text('新頁')), const Offset(400, 300));

        // 每一頁相鄰兩格的差都在正常換頁一格走得到的範圍內：停著與被帶著
        // 動的兩頁一格最多約 45，第三頁自己推入、返回時最多約 150（展開縮回
        // 卡片的開頭）；改前新頁一跳 80–1500、第三頁放開時一跳約 470。
        const limits = {'主頁': 60.0, '新頁': 60.0, '第三頁': 200.0};
        for (var i = 1; i < frames.length; i++) {
          for (final MapEntry(key: text, value: now) in frames[i].entries) {
            final before = frames[i - 1][text];
            if (before == null) continue;
            expect(
              distance(before, now),
              lessThan(limits[text]!),
              reason: '$text 第 $i 格',
            );
          }
        }
      });
    }

    testWidgets('a dialog opened mid-drag: once it closes the page comes '
        'back whole', (tester) async {
      await pumpApp(tester, AppPageTransition.slide);
      await push(tester);
      final page = tester.element(find.text('新頁'));
      final route = ModalRoute.of(page)!;
      final gesture = await holdDrag(tester);
      unawaited(
        showDialog<void>(
          context: page,
          builder: (_) => const AlertDialog(content: Text('對話框')),
        ),
      );
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      // 對話框開著時，這一頁停在放開時的地方。
      expect(tester.getCenter(find.text('新頁')).dx, closeTo(620, 1));

      Navigator.pop(tester.element(find.text('對話框')));
      await tester.pumpAndSettle();
      expect(tester.getCenter(find.text('新頁')), const Offset(400, 300));
      expect(route.animation!.value, 1);
      expect(Navigator.of(home).userGestureInProgress, isFalse);
      await slowDrag(tester, 800 * 0.25);
      await tester.pumpAndSettle();
      expect(find.text('新頁'), findsNothing);
    });

    testWidgets('removing the page while it comes back whole ends the '
        'gesture', (tester) async {
      await pumpApp(tester, AppPageTransition.slide);
      await push(tester);
      final page = tester.element(find.text('新頁'));
      final route = ModalRoute.of(page)!;
      final gesture = await holdDrag(tester);
      unawaited(
        showDialog<void>(
          context: page,
          builder: (_) => const AlertDialog(content: Text('對話框')),
        ),
      );
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      Navigator.pop(tester.element(find.text('對話框')));
      // 對話框關掉後這一頁開始回到整頁，途中被程式移除。
      await tester.pump();
      expect(Navigator.of(home).userGestureInProgress, isTrue);
      Navigator.of(home).removeRoute(route);
      await tester.pumpAndSettle();
      expect(find.text('新頁'), findsNothing);
      expect(Navigator.of(home).userGestureInProgress, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('closing the page in code mid-drag ends the gesture', (
      tester,
    ) async {
      await pumpApp(tester, AppPageTransition.slide);
      await push(tester);
      final gesture = await holdDrag(tester);
      Navigator.pop(tester.element(find.text('新頁')));
      await tester.pumpAndSettle();
      await gesture.up();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('新頁'), findsNothing);
      expect(Navigator.of(home).userGestureInProgress, isFalse);
    });

    testWidgets('past a fifth of the width it goes back within 0.2s', (
      tester,
    ) async {
      await pumpApp(tester, AppPageTransition.slide);
      await push(tester);
      await slowDrag(tester, 800 * 0.25);
      await tester.pump(); // 收尾的動畫從這一格開始計時。
      // 0.2 秒後的下一格送完，路由再下一格移除。
      await tester.pump(const Duration(milliseconds: 200 + 16));
      await tester.pump();
      expect(find.text('新頁'), findsNothing);
      expect(find.text('主頁'), findsOneWidget);
    });

    // 頁面上的橫向捲動用裝置的觸控門檻（Android 約 8，測試環境預設 18）；
    // 左緣的拖曳也要用同一個，不然慢慢拖時總是被底下的內容先接走。
    testWidgets('from the edge it wins over content that scrolls sideways', (
      tester,
    ) async {
      tester.view.gestureSettings = ui.GestureSettings(
        physicalTouchSlop: 8 * tester.view.devicePixelRatio,
      );
      addTearDown(tester.view.reset);
      await pumpApp(tester, AppPageTransition.slide);
      Navigator.push(
        home,
        MaterialPageRoute<void>(
          builder: (_) => Scaffold(
            body: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                const SizedBox(width: 400, child: Center(child: Text('新頁'))),
                for (var i = 0; i < 5; i++) const SizedBox(width: 400),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final gesture = await tester.startGesture(const Offset(5, 300));
      for (var i = 0; i < 40; i++) {
        await gesture.moveBy(const Offset(3, 0));
        await tester.pump(const Duration(milliseconds: 16));
      }
      // 頁面跟著手指往右，而不是清單被拖住。
      expect(tester.getCenter(find.text('新頁')).dx, greaterThan(250));
      await gesture.up();
      await tester.pumpAndSettle();
    });

    testWidgets('short of a fifth it springs back', (tester) async {
      await pumpApp(tester, AppPageTransition.slide);
      await push(tester);
      await slowDrag(tester, 800 * 0.15);
      await tester.pumpAndSettle();
      expect(tester.getCenter(find.text('新頁')), const Offset(400, 300));
    });

    testWidgets('a quick flick goes back even when short', (tester) async {
      await pumpApp(tester, AppPageTransition.slide);
      await push(tester);
      await tester.flingFrom(const Offset(5, 300), const Offset(80, 0), 1500);
      await tester.pumpAndSettle();
      expect(find.text('新頁'), findsNothing);
    });

    /// 從左緣以 [speed] px/s 等速拖 [frames] 格（120Hz），最後一次移動與放開
    /// 在同一格之前；回傳放開前最後一格與之後每一格新頁移動了多少（往右為
    /// 正），直到新頁離開或停住。
    Future<(double, List<double>)> dragAndRelease(
      WidgetTester tester, {
      required double speed,
      required int frames,
    }) async {
      const frame = Duration(microseconds: 8333);
      final step = speed * frame.inMicroseconds / 1e6;
      double x() => find.text('新頁').evaluate().isEmpty
          ? double.nan
          : tester.getCenter(find.text('新頁')).dx;
      final gesture = await tester.createGesture();
      var t = Duration.zero;
      await gesture.down(const Offset(5, 300), timeStamp: t);
      await tester.pump(frame);
      var before = x(), lastDrag = 0.0;
      for (var i = 1; i <= frames; i++) {
        t += frame;
        await gesture.moveBy(Offset(step, 0), timeStamp: t);
        if (i == frames) await gesture.up(timeStamp: t);
        await tester.pump(frame);
        lastDrag = x() - before;
        before = x();
      }
      final moves = <double>[];
      for (var i = 0; i < 60; i++) {
        await tester.pump(frame);
        final now = x();
        if (now.isNaN) break;
        moves.add(now - before);
        before = now;
      }
      return (lastDrag, moves);
    }

    testWidgets('let go fast, it carries on at the finger\'s speed', (
      tester,
    ) async {
      await pumpApp(tester, AppPageTransition.slide);
      await push(tester);
      final (lastDrag, moves) = await dragAndRelease(
        tester,
        speed: 1800,
        frames: 10,
      );
      expect(lastDrag, closeTo(15, 0.5));
      // 放開後不先慢下來再加速：在最快那一格之前，每一格至少和手指一樣快。
      final peak = moves.indexOf(moves.reduce(math.max));
      for (final move in moves.take(peak + 1)) {
        expect(move, greaterThanOrEqualTo(lastDrag * 0.95));
      }
      expect(find.text('新頁'), findsNothing);
    });

    testWidgets('a very fast flick near the end never passes the edge', (
      tester,
    ) async {
      await pumpApp(tester, AppPageTransition.slide);
      await push(tester);
      final (_, moves) = await dragAndRelease(tester, speed: 6000, frames: 12);
      expect(moves, everyElement(greaterThanOrEqualTo(0)));
      expect(find.text('新頁'), findsNothing);
    });

    testWidgets('springing back while still moving right does not go right '
        'first', (tester) async {
      await pumpApp(tester, AppPageTransition.slide);
      await push(tester);
      // 600px/s 拖 12% 放開：不到門檻，彈回。
      final (lastDrag, moves) = await dragAndRelease(
        tester,
        speed: 600,
        frames: 20,
      );
      expect(lastDrag, greaterThan(0));
      expect(moves, everyElement(lessThanOrEqualTo(0)));
      expect(tester.getCenter(find.text('新頁')), const Offset(400, 300));
    });
  });

  group('Android predictive back', () {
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

    testWidgets('the page follows the system gesture and leaves on commit', (
      tester,
    ) async {
      await pumpApp(tester, AppPageTransition.forward);
      await push(tester);
      await send(tester, 'startBackGesture', event(0, 0));
      await send(tester, 'updateBackGestureProgress', event(200, 0.5));
      // 進度照觸控重新取樣晚 38ms 才畫到。
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      // 照推進的返回：往右移 25% × 一半，淡到一半。
      expect(tester.getCenter(find.text('新頁')).dx, closeTo(500, 1));
      expect(pose(tester).first, closeTo(50, 0.5));
      expect(find.text('主頁'), findsOneWidget);

      await send(tester, 'commitBackGesture');
      await tester.pump(); // 收尾的動畫從這一格開始計時。
      // 0.2 秒後的下一格送完，路由再下一格移除。
      await tester.pump(const Duration(milliseconds: 200 + 16));
      await tester.pump();
      expect(find.text('新頁'), findsNothing);
    });

    testWidgets('a slow gesture moves the page every frame', (tester) async {
      await pumpApp(tester, AppPageTransition.slide);
      await push(tester);
      await send(tester, 'startBackGesture', event(0, 0));
      // 手指慢：系統每 32ms 才送一次，一次 1%（8px）；畫面每 8ms 一格。
      final xs = <double>[];
      for (var i = 1; i <= 12; i++) {
        await send(
          tester,
          'updateBackGestureProgress',
          event(8.0 * i, 0.01 * i),
        );
        for (var frame = 0; frame < 4; frame++) {
          await tester.pump(const Duration(milliseconds: 8));
          xs.add(tester.getCenter(find.text('新頁')).dx);
        }
      }
      // 開頭留一段給取樣延遲，之後每一格都往右移、步幅一樣。位移對齊到
      // 實體像素，每一步差在一個實體像素以內，加起來不偏。
      final pixel = 1 / tester.view.devicePixelRatio;
      final steps = [for (var i = 8; i < xs.length; i++) xs[i] - xs[i - 1]];
      for (final step in steps) {
        expect(step, closeTo(8 / 4, pixel + 0.01));
      }
      expect(xs.last - xs[7], closeTo(steps.length * 8 / 4, pixel + 0.01));
      await send(tester, 'cancelBackGesture');
      await tester.pumpAndSettle();
    });

    testWidgets('a cancelled gesture puts the page back', (tester) async {
      await pumpApp(tester, AppPageTransition.forward);
      await push(tester);
      await send(tester, 'startBackGesture', event(0, 0));
      await send(tester, 'updateBackGestureProgress', event(100, 0.3));
      await tester.pump();
      await send(tester, 'cancelBackGesture');
      await tester.pumpAndSettle();
      expect(tester.getCenter(find.text('新頁')), const Offset(400, 300));
    });

    for (final ending in ['cancelBackGesture', 'commitBackGesture']) {
      testWidgets('a page pushed mid-gesture ($ending) leaves the page whole', (
        tester,
      ) async {
        await pumpApp(tester, AppPageTransition.slide);
        await push(tester);
        final page = tester.element(find.text('新頁'));
        final route = ModalRoute.of(page)!;
        await send(tester, 'startBackGesture', event(0, 0));
        await send(tester, 'updateBackGestureProgress', event(100, 0.4));
        await tester.pump();

        Navigator.push(
          page,
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Center(child: Text('第三頁'))),
          ),
        );
        await tester.pump();
        await send(tester, ending);
        await tester.pumpAndSettle();
        Navigator.pop(tester.element(find.text('第三頁')));
        await tester.pumpAndSettle();

        // 回到這一頁時是整頁，也還能再拖曳返回。
        expect(tester.getCenter(find.text('新頁')), const Offset(400, 300));
        expect(route.animation!.value, 1);
        expect(route.popGestureEnabled, isTrue);
      });
    }

    for (final (transition, ending) in [
      for (final transition in AppPageTransition.values)
        for (final ending in ['commitBackGesture', 'cancelBackGesture'])
          (transition, ending),
    ]) {
      testWidgets('${transition.name}: a page pushed mid-gesture ($ending) '
          'makes no page jump until this page is whole again', (tester) async {
        await pumpApp(tester, transition);
        await tester.tapAt(card.center);
        await push(tester);
        final page = tester.element(find.text('新頁'));
        await send(tester, 'startBackGesture', event(0, 0));
        await send(tester, 'updateBackGestureProgress', event(200, 0.3));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 40));
        const frame = Duration(milliseconds: 8);
        final frames = <Map<String, List<double>>>[];
        void record() => frames.add({
          for (final text in ['主頁', '新頁', '第三頁'])
            if (find.text(text).evaluate().isNotEmpty)
              text: poseOf(tester, text),
        });
        Future<void> pumpFrames(int count) async {
          for (var i = 0; i < count; i++) {
            await tester.pump(frame);
            record();
          }
        }

        record();
        // 系統手勢途中推入第三頁（系統手勢不會被取消），推入途中才放開。
        Navigator.push(
          page,
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Center(child: Text('第三頁'))),
          ),
        );
        await pumpFrames(6);
        await send(tester, ending);
        await pumpFrames(80);
        expect(Navigator.of(home).userGestureInProgress, isFalse);
        Navigator.pop(tester.element(find.text('第三頁')));
        await pumpFrames(140);
        expect(tester.getCenter(find.text('新頁')), const Offset(400, 300));
        expect(Navigator.of(home).userGestureInProgress, isFalse);

        // 同左緣那一項的門檻。
        const limits = {'主頁': 60.0, '新頁': 60.0, '第三頁': 200.0};
        for (var i = 1; i < frames.length; i++) {
          for (final MapEntry(key: text, value: now) in frames[i].entries) {
            final before = frames[i - 1][text];
            if (before == null) continue;
            expect(
              distance(before, now),
              lessThan(limits[text]!),
              reason: '$text 第 $i 格',
            );
          }
        }
      });
    }

    testWidgets('a page that covers it at once right after commit does not '
        'send it back later', (tester) async {
      await pumpApp(tester, AppPageTransition.slide);
      await push(tester);
      final page = tester.element(find.text('新頁'));
      final route = ModalRoute.of(page)!;
      await send(tester, 'startBackGesture', event(0, 0));
      await send(tester, 'updateBackGestureProgress', event(100, 0.3));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      await send(tester, 'commitBackGesture');
      // 收尾開始後的下一幀，收尾那一格跑完之後（例如別的動畫播完時）才推入
      // 一個不播動畫的整頁：這一幀畫完，這一頁就不在畫面上了。
      await tester.pump(const Duration(milliseconds: 8));
      SchedulerBinding.instance.scheduleFrameCallback((_) {
        Navigator.push(
          page,
          PageRouteBuilder<void>(
            transitionDuration: Duration.zero,
            reverseTransitionDuration: Duration.zero,
            pageBuilder: (_, _, _) =>
                const Scaffold(body: Center(child: Text('第三頁'))),
          ),
        );
      });
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      // 被蓋住時不返回：手勢結束，這一頁停在半途。
      expect(Navigator.of(home).userGestureInProgress, isFalse);
      Navigator.pop(tester.element(find.text('第三頁')));
      await tester.pumpAndSettle();
      expect(tester.getCenter(find.text('新頁')), const Offset(400, 300));
      expect(route.animation!.value, 1);
      expect(Navigator.of(home).userGestureInProgress, isFalse);
    });

    testWidgets('closing the page in code mid-gesture ends the gesture', (
      tester,
    ) async {
      await pumpApp(tester, AppPageTransition.slide);
      await push(tester);
      await send(tester, 'startBackGesture', event(0, 0));
      await send(tester, 'updateBackGestureProgress', event(100, 0.4));
      await tester.pump();

      Navigator.pop(tester.element(find.text('新頁')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('新頁'), findsNothing);
      expect(Navigator.of(home).userGestureInProgress, isFalse);
    });
  });

  test('the reader cannot be swiped back', () {
    final route = BookOpenRoute(
      book: Book(bookUrl: 'https://a.example/1', origin: 'local', name: '書'),
    );
    expect(route.popGestureEnabled, isFalse);
  });

  test('an unknown or missing stored value falls back to slide', () {
    expect(AppPageTransition.fromStorage(null), AppPageTransition.slide);
    expect(AppPageTransition.fromStorage('fade'), AppPageTransition.slide);
    expect(AppPageTransition.fromStorage('glide'), AppPageTransition.glide);
  });
}

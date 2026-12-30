import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/skeleton/cover_reveal.dart';
import 'package:night_reader/shared/widgets/skeleton/launch_entrance.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton_reveal.dart';

import 'paint_samples.dart';

void main() {
  testWidgets('給了範圍的形狀只畫在範圍裡，沒給的不多裁一層', (tester) async {
    Future<void> pump(Rect? clip) => tester.pumpWidget(
      MaterialApp(
        home: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 100,
            child: SkeletonShapes(
              height: 20,
              shapes: (size) => [
                SkeletonShape(
                  const Rect.fromLTRB(60, 0, 100, 20),
                  clip: clip,
                ).shift(const Offset(-10, 0)),
              ],
            ),
          ),
        ),
      ),
    );
    await pump(const Rect.fromLTRB(0, 0, 80, 20));
    expect(
      find.byType(SkeletonShapes),
      paints
        ..clipRect(rect: const Rect.fromLTRB(-10, 0, 70, 20))
        ..rrect(),
    );
    await pump(null);
    expect(find.byType(SkeletonShapes), isNot(paints..clipRect()));
  });

  testWidgets(
    'skeletons sharing a breath wait at the deepest, take it up at its phase, '
    'settle and stop with it',
    (tester) async {
      // 閱讀器的紙與頁首頁尾：後出現的骨架照已經在走的那口呼吸，不從頭開始。
      const breathKind = SkeletonBreath.gentleSweep;
      final breath = SharedSkeletonBreath(vsync: tester);
      addTearDown(breath.dispose);
      breath.acquire();
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.hasRunningAnimations, isFalse, reason: '開始前停在最深');
      expect(breath.depthAt(0.3, breathKind), 1);

      breath.begin();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      final depth = breath.depthAt(0.3, breathKind);
      expect(depth, lessThan(1), reason: '先用的那一邊已經在呼吸');

      const box = SizedBox(width: 100, height: 20, child: SkeletonBox());
      await tester.pumpWidget(
        MaterialApp(
          home: SharedSkeletonBreathScope(
            breath: breath,
            child: const Skeleton(child: box),
          ),
        ),
      );
      expect(breath.depthAt(0.3, breathKind), depth, reason: '後出現的骨架不讓呼吸重來');

      // 掀紙前收住：這一口呼完、每個位置停在最深，整個畫面一起停。
      var settled = false;
      unawaited(breath.settle().then((_) => settled = true));
      await tester.pump(const Duration(milliseconds: 16));
      expect(settled, isFalse, reason: '還在呼完這一口');
      // 從最深起步的第一口：右緣晚半輪才開始，收住最多一輪半。
      await tester.pump(AppMotion.skeletonBreathCycle * 1.5);
      expect(settled, isTrue);
      expect(tester.hasRunningAnimations, isFalse, reason: '收住後畫面靜止');
      expect(breath.isBreathing, isFalse);
      for (final u in [0.0, 0.3, 0.7, 1.0]) {
        expect(breath.depthAt(u, breathKind), 1, reason: '整片停在最深');
      }
      breath.begin();
      await tester.pump();
      expect(tester.hasRunningAnimations, isTrue, reason: '從最深接著呼吸');

      breath.release();
      await tester.pump();
      expect(tester.hasRunningAnimations, isTrue, reason: '頁首頁尾的骨架還在用');
      await tester.pumpWidget(const MaterialApp(home: box));
      expect(tester.hasRunningAnimations, isFalse, reason: '沒人用就停');
      expect(breath.depthAt(0, breathKind), 1, reason: '停回最深');
    },
  );

  testWidgets('an immediate shared breath goes while anyone uses it, carries '
      'over a handoff, and starts over once nobody does', (tester) async {
    const breathKind = SkeletonBreath.gentleSweep;
    final breath = SharedSkeletonBreath.immediate(vsync: tester);
    addTearDown(breath.dispose);
    Widget app(Key? key) => MaterialApp(
      home: SharedSkeletonBreathScope(
        breath: breath,
        child: key == null
            ? const SizedBox()
            : Skeleton(
                key: key,
                child: const SizedBox(
                  width: 100,
                  height: 20,
                  child: SkeletonBox(),
                ),
              ),
      ),
    );
    double depth(int ms) => Skeleton.breathAt(
      ms / AppMotion.skeletonBreathCycle.inMilliseconds,
      0.3,
      breathKind,
    );
    await tester.pumpWidget(app(null));
    expect(tester.hasRunningAnimations, isFalse, reason: '還沒人用');

    await tester.pumpWidget(app(const ValueKey('前')));
    expect(breath.depthAt(0.3, breathKind), closeTo(depth(0), 1e-3));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpWidget(app(const ValueKey('後')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      breath.depthAt(0.3, breathKind),
      closeTo(depth(700), 1e-3),
      reason: '換了一塊骨架，接著同一口氣',
    );

    await tester.pumpWidget(app(null));
    expect(tester.hasRunningAnimations, isFalse, reason: '沒人用就停');
    await tester.pumpWidget(app(const ValueKey('再')));
    await tester.pump(const Duration(milliseconds: 200));
    expect(
      breath.depthAt(0.3, breathKind),
      closeTo(depth(200), 1e-3),
      reason: '從頭起',
    );
  });

  testWidgets('a hidden skeleton does not keep a shared breath going', (
    tester,
  ) async {
    final breath = SharedSkeletonBreath(vsync: tester);
    addTearDown(breath.dispose);
    Widget app({required bool shown}) => MaterialApp(
      home: SharedSkeletonBreathScope(
        breath: breath,
        child: TickerMode(
          enabled: shown,
          child: const Skeleton(
            child: SizedBox(width: 100, height: 20, child: SkeletonBox()),
          ),
        ),
      ),
    );
    await tester.pumpWidget(app(shown: false));
    await tester.pump(const Duration(milliseconds: 100));
    expect(breath.isBreathing, isFalse, reason: '藏起來的骨架不讓呼吸走');

    await tester.pumpWidget(app(shown: true));
    breath.begin();
    await tester.pump(const Duration(milliseconds: 100));
    expect(breath.isBreathing, isTrue, reason: '出現了才呼吸');
  });

  group('a shared breath between waiting, breathing and settling', () {
    const breathKind = SkeletonBreath.gentleSweep;
    const frame = Duration(milliseconds: 16);
    const us = [0.0, 0.25, 0.5, 0.75, 1.0];
    // 一般節奏一格（16ms，一輪 1.6 秒）最多變約 0.016（曲線最陡處），留一倍。
    const maxStep = 0.03;

    List<double> depths(SharedSkeletonBreath breath) => [
      for (final u in us) breath.depthAt(u, breathKind),
    ];

    testWidgets('settling before it begins is done at once and stays at the '
        'deepest; beginning then starts from the deepest, left first', (
      tester,
    ) async {
      final breath = SharedSkeletonBreath(vsync: tester);
      addTearDown(breath.dispose);
      breath.acquire();
      var settled = false;
      unawaited(breath.settle().then((_) => settled = true));
      await tester.pump();
      expect(settled, isTrue, reason: '還沒開始呼吸，收住立刻完成');
      await tester.pump(const Duration(milliseconds: 400));
      expect(depths(breath), everyElement(1));
      expect(breath.isBreathing, isFalse);
      expect(tester.hasRunningAnimations, isFalse);

      breath.begin();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(breath.isBreathing, isTrue);
      expect(breath.depthAt(0, breathKind), lessThan(1), reason: '左邊先變淺');
      expect(breath.depthAt(1, breathKind), 1, reason: '右邊還沒輪到');
      breath.release();
    });

    testWidgets('beginning while it settles lets this breath finish at the '
        'deepest, then starts again from the deepest without a jump', (
      tester,
    ) async {
      final breath = SharedSkeletonBreath(vsync: tester);
      addTearDown(breath.dispose);
      breath.acquire();
      breath.begin();
      await tester.pump();
      for (var i = 0; i < 40; i++) {
        await tester.pump(frame);
      }
      var settled = false;
      unawaited(breath.settle().then((_) => settled = true));
      await tester.pump(frame);
      breath.begin();

      var previous = depths(breath);
      var allDeep = -1;
      var lightAgain = -1;
      for (var i = 0; i < 200 && lightAgain < 0; i++) {
        await tester.pump(frame);
        final now = depths(breath);
        for (var j = 0; j < us.length; j++) {
          expect(
            (now[j] - previous[j]).abs(),
            lessThanOrEqualTo(maxStep),
            reason: '第 $i 格 u=${us[j]}',
          );
        }
        if (allDeep < 0 && now.every((d) => d == 1)) allDeep = i;
        if (allDeep >= 0 && now.first < 1) lightAgain = i;
        previous = now;
      }
      expect(allDeep, greaterThanOrEqualTo(0), reason: '先把這一口呼完、整片停在最深');
      expect(lightAgain, greaterThan(allDeep), reason: '再從最深接著呼吸');
      expect(settled, isTrue);
      expect(breath.isBreathing, isTrue);
      expect(previous.last, 1, reason: '從最深起，右邊還沒輪到');
      breath.release();
    });

    testWidgets('settling again after a begin that waits for the settle '
        'keeps it at the deepest', (tester) async {
      final breath = SharedSkeletonBreath(vsync: tester);
      addTearDown(breath.dispose);
      breath.acquire();
      breath.begin();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 640));
      unawaited(breath.settle());
      await tester.pump(frame);
      breath.begin();
      await tester.pump(frame);
      var settled = false;
      unawaited(breath.settle().then((_) => settled = true));
      await tester.pump(AppMotion.skeletonBreathCycle * 2);
      expect(settled, isTrue);
      expect(depths(breath), everyElement(1), reason: '後來的收住蓋過等著的開始');
      expect(breath.isBreathing, isFalse);
      expect(tester.hasRunningAnimations, isFalse);
    });

    testWidgets('the last user letting go mid-settle ends the settle, and a '
        'new user waits at the deepest until it begins', (tester) async {
      final breath = SharedSkeletonBreath(vsync: tester);
      addTearDown(breath.dispose);
      breath.acquire();
      breath.begin();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 640));
      var settled = false;
      unawaited(breath.settle().then((_) => settled = true));
      await tester.pump(frame);
      expect(settled, isFalse);

      breath.release();
      await tester.pump();
      expect(settled, isTrue, reason: '沒人用就不等這一口呼完');
      expect(depths(breath), everyElement(1));
      expect(tester.hasRunningAnimations, isFalse);

      breath.acquire();
      await tester.pump(const Duration(milliseconds: 400));
      expect(depths(breath), everyElement(1), reason: '回到一開始：等開始');
      expect(breath.isBreathing, isFalse);
      breath.begin();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(breath.depthAt(0, breathKind), lessThan(1));
      expect(breath.depthAt(1, breathKind), 1);
      breath.release();
    });
  });

  testWidgets('底下沒有形狀的骨架不空跑，形狀出現才開始呼吸，拿掉又停', (tester) async {
    Future<void> pump(Widget child) =>
        tester.pumpWidget(MaterialApp(home: Skeleton(child: child)));
    await pump(const Text('內容都好了'));
    await tester.pumpAndSettle();
    expect(tester.hasRunningAnimations, isFalse);
    await pump(const SkeletonBox(width: 40, height: 20));
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.hasRunningAnimations, isTrue);
    await pump(const Text('內容都好了'));
    await tester.pump();
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('重建時唯一的形狀換成新的一塊，呼吸接著走，和沒換過的一樣深', (tester) async {
    Widget app(int round) => MaterialApp(
      home: Column(
        children: [
          Skeleton(
            child: SkeletonBox(key: ValueKey(round), width: 40, height: 20),
          ),
          const Skeleton(child: SkeletonBox(width: 40, height: 20)),
        ],
      ),
    );
    List<double> depths() => [
      for (final box in find.byType(SkeletonBox).evaluate())
        Skeleton.phaseOf(box)!.depthAt(0, SkeletonBreath.gentleSweep),
    ];
    await tester.pumpWidget(app(0));
    for (var round = 1; round < 40; round++) {
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pumpWidget(
        app(round),
        duration: const Duration(milliseconds: 16),
      );
      final [replaced, kept] = depths();
      expect(replaced, closeTo(kept, 1e-9), reason: '第 $round 次重建');
    }
    expect(depths().first, lessThan(1), reason: '確實在呼吸');
  });

  testWidgets('骨架拆掉後形狀才放手，不出錯', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Skeleton(child: SkeletonBox(width: 40, height: 20)),
      ),
    );
    final phase = Skeleton.phaseOf(tester.element(find.byType(SkeletonBox)))!;
    void listener() {}
    phase.addListener(listener);
    await tester.pumpWidget(const SizedBox.shrink());
    phase.removeListener(listener);
    expect(tester.takeException(), isNull);
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('a plain skeleton breathes at once, already part way across', (
    tester,
  ) async {
    // 不在進場、也不跟共用呼吸的骨架：一出現就照一般的節奏呼吸，不從整片
    // 最深起（右邊一開始就比左邊淺）。
    tester.view.physicalSize = const Size(400, 40);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final boundary = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        home: RepaintBoundary(
          key: boundary,
          child: const ColoredBox(
            color: Color(0xFFFFFFFF),
            child: Align(
              alignment: Alignment.topLeft,
              child: Skeleton(
                child: SkeletonBox(
                  width: 400,
                  height: 20,
                  color: Color(0xFF000000),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 16));
    expect(tester.hasRunningAnimations, isTrue);
    int red(int x) => skeletonRed(x, 10);
    expect(red(5), lessThan(10), reason: '左邊在最深附近');
    expect(red(395), greaterThan(80), reason: '右邊已經在淺處');
  });

  test('whole breathing pulses every position together', () {
    for (final phase in [0.0, 0.2, 0.5, 0.8]) {
      expect(
        Skeleton.breathAt(phase, 1, SkeletonBreath.whole),
        Skeleton.breathAt(phase, 0, SkeletonBreath.whole),
      );
    }
    expect(Skeleton.breathAt(0, 0, SkeletonBreath.whole), 1);
    expect(
      Skeleton.breathAt(0.5, 0, SkeletonBreath.whole),
      closeTo(0.55, 1e-9),
    );
  });

  testWidgets('left-to-right breathing follows the screen position while '
      'the page is scaled', (tester) async {
    tester.view.physicalSize = const Size(400, 400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final boundary = GlobalKey();
    const black = Color(0xFF000000);
    // 換頁途中整頁縮小一半：上排一條 400 寬、下排兩條各 200 寬，在同一個
    // 螢幕位置要一樣深。
    await tester.pumpWidget(
      MaterialApp(
        home: RepaintBoundary(
          key: boundary,
          child: ColoredBox(
            color: const Color(0xFFFFFFFF),
            child: Align(
              alignment: Alignment.topLeft,
              child: Transform.scale(
                scale: 0.5,
                alignment: Alignment.topLeft,
                child: const Skeleton(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SkeletonBox(width: 400, height: 40, color: black),
                      SizedBox(height: 20),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          SkeletonBox(width: 200, height: 40, color: black),
                          SkeletonBox(width: 200, height: 40, color: black),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));
    int red(int x, int y) => skeletonRed(x, y);
    for (final x in [10, 60, 120, 180]) {
      expect(red(x, 10), closeTo(red(x, 40), 2), reason: 'x=$x');
    }
    // 由左而右：左右兩端深淺不同。
    expect(red(10, 10), isNot(closeTo(red(180, 10), 2)));
  });

  test('left-to-right breathing reaches the right edge later by its lag', () {
    for (final breath in [
      SkeletonBreath.gentleSweep,
      SkeletonBreath.waveSweep,
    ]) {
      for (final phase in [0.1, 0.3, 0.6, 0.9]) {
        expect(
          Skeleton.breathAt(phase + breath.lag, 1, breath),
          closeTo(Skeleton.breathAt(phase, 0, breath), 1e-9),
          reason: breath.name,
        );
      }
    }
    // 緩：左右兩端一深一淺。
    expect(Skeleton.breathAt(0, 0, SkeletonBreath.gentleSweep), 1);
    expect(
      Skeleton.breathAt(0, 1, SkeletonBreath.gentleSweep),
      closeTo(0.55, 1e-9),
    );
  });

  group('resting the breath (launch reveal)', () {
    const frame = Duration(milliseconds: 16);
    // 開 App 進場一輪呼吸的格數，加一格捨入：收住最多再呼一輪。
    final cycleFrames =
        (AppMotion.launchBreathCycle.inMicroseconds / frame.inMicroseconds)
            .ceil() +
        1;
    // 黑色骨架照一般節奏呼吸時，一格最多變約 4/255（曲線最陡處）；開 App
    // 的呼吸快幾倍，一格就多變幾倍，再加一的捨入。
    final maxStep =
        (4 *
                AppMotion.skeletonBreathCycle.inMicroseconds /
                AppMotion.launchBreathCycle.inMicroseconds)
            .ceil() +
        1;
    final boundary = GlobalKey();
    late LaunchEntranceMotion motion;

    /// 兩條 400 寬的黑色骨架疊在白底上（第二條 [second] 時才有），包在
    /// 開 App 的進場底下。[ticking] 是外層的 TickerMode，[reduce] 是減少
    /// 動態；重新 pump 時元件樹不變，骨架的狀態留著。
    Widget host({
      bool ticking = true,
      bool reduce = false,
      bool second = false,
    }) {
      const black = Color(0xFF000000);
      return MaterialApp(
        home: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: reduce),
            child: LaunchEntrance(
              child: Builder(
                builder: (context) {
                  motion = LaunchEntrance.maybeOf(context)!;
                  return RepaintBoundary(
                    key: boundary,
                    child: ColoredBox(
                      color: const Color(0xFFFFFFFF),
                      child: TickerMode(
                        enabled: ticking,
                        child: Column(
                          children: [
                            const Skeleton(
                              child: SkeletonBox(
                                width: 400,
                                height: 20,
                                color: black,
                              ),
                            ),
                            if (second)
                              const Skeleton(
                                child: SkeletonBox(
                                  width: 400,
                                  height: 20,
                                  color: black,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      );
    }

    const xs = [5, 100, 200, 300, 395];

    /// 第 [row] 條骨架在 [xs] 的紅色：黑色骨架疊在白底上，越小越深，
    /// 最深是 0。
    Future<List<int>> sample(WidgetTester tester, {int row = 0}) async {
      return [for (final x in xs) skeletonRed(x, 10 + row * 20)];
    }

    Future<void> setUpView(WidgetTester tester) async {
      tester.view.physicalSize = const Size(400, 40);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
    }

    // 各段從畫完那格才起算，分別進位，另留準備完成和動畫起始各一格。
    int framesFor(Duration duration) =>
        (duration.inMicroseconds / frame.inMicroseconds).ceil();
    final launchFrames =
        framesFor(AppMotion.skeletonReveal) +
        2 * framesFor(AppMotion.stillGap) +
        2;

    /// 一格一格推進到開 App 的骨架長完、停過 idle、開始呼吸的那一格。
    Future<void> grow(WidgetTester tester) async {
      for (var i = 0; i < launchFrames && !motion.breathing.value; i++) {
        await tester.pump(frame);
      }
      expect(motion.breathing.value, isTrue);
      await tester.pump(frame);
    }

    /// 一格一格推進 [frames] 格，每一格每個取樣點都和上一格接得上：一格
    /// 最多變 [maxStep]。
    Future<List<int>> pumpSmoothly(
      WidgetTester tester,
      List<int> previous,
      int frames,
    ) async {
      for (var i = 0; i < frames; i++) {
        await tester.pump(frame);
        final now = await sample(tester);
        for (var j = 0; j < xs.length; j++) {
          expect(
            (now[j] - previous[j]).abs(),
            lessThanOrEqualTo(maxStep),
            reason: '第 $i 格 x=${xs[j]}',
          );
        }
        previous = now;
      }
      return previous;
    }

    testWidgets('grows in at the deepest and only then starts breathing, from '
        'the left and without a jump', (tester) async {
      await setUpView(tester);
      await tester.pumpWidget(host());
      await tester.pump();
      // 長出期間不呼吸：每一格都停在最深。
      var frames = 0;
      while (!motion.skeleton.isCompleted) {
        expect(frames, lessThan(launchFrames), reason: '骨架沒有長完');
        expect(await sample(tester), everyElement(0), reason: '長出第 $frames 格');
        await tester.pump(frame);
        frames++;
      }
      expect(frames, greaterThan(30), reason: '長出要播完一整段');
      // 長完先停 idle（這一格整片重建），停的期間整片最深。
      var previous = await sample(tester);
      expect(previous, everyElement(0));
      var still = 0;
      while (!motion.breathing.value) {
        expect(frames + still, lessThan(launchFrames), reason: '長完後沒有開始呼吸');
        await tester.pump(frame);
        expect(await sample(tester), everyElement(0), reason: '長完停的第 $still 格');
        still++;
      }
      expect(still, greaterThan(4), reason: '停滿 idle 才呼吸');
      // 開始呼吸：從整片最深開始，左邊先變淺、右邊還沒輪到，一路接得上。
      previous = await pumpSmoothly(tester, previous, 12);
      expect(previous.first, greaterThan(0), reason: '左邊先開始變淺');
      expect(previous.last, 0, reason: '右邊還沒輪到');
      previous = await pumpSmoothly(tester, previous, cycleFrames);
      expect(previous.toSet(), hasLength(greaterThan(1)), reason: '照常由左而右呼吸');
    });

    testWidgets('finishes each position\'s breath and stops it at the '
        'deepest, without a jump', (tester) async {
      await setUpView(tester);
      await tester.pumpWidget(host());
      await grow(tester);
      // 呼吸到一半：左右兩端深淺不同，都還在變。
      await tester.pump(const Duration(milliseconds: 300));
      var previous = await sample(tester);
      expect(previous.toSet(), hasLength(greaterThan(1)), reason: '由左而右呼吸');

      var rested = false;
      unawaited(motion.rest.settle().then((_) => rested = true));
      final stopped = <int>{};
      var frames = 0;
      while (!rested) {
        await tester.pump(frame);
        expect(++frames, lessThanOrEqualTo(cycleFrames), reason: '最多再呼一輪');
        final now = await sample(tester);
        for (var i = 0; i < xs.length; i++) {
          expect((now[i] - previous[i]).abs(), lessThanOrEqualTo(maxStep));
          // 停在最深的位置不再動。
          if (stopped.contains(i)) expect(now[i], 0, reason: 'x=${xs[i]}');
          if (now[i] == 0) stopped.add(i);
        }
        previous = now;
      }
      await tester.pump(frame);
      expect(await sample(tester), everyElement(0), reason: '整條都停在最深');
      await tester.pump(const Duration(milliseconds: 500));
      expect(await sample(tester), everyElement(0), reason: '停住不再呼吸');
      expect(tester.hasRunningAnimations, isFalse);

      // 換場後還留著的骨架接著呼吸：從整片最深由左而右重新開始，不跳。
      motion.rest.release();
      previous = await pumpSmoothly(tester, previous, cycleFrames * 2);
      expect(previous.toSet(), hasLength(greaterThan(1)), reason: '又在呼吸');
    });

    testWidgets('a rest that starts before the right edge\'s turn still lets '
        'every position breathe once', (tester) async {
      await setUpView(tester);
      await tester.pumpWidget(host());
      await grow(tester);
      // 剛開始呼吸就收住：右邊還沒輪到，也要呼完第一口才停。
      var rested = false;
      unawaited(motion.rest.settle().then((_) => rested = true));
      final lightest = List.filled(xs.length, 0);
      var previous = await sample(tester);
      var frames = 0;
      while (!rested) {
        await tester.pump(frame);
        expect(++frames, lessThanOrEqualTo(cycleFrames * 3 ~/ 2 + 1));
        final now = await sample(tester);
        for (var i = 0; i < xs.length; i++) {
          expect((now[i] - previous[i]).abs(), lessThanOrEqualTo(maxStep));
          if (now[i] > lightest[i]) lightest[i] = now[i];
        }
        previous = now;
      }
      for (var i = 0; i < xs.length; i++) {
        expect(lightest[i], greaterThan(50), reason: 'x=${xs[i]} 要呼一口');
      }
      await tester.pump(frame);
      expect(await sample(tester), everyElement(0), reason: '整條都停在最深');
    });

    testWidgets('settling before the breath starts is done at once, keeps the '
        'skeleton at the deepest once breathing is due, and the release '
        'starts it from the deepest', (tester) async {
      await setUpView(tester);
      await tester.pumpWidget(host());
      await tester.pump(frame);
      var rested = false;
      unawaited(motion.rest.settle().then((_) => rested = true));
      await tester.pump(frame);
      expect(rested, isTrue, reason: '還沒開始呼吸，收住立刻完成');

      await grow(tester);
      for (var i = 0; i < 12; i++) {
        await tester.pump(frame);
        expect(await sample(tester), everyElement(0), reason: '收住了，到時間也不呼吸');
      }
      expect(tester.hasRunningAnimations, isFalse);

      final still = await sample(tester);
      motion.rest.release();
      final previous = await pumpSmoothly(tester, still, 12);
      expect(previous.first, greaterThan(0), reason: '從最深起，左邊先變淺');
      expect(previous.last, 0, reason: '右邊還沒輪到');
    });

    for (final (label, restFrames) in [('early', 2), ('late', 26)]) {
      testWidgets('releasing mid-rest ($label) finishes this breath at the '
          'deepest, then breathes again from the deepest without a jump', (
        tester,
      ) async {
        // 收住途中接著呼吸：已經停在最深的位置不跳回原本的明暗，進場的節奏
        // （一輪 0.6 秒）換回一般節奏（1.6 秒）也不跳；要求收住的等待在
        // 放開時就完成，之後不再回頭收住。
        await setUpView(tester);
        await tester.pumpWidget(host());
        await grow(tester);
        await tester.pump(const Duration(milliseconds: 300));
        var rested = false;
        unawaited(motion.rest.settle().then((_) => rested = true));
        var previous = await sample(tester);
        previous = await pumpSmoothly(tester, previous, restFrames);
        final stopped = {
          for (var i = 0; i < xs.length; i++)
            if (previous[i] == 0) i,
        };
        if (label == 'late') {
          expect(stopped, isNotEmpty, reason: '放開時已經有位置停在最深');
        }
        motion.rest.release();
        await tester.pump(frame);
        expect(rested, isTrue, reason: '放開就不再等收住');

        var allDeep = -1;
        var lightAgain = -1;
        for (var i = 0; i < cycleFrames * 3 && lightAgain < 0; i++) {
          final now = await sample(tester);
          for (var j = 0; j < xs.length; j++) {
            expect(
              (now[j] - previous[j]).abs(),
              lessThanOrEqualTo(maxStep),
              reason: '第 $i 格 x=${xs[j]}',
            );
            if (allDeep < 0 && stopped.contains(j)) {
              expect(now[j], 0, reason: '已經停住的 x=${xs[j]} 不跳回去');
            }
          }
          if (allDeep < 0 && now.every((v) => v == 0)) allDeep = i;
          if (allDeep >= 0 && now.first > 0) lightAgain = i;
          previous = now;
          await tester.pump(frame);
        }
        expect(allDeep, greaterThanOrEqualTo(0), reason: '先把這一口呼完');
        expect(lightAgain, greaterThan(allDeep), reason: '再從最深接著呼吸');
        await tester.pump(const Duration(seconds: 3));
        expect(tester.hasRunningAnimations, isTrue, reason: '不再回頭收住');
      });
    }

    testWidgets('a skeleton moved from a launch that has not breathed yet '
        'into one that already breathes starts breathing', (tester) async {
      tester.view.physicalSize = const Size(400, 200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final key = GlobalKey();
      late LaunchEntranceMotion breathingLaunch;
      SkeletonPhase? phase;
      Widget skeleton() => Skeleton(
        key: key,
        child: Builder(
          builder: (context) {
            phase = Skeleton.phaseOf(context);
            return const SkeletonBox(width: 400, height: 20);
          },
        ),
      );
      Widget app({required bool second, required bool moved}) => MaterialApp(
        home: Column(
          children: [
            SizedBox(
              height: 60,
              child: LaunchEntrance(
                child: Builder(
                  builder: (context) {
                    breathingLaunch = LaunchEntrance.maybeOf(context)!;
                    return moved ? skeleton() : const SizedBox();
                  },
                ),
              ),
            ),
            if (second)
              SizedBox(
                height: 60,
                child: LaunchEntrance(
                  child: moved ? const SizedBox() : skeleton(),
                ),
              ),
          ],
        ),
      );
      await tester.pumpWidget(app(second: false, moved: false));
      for (var i = 0; i < 200 && !breathingLaunch.breathing.value; i++) {
        await tester.pump(frame);
      }
      expect(breathingLaunch.breathing.value, isTrue);

      await tester.pumpWidget(app(second: true, moved: false));
      await tester.pump(frame);
      expect(phase!.depthAt(0, SkeletonBreath.gentleSweep), 1, reason: '等它的進場');

      await tester.pumpWidget(app(second: true, moved: true));
      for (var i = 0; i < 12; i++) {
        await tester.pump(frame);
      }
      expect(
        phase!.depthAt(0, SkeletonBreath.gentleSweep),
        lessThan(1),
        reason: '搬進已經在呼吸的進場，從最深起',
      );
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('a skeleton hidden mid-rest counts as rested instead of '
        'holding the launch forever', (tester) async {
      await setUpView(tester);
      await tester.pumpWidget(host());
      await grow(tester);
      await tester.pump(const Duration(milliseconds: 300));
      var rested = false;
      unawaited(motion.rest.settle().then((_) => rested = true));
      await tester.pump(frame);
      await tester.pump(frame);
      expect(rested, isFalse);

      await tester.pumpWidget(host(ticking: false));
      await tester.pump(frame);
      expect(rested, isTrue);
      // 再出現時停在最深，不接著呼吸。
      await tester.pumpWidget(host());
      await tester.pump(frame);
      expect(await sample(tester), everyElement(0));
    });

    testWidgets('turning animations off mid-rest leaves nothing ticking after '
        'the release', (tester) async {
      await setUpView(tester);
      await tester.pumpWidget(host());
      await grow(tester);
      await tester.pump(const Duration(milliseconds: 700));
      var rested = false;
      unawaited(motion.rest.settle().then((_) => rested = true));
      await tester.pump(frame);

      await tester.pumpWidget(host(reduce: true));
      await tester.pump(frame);
      expect(rested, isTrue);
      motion.rest.release();
      await tester.pump(const Duration(seconds: 2));
      expect(tester.hasRunningAnimations, isFalse);
    });

    testWidgets('a skeleton that appears mid-rest starts at the deepest and '
        'does not stretch the rest', (tester) async {
      await setUpView(tester);
      await tester.pumpWidget(host());
      await grow(tester);
      await tester.pump(const Duration(milliseconds: 300));
      var rested = false;
      unawaited(motion.rest.settle().then((_) => rested = true));
      await tester.pump(const Duration(milliseconds: 480));

      await tester.pumpWidget(host(second: true));
      expect(await sample(tester, row: 1), everyElement(0), reason: '一出現就最深');
      var frames = 30;
      while (!rested) {
        await tester.pump(frame);
        expect(++frames, lessThanOrEqualTo(cycleFrames), reason: '總共最多再呼一輪');
        expect(await sample(tester, row: 1), everyElement(0));
      }
    });

    testWidgets('tearing the launch down mid-rest ends the reveal quietly', (
      tester,
    ) async {
      await setUpView(tester);
      await tester.pumpWidget(host());
      // 隔 idle 長出（0.6 秒）、停 idle、呼吸半輪後開始收住。
      unawaited(
        motion.reveal(
          change: () {},
          duration: const Duration(milliseconds: 600),
          sweep: true,
        ),
      );
      await tester.pump(const Duration(milliseconds: 700));
      await tester.pump(const Duration(milliseconds: 820));
      await tester.pump(frame);

      await tester.pumpWidget(const SizedBox());
      await tester.pump(frame);
      await tester.pump(const Duration(seconds: 2));
      expect(tester.takeException(), isNull);
    });
  });

  Widget host(Widget child, {bool disableAnimations = false}) => MaterialApp(
    theme: buildAppTheme(AppStyle.paper, Brightness.light),
    home: MediaQuery(
      data: MediaQueryData(disableAnimations: disableAnimations),
      child: Scaffold(body: child),
    ),
  );

  testWidgets('switcher fades the content in over the skeleton', (
    tester,
  ) async {
    Widget switcher(bool loading) => host(
      SkeletonSwitcher(
        loading: loading,
        skeleton: const SkeletonBox(width: 40, height: 40),
        builder: (_) => const Text('內容'),
      ),
    );

    await tester.pumpWidget(switcher(true));
    expect(find.byType(SkeletonBox), findsOneWidget);
    expect(find.text('內容'), findsNothing);
    // 骨架在呼吸。
    expect(tester.hasRunningAnimations, isTrue);

    await tester.pumpWidget(switcher(false));
    await tester.pump(AppMotion.fade ~/ 2);
    expect(find.byType(SkeletonBox), findsOneWidget);
    expect(find.text('內容'), findsOneWidget);

    await tester.pumpAndSettle();
    expect(find.byType(SkeletonBox), findsNothing);
    expect(find.text('內容'), findsOneWidget);
  });

  group('waitForCovers', () {
    // 假封面：建好時登記，[decoded] 變成 true 時回報解碼好。
    final decoded = ValueNotifier(false);
    setUp(() => decoded.value = false);

    Widget switcher(bool loading) => host(
      SkeletonSwitcher(
        loading: loading,
        waitForCovers: CoverWait.onDevice,
        skeleton: const SkeletonBox(width: 40, height: 40),
        builder: (_) => ValueListenableBuilder<bool>(
          valueListenable: decoded,
          builder: (context, done, _) {
            final reveal = CoverRevealScope.waitingOf(context);
            done ? reveal?.remove('cover') : reveal?.add('cover');
            return const Text('內容');
          },
        ),
      ),
    );

    double contentOpacity(WidgetTester tester) => tester
        .widget<SkeletonRevealLayer>(
          find
              .ancestor(
                of: find.text('內容'),
                matching: find.byType(SkeletonRevealLayer),
              )
              .first,
        )
        .presence
        .value;

    testWidgets('the page waits for its covers, then fades in once', (
      tester,
    ) async {
      await tester.pumpWidget(switcher(true));
      await tester.pumpWidget(switcher(false));
      await tester.pump(const Duration(milliseconds: 100));
      // 內容已經建在骨架底下，還全透明，也點不到。
      expect(contentOpacity(tester), 0);
      expect(find.byType(SkeletonBox), findsOneWidget);
      expect(
        tester
            .hitTestOnBinding(tester.getCenter(find.text('內容')))
            .path
            .any((entry) => entry.target is RenderParagraph),
        isFalse,
      );

      decoded.value = true;
      await tester.pump();
      await tester.pump();
      await tester.pump(AppMotion.skeletonReveal ~/ 2);
      expect(contentOpacity(tester), inExclusiveRange(0, 1));
      expect(find.byType(SkeletonBox), findsOneWidget);

      await tester.pumpAndSettle();
      expect(contentOpacity(tester), 1);
      expect(find.byType(SkeletonBox), findsNothing);
    });

    testWidgets('a reload that finishes mid-fade still waits fully hidden', (
      tester,
    ) async {
      decoded.value = true;
      await tester.pumpWidget(switcher(false));
      decoded.value = false;
      await tester.pumpWidget(switcher(true));
      await tester.pump(const Duration(milliseconds: 80));
      await tester.pumpWidget(switcher(false));
      await tester.pump(const Duration(milliseconds: 20));
      expect(contentOpacity(tester), 0);

      decoded.value = true;
      await tester.pumpAndSettle();
      expect(contentOpacity(tester), 1);
    });

    testWidgets('a slow cover holds the page however long it takes; one that '
        'fails or goes away stops holding it', (tester) async {
      await tester.pumpWidget(switcher(true));
      await tester.pumpWidget(switcher(false));
      // 沒有時間上限：解碼得再久也等（原本 300ms 就不等了）。
      await tester.pump(const Duration(seconds: 3));
      expect(contentOpacity(tester), 0);
      expect(find.byType(SkeletonBox), findsOneWidget);

      // 失敗也算畫得出來（改畫預設封面）：不再等它。
      decoded.value = true;
      await tester.pump();
      await tester.pump();
      await tester.pump(AppMotion.skeletonReveal ~/ 2);
      expect(contentOpacity(tester), inExclusiveRange(0, 1));
      await tester.pumpAndSettle();
      expect(find.byType(SkeletonBox), findsNothing);
    });

    testWidgets('a cover taken off the page stops holding it', (tester) async {
      final shown = ValueNotifier(true);
      addTearDown(shown.dispose);
      await tester.pumpWidget(
        host(
          SkeletonSwitcher(
            loading: true,
            waitForCovers: CoverWait.onDevice,
            skeleton: const SkeletonBox(width: 40, height: 40),
            builder: (_) => const SizedBox(),
          ),
        ),
      );
      await tester.pumpWidget(
        host(
          SkeletonSwitcher(
            loading: false,
            waitForCovers: CoverWait.onDevice,
            skeleton: const SkeletonBox(width: 40, height: 40),
            builder: (_) => ValueListenableBuilder<bool>(
              valueListenable: shown,
              builder: (context, visible, _) =>
                  visible ? const _PendingCover() : const Text('內容'),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(SkeletonBox), findsOneWidget, reason: '封面還沒好');

      shown.value = false;
      await tester.pumpAndSettle();
      expect(find.byType(SkeletonBox), findsNothing);
    });
  });

  testWidgets('the skeleton stays still when animations are disabled', (
    tester,
  ) async {
    await tester.pumpWidget(
      host(
        const Skeleton(child: SkeletonBox(width: 40, height: 40)),
        disableAnimations: true,
      ),
    );
    expect(tester.hasRunningAnimations, isFalse);
  });

  // 骨架每一幀重用同一支畫筆（_breathingPaint）：上一筆留下的半透明顏色會
  // 乘到漸層上，讓呼吸的骨架變淡（PR #150 審查時重現的）。
  group('the reused brush', () {
    for (final dark in [false, true]) {
      final label = dark ? 'dark' : 'light';
      final background = dark ? Colors.black : Colors.white;

      List<int> redAt(List<Offset> points) {
        return [
          for (final p in points)
            skeletonRed(p.dx.toInt(), p.dy.toInt(), background: background),
        ];
      }

      testWidgets('breathing after animations come back is as deep as a '
          'fresh skeleton ($label)', (tester) async {
        tester.view.physicalSize = const Size(200, 200);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        Widget page({required bool still, required Key key}) => MaterialApp(
          theme: ThemeData(
            brightness: dark ? Brightness.dark : Brightness.light,
          ),
          home: MediaQuery(
            data: MediaQueryData(
              size: const Size(200, 200),
              disableAnimations: still,
            ),
            child: RepaintBoundary(
              child: ColoredBox(
                color: background,
                child: Align(
                  alignment: Alignment.topLeft,
                  child: Skeleton(
                    key: key,
                    child: const SkeletonBox(width: 100, height: 20),
                  ),
                ),
              ),
            ),
          ),
        );
        // 減少動態時畫的是半透明的單色，接著換回呼吸。
        await tester.pumpWidget(page(still: true, key: const ValueKey(1)));
        await tester.pumpWidget(page(still: false, key: const ValueKey(1)));
        final reused = redAt(const [Offset(10, 10)]);
        await tester.pumpWidget(page(still: false, key: const ValueKey(2)));
        final fresh = redAt(const [Offset(10, 10)]);
        expect(reused, fresh);
      });

      testWidgets('a see-through filled shape does not fade the breathing '
          'shape after it ($label)', (tester) async {
        tester.view.physicalSize = const Size(200, 200);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(
              brightness: dark ? Brightness.dark : Brightness.light,
            ),
            home: RepaintBoundary(
              child: ColoredBox(
                color: background,
                child: Skeleton(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SkeletonShapes(
                        height: 40,
                        shapes: (_) => const [
                          SkeletonShape(
                            Rect.fromLTWH(0, 0, 100, 10),
                            fill: Color(0x80000000),
                          ),
                          SkeletonShape(Rect.fromLTWH(0, 20, 100, 20)),
                        ],
                      ),
                      // 同一個位置、自己一支畫筆的骨架當對照。
                      const SkeletonBox(width: 100, height: 20),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        final [shape, reference] = redAt(const [
          Offset(10, 30),
          Offset(10, 50),
        ]);
        expect(shape, reference);
      });
    }
  });

  group('a degenerate screen geometry still paints (#203)', () {
    const black = Color(0xFF000000);

    /// 一條 [SkeletonBox] 和一塊 [SkeletonShapes]，包在 [transform] 底下，
    /// 視窗寬度是 [viewWidth]。
    Widget host(Matrix4 transform, {double viewWidth = 400}) => MaterialApp(
      home: Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(size: Size(viewWidth, 800)),
          child: Transform(
            transform: transform,
            child: Skeleton(
              child: Column(
                children: [
                  const SkeletonBox(width: 300, height: 40, color: black),
                  SkeletonShapes(
                    height: 40,
                    shapes: (size) => const [
                      SkeletonShape(Rect.fromLTWH(0, 0, 200, 20)),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    final transforms = <String, Matrix4>{
      'zero scale': Matrix4.diagonal3Values(0, 0, 1),
      'infinite scale': Matrix4.diagonal3Values(double.infinity, 1, 1),
      'NaN scale': Matrix4.diagonal3Values(double.nan, 1, 1),
      'infinite translation': Matrix4.translationValues(double.infinity, 0, 0),
      'huge scale': Matrix4.diagonal3Values(1e300, 1, 1),
    };

    for (final entry in transforms.entries) {
      testWidgets('${entry.key} does not throw', (tester) async {
        await tester.pumpWidget(host(entry.value));
        await tester.pump(const Duration(milliseconds: 200));
        expect(tester.takeException(), isNull);
      });
    }

    for (final width in [double.nan, double.infinity, 0.0]) {
      testWidgets('a view width of $width does not throw', (tester) async {
        await tester.pumpWidget(host(Matrix4.identity(), viewWidth: width));
        await tester.pump(const Duration(milliseconds: 200));
        expect(tester.takeException(), isNull);
      });
    }
  });
}

/// 一張還畫不出來的封面：建好時登記在等待裡，拆掉時拿掉（像
/// `BookCoverWidget`）。
class _PendingCover extends StatefulWidget {
  const _PendingCover();

  @override
  State<_PendingCover> createState() => _PendingCoverState();
}

class _PendingCoverState extends State<_PendingCover> {
  CoverReveal? _waitingOn;

  @override
  void dispose() {
    _waitingOn?.remove(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _waitingOn ??= CoverRevealScope.waitingOf(context)?..add(this);
    return const SizedBox(width: 40, height: 40);
  }
}

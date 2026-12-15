import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton_reveal.dart';

import '../../../support/theme_with.dart';

void main() {
  group('由左而右', () {
    double at(double progress, double u) =>
        SkeletonReveal.incomingOpacityAt(progress, u);

    test('每處淡換 420ms，右緣比左緣晚 180ms 開始', () {
      expect(at(0, 0), 0);
      expect(at(180 / 600, 1), 0);
      expect(at(196 / 600, 1), greaterThan(0));
      expect(at(210 / 600, 0), closeTo(0.5, 0.001));
      expect(at(0.5, 0), inExclusiveRange(0.8, 0.9));
      expect(at(0.5, 0.5), closeTo(0.5, 0.001));
      expect(at(0.5, 1), inExclusiveRange(0.1, 0.2));
      expect(at(390 / 600, 1), closeTo(0.5, 0.001));
      expect(at(404 / 600, 0), lessThan(1));
      expect(at(420 / 600, 0), 1);
      expect(at(1, 0), 1);
      expect(at(1, 1), 1, reason: '最後一幀整片都是內容');
    });

    test('every position starts and lands slowly', () {
      // 原本每個位置照進度直線淡入：左緣在最快時急停、右緣一開始就急衝，
      // 一格（16ms，0.6 秒的 1/37）就差 5% 以上，看起來在抖。
      const frame = 16 / 600;
      expect(at(0.7, 0) - at(0.7 - frame, 0), lessThan(0.01), reason: '左緣停住');
      expect(at(0.3 + frame, 1) - at(0.3, 1), lessThan(0.01), reason: '右緣開始');
      expect(at(frame, 0), lessThan(0.01), reason: '左緣開始');
      expect(at(1, 1) - at(1 - frame, 1), lessThan(0.01), reason: '右緣停住');
    });

    test('a whole-page fade is the same everywhere', () {
      final middle = SkeletonReveal.incomingOpacityAt(0.3, 0, sweep: false);
      expect(SkeletonReveal.incomingOpacityAt(0.3, 1, sweep: false), middle);
      expect(SkeletonReveal.incomingOpacityAt(0, 1, sweep: false), 0);
      expect(SkeletonReveal.incomingOpacityAt(1, 0, sweep: false), 1);
      // 淡入淡出曲線前段慢，0.3 時還不到 0.3。
      expect(middle, lessThan(0.3));
    });

    for (final incoming in SkeletonRevealSide.values) {
      test('漸層在換入 ${incoming.name} 時貼合每處淡入曲線', () {
        for (final progress in [0.1, 0.25, 0.5, 0.75, 0.9]) {
          final stops = SkeletonReveal.sweepStops(progress, incoming: incoming);
          expect(stops.first.$1, 0);
          expect(stops.last.$1, 1);
          // 停點之間畫成直線，和每個位置真正的濃度幾乎一樣。
          for (var i = 0; i < stops.length - 1; i++) {
            final (u0, a0) = stops[i];
            final (u1, a1) = stops[i + 1];
            for (var k = 1; k < 8; k++) {
              final u = u0 + (u1 - u0) * k / 8;
              final drawn = a0 + (a1 - a0) * k / 8;
              expect(
                drawn,
                closeTo(
                  SkeletonReveal.incomingOpacityAt(
                    progress,
                    u,
                    incoming: incoming,
                  ),
                  0.005,
                ),
                reason: '$progress $u',
              );
            }
          }
        }
        expect(SkeletonReveal.sweepStops(1, incoming: incoming), [
          (0.0, 1.0),
          (1.0, 1.0),
        ]);
      });
    }
  });

  group('SkeletonSwitcher', () {
    Widget host(SkeletonReveal reveal, {required bool loading}) => MaterialApp(
      theme: themeWith(AppStyle.paper, Brightness.light, [reveal]),
      home: Scaffold(
        body: SkeletonSwitcher(
          loading: loading,
          skeleton: const SkeletonBox(width: 40, height: 40),
          builder: (_) => const Text('內容'),
        ),
      ),
    );

    RenderSkeletonRevealLayer contentLayer(WidgetTester tester) =>
        tester.renderObject(
          find
              .ancestor(
                of: find.text('內容'),
                matching: find.byType(SkeletonRevealLayer),
              )
              .first,
        );

    testWidgets('takes the chosen time to reveal', (tester) async {
      const reveal = SkeletonReveal(
        style: SkeletonRevealStyle.fade,
        duration: Duration(milliseconds: 1000),
      );
      await tester.pumpWidget(host(reveal, loading: true));
      await tester.pumpWidget(host(reveal, loading: false));
      await tester.pump(const Duration(milliseconds: 900));
      expect(find.byType(SkeletonBox), findsOneWidget, reason: '還在換場');
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byType(SkeletonBox), findsNothing);
    });

    RenderSkeletonRevealLayer skeletonLayer(WidgetTester tester) =>
        tester.renderObject(
          find
              .ancestor(
                of: find.byType(SkeletonBox),
                matching: find.byType(SkeletonRevealLayer),
              )
              .first,
        );

    testWidgets('reloading grows the skeleton back from the left', (
      tester,
    ) async {
      const reveal = SkeletonReveal(duration: Duration(milliseconds: 1000));
      await tester.pumpWidget(host(reveal, loading: true));
      await tester.pumpWidget(host(reveal, loading: false));
      await tester.pumpAndSettle();
      await tester.pumpWidget(host(reveal, loading: true));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      final skeleton = skeletonLayer(tester);
      expect(skeleton.alphaAt(0), 1);
      expect(skeleton.alphaAt(1), 0, reason: '骨架長出時右緣仍在半程才起步');
      expect(contentLayer(tester).alphaAt(0), 0);
      expect(contentLayer(tester).alphaAt(1), 1);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('內容'), findsOneWidget, reason: '照選的時長，還沒換完');
      // 骨架會一直呼吸，等不到 pumpAndSettle。
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('內容'), findsNothing);
    });

    testWidgets('換場中重新載入，兩層從原濃度倒播', (tester) async {
      const reveal = SkeletonReveal();
      await tester.pumpWidget(host(reveal, loading: true));
      await tester.pumpWidget(host(reveal, loading: false));
      await tester.pump();
      await tester.pump(reveal.duration ~/ 2);
      final right = contentLayer(tester).alphaAt(1);
      expect(right, inExclusiveRange(0.1, 0.2));
      expect(skeletonLayer(tester).alphaAt(1), closeTo(1 - right, 0.001));
      await tester.pumpWidget(host(reveal, loading: true));
      expect(contentLayer(tester).alphaAt(1), right);
      expect(skeletonLayer(tester).alphaAt(1), closeTo(1 - right, 0.001));
      await tester.pump(const Duration(milliseconds: 60));
      expect(contentLayer(tester).alphaAt(1), inExclusiveRange(0, right));
      await tester.pump(reveal.duration);
    });

    testWidgets('the sweep masks the content only while it is moving', (
      tester,
    ) async {
      const reveal = SkeletonReveal();
      await tester.pumpWidget(host(reveal, loading: true));
      await tester.pumpWidget(host(reveal, loading: false));
      await tester.pump(reveal.duration ~/ 2);
      expect(contentLayer(tester).alwaysNeedsCompositing, isTrue);

      await tester.pumpAndSettle();
      expect(
        contentLayer(tester).alwaysNeedsCompositing,
        isFalse,
        reason: '換場結束後直接畫，不留一層遮罩',
      );
    });

    testWidgets('with a backdrop only the skeleton is masked, on top', (
      tester,
    ) async {
      var taps = 0;
      Widget backed({required bool loading}) => MaterialApp(
        home: Scaffold(
          body: SkeletonSwitcher(
            loading: loading,
            backdrop: const Color(0xFFE5E1D9),
            skeleton: const SkeletonBox(width: 40, height: 40),
            builder: (_) =>
                GestureDetector(onTap: () => taps++, child: const Text('內容')),
          ),
        ),
      );
      await tester.pumpWidget(backed(loading: true));
      await tester.pumpWidget(backed(loading: false));
      await tester.pump(const SkeletonReveal().duration ~/ 2);

      // 內容照常畫、不開圖層；骨架墊著底色蓋在上面，由左而右退開。
      expect(contentLayer(tester).alwaysNeedsCompositing, isFalse);
      final skeleton = skeletonLayer(tester);
      expect(skeleton.alwaysNeedsCompositing, isTrue);
      expect(skeleton.alphaAt(0), lessThan(skeleton.alphaAt(1)));
      final stack = tester.widget<Stack>(
        find
            .ancestor(
              of: find.byType(SkeletonBox),
              matching: find.byType(Stack),
            )
            .first,
      );
      expect((stack.children.last.key! as ValueKey<String>).value, 'skeleton');

      // 蓋在上面的骨架不擋點擊。
      await tester.tap(find.text('內容'), warnIfMissed: false);
      expect(taps, 1);

      await tester.pump(const SkeletonReveal().duration);
      expect(find.byType(SkeletonBox), findsNothing);
    });
  });

  group('SliverSkeletonSwitcher', () {
    Widget host(SkeletonReveal reveal, {required bool loading}) => MaterialApp(
      theme: themeWith(AppStyle.paper, Brightness.light, [reveal]),
      home: Scaffold(
        body: CustomScrollView(
          slivers: [
            const SliverToBoxAdapter(child: SizedBox(height: 100)),
            SliverSkeletonSwitcher(
              loading: loading,
              skeleton: const Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(height: 20),
                  SkeletonBox(key: Key('bar'), width: 80, height: 20),
                ],
              ),
              builder: (_) => [
                const SliverToBoxAdapter(child: SizedBox(height: 20)),
                const SliverToBoxAdapter(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: SizedBox(
                      key: Key('row'),
                      width: 80,
                      height: 20,
                      child: Text('內容'),
                    ),
                  ),
                ),
                SliverList.builder(
                  itemCount: 60,
                  itemBuilder: (_, i) =>
                      SizedBox(height: 40, child: Text('$i')),
                ),
              ],
            ),
          ],
        ),
      ),
    );

    /// 骨架那一層的濃度（內容那一層是 1 減它）。
    double skeletonOpacity(WidgetTester tester) => tester
        .widget<SkeletonRevealLayer>(
          find
              .ancestor(
                of: find.byKey(const Key('bar')),
                matching: find.byType(SkeletonRevealLayer),
              )
              .first,
        )
        .presence
        .value;

    int fadeLayers(WidgetTester tester) =>
        tester.layers.whereType<OpacityLayer>().length;

    /// 內容有三個 sliver：載入完成那一幀只換骨架，之後一幀建一個，三幀建完。
    Future<void> finishBuilding(WidgetTester tester) async {
      await tester.pump();
      await tester.pump();
      await tester.pump();
    }

    testWidgets('with prepare, the old skeleton stays until the work is done, '
        'a few milliseconds of it per frame', (tester) async {
      const reveal = SkeletonReveal(style: SkeletonRevealStyle.fade);
      const units = 9;
      var done = 0;
      double? preparedWidth;
      Widget prepared({required bool loading}) => MaterialApp(
        theme: themeWith(AppStyle.paper, Brightness.light, [reveal]),
        home: Scaffold(
          body: CustomScrollView(
            slivers: [
              SliverSkeletonSwitcher(
                loading: loading,
                skeleton: SkeletonBox(
                  key: Key(loading ? 'guessed' : 'known'),
                  width: 80,
                  height: 20,
                ),
                prepare: (_, width) sync* {
                  preparedWidth = width;
                  for (var i = 0; i < units; i++) {
                    yield () {
                      // 每件 0.6ms：每幀 2ms 的額度做三件，第四件估計會超過就留到下一幀。
                      final clock = Stopwatch()..start();
                      while (clock.elapsedMicroseconds < 600) {}
                      done++;
                    };
                  }
                },
                builder: (_) => [const SliverToBoxAdapter(child: Text('內容'))],
              ),
            ],
          ),
        ),
      );

      await tester.pumpWidget(prepared(loading: true));
      await tester.pumpWidget(prepared(loading: false));
      // 資料到的這一幀畫完就開始做。
      final perFrame = <int>[done];
      while (done < units) {
        // 還沒做完：照舊畫原本的骨架，不變形、不建內容。
        expect(find.byKey(const Key('guessed')), findsOneWidget);
        expect(find.byKey(const Key('known')), findsNothing);
        expect(find.text('內容'), findsNothing);
        final before = done;
        await tester.pump();
        perFrame.add(done - before);
      }
      expect(preparedWidth, 800);
      expect(perFrame.every((n) => n <= 3), isTrue, reason: '$perFrame');
      expect(perFrame.length, greaterThanOrEqualTo(units ~/ 3));

      // 做完之後才換上新骨架（最後一件剛好用完額度時多等一幀），再下一幀起
      // 照常建內容、換場。
      for (
        var i = 0;
        i < 2 && find.byKey(const Key('known')).evaluate().isEmpty;
        i++
      ) {
        expect(find.byKey(const Key('guessed')), findsOneWidget);
        await tester.pump();
      }
      expect(find.byKey(const Key('known')), findsOneWidget);
      expect(find.byKey(const Key('guessed')), findsNothing);
      expect(find.text('內容'), findsNothing);
      await tester.pumpAndSettle();
      expect(find.text('內容'), findsOneWidget);
      expect(find.byKey(const Key('known')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the skeleton stays on top of the laid-out content, then '
        'fades into it', (tester) async {
      const reveal = SkeletonReveal(style: SkeletonRevealStyle.fade);
      await tester.pumpWidget(host(reveal, loading: true));
      final skeletonBar = tester.getRect(find.byKey(const Key('bar')));
      expect(find.text('內容'), findsNothing);

      await tester.pumpWidget(host(reveal, loading: false));
      // 資料到的這一幀只換骨架、還不建內容（ADR 0018）；之後一幀建一個
      // sliver，骨架照舊蓋著。
      expect(find.text('內容'), findsNothing);
      expect(find.byKey(const Key('bar')), findsOneWidget);
      await finishBuilding(tester);
      // 內容排好、骨架還整個蓋著，兩者在同一個位置。
      expect(find.byKey(const Key('bar')), findsOneWidget);
      expect(tester.getRect(find.byKey(const Key('row'))), skeletonBar);
      expect(tester.getRect(find.byKey(const Key('bar'))), skeletonBar);
      expect(skeletonOpacity(tester), 1);
      expect(fadeLayers(tester), 0, reason: '內容全透明時不畫');

      await tester.pump();
      await tester.pump(reveal.duration ~/ 2);
      expect(skeletonOpacity(tester), inExclusiveRange(0, 1));
      expect(fadeLayers(tester), 2, reason: '內容淡入、骨架淡出');
      // 換場中捲動：骨架跟著內容走。
      tester
          .state<ScrollableState>(find.byType(Scrollable))
          .position
          .jumpTo(30);
      await tester.pump();
      expect(
        tester.getRect(find.byKey(const Key('bar'))),
        tester.getRect(find.byKey(const Key('row'))),
      );

      await tester.pumpAndSettle();
      expect(find.byKey(const Key('bar')), findsNothing);
      expect(fadeLayers(tester), 0, reason: '換場結束後直接畫，不留圖層');
      expect(tester.takeException(), isNull);
    });

    testWidgets('a skeleton scrolled down stays put while the content is '
        'built one sliver a frame', (tester) async {
      Widget tall({required bool loading}) => MaterialApp(
        home: Scaffold(
          body: CustomScrollView(
            slivers: [
              SliverSkeletonSwitcher(
                loading: loading,
                skeleton: const Column(
                  children: [
                    SizedBox(height: 1500),
                    SkeletonBox(key: Key('bar'), width: 80, height: 20),
                  ],
                ),
                builder: (_) => [
                  const SliverToBoxAdapter(child: SizedBox(height: 100)),
                  const SliverToBoxAdapter(child: SizedBox(height: 1420)),
                ],
              ),
            ],
          ),
        ),
      );
      await tester.pumpWidget(tall(loading: true));
      final position = tester
          .state<ScrollableState>(find.byType(Scrollable))
          .position;
      position.jumpTo(500);
      await tester.pump();
      final bar = tester.getRect(find.byKey(const Key('bar')));

      await tester.pumpWidget(tall(loading: false));
      // 只建好 100 高的第一段，捲動範圍照舊撐住，骨架沒有被拉回去。
      expect(position.pixels, 500);
      expect(tester.getRect(find.byKey(const Key('bar'))), bar);
      await tester.pumpAndSettle();
      expect(position.pixels, 500);
      expect(find.byKey(const Key('bar')), findsNothing);
    });

    testWidgets('the sweep fades the content in left first, right last', (
      tester,
    ) async {
      // 內容是一整條黑色，骨架不畫東西：截圖的每一處就是內容那一層的濃度。
      final shot = GlobalKey();
      Widget band({required bool loading}) => MaterialApp(
        theme: themeWith(AppStyle.paper, Brightness.light, const [
          SkeletonReveal(),
        ]),
        home: Scaffold(
          backgroundColor: Colors.white,
          body: RepaintBoundary(
            key: shot,
            child: ColoredBox(
              color: Colors.white,
              child: CustomScrollView(
                slivers: [
                  SliverSkeletonSwitcher(
                    loading: loading,
                    skeleton: const SizedBox(key: Key('bar'), height: 40),
                    builder: (_) => [
                      const SliverToBoxAdapter(
                        child: SizedBox(
                          height: 40,
                          child: ColoredBox(color: Colors.black),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpWidget(band(loading: true));
      await tester.pumpWidget(band(loading: false));
      await tester.pump();
      await tester.pump();
      await tester.pump(const SkeletonReveal().duration ~/ 2);
      final progress = 1 - skeletonOpacity(tester);
      expect(progress, inExclusiveRange(0.2, 0.8));

      final boundary =
          shot.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final (width, rgba) = (await tester.runAsync(() async {
        final image = await boundary.toImage();
        final data = await image.toByteData();
        final width = image.width;
        image.dispose();
        return (width, data!.buffer.asUint8List());
      }))!;
      for (final u in [0.05, 0.3, 0.5, 0.7, 0.95]) {
        final x = (u * (width - 1)).round();
        // 第 20 列的紅色通道：白底上疊濃度 a 的黑色是 255·(1 − a)。
        final red = rgba[(20 * width + x) * 4];
        expect(
          1 - red / 255,
          closeTo(SkeletonReveal.incomingOpacityAt(progress, x / width), 0.02),
          reason: 'u = $u',
        );
      }
      await tester.pumpAndSettle();
    });

    testWidgets('the content is tappable only through itself', (tester) async {
      const reveal = SkeletonReveal();
      await tester.pumpWidget(host(reveal, loading: true));
      await tester.pumpWidget(host(reveal, loading: false));
      await finishBuilding(tester);
      await tester.pump();
      await tester.pump(reveal.duration ~/ 2);
      // 疊在上面的骨架不攔點擊：點中的是內容那一列。
      final hit = tester.hitTestOnBinding(
        tester.getCenter(find.byKey(const Key('row'))),
      );
      expect(
        hit.path.any(
          (entry) =>
              entry.target == tester.renderObject(find.byKey(const Key('row'))),
        ),
        isTrue,
      );
      await tester.pumpAndSettle();
    });
  });
}

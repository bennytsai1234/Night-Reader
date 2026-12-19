import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';

import 'paint_samples.dart';

const _size = Size(400, 200);

const _radius = BorderRadius.all(Radius.circular(4));
const _cardRadius = BorderRadius.all(Radius.circular(12));

/// 一個形狀在畫面上的位置；[fill] 給了是不呼吸的實色。
typedef _Shape = ({Rect rect, BorderRadius radius, Color? fill});

/// 另一個 [Skeleton]（自己一份呼吸）裡的一條，不在畫面左緣：像頁首按鈕
/// 那種各自包一個 [Skeleton] 的骨架，照的一樣是螢幕上的位置。
const _apart = Rect.fromLTWH(200, 165, 180, 20);

/// 一條滿版的、一排三個，和一塊卡片底上的三條（[SkeletonShapes]），加上
/// 另一個 [Skeleton] 裡的 [_apart]。
List<_Shape> _shapes(Color card) => [
  (rect: const Rect.fromLTWH(0, 0, 400, 20), radius: _radius, fill: null),
  for (final x in [10.0, 140.0, 270.0])
    (rect: Rect.fromLTWH(x, 30, 120, 20), radius: _radius, fill: null),
  (rect: const Rect.fromLTWH(10, 60, 380, 90), radius: _cardRadius, fill: card),
  for (final bar in const [
    Rect.fromLTWH(20, 70, 200, 14),
    Rect.fromLTWH(20, 100, 300, 14),
    Rect.fromLTWH(250, 70, 120, 14),
  ])
    (rect: bar, radius: _radius, fill: null),
  (rect: _apart, radius: _radius, fill: null),
];

Widget _skeleton(Color card) {
  final shapes = _shapes(card);
  return Stack(
    children: [
      Positioned.fill(
        child: Skeleton(
          child: Stack(
            children: [
              for (final shape in shapes.take(4))
                Positioned.fromRect(
                  rect: shape.rect,
                  child: SkeletonBox(borderRadius: shape.radius),
                ),
              Positioned(
                left: 0,
                top: 60,
                width: 400,
                height: 90,
                child: SkeletonShapes(
                  height: 90,
                  shapes: (_) => [
                    for (final shape in shapes.skip(4).take(4))
                      SkeletonShape(
                        shape.rect.shift(const Offset(0, -60)),
                        radius: shape.radius,
                        fill: shape.fill,
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
      Positioned.fromRect(
        rect: _apart,
        child: const Skeleton(child: SkeletonBox(borderRadius: _radius)),
      ),
    ],
  );
}

void main() {
  // 骨架搬到別的位置、時間沒走（零時長的一幀）時，深淺照新的螢幕位置。
  // 放在最前面：這個程序裡第一個呼吸的骨架，一出現的下一幀就搬（原本一幀
  // 算一次轉換的計數，在第一個骨架出現後要再過一幀才開始數，沿用了舊位置）。
  testWidgets('breathing follows the screen when the skeleton moves', (
    tester,
  ) async {
    tester.view
      ..physicalSize = _size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final boundary = GlobalKey();
    Widget at(double left) => MaterialApp(
      home: RepaintBoundary(
        key: boundary,
        child: ColoredBox(
          color: const Color(0xFFFFFFFF),
          child: Stack(
            children: [
              Positioned(
                left: left,
                top: 0,
                width: 200,
                height: 80,
                child: const Skeleton(
                  child: SkeletonBox(
                    color: Color(0xFF000000),
                    borderRadius: BorderRadius.zero,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );

    int expected(Duration elapsed, int x) =>
        (255 *
                (1 -
                    Skeleton.breathAt(
                      elapsed.inMicroseconds /
                          AppMotion.skeletonBreathCycle.inMicroseconds,
                      (x + 0.5) / _size.width,
                      SkeletonBreath.gentleSweep,
                    )))
            .round();

    await tester.pumpWidget(at(0));
    await tester.pumpWidget(at(100));
    expect(skeletonRed(110, 20), closeTo(expected(Duration.zero, 110), 2));
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pumpWidget(at(160));
    const elapsed = Duration(milliseconds: 700);
    for (final x in [170, 350]) {
      expect(skeletonRed(x, 20), closeTo(expected(elapsed, x), 2));
    }
  });

  for (final brightness in Brightness.values) {
    testWidgets('breathing looks like its definition (${brightness.name})', (
      tester,
    ) async {
      tester.view
        ..physicalSize = _size
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final skeleton = GlobalKey();
      final theme = ThemeData(brightness: brightness);
      final background = theme.colorScheme.surface;
      final card = brightness == Brightness.dark
          ? const Color(0xFF2C2C2E)
          : const Color(0xFFF2F2F7);

      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: RepaintBoundary(
            key: skeleton,
            child: ColoredBox(color: background, child: _skeleton(card)),
          ),
        ),
      );
      final base = Skeleton.colorOf(skeleton.currentContext!);
      // 呼吸從第一個 tick 起算：先推一幀讓它開始，之後經過的時間就是相位。
      await tester.pump();
      var elapsed = Duration.zero;
      for (final at in const [0, 300, 700, 1100, 1500]) {
        final step = Duration(milliseconds: at) - elapsed;
        elapsed += step;
        final phase =
            elapsed.inMicroseconds /
            AppMotion.skeletonBreathCycle.inMicroseconds;
        await tester.pump(step);
        for (final shape in _shapes(card)) {
          for (final fraction in [0.05, 0.5, 0.95]) {
            final point = Offset(
              shape.rect.left + shape.rect.width * fraction,
              shape.fill == null ? shape.rect.center.dy : shape.rect.bottom - 8,
            );
            final actual = skeletonColor(point);
            final expected =
                shape.fill ??
                base.withValues(
                  alpha:
                      base.a *
                      Skeleton.breathAt(
                        phase,
                        point.dx / _size.width,
                        SkeletonBreath.gentleSweep,
                      ),
                );
            expect(
              actual.withValues(alpha: 1).toARGB32(),
              expected.withValues(alpha: 1).toARGB32(),
            );
            expect(
              actual.a,
              closeTo(expected.a, 2 / 255),
              reason: '$point at $at',
            );
          }
        }
      }
    });
  }
}

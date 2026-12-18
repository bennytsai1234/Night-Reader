import 'package:flutter/material.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton_reveal.dart';
import 'package:flutter_test/flutter_test.dart';

import 'skeleton_handoff.dart';

void main() {
  testWidgets('上一段骨架仍可見時不能當成下一段已就緒', (tester) async {
    await tester.pumpWidget(
      const SkeletonRevealLayer(
        side: SkeletonRevealSide.skeleton,
        presence: AlwaysStoppedAnimation(1.0),
        child: SizedBox(),
      ),
    );
    final watch = await watchSkeletonHandoffs(
      tester,
      () async {},
      maxFrames: 2,
    );
    expect(watch.interrupted, isTrue);
    expect(watch.toJson().single['stuck'], isTrue);
    await expectLater(
      waitForSkeletonsGone(tester, maxFrames: 2),
      throwsStateError,
    );
    await tester.pumpWidget(const SizedBox());
    await waitForSkeletonsGone(tester, maxFrames: 2);
  });

  testWidgets('仍在原頁時整片骨架被移除，報表與數值檢查都要指出', (tester) async {
    final showing = ValueNotifier(true);
    addTearDown(showing.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: ValueListenableBuilder<bool>(
          valueListenable: showing,
          builder: (_, show, _) => show
              ? const Center(
                  child: SkeletonRevealLayer(
                    side: SkeletonRevealSide.skeleton,
                    presence: AlwaysStoppedAnimation(1.0),
                    child: SizedBox.square(dimension: 50),
                  ),
                )
              : const SizedBox(),
        ),
      ),
    );
    final watch = SkeletonHandoffWatch();
    await watch.observe(tester);
    showing.value = false;
    await tester.pump();
    await watch.observe(tester);
    expect(watch.interrupted, isTrue);
    expect(watch.findings().single, contains('沒有換場'));
    expect(watch.toJson().single['lost'], isTrue);
  });

  const bar = Rect.fromLTWH(10, 10, 100, 8);

  test('一樣長、同一個位置：對得上', () {
    expect(compareBars([bar], [HandoffMark(bar, '字')]), isEmpty);
  });

  test('一樣長但往下偏了 3：位置不同', () {
    final problems = compareBars(
      [bar],
      [HandoffMark(const Rect.fromLTWH(10, 13, 100, 8), '字')],
    );
    expect(problems.map((p) => p.kind), ['shifted']);
  });

  test('骨架比字短：短了', () {
    final problems = compareBars(
      [bar],
      [HandoffMark(const Rect.fromLTWH(10, 10, 120, 8), '字')],
    );
    expect(problems.map((p) => p.kind), ['short']);
  });
}

import 'package:flutter/material.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';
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

  /// 0：載入中畫寬 40 的骨架；1：還在載入，骨架換成寬 80；2：資料到了。
  Future<SkeletonHandoffWatch> watchStages(
    WidgetTester tester,
    List<int> stages, {
    Widget Function(double width)? skeleton,
  }) async {
    final stage = ValueNotifier(stages.first);
    addTearDown(stage.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: Scaffold(
          body: ValueListenableBuilder<int>(
            valueListenable: stage,
            builder: (_, value, _) => SkeletonSwitcher(
              loading: value < 2,
              skeleton:
                  (skeleton ??
                  (width) => Align(
                    alignment: Alignment.topLeft,
                    child: SkeletonBox(width: width, height: 8),
                  ))(value == 0 ? 40 : 80),
              builder: (_) =>
                  const Align(alignment: Alignment.topLeft, child: Text('內容')),
            ),
          ),
        ),
      ),
    );
    final watch = SkeletonHandoffWatch();
    for (final value in stages) {
      stage.value = value;
      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        await watch.observe(tester);
      }
    }
    for (var i = 0; i < 60 && !watch.done; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      await watch.observe(tester);
    }
    await tester.pumpAndSettle();
    return watch;
  }

  Iterable<String> viewerProblems(SkeletonHandoffWatch watch) sync* {
    for (final snapshot in watch.toJson().single['snapshots'] as List) {
      for (final problem in snapshot['problems'] as List) {
        yield problem['kind'] as String;
      }
    }
  }

  testWidgets('骨架留白的地方不算缺漏', (tester) async {
    final watch = await watchStages(tester, [
      0,
      2,
    ], skeleton: (_) => const SizedBox.shrink());
    expect(watch.sawAny, isTrue);
    expect(watch.findings(), isEmpty);
    expect(viewerProblems(watch), isEmpty);
  });

  testWidgets('載入中骨架變了形要報', (tester) async {
    final watch = await watchStages(tester, [0, 1, 2]);
    expect(watch.findings().single, contains('變了形'));
    expect(viewerProblems(watch), contains('reshaped'));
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

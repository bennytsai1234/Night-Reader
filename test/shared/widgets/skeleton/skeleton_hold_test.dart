// 骨架載入中畫什麼，資料到了就照那個樣子換成內容：資料到的那一刻呼叫端
// 給了照新資料排的骨架，也不換上去（docs/design/loading.md「骨架換場」）。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';

void main() {
  Widget host(Widget child) => MaterialApp(
    theme: buildAppTheme(AppStyle.paper, Brightness.light),
    home: Scaffold(body: child),
  );

  const before = Key('loading-skeleton');
  const after = Key('skeleton-from-data');

  /// 骨架在換場期間每一格都是載入中那一份，從頭到尾沒出現照資料排的那份。
  Future<void> expectHeldUntilRevealed(WidgetTester tester) async {
    var sawSkeleton = false;
    for (var i = 0; i < 120; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(find.byKey(after), findsNothing, reason: '第 $i 格換了形');
      if (find.byKey(before).evaluate().isNotEmpty) sawSkeleton = true;
    }
    expect(sawSkeleton, isTrue, reason: '換場中看得到骨架');
    await tester.pumpAndSettle();
    expect(find.byKey(before), findsNothing);
    expect(find.text('內容'), findsOneWidget);
  }

  testWidgets(
    'SkeletonSwitcher keeps the loading skeleton through the reveal',
    (tester) async {
      Widget switcher({required bool loading, required Key skeleton}) => host(
        SkeletonSwitcher(
          loading: loading,
          skeleton: SkeletonBox(key: skeleton, width: 40, height: 40),
          builder: (_) => const Text('內容'),
        ),
      );
      await tester.pumpWidget(switcher(loading: true, skeleton: before));
      expect(find.byKey(before), findsOneWidget);
      await tester.pumpWidget(switcher(loading: false, skeleton: after));
      expect(find.byKey(after), findsNothing, reason: '資料到的那一格換了形');
      await expectHeldUntilRevealed(tester);

      // 重新載入時照這一次的骨架長回來。
      await tester.pumpWidget(switcher(loading: true, skeleton: after));
      await tester.pump(const Duration(seconds: 1));
      expect(find.byKey(after), findsOneWidget);
    },
  );

  testWidgets(
    'SliverSkeletonSwitcher keeps the loading skeleton through the reveal',
    (tester) async {
      Widget switcher({required bool loading, required Key skeleton}) => host(
        CustomScrollView(
          slivers: [
            SliverSkeletonSwitcher(
              loading: loading,
              skeleton: SkeletonBox(key: skeleton, width: 40, height: 40),
              builder: (_) => const [SliverToBoxAdapter(child: Text('內容'))],
            ),
          ],
        ),
      );
      await tester.pumpWidget(switcher(loading: true, skeleton: before));
      expect(find.byKey(before), findsOneWidget);
      await tester.pumpWidget(switcher(loading: false, skeleton: after));
      expect(find.byKey(after), findsNothing, reason: '資料到的那一格換了形');
      await expectHeldUntilRevealed(tester);
    },
  );
}

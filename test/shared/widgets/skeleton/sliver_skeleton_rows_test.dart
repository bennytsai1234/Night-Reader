import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/widgets/lists/later_row.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton_reveal.dart';
import 'package:night_reader/shared/widgets/skeleton/sliver_skeleton_switcher.dart';

import '../../../support/theme_with.dart';

/// 清單的列在骨架底下分幾幀補（`SliverSkeletonSwitcher.rows`）：補到一半重新
/// 載入、換資料或離開頁面，舊的那一輪作廢。
void main() {
  const rowCount = 11;
  const reveal = SkeletonReveal(
    style: SkeletonRevealStyle.fade,
    duration: Duration(milliseconds: 400),
  );
  const frame = Duration(milliseconds: 8);
  late RowBatch batch;

  setUp(() => batch = RowBatch(first: 2, perFrame: 3));

  Widget host({
    required bool loading,
    String data = '甲',
    int count = rowCount,
  }) => MaterialApp(
    theme: themeWith(AppStyle.paper, Brightness.light, [reveal]),
    home: Scaffold(
      body: CustomScrollView(
        slivers: [
          SliverSkeletonSwitcher(
            loading: loading,
            skeleton: const SizedBox(height: 300, child: Text('骨架')),
            rows: batch,
            builder: (_) => [
              SliverToBoxAdapter(child: Text('$data標題')),
              SliverList.builder(
                itemCount: count,
                itemBuilder: (_, i) => LaterRow(
                  batch: batch,
                  height: 40,
                  child: SizedBox(height: 40, child: Text('$data$i')),
                ),
              ),
            ],
          ),
        ],
      ),
    ),
  );

  int rows(String data) => [
    for (var i = 0; i < 30; i++)
      ...find.text('$data$i', skipOffstage: false).evaluate(),
  ].length;

  /// 骨架還剩多濃；換完、骨架拆掉後是 0。
  double skeleton(WidgetTester tester) {
    final layer = find.ancestor(
      of: find.text('骨架'),
      matching: find.byType(SkeletonRevealLayer),
    );
    return layer.evaluate().isEmpty
        ? 0
        : tester.widget<SkeletonRevealLayer>(layer.first).presence.value;
  }

  /// 資料 [data] 到了，停在列補到一半的那一幀。
  Future<void> untilHalfBuilt(
    WidgetTester tester,
    String data, {
    int count = rowCount,
  }) async {
    await tester.pumpWidget(host(loading: true, data: data, count: count));
    await tester.pumpWidget(host(loading: false, data: data, count: count));
    for (var i = 0; i < 20 && rows(data) == 0; i++) {
      await tester.pump(frame);
    }
    expect(rows(data), 2);
    expect(skeleton(tester), 1);
  }

  /// 一幀幀走到換完：開始淡入時 [data] 的列要已經齊了，一幀最多補 [atMost] 列。
  Future<void> expectReveals(
    WidgetTester tester,
    String data, {
    int count = rowCount,
    int atMost = 3,
  }) async {
    int? atReveal;
    var before = rows(data);
    for (var i = 0; i < 100 && skeleton(tester) > 0; i++) {
      await tester.pump(frame);
      expect(rows(data) - before, lessThanOrEqualTo(atMost));
      before = rows(data);
      if (skeleton(tester) < 1) atReveal ??= rows(data);
    }
    expect(atReveal, count, reason: '開始淡入時列要齊');
    // 淡完的下一幀才拆掉骨架。
    await tester.pump(frame);
    expect(find.text('骨架'), findsNothing, reason: '沒有卡在骨架');
    expect(find.text('$data標題'), findsOneWidget);
  }

  testWidgets('列分幾幀補，補齊才開始淡入', (tester) async {
    await untilHalfBuilt(tester, '甲');
    await expectReveals(tester, '甲');
  });

  testWidgets('補到一半重新載入：一直停在骨架，舊的一輪不換上來', (tester) async {
    await untilHalfBuilt(tester, '甲');
    await tester.pumpWidget(host(loading: true));
    for (var i = 0; i < 30; i++) {
      await tester.pump(frame);
      expect(skeleton(tester), 1, reason: '重新載入後第 $i 幀');
      expect(rows('甲'), 0);
    }
    await tester.pumpWidget(host(loading: false, data: '乙'));
    await expectReveals(tester, '乙');
    expect(rows('甲'), 0);
  });

  testWidgets('補到一半重新載入，新資料馬上就到：照新的一輪補齊才淡入', (tester) async {
    await untilHalfBuilt(tester, '甲');
    await tester.pumpWidget(host(loading: true));
    await tester.pumpWidget(host(loading: false, data: '乙'));
    await expectReveals(tester, '乙');
    expect(rows('甲'), 0);
  });

  testWidgets('補到一半換資料：換上新的，照樣補齊才淡入', (tester) async {
    await untilHalfBuilt(tester, '甲');
    await tester.pumpWidget(host(loading: false, data: '乙'));
    expect(rows('甲'), 0);
    await expectReveals(tester, '乙');
    expect(rows('甲'), 0);
  });

  testWidgets('補到一半換成更長的一份：多出來的列不會等到淡入後才補', (tester) async {
    await untilHalfBuilt(tester, '甲', count: 3);
    await tester.pumpWidget(host(loading: false, data: '乙', count: 20));
    await expectReveals(tester, '乙', count: 20, atMost: 20);
    expect(rows('甲'), 0);
  });

  testWidgets('補到一半離開頁面：不再動作', (tester) async {
    await untilHalfBuilt(tester, '甲');
    await tester.pumpWidget(const SizedBox.shrink());
    for (var i = 0; i < 10; i++) {
      await tester.pump(frame);
    }
    expect(tester.takeException(), isNull);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });
}

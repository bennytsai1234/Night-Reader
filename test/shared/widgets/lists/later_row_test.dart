import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/widgets/lists/later_row.dart';

void main() {
  testWidgets('一整批新的列照順序分幾格建，還沒輪到的先佔位；平常新建的列馬上建', (tester) async {
    final batch = RowBatch(first: 2, perFrame: 3);
    Widget list(int count) => MaterialApp(
      home: Column(
        children: [
          for (var i = 0; i < count; i++)
            LaterRow(
              batch: batch,
              height: 20,
              child: SizedBox(height: 20, child: Text('列$i')),
            ),
        ],
      ),
    );
    Iterable<String?> shown() =>
        tester.widgetList<Text>(find.byType(Text)).map((text) => text.data);

    await tester.pumpWidget(list(1));
    expect(shown(), ['列0']);

    unawaited(batch.begin());
    await tester.pumpWidget(list(8));
    expect(shown(), ['列0', '列1', '列2']);
    expect(tester.getTopLeft(find.byType(LaterRow).last).dy, 140);
    await tester.pump();
    expect(shown(), hasLength(6));
    await tester.pump();
    expect(shown(), [for (var i = 0; i < 8; i++) '列$i']);
    expect(tester.binding.hasScheduledFrame, isFalse);

    await tester.pumpWidget(list(12));
    expect(shown(), hasLength(12));
  });

  testWidgets('限定幾格補完時，列數多就一格多建幾列；第一格畫完就知道還要幾格', (tester) async {
    final batch = RowBatch(first: 2, perFrame: 3, withinFrames: 2);
    Future<List<int>> build(int count) async {
      final frames = batch.begin();
      int shown() => find.byType(Text).evaluate().length;
      await tester.pumpWidget(
        MaterialApp(
          key: UniqueKey(),
          home: Column(
            children: [
              for (var i = 0; i < count; i++)
                LaterRow(
                  batch: batch,
                  height: 20,
                  child: SizedBox(height: 20, child: Text('列$i')),
                ),
            ],
          ),
        ),
      );
      final counts = [shown()];
      for (var left = await frames; left > 0; left--) {
        await tester.pump();
        counts.add(shown());
      }
      return counts;
    }

    expect(await build(2), [2]);
    expect(await build(4), [2, 4]);
    expect(await build(8), [2, 5, 8]);
    expect(await build(14), [2, 8, 14]);
  });

  testWidgets('這一批可以另外給前幾列馬上建，之後的批次照原本的', (tester) async {
    final batch = RowBatch(first: 2, perFrame: 3);
    Future<int> built(String name) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Column(
            key: ValueKey(name),
            children: [
              for (var i = 0; i < 9; i++)
                LaterRow(batch: batch, height: 20, child: Text('列$i')),
            ],
          ),
        ),
      );
      return find.byType(Text).evaluate().length;
    }

    unawaited(batch.begin(first: 5));
    expect(await built('甲'), 5);
    await tester.pumpAndSettle();
    unawaited(batch.begin());
    expect(await built('乙'), 2);
    await tester.pumpAndSettle();
  });

  testWidgets('另外給前幾列、又限定幾格補完：晚建的從給的那一列之後算', (tester) async {
    final batch = RowBatch(first: 2, perFrame: 1, withinFrames: 2);
    final frames = batch.begin(first: 5);
    await tester.pumpWidget(
      MaterialApp(
        home: Column(
          children: [
            for (var i = 0; i < 11; i++)
              LaterRow(batch: batch, height: 20, child: Text('列$i')),
          ],
        ),
      ),
    );
    final rows = find.byType(Text);
    expect(rows, findsNWidgets(5));
    expect(await frames, 2);
    await tester.pump();
    expect(rows, findsNWidgets(8));
    await tester.pump();
    expect(rows, findsNWidgets(11));
  });

  testWidgets('系統關閉動畫時一次建完，不讓空位一格一格補滿', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final batch = RowBatch(first: 2, perFrame: 3);
    unawaited(batch.begin());
    await tester.pumpWidget(
      MaterialApp(
        home: Column(
          children: [
            for (var i = 0; i < 8; i++)
              LaterRow(batch: batch, height: 20, child: Text('列$i')),
          ],
        ),
      ),
    );
    expect(find.byType(Text), findsNWidgets(8));
  });

  testWidgets('手機開著無障礙服務時照樣分幾格建，建完每一列讀屏都拿得到', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(accessibleNavigation: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final semantics = tester.ensureSemantics();
    final batch = RowBatch(first: 2, perFrame: 3);
    unawaited(batch.begin());
    await tester.pumpWidget(
      MaterialApp(
        home: Column(
          children: [
            for (var i = 0; i < 8; i++)
              LaterRow(batch: batch, height: 20, child: Text('列$i')),
          ],
        ),
      ),
    );
    expect(find.byType(Text), findsNWidgets(2));
    await tester.pumpAndSettle();
    for (var i = 0; i < 8; i++) {
      expect(find.semantics.byLabel('列$i'), findsOne, reason: '列$i');
    }
    semantics.dispose();
  });
}

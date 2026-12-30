import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/widgets/glass/glass_segmented.dart';
import 'package:night_reader/shared/widgets/lists/grouped_labeled_row.dart';

import '../../../support/tap_reach.dart';

void main() {
  testWidgets('a segmented control in a labeled row is tappable over the '
      "row's whole 48 height", (tester) async {
    final changes = <int>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              GroupedLabeledRow(
                label: '對比',
                child: GlassSegmented<int>(
                  expand: false,
                  segments: const [GlassSegment(0, '標準'), GlassSegment(1, '高')],
                  selected: 0,
                  onChanged: changes.add,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    final row = tester.getRect(find.byType(GroupedLabeledRow));
    final track = tester.getRect(find.byType(GlassSegmented<int>));
    expect(row.height, 48);
    expect(track.height, GlassSegmented.trackHeight);

    final control = find.byType(GlassSegmented<int>);
    final far = reach(tester, track, control, max: 12);
    expect(far.top, closeTo(6, 0.5));
    expect(far.bottom, closeTo(6, 0.5));

    await tester.tapAt(Offset(track.right - 10, row.top + 1));
    await tester.pumpAndSettle();
    expect(changes, [1]);
  });

  testWidgets('字大到標籤右邊放不下時分段排到下一行整排寬，每段至少 44', (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final changes = <int>[];
    Widget page(double scale) => MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(textScaler: TextScaler.linear(scale)),
        child: Scaffold(
          body: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                GroupedLabeledRow(
                  label: '玻璃效果',
                  child: GlassSegmented<int>(
                    expand: false,
                    segments: const [
                      GlassSegment(0, '實色'),
                      GlassSegment(1, '霧面'),
                      GlassSegment(2, '玻璃'),
                      GlassSegment(3, '通透'),
                    ],
                    selected: 0,
                    onChanged: changes.add,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    await tester.pumpWidget(page(1));
    var title = tester.getRect(find.text('玻璃效果'));
    var track = tester.getRect(find.byType(GlassSegmented<int>));
    expect(track.left, greaterThan(title.right));

    await tester.pumpWidget(page(2));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final row = tester.getRect(find.byType(GroupedLabeledRow));
    title = tester.getRect(find.text('玻璃效果'));
    track = tester.getRect(find.byType(GlassSegmented<int>));
    expect(track.top, greaterThanOrEqualTo(title.bottom));
    expect(track.left, title.left);
    expect(track.right, row.right - (title.left - row.left));
    expect((track.width - 4) / 4, greaterThanOrEqualTo(44));
    for (final (index, label) in ['實色', '霧面', '玻璃', '通透'].indexed) {
      for (final dx in [-21.75, 21.75]) {
        changes.clear();
        await tester.tapAt(tester.getCenter(find.text(label)) + Offset(dx, 0));
        await tester.pumpAndSettle();
        expect(changes, index == 0 ? isEmpty : [index], reason: '$label $dx');
      }
    }
  });
}

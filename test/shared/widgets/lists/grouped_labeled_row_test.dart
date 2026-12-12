import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/widgets/glass/glass_segmented.dart';
import 'package:night_reader/shared/widgets/lists/grouped_labeled_row.dart';

import '../../../support/tap_reach.dart';

void main() {
  testWidgets('a segmented control in a labeled row is tappable over the '
      "row's whole 44 height", (tester) async {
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
    expect(row.height, 44);
    expect(track.height, GlassSegmented.trackHeight);

    final control = find.byType(GlassSegmented<int>);
    final far = reach(tester, track, control, max: 12);
    expect(far.top, closeTo(4, 0.5));
    expect(far.bottom, closeTo(4, 0.5));

    await tester.tapAt(Offset(track.right - 10, row.top + 1));
    await tester.pumpAndSettle();
    expect(changes, [1]);
  });
}

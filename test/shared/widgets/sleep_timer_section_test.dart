import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/playback/sleep_timer.dart';
import 'package:night_reader/shared/widgets/glass/glass_segmented.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/sleep_timer_section.dart';

import '../../support/tap_reach.dart';

void main() {
  testWidgets('the timer options reach 44 tall around their 36 tall track', (
    tester,
  ) async {
    final timer = SleepTimer(onExpired: () {});
    addTearDown(timer.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: GroupedContent(child: SleepTimerSection(timer: timer)),
          ),
        ),
      ),
    );
    final options = find.byType(GlassSegmented<SleepTimerOption>);
    final track = tester.getRect(options);
    expect(track.height, GlassSegmented.trackHeight);

    final far = reach(tester, track, options, max: 12);
    expect(far.top, closeTo(4, 0.5));
    expect(far.bottom, closeTo(4, 0.5), reason: '下面沒有別的東西時，往下也接得住');
  });
}

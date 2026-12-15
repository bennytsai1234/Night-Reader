import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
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
    expect(far.bottom, closeTo(4, 0.5), reason: '往下到自訂列之前也接得住');
  });

  testWidgets('輸入原值或加減會選用自訂，取消不改，播放中的兩邊共用倒數', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final timer = SleepTimer(onExpired: () {});
    final other = SleepTimer(onExpired: () {});
    addTearDown(timer.dispose);
    addTearDown(other.dispose);
    timer.sync(active: true, running: true);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(width: 329, child: SleepTimerSection(timer: timer)),
          ),
        ),
      ),
    );
    Future<void> tap(String text) async {
      await tester.tap(find.text(text));
      await tester.pumpAndSettle();
    }

    await tap('15');
    await tap('30 分鐘');
    await tap('取消');
    expect(timer.option, SleepTimerOption.minutes15);
    await tap('30 分鐘');
    await tap('確定');
    expect(other.option, SleepTimerOption.custom);
    expect(timer.remaining, isNotNull);
    await tap('關閉');
    await tester.tap(find.byIcon(Icons.add_rounded));
    await tester.pumpAndSettle();
    expect(other.duration, const Duration(minutes: 31));
    await tap('31 分鐘');
    await tester.enterText(find.byType(TextField), '180');
    await tap('確定');
    expect(other.customMinutes, 180);
    await tap('關閉');
    expect(timer.remaining, isNull);
    await tap('自訂');
    expect(timer.duration, const Duration(minutes: 180));
    timer.sync(active: false, running: false);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

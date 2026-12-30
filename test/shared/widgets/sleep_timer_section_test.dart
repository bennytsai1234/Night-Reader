import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:night_reader/core/playback/sleep_timer.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/glass/glass_segmented.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/lists/number_stepper_row.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';
import 'package:night_reader/shared/widgets/sleep_timer_section.dart';

import '../../support/tap_reach.dart';

/// 只觀察畫面排的秒、分鐘更新；播放本身的 15 分鐘定時照跑。
Future<void> _watchDisplayTimers(Future<void> Function(Iterable<Timer>) run) {
  final timers = <Timer>[];
  Timer record(Duration duration, Timer timer) {
    if (duration > Duration.zero && duration <= const Duration(minutes: 1)) {
      timers.add(timer);
    }
    return timer;
  }

  return runZoned(
    () => run(timers.where((timer) => timer.isActive)),
    zoneSpecification: ZoneSpecification(
      createTimer: (self, parent, zone, duration, callback) =>
          record(duration, parent.createTimer(zone, duration, callback)),
      createPeriodicTimer: (self, parent, zone, duration, callback) => record(
        duration,
        parent.createPeriodicTimer(zone, duration, callback),
      ),
    ),
  );
}

Widget _displays(SleepTimer timer, {bool visible = true}) => MaterialApp(
  home: Scaffold(
    body: TickerMode(
      enabled: visible,
      child: Column(
        children: [
          SleepTimerSection(timer: timer),
          SleepTimerButton(
            timer: timer,
            tooltip: '定時',
            tint: Colors.white,
            color: Colors.black,
            accent: Colors.blue,
            accentMuted: Colors.blueGrey,
            onPressed: () {},
          ),
        ],
      ),
    ),
  ),
);

void main() {
  testWidgets('沒開始、關閉或暫停倒數時，面板和按鈕都不排更新', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final timer = SleepTimer(onExpired: () {}, now: tester.binding.clock.now);
    addTearDown(timer.dispose);
    await _watchDisplayTimers((active) async {
      await tester.pumpWidget(_displays(timer));
      expect(active, isEmpty);
      await timer.choose(SleepTimerOption.minutes15);
      await tester.pump();
      expect(active, isEmpty);
      timer.sync(active: true, running: true);
      await tester.pump(const Duration(seconds: 2));
      expect(find.text('14:58'), findsOneWidget);
      expect(active, hasLength(2));
      timer.sync(active: true, running: false);
      await tester.pump(const Duration(minutes: 2));
      expect(active, isEmpty);
      expect(find.text('14:58'), findsOneWidget);
      timer.sync(active: true, running: true);
      await tester.pump(const Duration(seconds: 58));
      expect(find.text('14:00'), findsOneWidget);
      expect(find.text('14分'), findsOneWidget);
      await timer.choose(SleepTimerOption.off);
      await tester.pump();
      expect(active, isEmpty);
      expect(find.text('14分'), findsNothing);
    });
  });

  testWidgets('遮住或回背景時只停顯示，露出來補時間，背景照樣到期', (tester) async {
    SharedPreferences.setMockInitialValues({});
    var expired = 0;
    final timer = SleepTimer(
      onExpired: () => expired++,
      now: tester.binding.clock.now,
    );
    addTearDown(timer.dispose);
    await timer.choose(SleepTimerOption.minutes15);
    timer.sync(active: true, running: true);
    await _watchDisplayTimers((active) async {
      await tester.pumpWidget(_displays(timer));
      expect(active, hasLength(2));
      await tester.pumpWidget(_displays(timer, visible: false));
      expect(active, isEmpty);
      await tester.pump(const Duration(seconds: 65));
      await tester.pumpWidget(_displays(timer));
      expect(find.text('13:55'), findsOneWidget);
      expect(find.text('14分'), findsOneWidget);
      expect(active, hasLength(2));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      expect(active, isEmpty);
      await tester.pump(const Duration(seconds: 70));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(find.text('12:45'), findsOneWidget);
      expect(find.text('13分'), findsOneWidget);
      expect(active, hasLength(2));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump(const Duration(minutes: 12, seconds: 45));
      expect(expired, 1);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(find.text('13分'), findsNothing);
      expect(active, isEmpty);
    });
  });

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

    // 往下只到「自訂」那一列的控件為止，不足的往上補；每一段都量，只量中間
    // 會漏掉正下方有控件的那幾段。
    for (final option in SleepTimerOption.values) {
      if (option == SleepTimerOption.custom) continue;
      final label = tester.getRect(find.text(option.label));
      final column = Rect.fromLTRB(
        label.left,
        track.top,
        label.right,
        track.bottom,
      );
      final far = reach(tester, column, options, max: 12);
      expect(
        column.height + far.top + far.bottom,
        greaterThanOrEqualTo(43.5),
        reason: '「${option.label}」$far',
      );
    }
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

  testWidgets('「自訂」和步進鈕、分鐘數一樣高、上下切齊，點擊範圍仍是 44', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final timer = SleepTimer(onExpired: () {});
    addTearDown(timer.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(width: 329, child: SleepTimerSection(timer: timer)),
          ),
        ),
      ),
    );
    final custom = find.byType(GlassSegmented<bool>);
    final pill = tester.getRect(custom);
    // 步進鈕看得到的圓。
    final step = tester.getRect(
      find
          .ancestor(
            of: find.byIcon(Icons.add_rounded),
            matching: find.byType(DecoratedBox),
          )
          .first,
    );
    expect(pill.height, step.height);
    expect(pill.top, step.top);
    final far = reach(tester, pill, custom, max: 12);
    expect(far.top, closeTo(6, 0.5));
    expect(far.bottom, closeTo(6, 0.5));
  });

  testWidgets('字放大後每個選項都看得完整、一樣寬，分兩排也都點得到，骨架同高', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final timer = SleepTimer(onExpired: () {});
    addTearDown(timer.dispose);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final options = [
      for (final option in SleepTimerOption.values)
        if (option != SleepTimerOption.custom) option,
    ];
    for (final (width, scale, runs) in [
      (326.0, 1.0, 1),
      // 一排六段時每段要有 44：軌道內縮共 4，268 是最窄的一排寬度。
      (268.0, 1.0, 1),
      (267.0, 1.0, 2),
      (256.0, 1.0, 2),
      (326.0, 2.0, 2),
      (256.0, 1.6, 2),
      (256.0, 2.0, 2),
    ]) {
      final reason = '寬 $width、字級 $scale';
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      final section = SleepTimerSection(timer: timer);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: Center(
                child: SizedBox(
                  width: width + AppGrouped.rowPadding * 2,
                  child: GroupedContent(child: section),
                ),
              ),
            ),
          ),
        ),
      );
      final tracks = find.byType(GlassSegmented<SleepTimerOption>);
      expect(tracks, findsNWidgets(runs), reason: reason);

      final cell = (width - 4) / (options.length ~/ runs); // 軌道左右各內縮 2。
      for (final label in [for (final o in options) o.label, '自訂']) {
        final text = find.text(label);
        final paragraph = tester.renderObject<RenderBox>(text);
        final shown = tester.getRect(text);
        expect(
          paragraph.size.width,
          greaterThanOrEqualTo(
            paragraph.getMaxIntrinsicWidth(double.infinity) - 0.5,
          ),
          reason: '「$label」沒有被切，$reason',
        );
        expect(shown.width, lessThanOrEqualTo(cell), reason: '「$label」$reason');
      }

      // 每一段往上往下補的點擊範圍合起來有 44：第二排緊接著加減鈕。
      if (runs > 1) {
        for (var i = 0; i < runs; i++) {
          final track = tracks.at(i);
          final rect = tester.getRect(track);
          final far = reach(tester, rect, track, max: 12);
          expect(
            rect.height + far.top + far.bottom,
            greaterThanOrEqualTo(43),
            reason: '第 ${i + 1} 排，$far，$reason',
          );
        }
      }
      for (final option in options) {
        await tester.tap(find.text(option.label));
        await tester.pumpAndSettle();
        expect(timer.option, option, reason: reason);
      }
      await tester.tap(find.text('自訂'));
      await tester.pumpAndSettle();
      expect(timer.option, SleepTimerOption.custom, reason: reason);
      expect(tester.takeException(), isNull, reason: reason);

      final shape = GroupedItemShape.of(
        section,
        context: tester.element(find.byType(SleepTimerSection)),
        width: width,
      );
      expect(
        shape.height,
        moreOrLessEquals(
          tester.getSize(find.byType(SleepTimerSection)).height,
          epsilon: 0.5,
        ),
        reason: '骨架，$reason',
      );
    }
  });

  testWidgets('窄螢幕上按選項中心左右 21.75，選到的還是它', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final timer = SleepTimer(onExpired: () {});
    addTearDown(timer.dispose);
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1;
    for (final screen in [320.0, 360.0]) {
      tester.view.physicalSize = Size(screen, 720);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Padding(
              // 面板的左右邊距。
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: SleepTimerSection.card(timer),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      for (final option in SleepTimerOption.values) {
        if (option == SleepTimerOption.custom) continue;
        for (final dx in [-21.75, 21.75]) {
          await timer.choose(
            option == SleepTimerOption.off
                ? SleepTimerOption.minutes15
                : SleepTimerOption.off,
          );
          await tester.pumpAndSettle();
          await tester.tapAt(
            tester.getCenter(find.text(option.label)) + Offset(dx, 0),
          );
          await tester.pumpAndSettle();
          expect(
            timer.option,
            option,
            reason: '寬 $screen「${option.label}」偏 $dx',
          );
        }
      }
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('字放大、選項分兩排時倒數自己一行，看得完整，骨架同高', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final timer = SleepTimer(onExpired: () {});
    addTearDown(timer.dispose);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    timer.sync(active: true, running: true);
    await timer.choose(SleepTimerOption.minutes15);
    for (final (width, scale, below) in [
      (326.0, 1.0, false),
      (326.0, 2.0, true),
      (296.0, 1.6, true),
      (256.0, 2.0, true),
    ]) {
      final reason = '寬 $width、字級 $scale';
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      final section = SleepTimerSection(timer: timer);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: Center(
                child: SizedBox(width: width, child: section),
              ),
            ),
          ),
        ),
      );
      final countdown = find.textContaining(RegExp(r'^1[45]:\d\d$'));
      final shown = tester.getRect(countdown);
      final minutes = tester.getRect(find.byType(NumberStepperRow));
      expect(shown.top >= minutes.bottom, below, reason: reason);
      if (below) {
        final box = tester.renderObject<RenderBox>(countdown);
        expect(shown.width, box.size.width, reason: '沒有縮小，$reason');
      }
      final shape = GroupedItemShape.of(
        section,
        context: tester.element(find.byType(SleepTimerSection)),
        width: width,
      );
      expect(
        shape.height,
        moreOrLessEquals(
          tester.getSize(find.byType(SleepTimerSection)).height,
          epsilon: 0.5,
        ),
        reason: '骨架，$reason',
      );
    }
    timer.sync(active: false, running: false);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

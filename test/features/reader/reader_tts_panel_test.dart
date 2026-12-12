import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/playback/sleep_timer.dart';
import 'package:night_reader/features/reader/features/settings/reader_settings_controller.dart';
import 'package:night_reader/features/reader/features/tts/reader_tts_phase.dart';
import 'package:night_reader/features/reader/features/tts/reader_tts_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeTts extends ChangeNotifier implements ReaderTtsSheetController {
  _FakeTts(this.phase);

  @override
  ReaderTtsPhase phase;

  int stopped = 0;

  @override
  late final SleepTimer sleepTimer = SleepTimer(onExpired: () {});

  @override
  double get rate => 1;

  @override
  double get pitch => 1;

  @override
  Future<void> toggle() async {}

  @override
  Future<void> stop() async => stopped++;

  @override
  Future<void> setRate(double value) async {}

  @override
  Future<void> setPitch(double value) async {}

  @override
  void dispose() {
    sleepTimer.dispose();
    super.dispose();
  }
}

void main() {
  late ReaderSettingsController settings;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final getIt = GetIt.instance;
    if (getIt.isRegistered<SharedPreferences>()) {
      getIt.unregister<SharedPreferences>();
    }
    getIt.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
    settings = ReaderSettingsController();
  });

  tearDown(() {
    settings.dispose();
    GetIt.instance.reset();
  });

  Future<void> pumpPanel(WidgetTester tester, _FakeTts tts) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ReaderTtsPanel(tts: tts, settings: settings),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('第一組只有播放列與結束朗讀，沒有上一句、下一句', (tester) async {
    for (final phase in ReaderTtsPhase.values) {
      final tts = _FakeTts(phase);
      addTearDown(tts.dispose);
      await pumpPanel(tester, tts);

      expect(find.text('上一句'), findsNothing, reason: '$phase');
      expect(find.text('下一句'), findsNothing, reason: '$phase');
      final play = tester
          .getTopLeft(
            find.text(switch (phase) {
              ReaderTtsPhase.idle => '開始朗讀',
              ReaderTtsPhase.reading => '暫停朗讀',
              ReaderTtsPhase.paused => '繼續朗讀',
            }),
          )
          .dy;
      expect(tester.getTopLeft(find.text('結束朗讀')).dy, greaterThan(play));
    }
  });

  testWidgets('沒在朗讀時結束朗讀灰著，朗讀中與暫停中按了交給控制器', (tester) async {
    final idle = _FakeTts(ReaderTtsPhase.idle);
    addTearDown(idle.dispose);
    await pumpPanel(tester, idle);
    await tester.tap(find.text('結束朗讀'));
    await tester.pump();
    expect(idle.stopped, 0);

    for (final phase in [ReaderTtsPhase.reading, ReaderTtsPhase.paused]) {
      final tts = _FakeTts(phase);
      addTearDown(tts.dispose);
      await pumpPanel(tester, tts);
      await tester.tap(find.text('結束朗讀'));
      await tester.pump();
      expect(tts.stopped, 1, reason: '$phase');
    }
  });
}

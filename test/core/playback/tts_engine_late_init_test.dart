import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/playback/tts_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 系統的朗讀服務開得慢（開機後第一次、引擎剛更新）：初始化等過時限先當成
/// 開不起來，外掛把呼叫排著等它，之後連上了就算開好，下一次按朗讀照常念，
/// 不一直提示「沒有可用的朗讀引擎」到重開 App。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('flutter_tts');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  /// 測試用的等待上限，比 [TTSService.engineReplyWait] 短很多。
  const wait = Duration(milliseconds: 500);

  Completer<List<String>>? hangLanguages;
  final spoken = <String>[];

  /// 等 [future] 完成，最多三秒；沒完成就照現在的狀態繼續斷言。
  Future<void> settle(Future<void> future) async {
    await Future.any([
      future,
      Future<void>.delayed(const Duration(seconds: 3)),
    ]);
  }

  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    GetIt.instance.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'getLanguages':
          final hanging = hangLanguages;
          if (hanging != null) return hanging.future;
          return <String>['zh-TW'];
        case 'getEngines' || 'getVoices':
          return <Object>[];
        case 'speak':
          spoken.add(call.arguments as String);
          return 1;
      }
      return 1;
    });
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => Directory.systemTemp.path,
    );
  });
  tearDownAll(() {
    messenger.setMockMethodCallHandler(channel, null);
    GetIt.instance.reset();
  });

  setUp(() => TTSService.debugEngineReplyWait = wait);
  tearDown(() => TTSService.debugEngineReplyWait = null);

  test('a slow engine connecting late reads on the next press', () async {
    hangLanguages = Completer<List<String>>();
    final failures = <TtsFailure>[];
    final subscription = TTSService().failures.listen(failures.add);

    await settle(TTSService().speak('甲。'));
    await pumpEventQueue();
    expect(failures, [TtsFailure.engine]);
    expect(spoken, isEmpty);

    // 系統的朗讀服務這時才連上，排著的初始化跑完。
    hangLanguages!.complete(<String>['zh-TW']);
    hangLanguages = null;
    await Future<void>.delayed(const Duration(milliseconds: 100));
    await pumpEventQueue();
    failures.clear();

    await settle(TTSService().speak('乙。'));
    await pumpEventQueue();

    expect(failures, isEmpty);
    expect(spoken, ['乙。']);
    expect(TTSService().isPlaying, isTrue);
    await subscription.cancel();
  });
}

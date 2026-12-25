import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/playback/tts_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 念完的通知帶著那一句送去引擎的序號，閱讀器才分得出是不是現在這一句；
/// 停止之後才到的念完不算。念到每個字也通知一次，畫面跟著朗讀時靠它補跟。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('flutter_tts');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    GetIt.instance.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'getLanguages':
          return <String>['zh-TW'];
        case 'getEngines' || 'getVoices':
          return <Object>[];
      }
      return 1;
    });
  });
  tearDownAll(() {
    messenger.setMockMethodCallHandler(channel, null);
    GetIt.instance.reset();
  });

  /// 引擎說現在這一句念完了。
  Future<void> finishSentence() => messenger.handlePlatformMessage(
    channel.name,
    channel.codec.encodeMethodCall(const MethodCall('speak.onComplete', true)),
    (_) {},
  );

  test('a completion carries the id the sentence was spoken with', () async {
    final completions = <int>[];
    final subscription = TTSService().completions.listen(completions.add);

    await TTSService().speak('甲。', speechId: 7);
    await finishSentence();
    await pumpEventQueue();

    expect(completions, [7]);
    expect(TTSService().isPlaying, isFalse);
    await subscription.cancel();
  });

  test('a completion that arrives after stopping is not reported', () async {
    final completions = <int>[];
    final subscription = TTSService().completions.listen(completions.add);

    await TTSService().speak('甲。', speechId: 3);
    await TTSService().stop();
    await finishSentence();
    await pumpEventQueue();

    expect(completions, isEmpty);
    await subscription.cancel();
  });

  test('each word the engine reports notifies listeners', () async {
    await TTSService().speak('甲乙。', speechId: 5);
    var notified = 0;
    void count() => notified++;
    TTSService().addListener(count);
    addTearDown(() => TTSService().removeListener(count));

    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(
        const MethodCall('speak.onProgress', <String, String>{
          'text': '甲乙。',
          'start': '1',
          'end': '2',
          'word': '乙',
        }),
      ),
      (_) {},
    );

    expect(notified, 1);
  });
}

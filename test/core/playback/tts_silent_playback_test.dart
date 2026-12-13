import 'dart:async';
import 'dart:io';

import 'package:audio_service_platform_interface/audio_service_platform_interface.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/playback/system_playback.dart';
import 'package:night_reader/core/playback/tts_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 開媒體工作階段時一直不回應的系統。
class _SilentAudioPlatform extends AudioServicePlatform {
  final _never = Completer<void>();

  @override
  void setHandlerCallbacks(AudioHandlerCallbacks callbacks) {}

  @override
  Future<void> configure(ConfigureRequest request) => _never.future;
}

/// 系統一直不回應媒體工作階段時，第一次按朗讀最多等
/// [SystemPlayback.launchWait] 就照樣念，不停在「朗讀中」卻沒有聲音。另一個
/// 檔案：audio_service 一個程序只能開一次。用真的時間：開引擎與開工作階段
/// 途中有真的檔案讀寫，假時間推不動它們。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('silent system playback does not hold the first sentence', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    GetIt.instance.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
    addTearDown(GetIt.instance.reset);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final spoken = <String>[];
    messenger.setMockMethodCallHandler(const MethodChannel('flutter_tts'), (
      call,
    ) async {
      switch (call.method) {
        case 'getLanguages':
          return <String>['zh-TW'];
        case 'getEngines' || 'getVoices':
          return <Object>[];
        case 'speak':
          spoken.add(call.arguments as String);
      }
      return 1;
    });
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => Directory.systemTemp.path,
    );
    AudioServicePlatform.instance = _SilentAudioPlatform();

    unawaited(TTSService().speak('甲。'));
    final deadline = DateTime.now().add(
      SystemPlayback.launchWait + const Duration(seconds: 3),
    );
    while (spoken.isEmpty && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }

    expect(spoken, ['甲。']);
    expect(TTSService().isPlaying, isTrue);
  });
}

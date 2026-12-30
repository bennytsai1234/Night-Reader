import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/playback/tts_service.dart';
import 'package:night_reader/features/settings/tts_settings_page.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 「朗讀與語音」在朗讀引擎開好之前就打開時，引擎開好後選單跟著更新，
/// 顯示保存的引擎（原本只有開 App 時開引擎，頁面打開時一定已經開好）。
void main() {
  testWidgets('the 朗讀與語音 page shows the saved engine once the engine is up', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      PreferKey.ttsEngine: 'com.google.android.tts',
    });
    GetIt.instance.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
    addTearDown(GetIt.instance.reset);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    // 朗讀服務在頁面打開之後才回應（例如開 App 時等超過上限）。
    final engineUp = Completer<void>();
    messenger.setMockMethodCallHandler(const MethodChannel('flutter_tts'), (
      call,
    ) async {
      switch (call.method) {
        case 'getLanguages':
          await engineUp.future;
          return <String>['zh-TW'];
        case 'getEngines':
          return <Map<String, String>>[
            {'name': 'com.google.android.tts', 'label': 'Google 語音'},
          ];
        case 'getVoices':
          return <Map<String, String>>[
            for (var i = 0; i < 200; i++) {'name': '音色$i', 'locale': 'zh-TW'},
          ];
      }
      return 1;
    });

    // 開 App 時開始開引擎：保存的語速讀好了，停在等朗讀服務。
    final starting = TTSService().init();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.values.first, Brightness.dark),
        home: const TtsSettingsPage(),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Google 語音'), findsNothing, reason: '引擎還沒開好');

    engineUp.complete();
    await tester.runAsync(() => starting);
    await tester.pumpAndSettle();
    expect(find.text('Google 語音'), findsOneWidget);

    // 幾百個音色：進場換上內容的每一幀只建幾列，不整組擠在一起。
    var rows = 0;
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, _) {
      if (element.widget is GroupedCheckRow) rows++;
    };
    addTearDown(() => debugOnRebuildDirtyWidget = previous);
    await tester.tap(find.text('音色'));
    final perFrame = <int>[];
    for (var i = 0; i < 120; i++) {
      rows = 0;
      await tester.pump(const Duration(milliseconds: 16));
      perFrame.add(rows);
    }
    debugOnRebuildDirtyWidget = previous;
    expect(find.byType(GroupedCheckRow), findsWidgets);
    expect(perFrame, everyElement(lessThanOrEqualTo(3)), reason: '$perFrame');
  });
}

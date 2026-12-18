import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/sync/settings_sync.dart';
import 'package:night_reader/features/settings/launch_screen_theme_sync.dart';
import 'package:night_reader/features/settings/settings_provider.dart';
import 'package:night_reader/features/settings/theme_settings_provider.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _res = 'android/app/src/main/res';

String _hex(Color color) =>
    '#${(color.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';

String _capitalized(String name) => name[0].toUpperCase() + name.substring(1);

/// 深色書架可能的底色：純黑，加上底色不是純黑的深色風格。
Map<String, Color> _darkBackgrounds() => {
  'black': const Color(0xFF000000),
  for (final style in AppStyle.values)
    if (style.dark.background != const Color(0xFF000000))
      style.name: style.dark.background,
};

void main() {
  group('LaunchScreenThemeSync', () {
    const channel = MethodChannel('night_reader/launch_screen');
    late List<Map<Object?, Object?>> calls;
    late Future<bool> Function() reply;
    late ThemeSettingsProvider themeSettings;
    late SettingsProvider settings;
    late SharedPreferences prefs;

    setUp(() {
      calls = [];
      reply = () async => true;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method != 'setTheme') throw MissingPluginException();
            calls.add(call.arguments as Map<Object?, Object?>);
            return reply();
          });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    Future<void> pumpSync(
      WidgetTester tester, [
      Map<String, Object> stored = const {},
    ]) async {
      SharedPreferences.setMockInitialValues(stored);
      prefs = await SharedPreferences.getInstance();
      GetIt.instance.registerSingleton<SharedPreferences>(prefs);
      addTearDown(GetIt.instance.reset);
      themeSettings = ThemeSettingsProvider();
      settings = SettingsProvider();
      addTearDown(themeSettings.dispose);
      addTearDown(settings.dispose);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: themeSettings),
            ChangeNotifierProvider.value(value: settings),
          ],
          child: const LaunchScreenThemeSync(child: SizedBox()),
        ),
      );
    }

    Future<void> resume(WidgetTester tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
    }

    testWidgets('啟動時送一次，風格、純黑或深淺改了再送，其他設定改了不送', (tester) async {
      await pumpSync(tester);
      expect(calls.single, {
        'light': 'kraft',
        'dark': 'black',
        'mode': 'dark',
        'lightColor': 0xFFF6E5C8,
        'darkColor': 0xFF000000,
      });

      themeSettings.setStyle(Brightness.light, AppStyle.paper);
      await tester.pump();
      expect(calls.last['light'], 'paper');
      expect(calls.last['lightColor'], 0xFFDFD9CB);
      themeSettings.setStyle(Brightness.dark, AppStyle.tea);
      await tester.pump();
      expect(calls, hasLength(2), reason: '純黑開著時換深色風格，深色底仍是純黑');
      themeSettings.setPureBlack(false);
      await tester.pump();
      expect(calls.last['dark'], 'tea');
      expect(calls.last['darkColor'], 0xFF1B140D);
      settings.setThemeMode(ThemeMode.system);
      await tester.pump();
      expect(calls.last['mode'], 'system');
      themeSettings.setContrast(AppContrast.higher);
      await tester.pump();
      expect(
        calls.last['lightColor'],
        themeSettings.paletteFor(Brightness.light).background.toARGB32(),
      );
      expect(calls.last['lightColor'], isNot(0xFFDFD9CB));
      themeSettings.setGlassStrength(GlassStrength.values.last);
      themeSettings.setTextStyle(Brightness.light, AppStyle.tea);
      await resume(tester);
      expect(calls, hasLength(5));
    });

    testWidgets('送出的淺色、深色底色等於 App 當下風格的頁面底色，換風格後跟著換', (tester) async {
      int pageColor(Brightness brightness) => buildAppTheme(
        themeSettings.styleFor(brightness),
        brightness,
        textStyle: themeSettings.textStyleFor(brightness),
        contrast: themeSettings.contrast,
        accent: themeSettings.accent,
        pureBlack: themeSettings.pureBlack,
      ).scaffoldBackgroundColor.toARGB32();

      void expectPageColors() {
        expect(calls.last['lightColor'], pageColor(Brightness.light));
        expect(calls.last['darkColor'], pageColor(Brightness.dark));
      }

      await pumpSync(tester, {
        PreferKey.lightStyle: AppStyle.paper.name,
        PreferKey.darkStyle: AppStyle.tea.name,
        PreferKey.pureBlack: false,
      });
      expectPageColors();
      expect(calls.last['darkColor'], isNot(0xFF000000));

      themeSettings
        ..setStyle(Brightness.light, AppStyle.bamboo)
        ..setStyle(Brightness.dark, AppStyle.kraft)
        ..setContrast(AppContrast.higher);
      await tester.pump();
      expect(calls.last['light'], 'bamboo');
      expect(calls.last['dark'], 'kraft');
      expectPageColors();
    });

    testWidgets('另一台同步深淺與風格時，一次送出完整的新配色', (tester) async {
      await pumpSync(tester, {PreferKey.themeMode: 'light'});
      expect(calls.single['mode'], 'light');
      await prefs.setString(PreferKey.themeMode, 'system');
      await prefs.setString(PreferKey.lightStyle, 'paper');
      await prefs.setString(PreferKey.darkStyle, 'tea');
      await prefs.setBool(PreferKey.pureBlack, false);
      SettingsSync.applied.value++;
      await tester.pump();
      expect(calls, hasLength(2));
      expect(calls.last, {
        'light': 'paper',
        'dark': 'tea',
        'mode': 'system',
        'lightColor': 0xFFDFD9CB,
        'darkColor': 0xFF1B140D,
      });
    });

    testWidgets('送色失敗時回前景補送，成功後不重送', (tester) async {
      reply = () async => false;
      await pumpSync(tester);
      expect(calls, hasLength(1));
      reply = () async => throw PlatformException(code: 'failed');
      await resume(tester);
      reply = () async => throw MissingPluginException();
      await resume(tester);
      reply = () async => true;
      await resume(tester);
      await resume(tester);
      expect(calls, hasLength(4));
      expect(calls, everyElement(equals(calls.first)));
    });

    testWidgets('手機尚未回覆時連續換色，只接著送最後選的顏色', (tester) async {
      final gate = Completer<bool>();
      reply = () => gate.future;
      await pumpSync(tester);
      themeSettings.setStyle(Brightness.light, AppStyle.tea);
      await tester.pump();
      themeSettings.setStyle(Brightness.light, AppStyle.paper);
      settings.setThemeMode(ThemeMode.light);
      await tester.pump();
      expect(calls, hasLength(1));
      gate.complete(true);
      await tester.pump();
      expect(calls, hasLength(2));
      expect(calls.last['light'], 'paper');
      expect(calls.last['mode'], 'light');
    });

    Future<void> prepare(WidgetTester tester) =>
        LaunchScreenThemeSync.prepareNextLaunch(
          tester.element(find.byType(SizedBox)),
        );

    testWidgets('還原舊版共用風格時只替下次開啟備色，等手機回覆才完成', (tester) async {
      await pumpSync(tester, {
        PreferKey.lightStyle: 'tea',
        PreferKey.darkStyle: 'bamboo',
      });
      await prefs.setString(PreferKey.sharedStyle, 'paper');
      await prefs.setBool(PreferKey.pureBlack, false);
      await prefs.setString(PreferKey.themeMode, 'light');
      await prefs.setString(PreferKey.layerContrast, 'high');
      final gate = Completer<bool>();
      reply = () => gate.future;
      bool done = false;
      final prepared = prepare(tester).then((_) => done = true);
      await tester.pump();
      expect(done, isFalse);
      expect(calls.last, {
        'light': 'paper',
        'dark': 'paper',
        'mode': 'light',
        'lightColor': AppStyle.paper.light
            .withContrast(AppContrast.high.factor)
            .background
            .toARGB32(),
        'darkColor': AppStyle.paper.dark.background.toARGB32(),
        'nextLaunchOnly': true,
      });
      gate.complete(true);
      await prepared;
      expect(done, isTrue);
      expect(themeSettings.lightStyle, AppStyle.tea);
      expect(themeSettings.darkStyle, AppStyle.bamboo);
      expect(settings.themeMode, ThemeMode.dark);
      expect(prefs.getString(PreferKey.sharedStyle), 'paper');
      themeSettings.setTextStyle(Brightness.light, AppStyle.bean);
      await resume(tester);
      expect(calls, hasLength(2));
    });

    testWidgets('還原共用風格後再換淺色，下次開啟保留新淺色與還原的深色', (tester) async {
      await pumpSync(tester, {PreferKey.pureBlack: false});
      await prefs.setString(PreferKey.sharedStyle, 'paper');
      await prepare(tester);
      themeSettings.setStyle(Brightness.light, AppStyle.bamboo);
      await tester.pump();
      expect(calls.last['light'], 'bamboo');
      expect(calls.last['dark'], 'paper');
      final reopened = ThemeSettingsProvider();
      addTearDown(reopened.dispose);
      expect(reopened.lightStyle, AppStyle.bamboo);
      expect(reopened.darkStyle, AppStyle.paper);
    });

    testWidgets('還原新設定失敗後補送，下次開啟也包含讀者還原後的變更', (tester) async {
      await pumpSync(tester);
      await prepare(tester);
      expect(calls, hasLength(1), reason: '還原未改外觀時不用重送');
      await prefs.setString(PreferKey.lightStyle, 'bamboo');
      reply = () async => false;
      await prepare(tester);
      expect(calls.last['nextLaunchOnly'], isTrue);
      reply = () async => true;
      await resume(tester);
      expect(calls, hasLength(3));
      expect(calls.last, calls[1]);
      settings.setThemeMode(ThemeMode.light);
      await tester.pump();
      expect(calls[3]['light'], 'kraft');
      expect(calls[3]['mode'], 'light');
      expect(calls[3]['nextLaunchOnly'], isNull);
      expect(calls.last['light'], 'bamboo');
      expect(calls.last['mode'], 'light');
      expect(calls.last['nextLaunchOnly'], isTrue);
      await prefs.setString(PreferKey.lightStyle, 'kraft');
      await prepare(tester);
      expect(calls.last['light'], 'kraft');
      expect(calls.last['nextLaunchOnly'], isTrue);
    });

    testWidgets('深色底照實際的書架底色：純黑、或深色風格自己的底色', (tester) async {
      await pumpSync(tester, {PreferKey.pureBlack: false});
      final backgrounds = _darkBackgrounds();
      for (final style in AppStyle.values) {
        themeSettings.setStyle(Brightness.dark, style);
        await tester.pump();
        final key = calls.last['dark'];
        expect(
          backgrounds[key],
          themeSettings.paletteFor(Brightness.dark).background,
          reason: style.name,
        );
        expect(calls.last['darkColor'], backgrounds[key]!.toARGB32());
      }
    });
  });

  group('Android 啟動畫面資源', () {
    String colorsOf(String folder) =>
        File('$_res/$folder/launch_colors.xml').readAsStringSync();
    String? valueOf(String xml, String name) =>
        RegExp('<color name="$name">([^<]+)</color>').firstMatch(xml)?.group(1);

    test('每個淺色風格 × 深色底的顏色與書架底色一致', () {
      final day = colorsOf('values');
      final night = colorsOf('values-night');
      for (final style in AppStyle.values) {
        expect(
          valueOf(day, 'launch_${style.name}_light'),
          _hex(style.light.background),
          reason: '${style.name} 淺色',
        );
      }
      for (final MapEntry(key: dark, value: color)
          in _darkBackgrounds().entries) {
        expect(valueOf(day, 'launch_${dark}_dark'), _hex(color), reason: dark);
        for (final light in AppStyle.values) {
          final name = 'launch_${light.name}_$dark';
          expect(
            valueOf(day, name),
            '@color/launch_${light.name}_light',
            reason: '$name 淺色',
          );
          expect(
            valueOf(night, name),
            '@color/launch_${dark}_dark',
            reason: '$name 深色',
          );
        }
      }
    });

    test('每個組合都有啟動畫面主題，原生端也認得', () {
      final themes = File('$_res/values-v31/launch_themes.xml')
          .readAsStringSync();
      final activity = File(
        'android/app/src/main/kotlin/com/inkpage/reader/MainActivity.kt',
      ).readAsStringSync();
      void expectTheme(String name, String key) {
        expect(themes, contains('<style name="LaunchTheme.$name"'));
        expect(
          activity,
          contains(
            '"$key" to R.style.LaunchTheme_${name.replaceAll('.', '_')},',
          ),
        );
      }

      final darks = _darkBackgrounds().keys;
      for (final light in AppStyle.values) {
        expectTheme('Light.${_capitalized(light.name)}', light.name);
        for (final dark in darks) {
          expectTheme(
            'System.${_capitalized(light.name)}${_capitalized(dark)}',
            '${light.name}/$dark',
          );
        }
      }
      for (final dark in darks) {
        expectTheme('Dark.${_capitalized(dark)}', dark);
      }
    });
  });
}

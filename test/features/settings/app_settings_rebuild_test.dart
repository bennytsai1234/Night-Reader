import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/config/app_config.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/sync/settings_sync.dart';
import 'package:night_reader/features/settings/settings_provider.dart';
import 'package:night_reader/features/settings/theme_settings_provider.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/app_harness.dart';
import '../../support/navigation_budget.dart';

void main() {
  test('舊朗讀來源遷移到系統，舊偏好保留，套用同步時重讀現行設定', () async {
    SharedPreferences.setMockInitialValues({
      PreferKey.ttsSource: 'old',
      'reader_page_turn_mode': 2,
      PreferKey.language: 'zh_TW',
      PreferKey.autoRefresh: false,
      PreferKey.replaceEnableDefault: false,
    });
    final prefs = await SharedPreferences.getInstance();
    GetIt.instance.registerSingleton<SharedPreferences>(prefs);
    addTearDown(GetIt.instance.reset);
    final settings = SettingsProvider();
    addTearDown(settings.dispose);
    expect(settings.themeMode, ThemeMode.dark);
    expect(settings.locale, const Locale('zh', 'TW'));
    expect(AppConfig.autoRefresh, isFalse);
    expect(AppConfig.replaceEnableDefault, isFalse);
    await Future<void>.delayed(Duration.zero);
    expect(prefs.getString(PreferKey.ttsSource), 'system');
    expect(prefs.getInt('reader_page_turn_mode'), 2);

    await prefs.setString(PreferKey.themeMode, 'unknown');
    await prefs.remove(PreferKey.autoRefresh);
    await prefs.remove(PreferKey.replaceEnableDefault);
    SettingsSync.applied.value++;
    expect(settings.themeMode, ThemeMode.system);
    expect(settings.autoRefresh, isTrue);
    expect(settings.replaceEnableDefault, isTrue);
    expect(AppConfig.autoRefresh, isTrue);
    expect(AppConfig.replaceEnableDefault, isTrue);
  });

  testWidgets('一般設定通知不重建 App，深淺、語言與外觀仍會更新', (tester) async {
    setUpPhone(tester);
    await tester.runAsync(setUpApp);
    await pumpApp(tester);
    await rest(tester);
    final root = find.byType(MaterialApp);
    final context = tester.element(root);
    final settings = context.read<SettingsProvider>();
    final themeSettings = context.read<ThemeSettingsProvider>();
    final original = tester.widget<MaterialApp>(root);

    // 走真正的設定寫入與通知：原本 Consumer2 收到任何通知都新建 MaterialApp。
    settings.setAutoRefresh(!settings.autoRefresh);
    await tester.pump();
    final afterRefresh = tester.widget<MaterialApp>(root);
    settings.setReplaceEnableDefault(!settings.replaceEnableDefault);
    await tester.pump();
    final afterReplace = tester.widget<MaterialApp>(root);

    settings.setThemeMode(ThemeMode.dark);
    await tester.pump();
    final changedMode = tester.widget<MaterialApp>(root).themeMode;
    settings.setUiLanguage('en');
    await tester.pump();
    final changedLocale = tester.widget<MaterialApp>(root).locale;

    themeSettings.setStyle(Brightness.light, AppStyle.values.last);
    themeSettings.setStyle(Brightness.dark, AppStyle.values.last);
    await tester.pump();
    final changed = tester.widget<MaterialApp>(root);
    await tearDownApp(tester);

    expect(afterRefresh, same(original));
    expect(afterReplace, same(original));
    expect(changedMode, ThemeMode.dark);
    expect(changedLocale, const Locale('en'));
    expect(changed.theme, isNot(original.theme));
    expect(changed.darkTheme, isNot(original.darkTheme));
  });
}

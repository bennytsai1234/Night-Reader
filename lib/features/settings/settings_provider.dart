import 'dart:async';

import 'package:flutter/material.dart';
import 'package:night_reader/core/config/app_config.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/sync/settings_sync.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 全 App 共用的深淺模式、介面語言、書架更新、目錄與新書替換規則。
class SettingsProvider extends ChangeNotifier {
  SettingsProvider() {
    _load();
    unawaited(_migrateTtsSource());
    SettingsSync.applied.addListener(_reload);
  }

  static const ThemeMode defaultThemeMode = ThemeMode.dark;

  late ThemeMode themeMode;
  Locale? locale;
  late bool autoRefresh;
  late bool replaceEnableDefault;
  late bool hideUnreadChapterTitles;

  // 第一幀前同步讀完。還原與多台同步後也從同一份偏好重讀。
  void _load() {
    final prefs = getIt<SharedPreferences>();
    themeMode = parseThemeMode(prefs.get(PreferKey.themeMode));
    locale = _parseLocale(prefs.getString(PreferKey.language) ?? 'system');
    autoRefresh = prefs.getBool(PreferKey.autoRefresh) ?? true;
    hideUnreadChapterTitles =
        prefs.getBool(PreferKey.hideUnreadChapterTitles) ?? false;
    replaceEnableDefault =
        prefs.getBool(PreferKey.replaceEnableDefault) ?? true;
    AppConfig.autoRefresh = autoRefresh;
    AppConfig.replaceEnableDefault = replaceEnableDefault;
  }

  void _reload() {
    _load();
    notifyListeners();
  }

  @override
  void dispose() {
    SettingsSync.applied.removeListener(_reload);
    super.dispose();
  }

  ThemeMode parseThemeMode(Object? mode) => switch (mode) {
    'light' => ThemeMode.light,
    'dark' => ThemeMode.dark,
    String() => ThemeMode.system,
    _ => defaultThemeMode,
  };

  Locale? _parseLocale(String lang) {
    if (lang == 'system') return null;
    final parts = lang.split('_');
    return parts.length == 2 ? Locale(parts[0], parts[1]) : Locale(lang);
  }

  void setThemeMode(ThemeMode mode) {
    if (themeMode == mode) return;
    themeMode = mode;
    unawaited(_save(PreferKey.themeMode, mode.name));
    notifyListeners();
  }

  /// 介面語言和閱讀正文的繁簡轉換彼此獨立。
  void setUiLanguage(String choice) {
    final next = _parseLocale(choice);
    if (locale == next) return;
    locale = next;
    unawaited(_save(PreferKey.language, choice));
    notifyListeners();
  }

  void setHideUnreadChapterTitles(bool value) {
    if (value == hideUnreadChapterTitles) return;
    hideUnreadChapterTitles = value;
    unawaited(_save(PreferKey.hideUnreadChapterTitles, value));
    notifyListeners();
  }

  void setReplaceEnableDefault(bool value) {
    replaceEnableDefault = value;
    AppConfig.replaceEnableDefault = value;
    unawaited(_save(PreferKey.replaceEnableDefault, value));
    notifyListeners();
  }

  void setAutoRefresh(bool value) {
    autoRefresh = value;
    AppConfig.autoRefresh = value;
    unawaited(_save(PreferKey.autoRefresh, value));
    notifyListeners();
  }

  Future<void> _save(String key, Object value) async {
    final prefs = await SharedPreferences.getInstance();
    if (value is bool) {
      await prefs.setBool(key, value);
    } else if (value is String) {
      await prefs.setString(key, value);
    }
  }

  /// 舊版選了其他朗讀來源時，改回目前支援的系統朗讀。
  Future<void> _migrateTtsSource() async {
    final prefs = await SharedPreferences.getInstance();
    final source = prefs.getString(PreferKey.ttsSource);
    if (source != null && source != 'system') {
      await prefs.setString(PreferKey.ttsSource, 'system');
    }
  }
}

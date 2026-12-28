import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:night_reader/core/config/app_config.dart';
import 'package:night_reader/core/mine_words/mine_words.dart';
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
  List<String> mineWords = const [];

  bool hasMineWord(String word, {String? except}) {
    final normalized = MineWords.normalize(word.trim());
    return mineWords.any(
      (w) => w != except && MineWords.normalize(w) == normalized,
    );
  }

  /// 選字與閱讀偏好共用。照原字找要改的項目，避免同步後誤改別項。
  Future<bool> changeMineWord(
    String word, {
    String? original,
    int? position,
  }) async {
    final value = word.trim();
    if (value == original ||
        (value.isNotEmpty && hasMineWord(value, except: original))) {
      return false;
    }
    final updated = [...mineWords];
    final index = original == null
        ? (position ?? updated.length).clamp(0, updated.length)
        : updated.indexOf(original);
    if (index < 0) return false;
    if (original != null) updated.removeAt(index);
    if (value.isNotEmpty) updated.insert(index, value);
    final previous = mineWords;
    mineWords = List.unmodifiable(updated);
    final saved = mineWords;
    notifyListeners();
    try {
      // 清空也存空清單，還原備份時才能清掉另一台的舊詞。
      if (!await getIt<SharedPreferences>().setStringList(
        PreferKey.readerMineWords,
        updated,
      )) {
        throw StateError('雷點清單儲存失敗');
      }
      return true;
    } catch (_) {
      if (identical(mineWords, saved)) {
        mineWords = previous;
        notifyListeners();
      }
      rethrow;
    }
  }

  // 第一幀前同步讀完。還原與多台同步後也從同一份偏好重讀。
  void _load() {
    final prefs = getIt<SharedPreferences>();
    final words = prefs.get(PreferKey.readerMineWords);
    final read = words is List
        ? words
              .whereType<String>()
              .map((w) => w.trim())
              .where((w) => w.isNotEmpty)
              .toSet()
              .toList(growable: false)
        : const <String>[];
    // 每次同步都會重讀設定；內容沒變就沿用同一份，書籍詳情不重掃。
    if (!listEquals(read, mineWords)) mineWords = List.unmodifiable(read);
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

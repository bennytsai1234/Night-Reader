import 'dart:convert';

import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 發現頁只記讀者排過的分組。書源管理改名與刪組時也更新，
/// 即使發現頁沒開過，也不用從成員清單猜測兩組是否相同。
abstract final class ExploreGroupOrder {
  static String _key(BookSourceKind kind) =>
      '${PreferKey.exploreGroupOrderPrefix}${kind.name}';

  static List<String> read(BookSourceKind kind) {
    final value = getIt<SharedPreferences>().get(_key(kind));
    if (value == null) return const [];
    if (value is String) {
      try {
        final decoded = jsonDecode(value);
        if (decoded is List &&
            decoded.every((name) => name is String) &&
            decoded.toSet().length == decoded.length) {
          return decoded.cast<String>();
        }
      } on FormatException {
        // 讀不到順序時，下一次拖曳會重新寫入。
      }
    }
    AppLog.w('發現分組順序讀不懂，改按名稱排列');
    return const [];
  }

  static Future<bool> save(BookSourceKind kind, List<String> order) async {
    final prefs = getIt<SharedPreferences>();
    final key = _key(kind);
    final previous = prefs.get(key);
    final value = jsonEncode(order);
    if (previous == value) return true;
    try {
      if (await prefs.setString(key, value)) return true;
    } catch (error, stackTrace) {
      AppLog.e('發現分組順序寫入失敗', error: error, stackTrace: stackTrace);
    }
    // SharedPreferences 先改記憶體再寫磁碟。寫入失敗就還原，後來的新順序優先。
    if (prefs.get(key) == value) {
      try {
        if (previous is String) {
          await prefs.setString(key, previous);
        } else {
          await prefs.remove(key);
        }
      } catch (error, stackTrace) {
        AppLog.e('還原分組順序失敗', error: error, stackTrace: stackTrace);
      }
    }
    return false;
  }

  static Future<void> replace(String oldName, String? newName) async {
    for (final kind in BookSourceKind.values) {
      final saved = read(kind);
      if (!saved.contains(oldName)) continue;
      final updated = List.of(saved);
      final index = updated.indexOf(oldName);
      updated.removeAt(index);
      if (newName != null && !updated.contains(newName)) {
        updated.insert(index, newName);
      }
      if (!await save(kind, updated)) AppLog.w('分組已更新，發現頁排序沒有儲存');
    }
  }
}

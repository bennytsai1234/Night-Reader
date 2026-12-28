import 'package:shared_preferences/shared_preferences.dart';

/// 讀者替一種 AI 任務寫的平常偏好：寫一次，之後每次一起送給 AI；沒寫就不送。
/// 和 AI 找書的深度、本數一樣跟著備份走，不同步。
enum AiTaskPreference {
  find('ai_find.preference', '找書偏好', '例如：喜歡群像、節奏明快'),
  repair('ai_repair.preference', '修書源偏好', '例如：規則盡量簡短，少用程式'),
  create('ai_create.preference', '建立書源偏好', '例如：優先用手機版網頁'),
  replaceRule('ai_replace_rule.preference', '找替換規則偏好', '例如：保留作者寫的話');

  const AiTaskPreference(this.key, this.title, this.hint);

  final String key;
  final String title;
  final String hint;

  String read(SharedPreferences prefs) => prefs.getString(key)?.trim() ?? '';

  /// 開始一件工作時照現在存的讀。
  Future<String> load() async => read(await SharedPreferences.getInstance());

  /// 清空就移除，回到沒設定。
  Future<void> write(SharedPreferences prefs, String text) =>
      text.trim().isEmpty
      ? prefs.remove(key)
      : prefs.setString(key, text.trim());
}

/// 接在開場最後的一段；[over] 是和偏好衝突時優先的那一邊。沒有偏好是空字串，
/// 開場和沒有這個功能時一字不差。
String aiPreferenceSection(String preference, {required String over}) =>
    preference.isEmpty ? '' : '\n\n# 平常偏好（與$over衝突時，照$over）\n$preference';

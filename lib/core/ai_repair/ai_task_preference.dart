import 'dart:convert';

import 'package:night_reader/core/network/secret_text.dart';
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

/// 貼上的網址或登入欄位可能來自還沒讀過的書源。只在偏好裡處理，
/// 不改提示詞、工具格式和已儲存的文字。標頭可能含多筆 Cookie，遮到行尾。
final _urlLogin = RegExp(r'(https?://)[^/\s@]+@', caseSensitive: false);
final _credential = RegExp(
  r'((?:\b(?:(?:set-)?cookie|(?:proxy-)?authorization|api[_-]?key|'
  r'access[_-]?token|token|password|passwd|pwd|secret|session[_-]?id|'
  r'sid|auth|ticket|signature|sign)\b|帳號|账号|密碼|密码|金鑰|密钥)'
  r'''["']?[ \t]*[:：=][ \t]*)[^\r\n]+''',
  caseSensitive: false,
);

String _maskFields(String text) => text
    .replaceAllMapped(_urlLogin, (match) => '${match[1]}$hiddenSecret@')
    .replaceAllMapped(_credential, (match) => '${match[1]}$hiddenSecret');

/// 短金鑰也遮，只換偏好裡的值，不改提示詞和工具名稱。
String maskPreferenceKey(String preference, String? apiKey) =>
    apiKey == null || apiKey.isEmpty || preference.isEmpty
    ? preference
    : hideSecrets(_maskFields(preference), {apiKey});

/// 要給 AI 的偏好。留空不加欄位，也不在開場留多餘的換行。
String aiPreferenceText(String preference) => _maskFields(preference.trim());

/// 偏好只佔一行，換行和引號照 JSON 跳脫，不能另開一段冒充書源、要求或工具回覆。
String aiPreferenceSection(String preference, {required String over}) {
  final text = aiPreferenceText(preference);
  if (text.isEmpty) return '';
  final encoded = jsonEncode(text)
      .replaceAll('\u2028', r'\u2028')
      .replaceAll('\u2029', r'\u2029');
  return '\n\n# 平常偏好（與$over衝突時，照$over）\n'
      '${encoded.substring(1, encoded.length - 1)}';
}

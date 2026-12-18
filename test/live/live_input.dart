import 'package:flutter_test/flutter_test.dart';

/// 在註冊服務前檢查，讓預設跳過的 live 測試仍可正常載入。
bool hasLiveInputs(Map<String, String> env, List<String> names) {
  final missing = names.where((name) => (env[name] ?? '').trim().isEmpty);
  if (missing.isEmpty) return true;
  test('缺少實跑參數', () => fail('請指定 ${missing.join('、')}'));
  return false;
}

int positiveSetting(Map<String, String> env, String name, int fallback) {
  final raw = env[name];
  if (raw == null) return fallback;
  final value = int.tryParse(raw);
  if (value == null || value < 1) throw ArgumentError('$name 必須是正整數');
  return value;
}

List<int> chapterSelection(String? raw) {
  return (raw ?? '0,5,20')
      .split(',')
      .map((part) {
        final value = int.tryParse(part.trim());
        if (value == null || value < 0) {
          throw ArgumentError('NR_CHAPTERS 必須是逗號分隔的非負整數');
        }
        return value;
      })
      .toSet()
      .toList();
}

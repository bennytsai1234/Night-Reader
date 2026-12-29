import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../network/secret_text.dart';

/// 進度只需在本機認出原來的書源或分組。第一次保存時還不知道書源的
/// 登入資料，連書源名、網址、分組都不寫原文。只有主動選的全部才是空字串。
abstract final class AiFindScope {
  static const _prefix = 'nr-find-scope::';
  static const unavailable = '${_prefix}missing';
  static const message = '原本的搜尋範圍已無法確認，請重新選擇書源再找一次';

  static String _key(String text) =>
      sha256.convert(utf8.encode(text)).toString();
  static String source(String url) => '${_prefix}site:${_key(url)}';
  static String group(String name) => '${_prefix}group:${_key(name)}';

  static bool isSingle(String value) => value.startsWith('${_prefix}site:');
  static final _sourceKey = RegExp('^${_prefix}site:[0-9a-f]{64}\$');
  static final _groupKey = RegExp('^${_prefix}group:[0-9a-f]{64}\$');

  static bool isReference(String value) =>
      value == unavailable ||
      _sourceKey.hasMatch(value) ||
      value.split(',').every(_groupKey.hasMatch);

  /// 第 1 版直接存搜尋範圍。已經遮過的無法還原，也不能拿遮過的字去配對。
  static String save(String selection) {
    if (selection.isEmpty) return '';
    if (selection.contains(hiddenSecret)) return unavailable;
    if (isReference(selection)) return selection;
    final split = selection.indexOf('::');
    if (split >= 0) {
      final url = selection.substring(split + 2);
      return url.isEmpty ? unavailable : source(url);
    }
    final keys = {
      for (final name in selection.split(','))
        if (name.isNotEmpty) group(name),
    };
    return keys.isEmpty ? unavailable : keys.join(',');
  }
}

/// 正式書庫在接續前核對範圍。顯示暫停內容和單元測試的書庫不用連書源。
abstract interface class AiFindScopeGuard {
  Future<bool> acceptsScope(String saved);
}

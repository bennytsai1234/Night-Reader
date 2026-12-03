import 'dart:convert';

import '../models/source/lenient_json.dart';
import '../network/secret_text.dart';

/// 書源標頭整段遮掉時給 AI 看的字：和秘密一樣，AI 照抄回來時從原本的還原。
const String aiRepairHeaderHidden = hiddenSecret;

/// [header] 給 AI 看的樣子：一般標頭照原樣，其他鍵的值換成 [hiddenSecret]。
/// `@js:`／`<js>` 的動態標頭與讀不懂的整段換成 [hiddenSecret]。
String aiRepairHeaderView(String header) {
  final text = header.trim();
  if (text.isEmpty) return header;
  final lower = text.toLowerCase();
  if (lower.startsWith('@js:') || lower.startsWith('<js>')) return hiddenSecret;
  final Object? decoded;
  try {
    decoded = decodeLenientJson(text);
  } on FormatException {
    return hiddenSecret;
  }
  if (decoded is! Map) return hiddenSecret;
  return jsonEncode({
    for (final MapEntry(:key, :value) in decoded.entries)
      '$key': isPlainHeader('$key') ? '$value' : hiddenSecret,
  });
}

/// AI 改過的書源 [json] 裡，標頭中換成 [hiddenSecret] 的值從原本的書源還原：
/// AI 沒動標頭（或整份照抄開場的書源）時，不會把遮掉的值寫進書源。動態標頭
/// 或整段是 [hiddenSecret] 的照原樣還原；原本沒有的鍵拿掉。
Map<String, dynamic> restoreAiRepairHeader(
  String? originalHeader,
  Map<String, dynamic> json,
) {
  final header = json['header'];
  if (header is! String || !header.contains(hiddenSecret)) return json;
  final original = originalHeader ?? '';
  final text = header.trim();
  final restored = text == hiddenSecret
      ? original
      : _restoreHeaderValues(text, original);
  if (restored == header) return json;
  return {...json, 'header': restored};
}

String _restoreHeaderValues(String header, String originalHeader) {
  final Object? decoded;
  try {
    decoded = decodeLenientJson(header);
  } on FormatException {
    return header;
  }
  if (decoded is! Map) return header;
  final original = _headerValues(originalHeader);
  final out = <String, Object?>{};
  for (final MapEntry(:key, :value) in decoded.entries) {
    final name = '$key';
    if ('$value'.contains(hiddenSecret)) {
      final match = original.entries
          .where((entry) => entry.key.toLowerCase() == name.toLowerCase())
          .firstOrNull;
      if (match == null) continue;
      out[name] = match.value;
    } else {
      out[name] = value;
    }
  }
  return jsonEncode(out);
}

/// [header] 解成鍵與值；動態標頭或讀不懂時是空的。
Map<String, String> _headerValues(String header) {
  final text = header.trim();
  if (text.isEmpty) return const {};
  final lower = text.toLowerCase();
  if (lower.startsWith('@js:') || lower.startsWith('<js>')) return const {};
  final Object? decoded;
  try {
    decoded = decodeLenientJson(text);
  } on FormatException {
    return const {};
  }
  if (decoded is! Map) return const {};
  return {
    for (final MapEntry(:key, :value) in decoded.entries)
      '$key': value == null ? '' : '$value',
  };
}

import 'package:night_reader/core/ai_extract/title_normalizer.dart';

/// 查詢書名與搜尋結果書名的相關程度（ADR 0095 自動加入規則的延伸）。
///
/// - [exact]：正規化後同名，才可能自動加入書架（仍需作者、類別等規則）。
/// - [approximate]：同一本書的近似寫法（例如多了副標、少字、錯一字），
///   只放進「需確認」候選，不自動加入。
/// - [unrelated]：完全無關的結果，直接丟棄，不算找到也不算候選。
enum TitleRelevance { exact, approximate, unrelated }

/// 正規化時忽略的裝飾字尾（書源很常把這些字接在書名後面）。
const _editionSuffixes = [
  '最新章节',
  '全文阅读',
  '免费阅读',
  '无删减版',
  '未删减版',
  '精校全本',
  '精校版',
  '校对版',
  '无删减',
  '未删减',
  '全本小说',
  '全本',
  '完本',
  '完结版',
  '完结',
  '正版',
  '小说',
];

const _cjkNumberChars = '0-9零〇一二三四五六七八九十百千万两';

final _leadingBracketSequence = RegExp(r'^[（(\[【](\d+)[）)\]】]');
final _leadingSequence = RegExp(r'^(\d+)[.、:：)）\-—]+');
final _keepLettersAndNumbers = RegExp(r'[^\p{L}\p{N}]', unicode: true);
final _cjkChar = RegExp(r'[\u3400-\u9fff]');

final _explicitNumPart = RegExp('第([$_cjkNumberChars]+)(?:部|卷|册|集|季)\$');
final _numUnitPart = RegExp('([$_cjkNumberChars]+)(?:部|卷|册|集|季)\$');
final _volNumPart = RegExp('卷([$_cjkNumberChars]+)\$');
final _labelPart = RegExp(r'([上中下])(?:部|卷|册|集|季)$');
final _unitLabelPart = RegExp(r'(?:部|卷|册|集|季)([上中下])$');
final _englishPart = RegExp(r'(?:vol|volume|book|part)([0-9]+)$');
final _bareDigitPart = RegExp(r'([0-9]+)$');

/// 正規化後的書名，保留卷部資訊以便判斷「同名不同卷」與書架去重。
class ParsedBookTitle {
  const ParsedBookTitle({
    required this.base,
    this.part,
    this.partKind,
    this.partValue,
  });

  /// 去掉繁簡、全半形、標點、空白、書名號、開頭序號、版本字尾與卷標後的書名。
  final String base;

  /// 正規化卷標，例如 `v1`、`v上`、`b2`（尾端裸數字）。沒有卷標時為 null。
  final String? part;

  /// `v`：明確卷／部／冊／集／季／Vol；`b`：尾端裸數字（可能是續集）。
  final String? partKind;

  /// 卷標的值，例如 `1`、`上`；用來讓 `第2部` 與 `2卷` 視為同卷。
  final String? partValue;

  bool get isEmpty => base.isEmpty;
}

int? _parseCjkNumber(String text) {
  final direct = int.tryParse(text);
  if (direct != null) return direct;
  const digits = {
    '零': 0,
    '〇': 0,
    '一': 1,
    '二': 2,
    '两': 2,
    '三': 3,
    '四': 4,
    '五': 5,
    '六': 6,
    '七': 7,
    '八': 8,
    '九': 9,
  };
  var result = 0;
  var current = 0;
  var sawNumber = false;
  for (final rune in text.runes) {
    final ch = String.fromCharCode(rune);
    final digit = digits[ch];
    if (digit != null) {
      current = digit;
      sawNumber = true;
      continue;
    }
    final unit = switch (ch) {
      '十' => 10,
      '百' => 100,
      '千' => 1000,
      _ => null,
    };
    if (unit == null) return null;
    result += (current == 0 ? 1 : current) * unit;
    current = 0;
    sawNumber = true;
  }
  if (!sawNumber) return null;
  return result + current;
}

String? _normalizePartValue(String raw) {
  final number = _parseCjkNumber(raw);
  if (number != null) return '$number';
  if (raw == '上' || raw == '中' || raw == '下') return raw;
  return null;
}

({String base, String part, String kind, String value})? _takeVolumeSuffix(
  String clean,
) {
  Match? match =
      _explicitNumPart.firstMatch(clean) ??
      _numUnitPart.firstMatch(clean) ??
      _volNumPart.firstMatch(clean);
  String? value;
  if (match != null) {
    value = _normalizePartValue(match.group(1)!);
  }
  if (value == null) {
    match = _labelPart.firstMatch(clean) ?? _unitLabelPart.firstMatch(clean);
    if (match != null) value = _normalizePartValue(match.group(1)!);
  }
  if (value == null) {
    match = _englishPart.firstMatch(clean);
    if (match != null) value = _normalizePartValue(match.group(1)!);
  }
  if (match != null && value != null) {
    final base = clean.substring(0, match.start);
    if (base.isNotEmpty) {
      return (base: base, part: 'v$value', kind: 'v', value: value);
    }
  }

  // 尾端裸數字（例如「三体2」）多半是續集；當成嚴格卷號，查詢沒有寫時
  // 只算近似，不自動加入。只在數字前有中文字時才切，避免切壞「1984」。
  match = _bareDigitPart.firstMatch(clean);
  if (match != null) {
    final base = clean.substring(0, match.start);
    if (base.isNotEmpty && _cjkChar.hasMatch(base)) {
      final number = _parseCjkNumber(match.group(1)!);
      if (number != null) {
        final value = '$number';
        return (base: base, part: 'b$value', kind: 'b', value: value);
      }
    }
  }
  return null;
}

/// 把書名正規化成批次搜尋相關性判定用的基底與卷標。
ParsedBookTitle parseBookTitle(String raw) {
  var normalized = normalizeTitle(raw);
  normalized = normalized.replaceFirst(_leadingBracketSequence, '');
  normalized = normalized.replaceFirst(_leadingSequence, '');
  var clean = normalized.replaceAll(_keepLettersAndNumbers, '');

  String? part;
  String? partKind;
  String? partValue;
  var changed = true;
  while (changed && clean.isNotEmpty) {
    changed = false;
    for (final suffix in _editionSuffixes) {
      if (clean.length > suffix.length && clean.endsWith(suffix)) {
        clean = clean.substring(0, clean.length - suffix.length);
        changed = true;
        break;
      }
    }
    if (changed) continue;
    final volume = _takeVolumeSuffix(clean);
    if (volume != null && volume.base.isNotEmpty) {
      clean = volume.base;
      part ??= volume.part;
      partKind ??= volume.kind;
      partValue ??= volume.value;
      changed = true;
    }
  }

  return ParsedBookTitle(
    base: clean,
    part: part,
    partKind: partKind,
    partValue: partValue,
  );
}

/// 書名比對用的正規化鍵；同名不同卷會有不同鍵（保留「同名不同部」的區分）。
String canonicalTitleKey(String title) {
  final parsed = parseBookTitle(title);
  if (parsed.part == null) return parsed.base;
  return '${parsed.base}#${parsed.part}';
}

bool _editDistanceAtMostOne(String a, String b) {
  if ((a.length - b.length).abs() > 1) return false;
  if (a.length == b.length) {
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      if (a.codeUnitAt(i) != b.codeUnitAt(i) && ++diff > 1) return false;
    }
    return true;
  }
  final shorter = a.length < b.length ? a : b;
  final longer = a.length < b.length ? b : a;
  var i = 0;
  var j = 0;
  var skipped = false;
  while (i < shorter.length && j < longer.length) {
    if (shorter.codeUnitAt(i) == longer.codeUnitAt(j)) {
      i++;
      j++;
      continue;
    }
    if (skipped) return false;
    skipped = true;
    j++;
  }
  return true;
}

bool _isApproximateBase(String a, String b) {
  if (a.isEmpty || b.isEmpty || a == b) return false;
  final shorter = a.length <= b.length ? a : b;
  final longer = a.length <= b.length ? b : a;
  if (shorter.length < 2) return false;
  // 包含關係且長度至少一半：例如「诡秘之主」與「诡秘之主同人」。
  if (longer.contains(shorter) && shorter.length * 2 >= longer.length) {
    return true;
  }
  // 長書名差一個字（錯字、少字、多字）。
  if (shorter.length >= 4 && _editDistanceAtMostOne(a, b)) return true;
  return false;
}

/// 判斷搜尋結果書名與查詢書名的相關程度。
TitleRelevance titleRelevanceOf(String query, String candidate) {
  final wanted = parseBookTitle(query);
  final found = parseBookTitle(candidate);
  if (wanted.isEmpty || found.isEmpty) return TitleRelevance.unrelated;

  if (wanted.base == found.base) {
    final wp = wanted.part;
    final fp = found.part;
    if (wp == null && fp == null) return TitleRelevance.exact;
    if (wp != null && fp != null) {
      if (wp == fp) return TitleRelevance.exact;
      if (wanted.partValue != null && wanted.partValue == found.partValue) {
        return TitleRelevance.exact;
      }
      return TitleRelevance.approximate;
    }
    // 只有一邊寫卷標：明確的「第 N 卷／部／冊」或 Vol 視為裝飾可忽略；
    // 尾端裸數字（可能是續集）不自動加入，只當近似候選。
    final present = wp != null ? wanted : found;
    if (present.partKind == 'b') return TitleRelevance.approximate;
    return TitleRelevance.exact;
  }

  if (_isApproximateBase(wanted.base, found.base)) {
    return TitleRelevance.approximate;
  }
  return TitleRelevance.unrelated;
}

bool isExactTitleMatch(String query, String candidate) =>
    titleRelevanceOf(query, candidate) == TitleRelevance.exact;

bool isRelevantTitleMatch(String query, String candidate) =>
    titleRelevanceOf(query, candidate) != TitleRelevance.unrelated;

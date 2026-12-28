import 'dart:convert';
import 'dart:typed_data';

import 'package:night_reader/core/chinese/chinese_utils.dart';
import 'package:night_reader/core/models/reading/text_ranges.dart';

/// 一章正文每一段的長度與指紋，認得出換過的正文裡哪幾段還是同一段。
///
/// 指紋只看字：繁體折成簡體，標點與空白不算。切換繁簡、換源或改了替換
/// 規則後，字沒變的段落對得上，讀過的地方就接得過去（[carry]）。
final class TextFingerprint {
  const TextFingerprint._(this._pairs, this.id);

  factory TextFingerprint._from(Uint32List pairs) {
    var hash = _seed;
    for (final value in pairs) {
      hash = _mix(hash, value);
    }
    return TextFingerprint._(pairs, '${pairs.length ~/ 2}-$hash');
  }

  /// [displayText] 是閱讀器排出來的一章，段與段之間是兩個換行。
  factory TextFingerprint.of(String displayText) {
    final paragraphs = displayText.split(_separator);
    final pairs = Uint32List(paragraphs.length * 2);
    for (final (i, paragraph) in paragraphs.indexed) {
      pairs[i * 2] = paragraph.length;
      pairs[i * 2 + 1] = _hash(paragraph);
    }
    return TextFingerprint._from(pairs);
  }

  /// [encode] 寫出來的字；壞掉的當成沒有段落，什麼都對不上。
  factory TextFingerprint.decode(String text) {
    try {
      final bytes = Uint8List.fromList(base64Decode(text));
      if (bytes.length % 8 == 0) {
        return TextFingerprint._from(bytes.buffer.asUint32List());
      }
    } on FormatException {
      // 往下當成沒有段落。
    }
    return TextFingerprint._from(Uint32List(0));
  }

  static const String _separator = '\n\n';
  static const int _seed = 0x811C9DC5;

  /// 每段兩個數：長度、指紋。
  final Uint32List _pairs;

  /// 這份正文的身分：每一段的長度與字都一樣才相同。
  final String id;

  int get _count => _pairs.length ~/ 2;

  String encode() => base64Encode(
    _pairs.buffer.asUint8List(_pairs.offsetInBytes, _pairs.lengthInBytes),
  );

  /// 這份正文裡的 [ranges] 在 [target] 裡是哪幾段。[complete] 是全部都對到。
  ///
  /// 對不上的段落不猜。同樣的段落（「……」）出現不只一次時，兩邊次數一樣才
  /// 照先後對。段落長度變了（繁簡字數不同、標點增減）照比例換算。
  ({TextRanges ranges, bool complete}) carry(
    TextRanges ranges,
    TextFingerprint target,
  ) {
    if (ranges.isEmpty || id == target.id) {
      return (ranges: ranges, complete: true);
    }
    if (_count == 0 || target._count == 0) {
      return (ranges: TextRanges.empty, complete: false);
    }
    final here = _byHash();
    final there = target._byHash();
    final targetStarts = target._starts();
    final carried = <(int, int)>[];
    var complete = true;
    var next = 0;
    var start = 0;
    for (var i = 0; i < _count; i++) {
      final length = _pairs[i * 2];
      final end = start + length;
      while (next < ranges.list.length && ranges.list[next].$2 <= start) {
        next++;
      }
      for (var r = next; r < ranges.list.length; r++) {
        final (rangeStart, rangeEnd) = ranges.list[r];
        if (rangeStart >= end || length == 0) break;
        final hash = _pairs[i * 2 + 1];
        final same = here[hash]!;
        final match = there[hash];
        if (match == null || match.length != same.length) {
          complete = false;
          continue;
        }
        final to = match[same.indexOf(i)];
        final toLength = target._pairs[to * 2];
        int at(int offset) =>
            length == toLength ? offset : (offset * toLength / length).round();
        carried.add((
          targetStarts[to] + at((rangeStart - start).clamp(0, length)),
          targetStarts[to] + at((rangeEnd - start).clamp(0, length)),
        ));
      }
      start = end + _separator.length;
    }
    return (ranges: TextRanges(carried), complete: complete);
  }

  Map<int, List<int>> _byHash() {
    final found = <int, List<int>>{};
    for (var i = 0; i < _count; i++) {
      found.putIfAbsent(_pairs[i * 2 + 1], () => []).add(i);
    }
    return found;
  }

  List<int> _starts() {
    final starts = <int>[];
    var start = 0;
    for (var i = 0; i < _count; i++) {
      starts.add(start);
      start += _pairs[i * 2] + _separator.length;
    }
    return starts;
  }

  static int _hash(String paragraph) {
    var hash = _seed;
    for (final unit in ChineseUtils.t2s(paragraph).codeUnits) {
      if (_isWord(unit)) hash = _mix(hash, unit);
    }
    // 整段只有標點（「……」）：照原樣算，才和別的標點段落分得開。
    if (hash == _seed) {
      for (final unit in paragraph.codeUnits) {
        hash = _mix(hash, unit);
      }
    }
    return hash;
  }

  /// 標點與空白以外的字。
  static bool _isWord(int unit) {
    if (unit < 0x80) {
      return unit >= 0x30 && unit <= 0x39 ||
          unit >= 0x41 && unit <= 0x5A ||
          unit >= 0x61 && unit <= 0x7A;
    }
    return !(unit < 0xC0 ||
        unit >= 0x2000 && unit <= 0x2BFF ||
        unit >= 0x3000 && unit <= 0x303F ||
        unit >= 0xFE10 && unit <= 0xFE6F ||
        unit >= 0xFF00 && unit <= 0xFF0F ||
        unit >= 0xFF1A && unit <= 0xFF20 ||
        unit >= 0xFF3B && unit <= 0xFF40 ||
        unit >= 0xFF5B && unit <= 0xFF65);
  }

  /// 32 位元的 FNV-1a，一次吃一個數。
  static int _mix(int hash, int value) =>
      ((hash ^ value) * 0x01000193) & 0xFFFFFFFF;
}

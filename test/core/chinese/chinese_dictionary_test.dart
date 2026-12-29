// 字典的索引查法和最直接的做法（每筆拆成字放進查表）逐筆比對。字典是整個
// isolate 共用的靜態變數，自備的字典各在自己的 isolate 裡跑。

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/chinese/chinese_utils.dart';

/// 一個方向最直接的正向最長匹配。
class _Plain {
  _Plain(String phrases, String chars)
    : phrases = _parse(phrases),
      chars = _parse(chars) {
    lengths = this.phrases.keys.map((key) => key.length).toSet().toList()
      ..sort((a, b) => b - a);
  }

  final Map<String, String> phrases;
  final Map<String, String> chars;
  late final List<int> lengths;

  static Map<String, String> _parse(String data) {
    final result = <String, String>{};
    for (final line in data.split('\n')) {
      final tab = line.indexOf('\t');
      if (tab < 0) continue;
      final value = line.substring(tab + 1).trimRight();
      final space = value.indexOf(' ');
      result[line.substring(0, tab)] = space < 0
          ? value
          : value.substring(0, space);
    }
    return result;
  }

  String convert(String text) {
    final out = StringBuffer();
    var i = 0;
    outer:
    while (i < text.length) {
      for (final length in lengths) {
        if (length < 2 || i + length > text.length) continue;
        if (phrases[text.substring(i, i + length)] case final value?) {
          out.write(value);
          i += length;
          continue outer;
        }
      }
      final unit = text.codeUnitAt(i);
      final pair =
          unit & 0xFC00 == 0xD800 &&
          i + 1 < text.length &&
          text.codeUnitAt(i + 1) & 0xFC00 == 0xDC00;
      final char = text.substring(i, i + (pair ? 2 : 1));
      out.write(chars[char] ?? char);
      i += char.length;
    }
    return out.toString();
  }
}

/// 用 [data] 這四份字典轉 [texts]，傳回和最直接的做法不同的第一筆。
Future<String?> _firstDifference(List<String> data, List<String> texts) =>
    Isolate.run(() {
      ChineseUtils.initializeFromDictionaryData(data);
      final s2t = _Plain(data[0], data[1]);
      final t2s = _Plain(data[2], data[3]);
      for (final text in texts) {
        for (final (expected, actual) in [
          (s2t.convert(text), ChineseUtils.s2t(text)),
          (t2s.convert(text), ChineseUtils.t2s(text)),
        ]) {
          if (expected != actual) return '$text：應是 $expected，得到 $actual';
        }
      }
      return null;
    });

/// 照 [words] 隨機接出的句子，夾著英數、標點、補充平面與半個代理碼位。
List<String> _sentences(List<String> words, int count, int seed) {
  final random = Random(seed);
  final units = words.join().codeUnits;
  return [
    for (var i = 0; i < count; i++)
      [
        for (var j = 0; j < 1 + random.nextInt(12); j++)
          switch (random.nextInt(6)) {
            0 => 'a1 😀，',
            1 => String.fromCharCode(units[random.nextInt(units.length)]),
            2 => String.fromCharCode(random.nextInt(0x10000)),
            _ => words[random.nextInt(words.length)],
          },
      ].join(),
  ];
}

void main() {
  test('內建字典每一筆與隨機句子，兩個方向都和逐筆查表一樣', () async {
    final data = [
      for (final path in ChineseUtils.dictionaryAssetPaths)
        File(path).readAsStringSync(),
    ];
    final entries = [
      for (final part in data)
        for (final line in part.split('\n'))
          if (line.contains('\t')) line.split('\t'),
    ];
    expect(entries.length, greaterThan(57000));
    final texts = [
      for (final entry in entries) ...[
        entry[0],
        entry[1],
        'x${entry[0]}${entry[1]} ',
      ],
      ..._sentences([for (final entry in entries) entry[0]], 60000, 3),
    ];
    expect(await _firstDifference(data, texts), isNull);
  });

  test('長詞、行尾空白、多個候選、重複與補充平面的詞也一樣', () async {
    final long = '甲' * 32;
    final longer = '甲' * 40;
    final phrases = [
      '甲乙\t短',
      '甲乙丙\t長 下一個',
      '𠮶人\t補充',
      '$long\t超長',
      '$longer\t更長\t',
      '甲甲\t舊',
      '甲甲\t新',
      '丙丁\t前\t 後',
      '丁丁\t尾\u3000 ',
      '戊戊\t',
      '己己\t ',
      '沒有定位字元',
    ].join('\n');
    const chars = '𠮶\t字\n丙\t末\t\n丁\t定\r\n戊\t物 茂';
    final data = [phrases, chars, chars, phrases];
    final words = [
      for (final line in phrases.split('\n')) line.split('\t').first,
      '甲' * 31,
      '甲' * 33,
      ...['𠮶', '丙', '丁', '戊', '\uD842'],
    ];
    expect(
      await _firstDifference(data, [...words, ..._sentences(words, 20000, 7)]),
      isNull,
    );
    expect(
      await Isolate.run(() {
        ChineseUtils.initializeFromDictionaryData(data);
        return [
          for (final word in [long, '丙', '甲甲', '甲乙丙', '戊'])
            ChineseUtils.s2t(word),
        ];
      }),
      ['超長', '末', '新', '長', '物'],
    );
  });

  test('換過字典就要更新字典版本，存著轉換結果的暫存才會重算', () {
    final all = [
      for (final path in ChineseUtils.dictionaryAssetPaths)
        ...File(path).readAsBytesSync(),
    ];
    expect(
      ChineseUtils.dictionaryVersion,
      sha256.convert(all).toString().substring(0, 16),
      reason: '四份字典的內容和記著的版本不同，把 dictionaryVersion 改成新的值',
    );
    expect(utf8.decode(all), contains('\t'));
  });
}

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/chinese/chinese_utils.dart';
import 'package:night_reader/core/models/reading/text_fingerprint.dart';
import 'package:night_reader/core/models/reading/text_ranges.dart';

void main() {
  setUpAll(
    () => ChineseUtils.initializeFromDictionaryData([
      for (final path in ChineseUtils.dictionaryAssetPaths)
        File(path).readAsStringSync(),
    ]),
  );

  String chapter(List<String> paragraphs) => paragraphs.join('\n\n');
  String marked(String text, TextRanges ranges) =>
      [for (final (start, end) in ranges.list) text.substring(start, end)]
          .join('|');

  group('ranges', () {
    test('join across a paragraph break, and stay apart across real text', () {
      expect(TextRanges([(12, 20), (0, 10)]).list, [(0, 20)]);
      expect(TextRanges([(0, 10), (13, 20)]).list, [(0, 10), (13, 20)]);
      expect(TextRanges([(5, 5), (-3, 4), (9, 7)]).isEmpty, isTrue);
    });

    test('subtracting cuts, and covers only when the whole piece is in', () {
      final ranges = TextRanges([(0, 100), (200, 300)]);
      expect(ranges.minus(TextRanges([(40, 60), (250, 400)])).list, [
        (0, 40),
        (60, 100),
        (200, 250),
      ]);
      expect(ranges.minus(ranges).isEmpty, isTrue);
      expect(ranges.covers(10, 90), isTrue);
      expect(ranges.covers(90, 210), isFalse);
    });

    test('survive the text form, and broken text is dropped', () {
      final ranges = TextRanges([(0, 12), (30, 41)]);
      expect(TextRanges.decode(ranges.encode()), ranges);
      expect(TextRanges.decode('0-12 x-9 7 30-41'), ranges);
    });
  });

  test('the same text has the same id; one changed word does not', () {
    final text = chapter(['第一章', '雨停了。', '他沒有回頭。']);
    expect(TextFingerprint.of(text).id, TextFingerprint.of(text).id);
    expect(
      TextFingerprint.of(chapter(['第一章', '雨停了。', '他沒有抬頭。'])).id,
      isNot(TextFingerprint.of(text).id),
    );
    final stored = TextFingerprint.decode(TextFingerprint.of(text).encode());
    expect(stored.id, TextFingerprint.of(text).id);
  });

  test('traditional, simplified and other punctuation are the same words', () {
    final old = chapter(['第一章', '後來，頭髮亂了。', '「還沒。」他說。', '結尾']);
    final now = chapter(['第一章', '后来头发乱了……', '“还没！”他说', '结尾']);
    final carried = TextFingerprint.of(old)
        .carry(TextRanges([(5, 27)]), TextFingerprint.of(now));
    expect(carried.complete, isTrue);
    expect(marked(now, carried.ranges), '后来头发乱了……\n\n“还没！”他说\n\n结尾');
  });

  test('inserted paragraphs shift the marks, changed ones are left dark', () {
    final old = chapter(['甲段落', '乙段落', '丙段落', '丁段落']);
    final now = chapter(['新的開頭', '甲段落', '改過的段落', '丙段落', '丁段落']);
    final carried = TextFingerprint.of(old)
        .carry(TextRanges([(0, 13)]), TextFingerprint.of(now));
    expect(carried.complete, isFalse, reason: '乙段落不在了');
    expect(marked(now, carried.ranges), '甲段落|丙段落');
  });

  test('repeated paragraphs match in order only when both have as many', () {
    final old = chapter(['嗯', '他走了', '嗯', '她也走了']);
    final same = chapter(['前言', '嗯', '他走了', '嗯', '她也走了']);
    final fewer = chapter(['嗯', '他走了', '她也走了']);
    final second = TextRanges([(8, 9)]);
    final print = TextFingerprint.of(old);
    expect(print.carry(second, TextFingerprint.of(same)).ranges.list, [
      (12, 13),
    ]);
    expect(
      print.carry(second, TextFingerprint.of(fewer)).ranges.isEmpty,
      isTrue,
    );
  });

  test('壞掉或缺少的指紋不能當作已經全部對上而刪掉原紀錄', () {
    final text = TextFingerprint.of('這是正文');
    expect(
      TextFingerprint.decode('').carry(TextRanges([(0, 4)]), text).complete,
      isFalse,
    );
  });

  test('a damaged fingerprint matches nothing', () {
    final text = TextFingerprint.of(chapter(['甲', '乙']));
    for (final broken in ['', '***', 'AAAA']) {
      final carried = TextFingerprint.decode(broken)
          .carry(TextRanges([(0, 4)]), text);
      expect(carried.ranges.isEmpty, isTrue, reason: broken);
    }
  });
}

import 'dart:isolate';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/models/replace_rule.dart';
import 'package:night_reader/core/utils/java_regexp.dart';
import 'package:night_reader/core/utils/rule_pattern.dart';

void main() {
  test('只在開頭不固定、看得出一定會出現的字時才先找字', () {
    for (final (pattern, needles) in [
      (r'【?本站地址.*?最新', ['本站地址']),
      (r'.{0,20}(?:访问|浏览)用户请', ['用户请']),
      (r'\s*广告|推荐本书\d+', ['广告', '推荐本书']),
      (r'(?s).*开始.+结束了', ['结束了']),
      (r'[【\[]?www\.example\.com', ['www.example.com']),
      (r'x?abc?d+e*f{2}gh', ['ab']),
      (r'[^\n]*广告】?', ['广告']),
      (r'x{0,3}广告', ['广告']),
      // 開頭是固定的字，引擎自己就很快。
      (r'广告.*', null),
      (r'(?:手机|电脑)用户请', null),
      (r'(?:手机|电脑)?用户请', null),
      (r'(广告)', null),
      (r'^\s*广告', null),
      (r'[【\[]广告', null),
      // 看不出一定有什麼字。
      (r'【?广告|', null),
      (r'【?广告|\d+', null),
      (r'(?i).*abc广告', null),
      (r'.*(?i:a)广告', null),
      (r'.*(a)\1广告', null),
      (r'.*[^[a-z]]广告', null),
      (r'.*\Q广告.\E', null),
      (r'.*𠮶?广告', null),
      (r'.*', null),
      (r'', null),
      (r'\', null),
    ]) {
      expect(ruleNeedles(pattern), needles, reason: pattern);
    }
  });

  test('條件改過後重新比對，沿用規則時每段文字都會再看一次', () async {
    final rule = ReplaceRule(pattern: '【?網站', replacement: '新')
      ..patternCache = ReplacePatternCache();
    expect(rule.apply('正文'), '正文');
    expect(rule.apply('【網站'), '新');
    expect(rule.apply('網站'), '新');
    rule.pattern = '【?來源';
    expect(rule.apply('網站與來源'), '網站與新');
    rule.replacement = '另';
    expect(await Isolate.run(() => rule.apply('來源')), '另');
    rule.pattern = '[';
    expect(rule.apply('來源'), '來源');
    rule.pattern = '網站';
    expect(rule.apply('來源與網站'), '來源與另');
  });

  test('每章從欄位重建規則也能沿用條件，替換內容取新的，不影響匯出', () {
    final cache = ReplacePatternCache();
    ReplaceRule next(String replacement) =>
        ReplaceRule.fromJson({'pattern': '【?網站', 'replacement': replacement})
          ..patternCache = cache;
    final first = next('甲');
    expect(first.apply('沒有命中'), '沒有命中');
    final second = next('乙');
    expect(second.apply('網站'), '乙');
    expect(first.apply('網站'), '甲');
    expect(
      second.toJson(),
      ReplaceRule(pattern: '【?網站', replacement: '乙').toJson(),
    );
    second.pattern = '【?目錄';
    expect(second.apply('網站、目錄'), '網站、乙');
  });

  test('說對不到的，正則真的都對不到', () {
    final random = Random(7);
    const pieces = [
      '广',
      '告',
      'a',
      'b',
      r'\.',
      r'\d',
      r'\s',
      '.',
      '[广a]',
      r'[^\]b]',
      '(?:广告|b)',
      '(告)',
      '(?=a)',
      '(?!b)',
      '|',
      '^',
      r'$',
      r'\n',
      r'\(',
      '(?:a|(?:b广)+)',
    ];
    const quantifiers = [
      '',
      '',
      '',
      '',
      '?',
      '*',
      '+',
      '+?',
      '*?',
      '++',
      '{2}',
      '{0,1}',
      '{1,}?',
    ];
    const letters = ['广', '告', 'a', 'b', '.', '1', ' ', '\n', '(', ']'];
    var skipped = 0;
    for (var i = 0; i < 20000; i++) {
      final pattern = [
        if (random.nextInt(8) == 0) '(?s)',
        for (var k = 0; k < 1 + random.nextInt(6); k++)
          pieces[random.nextInt(pieces.length)] +
              quantifiers[random.nextInt(quantifiers.length)],
      ].join();
      final RegExp reg;
      try {
        reg = javaRegExp(pattern);
      } on FormatException {
        continue;
      }
      final rule = ReplaceRule(pattern: pattern);
      for (var t = 0; t < 4; t++) {
        final text = [
          for (var k = 0; k < random.nextInt(12); k++)
            letters[random.nextInt(letters.length)],
        ].join();
        if (rule.expressionFor(text) != null) continue;
        skipped++;
        expect(reg.hasMatch(text), isFalse, reason: '$pattern ⟶ $text');
      }
    }
    expect(skipped, greaterThan(1000));
  });
}

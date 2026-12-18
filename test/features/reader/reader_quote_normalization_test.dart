import 'dart:collection';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/chapter/reader_content_transformer.dart';

/// 臺灣排版的引號契約：中文脈絡的各種引號一律成為「」，內層為『』。
void main() {
  test('curly, straight and full-width quotes become corner brackets', () {
    expect(normalizeTypography('他說“走吧”。'), '他說「走吧」。');
    expect(normalizeTypography('他說"走吧"。'), '他說「走吧」。');
    expect(normalizeTypography('他說＂走吧＂。'), '他說「走吧」。');
    expect(normalizeTypography('“他說‘不要’。”'), '「他說『不要』。」');
    expect(normalizeTypography('他說＇不要＇。'), '他說『不要』。');
  });

  test('half-width brackets in Chinese become full-width, nested ones too', () {
    expect(normalizeTypography('他說(真的)。'), '他說（真的）。');
    expect(normalizeTypography('他說(她想(真的嗎)還是假的)'), '他說（她想（真的嗎）還是假的）');
    expect(normalizeTypography('他說[她想[真的嗎]還是假的]'), '他說「她想「真的嗎」還是假的」');
  });

  test('Latin and unpaired brackets stay as they are', () {
    expect(normalizeTypography('f(g(x)) + [1]'), 'f(g(x)) + [1]');
    expect(normalizeTypography('他說(f(x))'), '他說（f(x)）');
    expect(normalizeTypography('他說(真的'), '他說(真的');
    expect(normalizeTypography('真的)他說'), '真的)他說');
    expect(normalizeTypography('他說(第一行\n第二行)'), '他說(第一行\n第二行)');
  });

  test('deeply nested brackets are paired in one pass', () {
    const depth = 50000;
    final nested = '中${'(' * depth}x${')' * depth}';
    final input = _CountedRunes(nested.runes.toList());
    final expected = '中（${'(' * (depth - 1)}x${')' * (depth - 1)}）';
    expect(normalizeBracketRunes(input), expected);
    expect(input.reads, lessThanOrEqualTo(input.length * 6));
    expect(normalizeTypography(nested), expected);
  });

  test('pure Latin lines keep their quotes', () {
    expect(normalizeTypography('He said “hello”.'), 'He said “hello”.');
    expect(normalizeTypography("don't"), "don't");
  });
}

class _CountedRunes extends UnmodifiableListView<int> {
  _CountedRunes(super.source);

  int reads = 0;

  @override
  int operator [](int index) {
    if (++reads > length * 6) fail('巢狀括號重複掃描內文');
    return super[index];
  }
}

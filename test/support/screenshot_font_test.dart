import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/fonts/font_data.dart';

import 'screenshot.dart';

/// 最小的字型：`cmap` 格式 12 把 [glyphs] 的碼位對到字形，GSUB 的 [feature]
/// 指向一個單一替換（格式 2），把每個字形換成 [substitutes] 的對應項。
({Uint8List font, int substitutes}) _font({
  required Map<int, int> glyphs,
  required List<int> substitutes,
  String feature = 'fwid',
}) {
  final b = BytesBuilder();
  void u16(int v) => b.add([v >> 8 & 0xFF, v & 0xFF]);
  void u32(int v) =>
      b.add([v >> 24 & 0xFF, v >> 16 & 0xFF, v >> 8 & 0xFF, v & 0xFF]);
  void tag(String t) => b.add(t.codeUnits);

  const cmap = 12 + 16 * 2;
  final cmapLength = 4 + 8 + 16 + 12 * glyphs.length;
  final gsub = cmap + cmapLength;
  // 檔頭與兩筆表格紀錄
  u32(0x00010000);
  u16(2);
  u16(0);
  u16(0);
  u16(0);
  tag('GSUB');
  u32(0);
  u32(gsub);
  u32(0);
  tag('cmap');
  u32(0);
  u32(cmap);
  u32(cmapLength);
  // cmap：一個格式 12 子表，每個碼位一組
  u16(0);
  u16(1);
  u16(3);
  u16(10);
  u32(12);
  u16(12);
  u16(0);
  u32(16 + 12 * glyphs.length);
  u32(0);
  u32(glyphs.length);
  for (final MapEntry(key: cp, value: glyph) in glyphs.entries) {
    u32(cp);
    u32(cp);
    u32(glyph);
  }
  // GSUB：檔頭 10、功能清單、一個功能、查表清單、一個查表、一個子表、覆蓋表
  const featureList = 10;
  const featureTable = featureList + 2 + 6;
  const lookupList = featureTable + 6;
  const lookup = lookupList + 4;
  const subtable = lookup + 8;
  final coverage = subtable + 6 + 2 * substitutes.length;
  u16(1);
  u16(0);
  u16(0);
  u16(featureList);
  u16(lookupList);
  u16(1);
  tag(feature);
  u16(featureTable - featureList);
  u16(0);
  u16(1);
  u16(0);
  u16(1);
  u16(lookup - lookupList);
  u16(1);
  u16(0);
  u16(1);
  u16(subtable - lookup);
  u16(2);
  u16(coverage - subtable);
  u16(substitutes.length);
  substitutes.forEach(u16);
  u16(1);
  u16(glyphs.length);
  glyphs.values.forEach(u16);
  return (font: b.toBytes(), substitutes: gsub + subtable + 6);
}

List<int> _read(Uint8List font, int at, int count) {
  final data = ByteData.sublistView(font);
  return [for (var i = 0; i < count; i++) data.getUint16(at + 2 * i)];
}

void main() {
  test('fwid 不改英數字，中文與全形標點照舊', () {
    final f = _font(
      glyphs: {0x41: 1, 0x2E: 2, 0x3002: 3, 0xFF0E: 4},
      substitutes: [11, 12, 13, 14],
    );
    expect(keepWesternOutOfFwid(f.font), 2);
    expect(_read(f.font, f.substitutes, 4), [1, 2, 13, 14]);
    expect(keepWesternOutOfFwid(f.font), 0);
  });

  test('其他功能的替換照原樣', () {
    final f = _font(glyphs: {0x41: 1}, substitutes: [11], feature: 'hwid');
    expect(keepWesternOutOfFwid(f.font), 0);
    expect(_read(f.font, f.substitutes, 1), [11]);
  });

  final noto = File('/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc');
  test('思源黑體：英數字與西文符號不再換成全形', () {
    final font = noto.readAsBytesSync();
    // 每套字一份 fwid 子表，各有百來個西文字形（實數依字型版本）。
    expect(keepWesternOutOfFwid(font), greaterThan(100));
    expect(keepWesternOutOfFwid(font), 0);
  }, skip: noto.existsSync() ? false : '這台沒有思源黑體');

  test('字型集合把指定那一套換到第一個', () {
    final b = BytesBuilder()
      ..add('ttcf'.codeUnits)
      ..add([0, 1, 0, 0, 0, 0, 0, 3]);
    for (final offset in [100, 200, 300]) {
      b.add([0, 0, offset >> 8, offset & 0xFF]);
    }
    final font = b.toBytes();
    FontData.selectFace(font, 2);
    final data = ByteData.sublistView(font);
    expect(
      [for (var i = 0; i < 3; i++) data.getUint32(12 + 4 * i)],
      [300, 200, 100],
    );
    expect(() => FontData.selectFace(font, 3), throwsRangeError);
    expect(
      () => FontData.selectFace(Uint8List.fromList([0, 1, 0, 0]), 0),
      throwsArgumentError,
    );
  });
}

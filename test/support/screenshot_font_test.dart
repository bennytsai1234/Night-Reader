import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'screenshot.dart';

const _gsub = 12 + 16; // 檔頭 12 位元組 + 一筆表格紀錄
const _featureList = 10; // GSUB 檔頭之後

/// 只有一個 GSUB 表、功能清單是 [tags] 的最小字型檔頭。
Uint8List _fontWithFeatures(List<String> tags) {
  const gsub = _gsub;
  const featureList = _featureList;
  final bytes = ByteData(gsub + featureList + 2 + 6 * tags.length);
  bytes.setUint32(0, 0x00010000);
  bytes.setUint16(4, 1);
  for (final (i, c) in 'GSUB'.codeUnits.indexed) {
    bytes.setUint8(12 + i, c);
  }
  bytes.setUint32(12 + 8, gsub);
  bytes.setUint16(gsub, 1);
  bytes.setUint16(gsub + 6, featureList);
  bytes.setUint16(gsub + featureList, tags.length);
  for (final (k, tag) in tags.indexed) {
    for (final (i, c) in tag.codeUnits.indexed) {
      bytes.setUint8(gsub + featureList + 2 + 6 * k + i, c);
    }
  }
  return bytes.buffer.asUint8List();
}

List<String> _tags(Uint8List font, int count) {
  const list = _gsub + _featureList + 2;
  return [
    for (var k = 0; k < count; k++)
      String.fromCharCodes(font.sublist(list + 6 * k, list + 6 * k + 4)),
  ];
}

void main() {
  test('拿掉 fwid，其他功能與排序不變', () {
    final font = _fontWithFeatures(['aalt', 'fwid', 'fwid', 'hwid']);
    expect(disableGsubFeature(font), 2);
    expect(_tags(font, 4), ['aalt', 'fwic', 'fwic', 'hwid']);
    expect(disableGsubFeature(font), 0);
  });

  test('沒有 GSUB 的字型照原樣', () {
    final font = _fontWithFeatures(['fwid']);
    font.setRange(12, 16, 'GPOS'.codeUnits);
    expect(disableGsubFeature(font), 0);
    expect(_tags(font, 1), ['fwid']);
  });
}

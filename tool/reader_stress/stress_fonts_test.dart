import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'stress_fonts.dart';

void main() {
  test('字族、載入順序和轉換結果都要一致，提交號不影響比對', () {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    File manifest(String revision) => File('${dir.path}/$revision.json')
      ..writeAsStringSync(jsonEncode({'base': 'sdk', 'revision': revision}));
    final first = manifest('a');
    final fonts = {
      'ui': ['a', 'b'],
      'body': ['c', 'd'],
    };
    final key = recordFonts(first, fonts);
    expect(recordFonts(first, fonts), key);
    expect(recordFonts(manifest('b'), fonts), key);
    for (final altered in [
      {
        'ui': ['a', 'b'],
        'body': ['a', 'b'],
      },
      {
        'ui': ['a', 'b'],
        'body': ['d', 'c'],
      },
      {
        'ui': ['a', 'b'],
        'other': ['c', 'd'],
      },
    ]) {
      expect(() => recordFonts(first, altered), throwsStateError);
      expect(recordFonts(manifest('c'), altered), isNot(key));
    }
    expect(() => recordFonts(first, {}), throwsStateError);
  });
}

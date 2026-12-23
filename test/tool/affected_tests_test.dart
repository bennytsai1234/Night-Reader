import 'package:flutter_test/flutter_test.dart';

import '../../tool/affected_tests.dart';

const _sources = {
  'lib/a.dart': "import 'package:app/core/b.dart';",
  'lib/core/b.dart': "part 'b.g.dart';",
  'lib/core/b.g.dart': "part of 'b.dart';",
  'lib/io.dart': '',
  'lib/web.dart': '',
  'lib/pick.dart': "export 'io.dart'\n    if (dart.library.html) 'web.dart';",
  'test/a_test.dart': "import 'package:app/a.dart';",
  'test/pick_test.dart': "import 'package:app/pick.dart';",
  'test/support/shell.dart': "import 'package:app/a.dart';",
  'test/deep/shell_test.dart': "import '../support/shell.dart';",
  'test/scan_test.dart': "final d = Directory('lib');",
  'test/scan_tests_test.dart': "Directory('test').listSync()",
  'test/font_test.dart': r"final f = File('assets/fonts/$name.ttf');",
  'test/alone_test.dart': "import 'dart:io';",
};

Affected _run(List<String> changed) =>
    affectedTests(package: 'app', sources: _sources, changed: changed);

void main() {
  test('改到的檔隔著幾層匯入、part 與測試共用的檔，都找得到測試', () {
    expect(_run(['lib/core/b.g.dart']).tests, [
      'test/a_test.dart',
      'test/deep/shell_test.dart',
      'test/scan_test.dart',
    ]);
  });

  test('條件匯入的每一邊都算', () {
    expect(_run(['lib/web.dart']).tests, contains('test/pick_test.dart'));
    expect(_run(['lib/io.dart']).tests, contains('test/pick_test.dart'));
  });

  test('改測試共用的檔只跑用到它的，改測試檔只跑它自己，掃整個測試資料夾的都跑', () {
    expect(_run(['test/support/shell.dart']).tests, [
      'test/deep/shell_test.dart',
      'test/scan_tests_test.dart',
    ]);
    expect(_run(['test/alone_test.dart']).tests, [
      'test/alone_test.dart',
      'test/scan_tests_test.dart',
    ]);
  });

  test('檔刪掉了，還匯入它的測試照跑', () {
    final sources = {..._sources}..remove('lib/core/b.dart');
    expect(
      affectedTests(
        package: 'app',
        sources: sources,
        changed: ['lib/core/b.dart'],
      ).tests,
      contains('test/a_test.dart'),
    );
  });

  test('看不出影響範圍的檔改了就跑全部，並說明是哪個檔', () {
    final all = _sources.keys.where((f) => f.endsWith('_test.dart')).length;
    for (final file in [
      'pubspec.lock',
      'assets/fonts/x.ttf',
      'android/app/build.gradle',
      'third_party/p/lib/p.dart',
      'test/flutter_test_config.dart',
      'test/fixtures/book.txt',
      '.github/workflows/ci.yml',
    ]) {
      final result = _run(['lib/a.dart', file]);
      expect(result.tests, hasLength(all), reason: file);
      expect(result.reason, file);
    }
  });

  test('只改說明文件不跑測試，除非有測試讀它', () {
    expect(_run(['README.md', 'docs/x.md']).tests, isEmpty);
    expect(
      affectedTests(
        package: 'app',
        sources: {
          ..._sources,
          'test/privacy_test.dart': "File('PRIVACY.md').readAsStringSync()",
        },
        changed: ['PRIVACY.md'],
      ).tests,
      ['test/privacy_test.dart'],
    );
  });
}

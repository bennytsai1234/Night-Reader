import 'package:flutter_test/flutter_test.dart';

import '../../tool/affected_tests.dart';
import '../support/lib_files.dart';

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
  test('資料模型、工具與資料庫不直接或間接匯入上層服務', () {
    final sources = {
      for (final file in libDartFiles())
        file.path.replaceAll(r'\', '/'): file.readAsStringSync(),
    };
    final lower = RegExp(r'^lib/core/(models|utils|database)/');
    final upper = RegExp(
      r'^lib/(features/|core/(engine|download|sync|playback|source_check|ai_repair|backup|background_work)/)',
    );
    // 讓每個底層檔案各有一個只匯入它的測試，沿用實際挑測試的規則追到上層。
    final probes = {
      for (final path in sources.keys.where(lower.hasMatch))
        '${path}_test.dart': path,
    };
    final services = sources.keys.where(upper.hasMatch);
    expect(probes, isNotEmpty);
    expect(services, isNotEmpty);
    final result = affectedTests(
      package: 'night_reader',
      sources: {
        ...sources,
        for (final MapEntry(key: test, value: path) in probes.entries)
          test: "import 'package:night_reader/${path.substring(4)}';",
      },
      changed: services,
    );
    final violations = result.tests.map((test) => probes[test]!);
    expect(
      violations.isEmpty,
      isTrue,
      reason:
          '把共用資料與小函式移到底層，或由上層傳入需要的服務。'
          '只取已註冊的服務時匯入 di/get_it.dart。\n'
          '${violations.join('\n')}',
    );
  });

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

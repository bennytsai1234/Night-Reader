// 列出受改動影響的測試檔，一行一個；判斷不了時列出全部。
//
//   dart tool/affected_tests.dart            和 origin/beta 分岔之後的改動，含還沒提交的
//   dart tool/affected_tests.dart HEAD^1     和指定的提交比
//
// 平常透過 tool/flutter_test.sh --affected 使用。原因印在 stderr。
//
// 測試檔直接或間接匯入的檔有改，或程式裡寫到改動的路徑（掃 lib/ 的檢查、讀
// 字型與設定檔的測試），就算受影響。匯入關係看不出影響的檔（套件版本、素材、
// 原生程式、測試共用設定）改了就跑全部，只有 [_unrelated] 列的例外。
import 'dart:convert';
import 'dart:io';

/// 測試不會用到的檔。有測試寫到它的路徑時仍算受影響。
final _unrelated = RegExp(r'\.md$|^docs/|^website/|^\.maestro/|^LICENSE$');

final _directive = RegExp(
  r'''^\s*(?:import|export|part)\s+(?!of\b)([^;]+);''',
  multiLine: true,
);
final _quoted = RegExp(r'''['"]([^'"]+)['"]''');

/// 字串裡的專案路徑；遇到 `$` 內插就取前面那一段。`test` 是常見的字，只有
/// `Directory('test')` 才當成掃整個資料夾。
final _pathInString = RegExp(
  r'''['"]((?:lib|test|assets|android|ios|third_party|tool|website|docs|\.github)/[^'"$\s]*|lib(?=['"])|(?<=Directory\(['"])test(?=['"])|[\w.-]+\.(?:yaml|lock|md)(?=['"]))''',
);

/// 受影響的測試檔；要跑全部時 [tests] 是全部，[reason] 寫是哪個檔造成的。
typedef Affected = ({List<String> tests, String? reason});

/// [sources] 是專案裡所有 Dart 檔的路徑與內容，[changed] 是改動的檔。
Affected affectedTests({
  required String package,
  required Map<String, String> sources,
  required Iterable<String> changed,
}) {
  final tests = sources.keys.where((f) => f.endsWith('_test.dart')).toList()
    ..sort();
  final changedFiles = changed.toSet();
  for (final file in changedFiles) {
    if (_unrelated.hasMatch(file) || _followed(file)) continue;
    return (tests: tests, reason: file);
  }

  final direct = {
    for (final MapEntry(key: file, value: text) in sources.entries)
      file: _imports(package, file, text).toSet(),
  };
  final touched = {
    for (final MapEntry(key: file, value: text) in sources.entries)
      if (changedFiles.contains(file) ||
          (file.startsWith('test/') && _mentions(text, changedFiles)))
        file,
  };

  // 從改動的檔往回找誰匯入它。
  final importers = <String, List<String>>{};
  direct.forEach((file, imported) {
    for (final target in imported) {
      (importers[target] ??= []).add(file);
    }
  });
  // 刪掉的檔已經沒有內容，還匯入它的檔一樣算受影響。
  final reached = {...touched, ...changedFiles};
  final pending = [...reached];
  while (pending.isNotEmpty) {
    for (final file in importers[pending.removeLast()] ?? const <String>[]) {
      if (reached.add(file)) pending.add(file);
    }
  }
  return (tests: tests.where(reached.contains).toList(), reason: null);
}

/// 匯入關係找得到影響範圍的檔。測試共用設定由 Flutter 自動載入，沒有人匯入它。
bool _followed(String file) =>
    file.endsWith('.dart') &&
    (file.startsWith('lib/') || file.startsWith('test/')) &&
    !file.endsWith('flutter_test_config.dart');

/// 條件匯入（`if (dart.library.io) '…'`）的每一個檔都算。
Iterable<String> _imports(String package, String file, String text) sync* {
  for (final directive in _directive.allMatches(text)) {
    for (final quoted in _quoted.allMatches(directive[1]!)) {
      final uri = quoted[1]!;
      if (uri.startsWith('package:$package/')) {
        yield 'lib/${uri.substring('package:$package/'.length)}';
      } else if (!uri.contains(':')) {
        // 多行字串裡也可能有長得像匯入的字。
        final relative = Uri.tryParse(uri);
        if (relative != null) yield Uri.parse(file).resolveUri(relative).path;
      }
    }
  }
}

bool _mentions(String text, Set<String> changed) => _pathInString
    .allMatches(text)
    .any((m) => changed.any((file) => file.startsWith(m[1]!)));

Future<List<String>> _git(List<String> arguments) async {
  final result = await Process.run(
    'git',
    ['-c', 'core.quotepath=false', ...arguments],
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
  if (result.exitCode != 0) {
    throw ProcessException('git', arguments, '${result.stderr}');
  }
  return LineSplitter.split(result.stdout as String)
      .where((line) => line.isNotEmpty)
      .toList();
}

Future<void> main(List<String> arguments) async {
  final base = arguments.isEmpty
      ? (await _git(['merge-base', 'origin/beta', 'HEAD'])).single
      : arguments.single;
  final untracked = await _git(['ls-files', '--others', '--exclude-standard']);
  // 改名要同時看到舊路徑與新路徑。
  final changed = {
    ...await _git(['diff', '--name-only', '--no-renames', base]),
    ...untracked,
  };
  final files = {
    ...await _git(['ls-files', '--', '*.dart']),
    ...untracked.where((file) => file.endsWith('.dart')),
  };
  // 一次讀完，檔案多時比逐個等快。刪掉還沒提交的檔仍列在 git 裡。
  final paths = [
    for (final path in files)
      if ((path.startsWith('lib/') || path.startsWith('test/')) &&
          File(path).existsSync())
        path,
  ];
  final sources = Map.fromIterables(
    paths,
    await Future.wait([for (final path in paths) File(path).readAsString()]),
  );
  final package = RegExp(
    r'^name:\s*(\S+)',
    multiLine: true,
  ).firstMatch(await File('pubspec.yaml').readAsString())![1]!;
  final result = affectedTests(
    package: package,
    sources: sources,
    changed: changed,
  );
  final total = sources.keys.where((f) => f.endsWith('_test.dart')).length;
  stderr.writeln(
    result.reason == null
        ? '改了 ${changed.length} 個檔，影響 ${result.tests.length}／$total 個測試檔。'
        : '改到 ${result.reason}，看不出影響範圍，跑全部 $total 個測試檔。',
  );
  result.tests.forEach(stdout.writeln);
}

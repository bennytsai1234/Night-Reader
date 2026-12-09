import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 守門：畫面程式不直接寫動畫的快慢與曲線。
///
/// 動畫的時長、曲線與預留停頓都寫在 `AppMotion`（`lib/shared/theme/app_tokens.dart`），
/// 畫面只引用表上的名字；要改節奏改表、不改畫面（ADR 0095，`docs/design/rhythm.md`）。
///
/// 兩條檢查：
/// 1. 動畫參數（`duration`、`curve`、`transitionDuration` 這類）的值裡出現
///    `Duration(…)`、`Curves.`、`Easing.`、`Cubic(`、`Interval(` 這類寫死的值。
///    `Duration.zero`（關掉動畫）不算。
/// 2. 曲線不論傳給誰，都不在表以外直接寫。
///
/// 不在範圍：`Timer`、`Future.delayed`、網路逾時、防抖、重試這類不是動畫的等待。
void main() {
  test('畫面程式不直接寫動畫的快慢與曲線', () {
    final violations = <String>[];
    final hardCodedFiles = <String>{};
    for (final file in _dartFiles()) {
      final path = _libRelative(file);
      if (path == 'shared/theme/app_tokens.dart') continue;
      final source = _blankComments(file.readAsStringSync());
      final lines = <int>{
        ..._parameterViolations(source),
        ..._curveViolations(source),
      };
      if (lines.isEmpty) continue;
      hardCodedFiles.add(path);
      if (_exceptions.containsKey(path)) continue;
      for (final line in lines.toList()..sort()) {
        violations.add('lib/$path:$line');
      }
    }

    final stale = [
      for (final path in _exceptions.keys)
        if (!hardCodedFiles.contains(path)) path,
    ];

    expect(
      violations,
      isEmpty,
      reason:
          '動畫快慢與曲線寫在 `AppMotion`（`lib/shared/theme/app_tokens.dart`），'
          '不在畫面裡直接寫。下面這些地方改成讀表上的名字；表上沒有合用的格子，'
          '先在表上照用途新增一格再引用：\n${violations.join('\n')}',
    );
    expect(
      stale,
      isEmpty,
      reason:
          '例外清單上的檔案已經沒有寫死的動畫值，把這幾項從 `_exceptions` 刪掉：\n'
          '${stale.join('\n')}',
    );
  });
}

/// 刻意照來源 App、不放進 `AppMotion` 的檔案（相對 `lib/`）→ 原因。
/// 清單上的檔案若已經沒有寫死的值，測試會要求刪掉那一項。
const _exceptions = <String, String>{
  'shared/navigation/app_page_transition.dart':
      '七種換頁的時長與曲線照來源 App（ADR 0020），手勢中途補回用線性',
  'shared/navigation/transition_poses.dart': '七種換頁的曲線與姿勢照來源 App（ADR 0020）',
  'features/comic_reader/comic_strip_view.dart': '放大時的左右甩動與縮放照 Mihon',
  'shared/widgets/text/drag_overflow_text.dart': '拖曳溢出文字放開後的甩動照 Mihon',
};

/// 動畫參數名：`duration`、`curve`，和所有以 `Duration`、`Curve` 結尾的名字
/// （`reverseDuration`、`switchInCurve`、`transitionDuration`、`pageTurnDuration`、
/// `sizeCurve`、`firstCurve` 這類，含 `Duration get transitionDuration =>`）。
final _parameterName = RegExp(
  r'(?<![\w.])(duration|curve|\w+Duration|\w+Curve)\s*(?::|=>)',
);

/// 名字帶 `Duration` 但不是動畫的：網路與檢查的逾時。
const _notAnimationNames = {'timeoutDuration'};

/// 這些呼叫的 `duration` 是提示停留多久，不是動畫。
const _displayTimeCalls = {'SnackBar', '_showNotice'};

/// 寫死的動畫值。
final _hardCoded = RegExp(
  r'\bDuration\((?!\s*\))|\bCurves\.|\bEasing\.|\bCubic\(|\bInterval\(|'
  r'\bElastic(?:In|Out|InOut)Curve\b|\bSawTooth\(|\bThreshold\(',
);

/// 曲線不論傳給誰都不在表以外直接寫。
final _curveToken = RegExp(
  r'\bCurves\.|\bEasing\.|\bCubic\(|\bInterval\(|\bElastic(?:In|Out|InOut)Curve\b',
);

Iterable<File> _dartFiles() =>
    Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart') && !f.path.endsWith('.g.dart'));

String _libRelative(File file) {
  final normalized = file.path.replaceAll('\\', '/');
  return normalized.substring(normalized.indexOf('lib/') + 4);
}

/// 把註解換成空白（保留換行，行號不變）。
String _blankComments(String source) {
  String blank(Match m) => m[0]!.replaceAll(RegExp(r'[^\n]'), ' ');
  return source
      .replaceAllMapped(RegExp(r'/\*[\s\S]*?\*/'), blank)
      .replaceAllMapped(RegExp(r'(?<!:)//[^\n]*'), blank);
}

int _lineOf(String source, int offset) =>
    '\n'.allMatches(source.substring(0, offset)).length + 1;

Set<int> _parameterViolations(String source) {
  final lines = <int>{};
  for (final match in _parameterName.allMatches(source)) {
    final name = match[1]!;
    if (_notAnimationNames.contains(name)) continue;
    // `Duration? get duration =>`：定時長度，不是動畫參數。
    if (name == 'duration' && _followsGet(source, match.start)) continue;
    if (name == 'duration' &&
        _displayTimeCalls.contains(_enclosingCall(source, match.start))) {
      continue;
    }
    final value = _value(source, match.end);
    if (_hardCoded.hasMatch(value)) {
      lines.add(_lineOf(source, match.start));
    }
  }
  return lines;
}

Set<int> _curveViolations(String source) => {
  for (final match in _curveToken.allMatches(source))
    _lineOf(source, match.start),
};

/// 參數值：從 [start] 到同一層的 `,`、`;` 或外層括號的右括號。
String _value(String source, int start) {
  var depth = 0;
  for (var i = start; i < source.length; i++) {
    final c = source[i];
    if (c == '(' || c == '[' || c == '{') depth++;
    if (c == ')' || c == ']' || c == '}') {
      if (depth == 0) return source.substring(start, i);
      depth--;
    }
    if (depth == 0 && (c == ',' || c == ';')) {
      return source.substring(start, i);
    }
  }
  return source.substring(start);
}

bool _followsGet(String source, int start) =>
    RegExp(r'\bget\s+$').hasMatch(source.substring(0, start));

/// [offset] 所在的那一層括號是哪個呼叫的參數；找不到時是空字串。
String _enclosingCall(String source, int offset) {
  var depth = 0;
  for (var i = offset - 1; i >= 0; i--) {
    final c = source[i];
    if (c == ')' || c == ']' || c == '}') depth++;
    if (c == '(' || c == '[' || c == '{') {
      if (depth == 0) {
        if (c != '(') return '';
        final name = RegExp(r'(\w+)\s*$').firstMatch(source.substring(0, i));
        return name?[1] ?? '';
      }
      depth--;
    }
  }
  return '';
}

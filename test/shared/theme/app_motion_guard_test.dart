import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 守門：畫面程式不直接寫動畫的快慢與曲線。
///
/// 動畫的時長、曲線與預留停頓都寫在 `AppMotion`（`lib/shared/theme/app_tokens.dart`），
/// 畫面只引用表上的名字；要改節奏改表、不改畫面。
///
/// 三條檢查：
/// 1. 動畫參數（`duration`、`curve`、`transitionDuration` 這類）的值裡出現
///    `Duration(…)`、`Curves.`、`AppCurves.`、`Easing.`、`Cubic(`、`AppCubic(`、`Interval(` 這類寫死的值。
///    `Duration.zero`（關掉動畫）不算。
/// 2. 曲線不論傳給誰，都不在表以外直接寫。
/// 3. 動畫參數引用表以外宣告成 `const Duration 名字 = Duration(…)` 的常數
///    （先寫成常數再拿來當動畫時長，等於繞過第 1 條）。
///
/// 不在範圍：`Timer`、`Future.delayed`、網路逾時、防抖、重試這類不是動畫的等待。
///
/// 另有一條：動畫中先不回收記憶體的開和關都在 `AnimationLatency`，別處不直接要
/// performance mode。
void main() {
  test('畫面程式不直接寫動畫的快慢與曲線', () {
    final violations = <String>[];
    final hardCodedFiles = <String>{};
    final sources = {
      for (final file in _dartFiles())
        if (_libRelative(file) != 'shared/theme/app_tokens.dart')
          _libRelative(file): _blankComments(file.readAsStringSync()),
    };
    final constants = {
      for (final MapEntry(key: path, value: source) in sources.entries)
        if (!_exceptions.containsKey(path) &&
            !_exceptionConstants.containsKey(path))
          for (final match in _durationConstant.allMatches(source)) match[1]!,
    };
    final staleConstants = [
      for (final path in _exceptionConstants.keys)
        if (!_durationConstant.hasMatch(sources[path] ?? '')) path,
    ];
    final constantUse = RegExp(
      r'(?<!\w)(?:' + constants.join('|') + r')(?!\w)',
    );
    for (final MapEntry(key: path, value: source) in sources.entries) {
      final lines = <int>{
        ..._parameterViolations(source, constantUse),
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
      ...staleConstants,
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

  test('動畫中不回收記憶體只經 AnimationLatency 的開關', () {
    final violations = [
      for (final file in _dartFiles())
        if (_libRelative(file) != 'shared/widgets/animation_latency.dart')
          for (final line in _directModeRequests(
            _blankComments(file.readAsStringSync()),
          ))
            'lib/${_libRelative(file)}:$line',
    ];

    expect(
      violations,
      isEmpty,
      reason:
          '動畫中先不回收記憶體一律經 `AnimationLatency.request()`（或包在 App '
          '外面的 `AnimationLatency`），不直接要 performance mode，開和關才由同一個地方管：\n'
          '${violations.join('\n')}',
    );
  });
}

/// 直接要 performance mode 的呼叫：框架的 `requestPerformanceMode(` 與
/// 通知 Dart 的 `requestDartPerformanceMode(`。
final _modeRequest = RegExp(r'\brequest(?:Dart)?PerformanceMode\s*\(');

Set<int> _directModeRequests(String source) => {
  for (final match in _modeRequest.allMatches(source))
    _lineOf(source, match.start),
};

/// 刻意照來源 App、不放進 `AppMotion` 的檔案（相對 `lib/`）→ 原因。
/// 清單上的檔案若已經沒有寫死的值，測試會要求刪掉那一項。
const _exceptions = <String, String>{
  'shared/navigation/app_page_transition.dart':
      '七種換頁的時長與曲線照來源 App（ADR 0020），手勢中途補回用線性',
  'shared/navigation/transition_poses.dart': '七種換頁的曲線與姿勢照來源 App（ADR 0020）',
  'features/comic_reader/comic_strip_view.dart': '放大時的左右甩動與縮放照 Mihon',
  'shared/widgets/text/drag_overflow_text.dart': '拖曳溢出文字放開後的甩動照 Mihon',
};

/// 宣告照來源 App 的時長常數、給別的檔案拿去當動畫參數的檔案（相對 `lib/`）
/// → 原因。這裡宣告的常數不算第 3 條的違規；檔案裡已經沒有時長常數時，
/// 測試會要求刪掉那一項。
const _exceptionConstants = <String, String>{
  'shared/navigation/back_swipe.dart': '拖曳返回取消時滑回的時長照 Telegram',
};

/// 動畫參數名：`duration`、`curve`，和所有以 `Duration`、`Curve` 結尾的名字
/// （`reverseDuration`、`switchInCurve`、`transitionDuration`、`pageTurnDuration`、
/// `sizeCurve`、`firstCurve` 這類，含 `Duration get transitionDuration =>` 與
/// 參數的預設值 `this.duration = const Duration(…)`）。
final _parameterName = RegExp(
  r'(?<![\w.])(?:this\.|super\.)?(duration|curve|\w+Duration|\w+Curve)\s*'
  r'(?::|=>|=(?=\s*const\b))',
);

/// 名字帶 `Duration` 但不是動畫的：網路與檢查的逾時。
const _notAnimationNames = {'timeoutDuration'};

/// 這些呼叫的 `duration` 是提示停留多久，不是動畫。
const _displayTimeCalls = {'SnackBar', '_showNotice'};

/// 寫死的動畫值。
final _hardCoded = RegExp(
  r'\bDuration\((?!\s*\))|\b(?:App)?Curves\.|\bEasing\.|\b(?:App)?(?:ThreePoint)?Cubic\(|\bInterval\(|'
  r'\bElastic(?:In|Out|InOut)Curve\b|\bSawTooth\(|\bThreshold\(',
);

/// 表以外宣告的時長常數：`const Duration 名字 = Duration(…)`（含 `static`）。
/// 多半是計時與逾時，只有被拿去當動畫參數時才算違規。
final _durationConstant = RegExp(
  r'\bconst\s+Duration\s+(\w+)\s*=\s*Duration\(',
);

/// 曲線不論傳給誰都不在表以外直接寫。
final _curveToken = RegExp(
  r'\b(?:App)?Curves\.|\bEasing\.|\b(?:App)?(?:ThreePoint)?Cubic\(|\bInterval\(|\bElastic(?:In|Out|InOut)Curve\b',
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

Set<int> _parameterViolations(String source, RegExp constantUse) {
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
    if (_hardCoded.hasMatch(value) || constantUse.hasMatch(value)) {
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

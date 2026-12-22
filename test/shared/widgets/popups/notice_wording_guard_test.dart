import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 守門：底部提示的固定文字用同一套說法，而且手機寬度一行放得下。
///
/// 提示只排一行（`AppNotice`），太長要用拖的才看得完。寬 360 的手機扣掉
/// 邊距約放得下 19 個字，帶按鈕約 15 個字；插進去的數量每個算三位數；
/// 書名這類長度不定的放不下就用拖的。`failureMessage` 的原因來自系統或書源，不算在內。
void main() {
  final calls = _noticeCalls();

  test('掃得到提示的呼叫', () {
    expect(calls.length, greaterThan(100));
    expect(calls.where((call) => call.hasAction), isNotEmpty);
  });

  test('提示不用這些說法', () {
    // 左邊是不用的，右邊是換成的說法。
    const banned = {
      '成功匯入': '已匯入',
      '該': '這個、這本',
      '未取得': '沒有',
      '未解析': '讀不出',
      '未匯入': '沒有匯入',
      '未能': '沒有、不能',
      '無效': '不對、讀不出',
      '至剪貼簿': '已複製…',
    };
    expect([
      for (final call in calls)
        for (final text in call.texts)
          for (final MapEntry(key: word, value: instead) in banned.entries)
            if (text.contains(word))
              '${call.where}「$text」：「$word」改寫成「$instead」',
    ], isEmpty);
  });

  test('提示一行放得下', () {
    expect([
      for (final call in calls)
        if (!call.isFailure)
          for (final text in call.texts)
            if (_width(text) > (call.hasAction ? 15.5 : 19.5))
              '${call.where}「$text」',
    ], isEmpty);
  });
}

typedef _Call = ({
  String where,
  List<String> texts,
  bool hasAction,
  bool isFailure,
});

final _callStart = RegExp(
  r'(?:AppNotice\.of\(\w+\)|\w*[nN]otices?)\??\s*\.show\(|(?<![\w.])_?(?:showNotice|emitUserNotice)\(',
);
final _literal = RegExp(r"'((?:[^'\\]|\\.)*)'");
final _han = RegExp('[一-鿿]');
final _interpolation = RegExp(r'\$\{[^}]*\}|\$\w+');

List<_Call> _noticeCalls() => [
  for (final file
      in Directory('lib')
          .listSync(recursive: true)
          .whereType<File>()
          .where((file) => file.path.endsWith('.dart')))
    ..._callsIn(
      file.path.replaceAll(r'\', '/'),
      file.readAsStringSync().replaceAll('\r\n', '\n'),
    ),
];

Iterable<_Call> _callsIn(String path, String source) sync* {
  for (final match in _callStart.allMatches(source)) {
    final arguments = _arguments(source, match.end - 1);
    final line = '\n'.allMatches(source.substring(0, match.start)).length + 1;
    yield (
      where: '$path:$line',
      texts: [
        for (final literal in _literal.allMatches(arguments))
          if (_han.hasMatch(literal[1]!)) literal[1]!,
      ],
      hasAction: arguments.contains('action:') || arguments.contains('undo:'),
      isFailure: arguments.contains('failureMessage('),
    );
  }
}

/// 從左括號 [open] 到對應的右括號，字串裡的括號不算。
String _arguments(String source, int open) {
  var depth = 0;
  String? quote;
  for (var i = open; i < source.length; i++) {
    final char = source[i];
    if (quote != null) {
      if (char == r'\') {
        i++;
      } else if (char == quote) {
        quote = null;
      }
    } else if (char == "'" || char == '"') {
      quote = char;
    } else if ('([{'.contains(char)) {
      depth++;
    } else if (')]}'.contains(char) && --depth == 0) {
      return source.substring(open, i + 1);
    }
  }
  return source.substring(open);
}

/// 約幾個中文字寬：中文與全形標點 1，英數 0.55、空白 0.3，插進去的資料照三位數。
double _width(String text) => text
    .replaceAll(_interpolation, '000')
    .runes
    .fold(
      0,
      (sum, rune) =>
          sum +
          (rune > 0x2000
              ? 1
              : rune == 0x20
              ? 0.3
              : 0.55),
    );

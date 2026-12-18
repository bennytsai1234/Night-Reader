import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:flutter_test/flutter_test.dart';

const _spinner = 'CircularProgressIndicator';

void main() {
  test('不定進度轉圈使用共用元件，保留有聲書播放鍵', () {
    final violations = <String>[];
    var playButtons = 0;
    for (final file in Directory(
      'lib',
    ).listSync(recursive: true).whereType<File>()) {
      final path = file.path.replaceAll(r'\', '/');
      if (!path.endsWith('.dart') ||
          path == 'lib/shared/widgets/loading_spinner.dart') {
        continue;
      }
      for (final call in _calls(file.readAsStringSync())) {
        if (path == 'lib/features/audiobook/audiobook_page.dart' &&
            call.owner == '_Controls') {
          playButtons++;
        } else {
          violations.add('$path:${call.line}');
        }
      }
    }
    expect(violations, isEmpty, reason: '改用 LoadingSpinner，移除動畫時才能靜止');
    expect(playButtons, 1, reason: '只保留播放鍵，移除時一併刪掉例外');
  });

  test('辨認建構、別名與空值，略過樣式、註解、字串和指定進度', () {
    final calls = _calls('''
void check(Object w) {
  final a = CircularProgressIndicator(strokeWidth: 2);
  final b = const CircularProgressIndicator();
  final c = CircularProgressIndicator.adaptive();
  final d = CircularProgressIndicator(value: 0.4);
  final e = CircularProgressIndicator(color: f(g(1)), value: progress);
  switch (w) { case CircularProgressIndicator(): break; }
  if (w is CircularProgressIndicator) {}
  // CircularProgressIndicator()
  /* CircularProgressIndicator() */
  print("CircularProgressIndicator()");
  final f = CircularProgressIndicator(value: null);
  final g = ui.CircularProgressIndicator();
  final h = CircularProgressIndicator(color: color(value: 1));
  final i = const ui.CircularProgressIndicator.adaptive();
  final j = ui.CircularProgressIndicator.adaptive();
}
''');
    expect(calls.map((c) => c.line), [2, 3, 4, 12, 13, 14, 15, 16]);
  });
}

typedef _Call = ({int line, String? owner});

List<_Call> _calls(String source) {
  if (!source.contains(_spinner)) return [];
  final parsed = parseString(content: source);
  final calls = <_Call>[];
  parsed.unit.accept(
    _SpinnerVisitor((node) {
      calls.add((
        line: parsed.lineInfo.getLocation(node.offset).lineNumber,
        owner: node
            .thisOrAncestorOfType<ClassDeclaration>()
            ?.namePart
            .typeName
            .lexeme,
      ));
    }),
  );
  return calls;
}

class _SpinnerVisitor extends RecursiveAstVisitor<void> {
  _SpinnerVisitor(this.onCall);
  final void Function(AstNode) onCall;

  @override
  void visitArgumentList(ArgumentList node) {
    super.visitArgumentList(node);
    final parent = node.parent;
    if (parent is! MethodInvocation && parent is! InstanceCreationExpression) {
      return;
    }
    // 未解析型別時，省略 const 的建構也可能被解析成一般呼叫。
    final name = node.leftParenthesis.previous!;
    final type = name.lexeme == 'adaptive' || name.lexeme == 'new'
        ? name.previous?.previous
        : name;
    if (type?.lexeme != _spinner) return;
    for (final arg in node.arguments.whereType<NamedArgument>()) {
      if (arg.name.lexeme == 'value' &&
          arg.argumentExpression.unParenthesized is! NullLiteral) {
        return;
      }
    }
    onCall(parent!);
  }
}

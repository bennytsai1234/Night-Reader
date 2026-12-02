import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/engine/analyze_rule.dart';
import 'package:night_reader/core/engine/js/js_engine.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/models/source/book_source.dart';

import '../../../test_helper.dart';

/// 規則 JS 的遞迴上限：寫錯、無限遞迴的書源程式只讓這一條規則失敗，不會把
/// 整個程序撞死。QuickJS 的堆疊上限見 `third_party/flutter_js/PATCHES.md`；
/// 規則 JS 呼叫 Java 再跑回規則 JS 的層數同 Legado 的
/// `RhinoContext.checkRecursive`，第 10 層失敗。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setupTestDI();
  final quickJsSkip = quickJsUnavailableReason();

  const runaway = 'function f(n) { return n > 200000 ? 0 : f(n + 1); }';

  test('深遞迴丟進規則自己的 try 接得到', () {
    final engine = JsEngine();
    addTearDown(engine.dispose);

    final caught =
        '${engine.evaluate('try { $runaway f(0); "ok" } catch (e) { "caught:" + e }')}';

    expect(caught, startsWith('caught:'));
    expect(caught, contains('stack overflow'));
  }, skip: quickJsSkip);

  test('沒接住的深遞迴是 RuleJsException，後面的規則照跑', () {
    final engine = JsEngine();
    addTearDown(engine.dispose);

    expect(
      () => engine.evaluate('$runaway f(0)'),
      throwsA(isA<RuleJsException>()),
    );
    expect(engine.evaluate('1 + 1'), 2);
  }, skip: quickJsSkip);

  test('規則 JS 再呼叫規則 JS 時在第 10 層停下', () {
    final rule = AnalyzeRule(
      source: BookSource(
        bookSourceUrl: 'https://js.test',
        bookSourceName: '巢狀',
        jsLib:
            'var depth = 0;'
            'function f() { depth++; return java.getString("@js:f()"); }',
      ),
    ).setContent('<p>x</p>', baseUrl: 'https://js.test/');
    addTearDown(rule.dispose);

    // 內層的 java.getString 接住錯誤回空字串，外層照常結束；數到的層數是
    // 第 10 層還沒開始跑就失敗了。
    expect(rule.getString('@js:f(); depth'), '9');
  }, skip: quickJsSkip);
}

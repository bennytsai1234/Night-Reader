import 'dart:ffi';

import 'package:flutter_js/flutter_js.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/engine/js/rule_js_budget.dart';
import 'package:night_reader/core/exception/app_exception.dart';

/// `JsDeadline` 接到 JavaScriptCore 的執行時限（ADR 0087）：設、清、等網路
/// 時暫停、停止時用極小正值。iOS 才有的私有函式在這裡換成假的。
void main() {
  final setCalls = <String>[];
  final clearCalls = <String>[];
  final group = Pointer<Void>.fromAddress(1);

  setUp(() {
    setCalls.clear();
    clearCalls.clear();
    JscExecutionTimeLimit.register(group);
  });

  tearDown(() {
    JscExecutionTimeLimit.nativesOverride = null;
    JscExecutionTimeLimit.unregister(group);
    JsDeadline.clear();
  });

  void useNatives({bool withClear = true}) {
    JscExecutionTimeLimit.nativesOverride = JscExecutionTimeLimitNatives(
      set: (group, limit, callback, context) => setCalls.add(
        '${group.address} $limit ${callback.address} ${context.address}',
      ),
      clear: withClear ? (group) => clearCalls.add('${group.address}') : null,
    );
  }

  test('設定的剩餘時間套到活著的所有執行環境，回呼傳 null', () {
    useNatives();
    JsDeadline.set(const Duration(seconds: 2));
    expect(setCalls, ['1 2.0 0 0']);

    final second = Pointer<Void>.fromAddress(2);
    JscExecutionTimeLimit.register(second);
    addTearDown(() => JscExecutionTimeLimit.unregister(second));
    setCalls.clear();

    JsDeadline.set(const Duration(milliseconds: 1500));
    expect(setCalls, ['1 1.5 0 0', '2 1.5 0 0']);
  });

  test('要立刻停下時設極小正值，不設 0 秒', () {
    useNatives();
    JsDeadline.set(Duration.zero);
    expect(setCalls, ['1 0.001 0 0']);
  });

  test('規則跑到一半才建的執行環境照剩下的時間設', () {
    useNatives();
    JsDeadline.set(const Duration(seconds: 5));
    setCalls.clear();

    final late = Pointer<Void>.fromAddress(2);
    JscExecutionTimeLimit.register(late);
    addTearDown(() => JscExecutionTimeLimit.unregister(late));

    expect(setCalls, hasLength(1));
    final [groupAddress, seconds, callback, context] = setCalls.single.split(
      ' ',
    );
    expect(groupAddress, '2');
    expect(callback, '0');
    expect(context, '0');
    expect(double.parse(seconds), greaterThan(4));
    expect(double.parse(seconds), lessThanOrEqualTo(5));
  });

  test('清除用 JavaScriptCore 的清掉函式', () {
    useNatives();
    JsDeadline.set(const Duration(seconds: 2));
    setCalls.clear();

    JsDeadline.clear();
    expect(setCalls, isEmpty);
    expect(clearCalls, ['1']);
  });

  test('函式庫沒有清掉函式時用無限大清除', () {
    useNatives(withClear: false);
    JsDeadline.clear();
    expect(setCalls, ['1 Infinity 0 0']);
  });

  test('等網路時清掉，等完照剩下的時間重設', () {
    useNatives();
    final budget = RuleJsBudget.enter();
    try {
      setCalls.clear();
      expect(budget.beginWait(), isNotNull);
      expect(clearCalls, ['1']);
      expect(setCalls, isEmpty);

      budget.endWait();
      expect(setCalls, hasLength(1));
      expect(setCalls.single, startsWith('1 '));
    } finally {
      budget.exit();
    }
    // 規則結束：時限清掉。
    expect(clearCalls, ['1', '1']);
  });

  test('規則碰到上限時設極小正值', () {
    useNatives();
    final budget = RuleJsBudget.enter();
    try {
      setCalls.clear();
      budget.stop(RuleJsLimit.time);
      expect(setCalls, ['1 0.001 0 0']);
    } finally {
      budget.exit();
    }
  });
}

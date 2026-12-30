import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';

/// AI 工作做完、換成結果的那一格起，逐格驗：[result] 還看不到時就先畫好，淡入
/// 的樣子與時長照 [AppMotion.stageSwapInCurve]；讀屏與點擊同一時間只碰得到看得到
/// 的，不會同時念到舊的 [old] 和新的，也按不到還看不見的。
///
/// 剛建出 [result] 的那一格之後叫，中間不能再走時間。呼叫的測試要先
/// `ensureSemantics`。
Future<void> expectResultFadesIn(
  WidgetTester tester, {
  required String result,
  required String old,
}) async {
  final shown = find.text(result);
  const frame = Duration(milliseconds: 8);
  var ahead = 0;
  for (var at = Duration.zero; at < AppMotion.fade + frame * 3; at += frame) {
    if (at > Duration.zero) await tester.pump(frame);
    final fade = tester.widget<FadeTransition>(
      find.ancestor(of: shown, matching: find.byType(FadeTransition)).first,
    );
    final progress = at.inMicroseconds / AppMotion.fade.inMicroseconds;
    final planned = AppMotion.stageSwapInCurve.transform(
      progress.clamp(0.0, 1.0),
    );
    // 差不到 255 分之 1，看不出來。
    expect(fade.opacity.value, closeTo(planned, 1.01 / 255), reason: '$at');
    if (planned == 0 && at > Duration.zero) {
      ahead++;
      expect(tester.renderObject(shown).debugNeedsPaint, isFalse);
    }
    final reachable = planned > 1 / 255
        ? findsOne
        : planned == 0
        ? findsNothing
        : anything;
    final label = RegExp(RegExp.escape(result));
    expect(find.semantics.byLabel(label), reachable, reason: '$at');
    expect(shown.hitTestable(), reachable, reason: '$at');
    expect(find.semantics.byLabel(RegExp(RegExp.escape(old))), findsNothing);
    expect(find.text(old).hitTestable(), findsNothing);
  }
  expect(ahead, greaterThan(2));
  expect(find.text(old), findsNothing);
}

import 'package:flutter/gestures.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// 長按 [at] 把那一項拿起來，手指還按著。
Future<TestGesture> pickUp(WidgetTester tester, Offset at) async {
  final gesture = await tester.startGesture(at);
  await tester.pump(kLongPressTimeout);
  await tester.pump(const Duration(milliseconds: 16));
  return gesture;
}

/// 手指從 [from] 一步一步移到 [to]。
Future<void> moveFinger(
  WidgetTester tester,
  TestGesture gesture,
  Offset from,
  Offset to, {
  int steps = 6,
}) async {
  for (var i = 1; i <= steps; i++) {
    await gesture.moveTo(Offset.lerp(from, to, i / steps)!);
    await tester.pump(const Duration(milliseconds: 16));
  }
}

/// 長按 [from] 拿起來、拖到 [to] 放開；放開後還沒播完。
Future<void> dragToReorder(WidgetTester tester, Offset from, Offset to) async {
  final gesture = await pickUp(tester, from);
  await moveFinger(tester, gesture, from, to);
  await gesture.up();
  await tester.pump();
}

/// 用讀屏的動作把 [item] 那一項往下移一格；要先開
/// [WidgetTester.ensureSemantics]。
void moveDownBySemantics(WidgetTester tester, Finder item) {
  final action = CustomSemanticsAction.getIdentifier(
    CustomSemanticsAction(
      label: WidgetsLocalizations.of(tester.element(item)).reorderItemDown,
    ),
  );
  SemanticsNode? node = tester.getSemantics(item);
  while (node != null &&
      !(node.getSemanticsData().customSemanticsActionIds ?? const []).contains(
        action,
      )) {
    node = node.parent;
  }
  if (node == null) fail('讀屏沒有「往下移」');
  node.owner!.performAction(node.id, SemanticsAction.customAction, action);
}

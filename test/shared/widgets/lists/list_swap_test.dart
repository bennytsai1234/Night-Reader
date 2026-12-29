import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/widgets/lists/list_swap.dart';

/// 清單換看法時先在底下排好再換上（ADR 0037 策略一）。
void main() {
  late ValueNotifier<String> view;

  var swaps = 0;

  Future<void> pumpList(WidgetTester tester, {bool fromBlank = false}) async {
    swaps = 0;
    view = ValueNotifier('甲');
    addTearDown(view.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ValueListenableBuilder(
            valueListenable: view,
            builder: (context, name, _) => ListSwap(
              view: name,
              fromBlank: fromBlank,
              onSwapped: () => swaps++,
              builder: (context, controller) => ListView.builder(
                controller: controller,
                itemExtent: 50,
                itemCount: 100,
                itemBuilder: (context, i) => ListSwapSlot(
                  placeholderBuilder: (_) => const SizedBox.expand(),
                  child: Text('$name$i'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    if (!fromBlank) await tester.pumpAndSettle();
  }

  testWidgets('點狀態列捲回頂端的那個 controller 只帶動畫面上這一份', (tester) async {
    await pumpList(tester);
    final primary = PrimaryScrollController.of(
      tester.element(find.byType(ListSwap)),
    );
    await tester.drag(find.text('甲3'), const Offset(0, -500));
    await tester.pumpAndSettle();
    expect(primary.position.pixels, greaterThan(300));

    view.value = '乙';
    await tester.pump();
    expect(primary.positions, hasLength(1), reason: '底下還在建的那份不算');
    await tester.pumpAndSettle();
    expect(find.text('甲10'), findsNothing);
    expect(primary.positions, hasLength(1));
    expect(primary.position.pixels, greaterThan(300), reason: '捲到的位置照舊');

    primary.jumpTo(0);
    await tester.pumpAndSettle();
    expect(find.text('乙0').hitTestable(), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets('第一份直接建；換看法時一幀一列', (tester) async {
    await pumpList(tester);
    expect(find.text('甲0'), findsOneWidget);
    view.value = '乙';
    var built = 0;
    while (true) {
      await tester.pump(const Duration(milliseconds: 8));
      final now = find.textContaining('乙', skipOffstage: false).evaluate();
      expect(now.length - built, lessThanOrEqualTo(1));
      built = now.length;
      if (!tester.binding.hasScheduledFrame) break;
    }
    expect(find.text('乙0').hitTestable(), findsOneWidget);
    expect(built, greaterThan(10));
  });

  testWidgets('fromBlank：第一份也一幀一列，排好前留白', (tester) async {
    await pumpList(tester, fromBlank: true);
    var built = 0;
    while (tester.binding.hasScheduledFrame) {
      expect(find.byType(Text).hitTestable(), findsNothing);
      await tester.pump(const Duration(milliseconds: 8));
      final now = find.textContaining('甲', skipOffstage: false).evaluate();
      expect(now.length - built, lessThanOrEqualTo(1));
      built = now.length;
      if (swaps > 0) break;
    }
    await tester.pump();
    expect(swaps, 1);
    expect(find.text('甲0').hitTestable(), findsOneWidget);
    expect(
      PrimaryScrollController.of(tester.element(find.byType(ListSwap)))
          .positions,
      hasLength(1),
    );
  });
}

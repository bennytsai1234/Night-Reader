import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/widgets/lists/trailing_swap.dart';

void main() {
  final pressed = <String>[];
  setUp(pressed.clear);

  Future<void> show(WidgetTester tester, String label) => tester.pumpWidget(
    MaterialApp(
      home: Center(
        child: TrailingSwap(
          key: const ValueKey('trailing'),
          child: TextButton(
            key: ValueKey(label),
            onPressed: () => pressed.add(label),
            child: Text(label),
          ),
        ),
      ),
    ),
  );

  testWidgets('列尾淡換到一半又連著換回來，每一格都正常，最後只剩要的那個', (tester) async {
    await show(tester, '開關');
    for (final label in ['把手', '開關', '把手', '開關']) {
      await show(tester, label);
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(milliseconds: 40));
      expect(tester.takeException(), isNull);
    }
    await tester.pumpAndSettle();
    expect(find.text('開關'), findsOneWidget);
    expect(find.text('把手'), findsNothing);
  });

  testWidgets('手指按著列尾時換成別的：放開不會按到換掉的，再按是新的', (tester) async {
    await show(tester, '開關');
    final at = tester.getCenter(find.text('開關'));
    final finger = await tester.startGesture(at);
    await tester.pump(const Duration(milliseconds: 150));
    await show(tester, '把手');
    await tester.pump(const Duration(milliseconds: 40));
    await finger.up();
    await tester.pump();
    expect(pressed, isEmpty);
    await tester.tapAt(at);
    await tester.pumpAndSettle();
    expect(pressed, ['把手']);
  });
}

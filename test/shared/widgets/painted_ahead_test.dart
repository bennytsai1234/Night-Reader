import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/widgets/painted_ahead.dart';

void main() {
  testWidgets('看得見之前念不到也按不到；換一個淡化進度就照新的', (tester) async {
    final semantics = tester.ensureSemantics();
    var taps = 0;
    Future<void> pump(Animation<double> fade) => tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: FadeTransition(
          opacity: fade,
          child: InertUntilSeen(
            fade: fade,
            child: GestureDetector(
              onTap: () => taps++,
              child: const SizedBox.expand(child: Text('書')),
            ),
          ),
        ),
      ),
    );
    final spoken = find.semantics.byLabel('書');
    Future<void> expectSeen(bool seen) async {
      await tester.pump();
      expect(spoken, seen ? findsOne : findsNothing);
      final before = taps;
      await tester.tapAt(const Offset(100, 100));
      expect(taps - before, seen ? 1 : 0);
    }

    final first = AnimationController(vsync: tester);
    addTearDown(first.dispose);
    first.value = PaintedAhead.unseen;
    await pump(first);
    await expectSeen(false);

    // 換成已經全部顯示、之後不會再動的進度。
    await pump(kAlwaysCompleteAnimation);
    await expectSeen(true);

    // 換掉的那個再動也不影響；換回來就照它現在的值。
    first.value = 0;
    await expectSeen(true);
    await pump(first);
    await expectSeen(false);
    first.value = 0.5;
    await expectSeen(true);
    semantics.dispose();
  });
}

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';

void main() {
  double scaleOf(WidgetTester tester) =>
      tester.widget<AnimatedScale>(find.byType(AnimatedScale)).scale;

  Future<void> pumpButton(WidgetTester tester, VoidCallback onTap) =>
      tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: PressScale(
              onTap: onTap,
              child: const SizedBox.square(dimension: 80),
            ),
          ),
        ),
      );

  testWidgets('a light tap springs back right after its frame', (tester) async {
    await pumpButton(tester, () {});
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(PressScale)),
    );
    await tester.pump();
    expect(scaleOf(tester), lessThan(1), reason: '按下縮小');

    await gesture.up();
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump();
    expect(scaleOf(tester), 1, reason: '點擊那一幀畫完就回彈');
  });

  testWidgets('a heavy tap holds the press until its work is done', (
    tester,
  ) async {
    // 點擊那一幀很重（例如推入閱讀器）：回彈不和它擠在一起。
    await pumpButton(tester, () {});
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(PressScale)),
    );
    await tester.pump();

    await gesture.up();
    await tester.pump(const Duration(microseconds: 16001));
    await tester.pump();
    expect(scaleOf(tester), lessThan(1), reason: '重的那一幀與之後的停頓都停在按下的大小');

    await tester.pump(AppMotion.stillGap);
    await tester.pump();
    expect(scaleOf(tester), 1, reason: '停過預留停頓才回彈');
  });

  testWidgets('a tap that pushes a page springs back once it is covered', (
    tester,
  ) async {
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        home: Center(
          child: PressScale(
            onTap: () {
              navigator.currentState!.push(
                MaterialPageRoute<void>(builder: (_) => const SizedBox()),
              );
            },
            child: const SizedBox.square(dimension: 80),
          ),
        ),
      ),
    );
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(PressScale)),
    );
    await tester.pump();
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 40));
    await tester.pump();

    // 換頁中這一頁正被蓋住：停過預留停頓也不回彈，換頁的每一幀都不重畫它。
    await tester.pump(AppMotion.stillGap);
    await tester.pump();
    double scale() => tester
        .widget<AnimatedScale>(
          find.descendant(
            of: find.byType(PressScale, skipOffstage: false),
            matching: find.byType(AnimatedScale, skipOffstage: false),
          ),
        )
        .scale;
    expect(scale(), lessThan(1));

    await tester.pumpAndSettle();
    expect(scale(), 1, reason: '完全蓋住後才回彈');
  });

  testWidgets('system buttons shrink the same way and paint no press tint', (
    tester,
  ) async {
    var enabled = true;
    late StateSetter rebuild;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: StatefulBuilder(
              builder: (context, setState) {
                rebuild = setState;
                return PressScaleButton(
                  builder: (_, states) => IconButton(
                    statesController: states,
                    style: PressScaleButton.style,
                    icon: const Icon(Icons.search_rounded),
                    onPressed: enabled ? () {} : null,
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
    double scale() => tester
        .widget<AnimatedScale>(
          find.descendant(
            of: find.byType(PressScaleButton),
            matching: find.byType(AnimatedScale),
          ),
        )
        .scale;
    var gesture = await tester.startGesture(
      tester.getCenter(find.byType(IconButton)),
    );
    // 系統按鈕要等一小段才算按下（可能是在捲動）。
    await tester.pump(kPressTimeout);
    await tester.pump(const Duration(milliseconds: 50));
    expect(scale(), lessThan(1), reason: '按下縮小');
    final overlay = tester
        .widget<InkWell>(
          find.descendant(
            of: find.byType(IconButton),
            matching: find.byWidgetPredicate((w) => w is InkWell),
          ),
        )
        .overlayColor;
    expect(overlay?.resolve({WidgetState.pressed}), Colors.transparent);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(scale(), 1, reason: '放開回彈');

    // 按著時變成不能按（到了最後一章）：不留在縮小的樣子。
    gesture = await tester.startGesture(
      tester.getCenter(find.byType(IconButton)),
    );
    await tester.pump(kPressTimeout);
    await tester.pump(const Duration(milliseconds: 50));
    expect(scale(), lessThan(1));
    rebuild(() => enabled = false);
    await tester.pumpAndSettle();
    expect(scale(), 1);
    await gesture.up();
  });

  testWidgets('pressing and springing back repaint only the button, not '
      'what holds it', (tester) async {
    var barPaints = 0;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: CustomPaint(
            painter: _CountingPainter(() => barPaints++),
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: PressScale(
                onTap: () {},
                child: const SizedBox.square(dimension: 80),
              ),
            ),
          ),
        ),
      ),
    );
    barPaints = 0;
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(PressScale)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 8));
    await tester.pumpAndSettle();
    expect(scaleOf(tester), 1);
    expect(barPaints, 0, reason: '外面那一條在按壓與回彈的每一幀都不重畫');
  });
}

class _CountingPainter extends CustomPainter {
  _CountingPainter(this.onPaint);

  final VoidCallback onPaint;

  @override
  void paint(Canvas canvas, Size size) => onPaint();

  @override
  bool shouldRepaint(_CountingPainter oldDelegate) => false;
}

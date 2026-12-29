import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/widgets/text/steady_text_style.dart';

void main() {
  testWidgets('換深淺那一格字色就到位，之後不再每格重建', (tester) async {
    var builds = 0;
    late TextStyle style;
    final text = Builder(
      builder: (context) {
        builds++;
        style = DefaultTextStyle.of(context).style;
        return const SizedBox.shrink();
      },
    );
    final page = Scaffold(body: SteadyTextStyle(child: text));
    Future<void> show(ThemeMode mode) => tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.light(),
        darkTheme: ThemeData.dark(),
        themeMode: mode,
        themeAnimationStyle: AnimationStyle.noAnimation,
        home: page,
      ),
    );

    await show(ThemeMode.light);
    // 沒有換色時，和 Material 給的預設字樣一樣。
    final material = DefaultTextStyle.of(
      tester.element(find.byType(SteadyTextStyle)),
    ).style;
    expect(style, material);

    await show(ThemeMode.dark);
    final changed = builds;
    final arrived = style;
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(builds, changed);
    expect(
      arrived,
      DefaultTextStyle.of(tester.element(find.byType(SteadyTextStyle))).style,
    );
  });
}

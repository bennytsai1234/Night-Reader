// 換過配色後按住切換島拖過各分頁：分頁一露出來就是新的配色。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/home/main_page.dart';
import 'package:night_reader/shared/widgets/glass/floating_tab_bar.dart';

class _Tab extends StatelessWidget {
  const _Tab(this.name);

  final String name;

  @override
  Widget build(BuildContext context) => ColoredBox(
    key: ValueKey(name),
    color: Theme.of(context).colorScheme.primary,
    child: const SizedBox.expand(),
  );
}

void main() {
  const size = Size(393, 852);
  const names = ['甲', '乙', '丙'];

  testWidgets('拖著切換島走一遍，露出來的分頁都是新配色', (tester) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final color = ValueNotifier<Color>(Colors.red);
    addTearDown(color.dispose);
    final page = MainPage(
      destinations: [
        for (final (i, name) in names.indexed)
          MainDestination(
            icon: Icons.book_outlined,
            label: '第$i',
            page: _Tab(name),
          ),
      ],
    );
    await tester.pumpWidget(
      ValueListenableBuilder(
        valueListenable: color,
        builder: (_, color, _) => MaterialApp(
          themeAnimationDuration: Duration.zero,
          theme: ThemeData(colorScheme: ColorScheme.light(primary: color)),
          home: page,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final bar = find.byType(FloatingTabBar);
    Offset tab(int i) =>
        tester.getCenter(find.descendant(of: bar, matching: find.text('第$i')));
    // 各分頁都看過一次，留著舊配色。
    for (final i in [1, 2, 0]) {
      await tester.tapAt(tab(i));
      await tester.pumpAndSettle();
    }

    final shown = <String>{};
    final stale = <String>[];
    void look(int frame) {
      for (final name in names) {
        final finder = find.byKey(ValueKey(name), skipOffstage: false);
        if (finder.evaluate().isEmpty) continue;
        final rect = tester.getRect(finder);
        if (!rect.overlaps(Offset.zero & size)) continue;
        shown.add(name);
        if (tester.widget<ColoredBox>(finder).color != color.value) {
          stale.add('第 $frame 格 $name');
        }
      }
    }

    final (first, last) = (tab(0), tab(2));
    color.value = Colors.green;
    final finger = await tester.startGesture(first);
    for (var i = 0; i < 140; i++) {
      if (i > 20) {
        await finger.moveTo(
          Offset.lerp(first, last, ((i - 20) / 80).clamp(0, 1))!,
        );
      }
      await tester.pump(const Duration(microseconds: 8333));
      look(i);
    }
    await finger.up();
    for (var i = 140; i < 200; i++) {
      await tester.pump(const Duration(microseconds: 8333));
      look(i);
    }
    expect(shown, names.toSet());
    expect(stale, isEmpty);
  });
}

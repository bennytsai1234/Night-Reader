import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/lists/kept_rows.dart';

/// 兩列：第一列在自己的 build 裡讀主題與字級，第二列的顏色由外層帶進去。
class _Rows extends StatefulWidget {
  const _Rows();

  @override
  State<_Rows> createState() => _RowsState();
}

class _RowsState extends State<_Rows> {
  final KeptRows _rows = KeptRows();
  int built = 0;

  void refresh() => setState(() {});

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    return Column(
      children: [
        _rows.of('own', 0, () {
          built++;
          return const GroupedRow(title: '自己讀', translateTitle: false);
        }),
        _rows.of('given', primary, () {
          built++;
          return ColoredBox(
            key: const ValueKey('given'),
            color: primary,
            child: const SizedBox(height: 10, width: 10),
          );
        }),
      ],
    );
  }
}

void main() {
  Widget app({required Color seed, double scale = 1}) => MaterialApp(
    themeAnimationDuration: Duration.zero,
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(
        seedColor: seed,
        brightness: seed == Colors.red ? Brightness.light : Brightness.dark,
      ),
    ),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context)
          .copyWith(textScaler: TextScaler.linear(scale)),
      child: child!,
    ),
    home: const Scaffold(body: _Rows()),
  );

  testWidgets('內容沒變的列沿用同一個元件；換主題、換字級時照樣更新', (tester) async {
    await tester.pumpWidget(app(seed: Colors.red));
    final state = tester.state<_RowsState>(find.byType(_Rows));
    Widget row() => tester.widget(find.byType(GroupedRow));
    Color? textColor() => tester
        .widget<RichText>(
          find.descendant(
            of: find.text('自己讀'),
            matching: find.byType(RichText),
          ),
        )
        .text
        .style!
        .color;
    Color given() =>
        tester.widget<ColoredBox>(find.byKey(const ValueKey('given'))).color;

    final kept = row();
    final color = textColor();
    final primary = given();
    final height = tester.getSize(find.text('自己讀')).height;
    state.refresh();
    await tester.pump();
    expect(state.built, 2);

    await tester.pumpWidget(app(seed: Colors.blue));
    await tester.pumpAndSettle();
    expect(row(), same(kept));
    expect(textColor(), isNot(color));
    expect(given(), isNot(primary));
    expect(state.built, 3, reason: '只有把主題色帶進去的那一列重建');

    await tester.pumpWidget(app(seed: Colors.blue, scale: 2));
    await tester.pumpAndSettle();
    expect(row(), same(kept));
    expect(
      tester.getSize(find.text('自己讀')).height,
      moreOrLessEquals(height * 2, epsilon: 2),
    );
  });
}

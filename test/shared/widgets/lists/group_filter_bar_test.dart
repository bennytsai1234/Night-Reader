import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/group_filter_bar.dart';

import '../../../support/tap_reach.dart';

void main() {
  Future<List<String?>> pumpBar(
    WidgetTester tester, {
    String? selected,
    List<String> groups = const ['精品', '男頻', '女頻'],
  }) async {
    final changes = <String?>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(16),
            child: GroupFilterBar<String?>(
              all: const GroupFilterOption<String?>(null, '全部', count: 12),
              groups: [
                for (var i = 0; i < groups.length; i++)
                  GroupFilterOption<String?>(
                    groups[i],
                    groups[i],
                    count: i + 1,
                  ),
              ],
              selected: selected,
              onChanged: changes.add,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    return changes;
  }

  testWidgets('shows every group with its source count', (tester) async {
    await pumpBar(tester);

    expect(find.text('全部'), findsOneWidget);
    expect(find.text('12'), findsOneWidget);
    expect(find.text('精品'), findsOneWidget);
    expect(find.text('女頻'), findsOneWidget);
    expect(find.text('3'), findsOneWidget);
  });

  testWidgets('reports a different group and ignores the selected one', (
    tester,
  ) async {
    final changes = await pumpBar(tester, selected: '男頻');

    await tester.tap(find.text('男頻'));
    await tester.tap(find.text('精品'));
    await tester.tap(find.text('全部'));

    expect(changes, ['精品', null]);
  });

  testWidgets('picker sheet lists, filters and applies groups', (tester) async {
    final changes = await pumpBar(
      tester,
      selected: '精品',
      groups: [for (var i = 0; i < 20; i++) '分組$i'],
    );

    await tester.tap(find.bySemanticsLabel('全部分組'));
    await tester.pumpAndSettle();
    expect(find.text('選擇分組'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '分組1');
    await tester.pump();
    final sheet = find.byType(BottomSheet);
    // 分組1 與 分組10–19 符合，「全部」在篩選時隱藏。
    expect(
      find.descendant(of: sheet, matching: find.byType(GlassCapsule)),
      findsNWidgets(11),
    );
    expect(find.descendant(of: sheet, matching: find.text('全部')), findsNothing);

    await tester.tap(find.descendant(of: sheet, matching: find.text('分組15')));
    await tester.pumpAndSettle();

    expect(find.text('選擇分組'), findsNothing);
    expect(changes, ['分組15']);
  });

  testWidgets('choosing 全部 in the sheet reports the null value', (
    tester,
  ) async {
    final changes = await pumpBar(tester, selected: '精品');

    await tester.tap(find.bySemanticsLabel('全部分組'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(of: find.byType(BottomSheet), matching: find.text('全部')),
    );
    await tester.pumpAndSettle();

    expect(changes, [null]);
  });

  testWidgets('closing the sheet changes nothing', (tester) async {
    final changes = await pumpBar(tester, selected: '精品');

    await tester.tap(find.bySemanticsLabel('全部分組'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('關閉'));
    await tester.pumpAndSettle();

    expect(changes, isEmpty);
  });

  Future<void> pumpControlledBar(
    WidgetTester tester, {
    String? selected,
  }) async {
    await tester.binding.setSurfaceSize(const Size(360, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(16),
            child: _ControlledBar(selected: selected),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  void expectSelectedChipVisible(WidgetTester tester, String label) {
    final capsule = find.ancestor(
      of: find.text(label),
      matching: find.byType(GlassCapsule),
    );
    expect(capsule, findsOneWidget);
    expect(tester.widget<GlassCapsule>(capsule).selected, isTrue);

    final viewport = tester.getRect(
      find.descendant(
        of: find.byWidgetPredicate((widget) => widget is GroupFilterBar),
        matching: find.byType(Scrollable),
      ),
    );
    final chip = tester.getRect(capsule);
    expect(chip.left, greaterThanOrEqualTo(viewport.left - 0.5));
    expect(chip.right, lessThanOrEqualTo(viewport.right + 0.5));
  }

  testWidgets('reveals the selected group when it starts out of view', (
    tester,
  ) async {
    await pumpControlledBar(tester, selected: '分組19');

    expectSelectedChipVisible(tester, '分組19');
  });

  testWidgets('reveals a group picked far away in the sheet', (tester) async {
    await pumpControlledBar(tester, selected: '分組0');
    expectSelectedChipVisible(tester, '分組0');

    await tester.tap(find.bySemanticsLabel('全部分組'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(BottomSheet),
        matching: find.text('分組19'),
      ),
    );
    await tester.pumpAndSettle();

    expectSelectedChipVisible(tester, '分組19');
  });

  testWidgets('the capsules and the grid button stay 34 tall but reach 44', (
    tester,
  ) async {
    await pumpBar(tester);
    final bar = find.byType(GroupFilterBar<String?>);
    final grid = find.byIcon(Icons.grid_view_rounded);
    final button = find.ancestor(
      of: grid,
      matching: find.byType(GlassIconButton),
    );
    final rect = tester.getRect(button);
    expect(rect.size, const Size.square(GroupFilterBar.height));

    final far = reach(tester, rect, bar, max: 12);
    expect(far.top, closeTo(5, 0.5));
    expect(far.bottom, closeTo(5, 0.5));
  });

  group('分組很多時先建看得到的', () {
    const count = 24;
    const frame = Duration(milliseconds: 16);
    final names = [for (var i = 0; i < count; i++) '分組${i + 10}'];

    late ValueNotifier<({List<String> groups, String? selected})> shown;

    /// 面板先開著，分組晚一點才讀到。
    Future<void> openThenLoad(
      WidgetTester tester, {
      String? selected,
      bool busy = false,
      bool touchFirst = false,
      List<String>? groups,
    }) async {
      await tester.binding.setSurfaceSize(const Size(360, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      shown = ValueNotifier((groups: const [], selected: null));
      addTearDown(shown.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  ValueListenableBuilder(
                    valueListenable: shown,
                    builder: (_, value, _) => GroupFilterBar<String?>(
                      all: const GroupFilterOption(null, '全部', count: count),
                      groups: [
                        for (final name in value.groups)
                          GroupFilterOption(name, name, count: 3),
                      ],
                      selected: value.selected,
                      onChanged: (picked) => shown.value = (
                        groups: shown.value.groups,
                        selected: picked,
                      ),
                    ),
                  ),
                  if (busy) const CircularProgressIndicator(),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      if (touchFirst) {
        await tester.tapAt(
          tester.getCenter(find.byType(SingleChildScrollView)),
        );
        await tester.pump(const Duration(seconds: 1));
      }
      shown.value = (groups: groups ?? names, selected: selected);
      await tester.pump();
    }

    /// 建好的分組膠囊，由左到右。
    List<String> built(WidgetTester tester) => [
      for (final name in names)
        if (find.text(name).evaluate().isNotEmpty) name,
    ];

    double offset(WidgetTester tester) => tester
        .state<ScrollableState>(
          find.descendant(
            of: find.byType(GroupFilterBar<String?>),
            matching: find.byType(Scrollable),
          ),
        )
        .position
        .pixels;

    /// 讀到的那一格：畫面上滿滿的，看不到的最多多建三顆。
    void expectOnlyVisible(WidgetTester tester) {
      final viewport = tester.getRect(find.byType(SingleChildScrollView));
      final chips = [
        for (final name in built(tester))
          tester.getRect(
            find.ancestor(
              of: find.text(name),
              matching: find.byType(GlassCapsule),
            ),
          ),
      ];
      expect(chips, hasLength(lessThan(count)));
      expect(chips.last.right, greaterThanOrEqualTo(viewport.right));
      expect(
        chips.where((chip) => chip.left >= viewport.right),
        hasLength(lessThanOrEqualTo(3)),
      );
    }

    void expectCentered(WidgetTester tester, String name) {
      expectSelectedChipVisible(tester, name);
      final viewport = tester.getRect(find.byType(SingleChildScrollView));
      expect(
        tester.getCenter(find.text(name)).dx,
        closeTo(viewport.center.dx, 20),
      );
    }

    testWidgets('讀到的那一格只建看得到的，其餘靜止後一格一顆接在右邊', (tester) async {
      await openThenLoad(tester);
      expectOnlyVisible(tester);

      final first = tester.getRect(find.text(names.first));
      await tester.pump(AppMotion.stillGap + frame);
      var before = built(tester);
      for (var i = 0; i < count && before.length < count; i++) {
        await tester.pump(frame);
        final now = built(tester);
        expect(now, names.take(now.length), reason: '照順序接在右邊');
        expect(now.length - before.length, lessThanOrEqualTo(1));
        before = now;
      }
      expect(built(tester), names);
      expect(tester.getRect(find.text(names.first)), first);
      expect(offset(tester), 0);
    });

    testWidgets('旁邊一直有動畫時半秒後也會補', (tester) async {
      await openThenLoad(tester, busy: true);
      expectOnlyVisible(tester);

      await tester.pump(AppMotion.latencySettle);
      for (var i = 0; i < count; i++) {
        await tester.pump(frame);
      }
      expect(built(tester), names);
    });

    testWidgets('手指一碰到就補齊，能一路捲到底', (tester) async {
      await openThenLoad(tester);

      final finger = await tester.startGesture(
        tester.getCenter(find.byType(SingleChildScrollView)),
      );
      await tester.pump();
      expect(built(tester), names);
      expect(offset(tester), 0);

      // 第一段只用來認出是拖曳。
      await finger.moveBy(const Offset(-50, 0));
      await finger.moveBy(const Offset(-5000, 0));
      await tester.pump();
      await finger.up();
      await tester.pumpAndSettle();
      final viewport = tester.getRect(find.byType(SingleChildScrollView));
      expect(
        tester.getRect(find.text(names.last)).right,
        lessThanOrEqualTo(viewport.right),
      );
    });

    testWidgets('捲到中間後分組數字更新，位置不跳', (tester) async {
      await openThenLoad(tester);
      await tester.drag(
        find.byType(SingleChildScrollView),
        const Offset(-400, 0),
      );
      await tester.pumpAndSettle();
      final before = offset(tester);
      expect(before, greaterThan(100));

      shown.value = (groups: [...names], selected: null);
      await tester.pump();
      expect(built(tester), names);
      await tester.pumpAndSettle();
      expect(offset(tester), before);
    });

    testWidgets('讀到時選中的在畫面外：當格就捲到中間', (tester) async {
      await openThenLoad(tester, selected: names[15]);
      expect(built(tester), names);
      await tester.pumpAndSettle();
      expectCentered(tester, names[15]);
    });

    testWidgets('選了還沒建的分組：補齊並捲到中間', (tester) async {
      await openThenLoad(tester);
      expect(built(tester), isNot(contains(names[15])));

      shown.value = (groups: names, selected: names[15]);
      await tester.pump();
      expect(built(tester), names);
      await tester.pumpAndSettle();
      expectCentered(tester, names[15]);
    });

    testWidgets('分組還沒讀到就碰過這一列，讀到時照樣只建看得到的', (tester) async {
      await openThenLoad(tester, touchFirst: true);
      expectOnlyVisible(tester);
    });

    testWidgets('半形片假名與組合表情照看起來的寬度估，不會少建右緣那一顆', (tester) async {
      Future<int> builtWith(String unit) async {
        await openThenLoad(
          tester,
          groups: [for (var i = 0; i < count; i++) '${unit * 4}${i + 10}'],
        );
        final chips = find.byType(GlassCapsule).evaluate().length;
        await tester.pumpWidget(const SizedBox.shrink());
        return chips;
      }

      expect(await builtWith('ｶ'), await builtWith('a'));
      expect(await builtWith('👨‍👩‍👧'), await builtWith('家'));
    });

    testWidgets('補到一半就關掉不出錯', (tester) async {
      await openThenLoad(tester);
      await tester.pump(AppMotion.stillGap + frame);
      await tester.pump(frame);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });
}

class _ControlledBar extends StatefulWidget {
  const _ControlledBar({required this.selected});

  final String? selected;

  @override
  State<_ControlledBar> createState() => _ControlledBarState();
}

class _ControlledBarState extends State<_ControlledBar> {
  late String? _selected = widget.selected;

  @override
  Widget build(BuildContext context) {
    return GroupFilterBar<String?>(
      all: const GroupFilterOption<String?>(null, '全部', count: 20),
      groups: [
        for (var i = 0; i < 20; i++)
          GroupFilterOption<String?>('分組$i', '分組$i', count: i + 1),
      ],
      selected: _selected,
      onChanged: (value) => setState(() => _selected = value),
    );
  }
}

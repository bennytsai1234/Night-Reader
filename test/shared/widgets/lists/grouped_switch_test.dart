import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/lists/trailing_swap.dart';

void main() {
  Widget host(Widget child) => MaterialApp(
    home: Scaffold(body: Center(child: child)),
  );

  testWidgets('is a 40x24 track', (tester) async {
    await tester.pumpWidget(
      host(GroupedSwitch(value: true, onChanged: (_) {})),
    );

    expect(tester.getSize(find.byType(GroupedSwitch)), const Size(40, 24));
  });

  testWidgets('a tap toggles it', (tester) async {
    bool? changed;
    await tester.pumpWidget(
      host(GroupedSwitch(value: false, onChanged: (v) => changed = v)),
    );

    await tester.tap(find.byType(GroupedSwitch));

    expect(changed, isTrue);
  });

  testWidgets('a disabled switch is announced as disabled', (tester) async {
    await tester.pumpWidget(host(const GroupedSwitch(value: false)));

    expect(
      tester.getSemantics(
        find
            .descendant(
              of: find.byType(GroupedSwitch),
              matching: find.byType(Semantics),
            )
            .first,
      ),
      matchesSemantics(
        hasToggledState: true,
        hasEnabledState: true,
        isEnabled: false,
      ),
    );
  });

  testWidgets('a switch row is 48 tall and so are its card neighbours', (
    tester,
  ) async {
    await tester.pumpWidget(
      host(
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            GroupedSection(
              children: [
                const GroupedRow(title: '一般列'),
                GroupedSwitchRow(title: '開關列', value: true, onChanged: (_) {}),
              ],
            ),
          ],
        ),
      ),
    );

    expect(
      tester.getSize(find.byType(GroupedSwitchRow)).height,
      AppGrouped.controlRowHeight,
    );
    final plain = find
        .ancestor(of: find.text('一般列'), matching: find.byType(ConstrainedBox))
        .first;
    expect(tester.getSize(plain).height, AppGrouped.controlRowHeight);
  });

  group('a switch at the end of a tappable row', () {
    // 書源列、替換規則列的樣子：整列點了開編輯，列尾是開關。
    Future<({List<bool> toggled, List<String> rowTaps})> pumpRow(
      WidgetTester tester,
    ) async {
      final toggled = <bool>[];
      final rowTaps = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: InkWell(
                onTap: () => rowTaps.add('edit'),
                child: SizedBox(
                  height: 79,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Row(
                      children: [
                        const Expanded(child: Text('規則')),
                        TrailingSwap(
                          child: Padding(
                            padding: const EdgeInsets.only(left: 10),
                            child: GroupedSwitch(
                              value: false,
                              onChanged: toggled.add,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      return (toggled: toggled, rowTaps: rowTaps);
    }

    testWidgets('a tap up to 22 above or below the track toggles it, not '
        'the row', (tester) async {
      final row = await pumpRow(tester);
      final track = tester.getRect(find.byType(GroupedSwitch));
      expect(track.size, const Size(40, 24), reason: '畫出來的大小不變');

      await tester.tapAt(track.center - const Offset(0, 15));
      await tester.tapAt(track.center + const Offset(0, 21));
      expect(row.toggled, [true, true]);
      expect(row.rowTaps, isEmpty);

      await tester.tapAt(track.center - const Offset(0, 23));
      expect(row.toggled, hasLength(2));
      expect(row.rowTaps, ['edit'], reason: '44 以外照舊是整列的點擊');
    });

    testWidgets('the 2 beside the track on the text side also toggles', (
      tester,
    ) async {
      final row = await pumpRow(tester);
      final track = tester.getRect(find.byType(GroupedSwitch));
      await tester.tapAt(track.centerLeft - const Offset(1.5, 0));
      expect(row.toggled, [true]);
      expect(row.rowTaps, isEmpty);
    });
  });
}

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';

void main() {
  testWidgets('a capsule whose name does not fit drags the name without '
      'tapping, and a tap still opens it', (tester) async {
    var taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 150,
              child: Row(
                children: [
                  Flexible(
                    child: GlassCapsule(
                      label: '起點中文網・全本小說免費閱讀（備用）',
                      icon: Icons.layers_outlined,
                      trailingIcon: Icons.expand_more_rounded,
                      selected: true,
                      blur: false,
                      onTap: () => taps++,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    final capsule = find.byType(GlassCapsule);
    // 收到最後一個完整的字，膠囊比可用的 150 窄。
    expect(tester.getSize(capsule).width, lessThan(150));
    final line = find.descendant(
      of: capsule,
      matching: find.byType(SingleChildScrollView),
    );
    await tester.drag(line, const Offset(-40, 0));
    await tester.pumpAndSettle();
    final position = tester
        .state<ScrollableState>(
          find.descendant(of: line, matching: find.byType(Scrollable)),
        )
        .position;
    expect(position.pixels, greaterThan(0));
    expect(taps, 0);

    await tester.tap(capsule);
    await tester.pumpAndSettle();
    expect(taps, 1);
  });
}

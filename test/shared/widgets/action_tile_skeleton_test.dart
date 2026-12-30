import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/action_tiles.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';

import '../../support/skeleton_match.dart';

void main() {
  for (final brightness in Brightness.values) {
    for (final scale in [1.0, 2.0]) {
      testWidgets('動作鈕載入中就是卡片底，圖示與字的位置和載好一樣'
          '（${brightness.name}，字級 $scale）', (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(AppStyle.paper, brightness),
            home: MediaQuery.withClampedTextScaling(
              minScaleFactor: scale,
              maxScaleFactor: scale,
              child: Scaffold(
                body: Row(
                  children: [
                    const Expanded(child: ActionTileSkeleton(label: '已在書架')),
                    Expanded(
                      child: ActionTile(
                        icon: Icons.library_add_check_rounded,
                        label: '已在書架',
                        onTap: () {},
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

        final tile = tester.getRect(find.byType(ActionTile));
        final shapes = find.byType(SkeletonShapes);
        final skeleton = skeletonLayoutOf(tester, shapes);
        final fromSkeleton = Offset(tile.left, 0);
        expect(skeleton.cards.single.shift(fromSkeleton), tile);
        final card = tester
            .widget<SkeletonShapes>(shapes)
            .shapes(tile.size)
            .singleWhere((shape) => shape.fill != null);
        expect(card.fill, AppChrome.of(tester.element(shapes)).groupedSurface);

        final marks = [
          for (final mark in skeleton.marks) mark.shift(fromSkeleton),
        ];
        final content = contentLayoutOf(
          tester,
          find.byType(ActionTile),
          cards: [tile],
        ).marks;
        expect(
          skeletonMismatches(
            SkeletonLayout(marks: marks, cards: const []),
            SkeletonLayout(marks: content, cards: const []),
            visible: tile,
          ),
          isEmpty,
        );
        expect(marks, hasLength(2));
      });
    }
  }

  testWidgets('停用的動作鈕載入中就一樣淡，載好不會再變淡一次', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: Scaffold(
          body: Row(
            children: [
              for (final enabled in [true, false]) ...[
                Expanded(
                  child: ActionTileSkeleton(label: '換源', enabled: enabled),
                ),
                Expanded(
                  child: ActionTile(
                    icon: Icons.swap_horiz_rounded,
                    label: '換源',
                    onTap: enabled ? () {} : null,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );

    List<double> dims(Finder tiles) => [
      for (final tile in tiles.evaluate())
        tester
            .widgetList<Opacity>(
              find.descendant(
                of: find.byElementPredicate((element) => element == tile),
                matching: find.byType(Opacity),
              ),
            )
            .fold(1, (value, dim) => value * dim.opacity),
    ];
    final skeletons = dims(find.byType(ActionTileSkeleton));
    expect(skeletons, [1, lessThan(1)]);
    expect(skeletons, dims(find.byType(ActionTile)));
  });
}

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
        final content = contentLayoutOf(tester, find.byType(ActionTile)).marks;
        for (final mark in marks) {
          expect(
            content.any(
              (rect) =>
                  (rect.topLeft - mark.topLeft).distance < 0.5 &&
                  (rect.bottomRight - mark.bottomRight).distance < 0.5,
            ),
            isTrue,
            reason: '$mark 對不到內容 $content',
          );
        }
        expect(marks, hasLength(2));
      });
    }
  }
}

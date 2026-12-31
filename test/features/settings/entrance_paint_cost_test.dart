import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton_reveal.dart';

import '../../support/app_harness.dart';
import '../../support/navigation_budget.dart';

/// 進設定頁時，整頁的字不擠在骨架開始換成內容的那一格一起第一次畫：字形要
/// 現做，手機會在畫面剛動起來時停住（ADR 0037 策略一）。先畫也只畫剛建好的
/// 那一列，骨架停著、呼吸的每一格都不多畫底下的內容（ADR 0035）。
void main() {
  testWidgets('進設定頁：先畫的兩頁一格一列，其他頁換場才畫', (tester) async {
    setUpPhone(tester);
    await tester.runAsync(() async {
      await setUpApp();
      await seedLibrary(withContent: false);
    });
    await pumpApp(tester);
    await tester.tap(find.text('我的').first);
    await settle(tester);

    for (final (page, ahead) in [
      ('外觀與主題', true),
      ('閱讀偏好', true),
      ('朗讀與語音', false),
    ]) {
      final frame = <RenderParagraph>[];
      final times = <RenderParagraph, int>{};
      debugOnProfilePaint = (object) {
        if (object is RenderParagraph) frame.add(object);
      };
      // 每一格：在哪一段、清單裡畫了幾段字、其中幾段是第一次。
      final frames = <({String stage, int painted, int fresh})>[];
      final list = find.byType(GroupedListView, skipOffstage: false).last;
      try {
        await tester.tap(find.text(page));
        for (var i = 0; i < 180; i++) {
          frame.clear();
          await tester.pump(const Duration(milliseconds: 8));
          final route = ModalRoute.of(tester.element(list))!;
          if (route.isFirst) continue;
          final listed = tester.renderObject(list);
          final texts = [
            for (final text in frame)
              if (_isUnder(text, listed)) text,
          ];
          var fresh = 0;
          for (final text in texts) {
            if ((times[text] = (times[text] ?? 0) + 1) == 1) fresh++;
          }
          final layers = tester
              .renderObjectList<RenderSkeletonRevealLayer>(
                find.descendant(
                  of: list,
                  matching: find.byType(SkeletonRevealLayer),
                ),
              )
              .toList();
          final stage = !route.animation!.isCompleted
              ? '進場'
              : layers.any((layer) => layer.revealPartial)
              ? '換場'
              : find
                    .descendant(of: list, matching: find.byType(SkeletonShapes))
                    .evaluate()
                    .isNotEmpty
              ? '骨架'
              : '內容';
          frames.add((stage: stage, painted: texts.length, fresh: fresh));
        }
      } finally {
        debugOnProfilePaint = null;
      }
      Iterable<int> freshIn(String stage) =>
          frames.where((f) => f.stage == stage).map((f) => f.fresh);
      expect(frames.map((f) => f.stage).toSet(), {'進場', '骨架', '換場', '內容'});
      expect(freshIn('進場'), everyElement(0), reason: '$page 換頁動畫中不畫內容');
      if (ahead) {
        expect(freshIn('骨架').where((n) => n > 0).length, greaterThan(5));
        expect(
          freshIn('骨架'),
          everyElement(lessThanOrEqualTo(12)),
          reason: page,
        );
        expect(freshIn('換場'), everyElement(0), reason: '$page 換場時字都畫過了');
        for (final f in frames.where((f) => f.stage != '內容')) {
          expect(f.painted, f.fresh, reason: '$page 畫過的列不重畫');
        }
      } else {
        // 換場的第一格濃度還是 0，算在骨架那一段。
        final drawn = frames.where((f) => f.stage != '內容' && f.fresh > 0);
        expect(drawn, hasLength(1), reason: '$page 照舊換場時整頁一起畫');
      }
      await settle(tester);
      Navigator.of(tester.element(find.text(page).last)).pop();
      await settle(tester);
    }
    await tearDownApp(tester);
  });
}

bool _isUnder(RenderObject object, RenderObject ancestor) {
  for (RenderObject? at = object; at != null; at = at.parent) {
    if (identical(at, ancestor)) return true;
  }
  return false;
}

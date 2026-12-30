import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/models/replace_rule.dart';
import 'package:night_reader/features/reader/features/replace_rule/reader_replace_rule_editor_sheet.dart';
import 'package:night_reader/features/reader/features/replace_rule/replace_rule_drafts.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';

import '../../../../support/opener.dart';
import '../../../../support/screen.dart';
import '../../../../support/skeleton_match.dart';

/// 規則編輯面板有八個輸入框，一次建完會讓滑入的第一幀卡住。滑入時只畫
/// 骨架，滑到位才逐列建，骨架和換上的內容逐塊對得上（ADR 0029）。
void main() {
  setUp(ReplaceRuleDrafts.instance.clear);

  final skeleton = find.byType(SkeletonShapes);
  final fields = find.byType(TextField);

  for (final brightness in Brightness.values) {
    for (final scale in [1.0, 1.3]) {
      testWidgets('滑入時不建輸入框，之後每幀最多多建一個；骨架對得上內容'
          '（$brightness、字級 $scale）', (tester) async {
        // 夠高，整張面板不必捲動，高度不對時真的會長高或縮短。
        useScreen(tester, const Size(393 * 3, 2400 * 3), 3);
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await pumpOpener(
          tester,
          (context) => ReaderReplaceRuleEditorSheet.show(
            context,
            // 沒改到字的規則：試跑結果和測試原文一樣長。
            rule: ReplaceRule(
              name: '去廣告',
              group: '自訂',
              pattern: r'junk\d+',
              replacement: '換掉',
              scope: '甲書',
              excludeScope: '乙書',
            ),
            testSample: '天色漸暗，城門即將關閉。',
            onSave: (_) async {},
          ),
          theme: buildAppTheme(AppStyle.paper, brightness),
        );
        await tester.tap(find.text('open'));
        await tester.pump();
        expect(fields, findsNothing, reason: '滑入第一幀就建了輸入框');
        expect(skeleton, findsOneWidget);

        final sheet = find.byType(AppBottomSheet);
        final first = tester.getSize(sheet);
        SkeletonLayout? drawn;
        double? lastTop;
        var built = 0;
        var tail = 0;
        for (var frame = 1; tail < 20; frame++) {
          expect(frame, lessThan(600), reason: '骨架一直沒換完');
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 1)),
          );
          await tester.pump(const Duration(milliseconds: 8));
          expect(tester.getSize(sheet), first, reason: '第 $frame 幀高度變了');
          final top = tester.getRect(sheet).top;
          final now = fields.evaluate().length;
          if (top != lastTop) {
            expect(now, 0, reason: '第 $frame 幀還在滑就建了輸入框');
          } else if (skeleton.evaluate().isNotEmpty) {
            drawn ??= skeletonLayoutOf(tester, skeleton);
          }
          lastTop = top;
          expect(now - built, lessThanOrEqualTo(1), reason: '第 $frame 幀');
          built = now;
          if (skeleton.evaluate().isEmpty) tail++;
        }
        expect(built, 8);
        if (scale != 1) return;
        // 輸入框裡的字由輸入框自己畫，量不到，只比框外的每一塊。
        final content = find.byType(GroupedSheetContent);
        final boxes = [
          for (final field in fields.evaluate())
            tester.getRect(find.byWidget(field.widget)),
        ];
        expect(
          skeletonMismatches(
            SkeletonLayout(
              marks: [
                for (final mark in drawn!.marks)
                  if (!boxes.any((box) => box.contains(mark.center))) mark,
              ],
              cards: drawn.cards,
            ),
            contentLayoutOf(tester, content),
            visible: tester.getRect(content),
          ),
          isEmpty,
        );
      });
    }
  }
}

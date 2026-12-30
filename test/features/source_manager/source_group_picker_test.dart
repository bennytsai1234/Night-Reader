import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/features/source_manager/widgets/source_group_dialogs.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';

import '../../support/opener.dart';

/// 分組「選成員」頁：打開、勾選、搜尋時每一幀做多少事（ADR 0037）。
void main() {
  testWidgets('打開時一格最多建一列，勾一個只重建那一列', (tester) async {
    Set<String>? chosen;
    await pumpOpener(
      tester,
      (context) async => chosen = await showSourceGroupMemberPicker(
        context,
        actionLabel: '加入',
        group: '小說',
        sources: [
          for (var i = 0; i < 300; i++)
            BookSource(
              bookSourceUrl: 'https://s$i.example',
              bookSourceName: '書源$i',
            ),
        ],
      ),
      label: '打開',
      theme: buildAppTheme(AppStyle.paper, Brightness.light),
    );
    await tester.tap(find.text('打開'));

    var rows = 0;
    debugOnRebuildDirtyWidget = (element, _) {
      if (element.widget is GroupedCheckRow) rows++;
    };
    try {
      final perFrame = <int>[];
      do {
        rows = 0;
        await tester.pump(const Duration(milliseconds: 8));
        perFrame.add(rows);
      } while (tester.binding.hasScheduledFrame && perFrame.length < 300);
      expect(perFrame, everyElement(lessThanOrEqualTo(1)));
      expect(perFrame.first, 0);

      rows = 0;
      await tester.tap(find.text('書源3'));
      await tester.pumpAndSettle();
      expect(rows, 1);
    } finally {
      debugOnRebuildDirtyWidget = null;
    }
    expect(find.text('完成（1）'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '沒有這個');
    await tester.pumpAndSettle();
    expect(find.byType(GroupedCheckRow), findsNothing);
    await tester.enterText(find.byType(TextField), 's299');
    await tester.pumpAndSettle();
    await tester.tap(find.text('書源299'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('完成（2）'));
    await tester.pumpAndSettle();
    expect(chosen, {'https://s3.example', 'https://s299.example'});
  });
}

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/text_view/reader_text_view.dart';

import '../../support/app_harness.dart';
import '../../support/navigation_budget.dart';

// 整個 App 一個檔案只開一次（setUpApp）。
void main() {
  testWidgets('自動翻頁時長按正文提示不能選字，同一則提示不疊第二次', (tester) async {
    setUpPhone(tester);
    await tester.runAsync(() async {
      await setUpApp();
      await seedLibrary();
    });
    await pumpApp(tester);
    await openReader(tester);
    await rest(tester);

    const centre = Offset(196, 420);
    await showReaderMenu(tester);
    await tester.tap(find.byTooltip('開始自動翻頁'));
    await rest(tester);
    // 收起選單，長按才落在正文上（選單開著時不提示）。
    var reader = tester.widget<ReaderTextView>(find.byType(ReaderTextView));
    if (reader.controlsVisible?.value ?? false) {
      await tester.binding.handlePopRoute();
      await rest(tester);
    }
    reader = tester.widget<ReaderTextView>(find.byType(ReaderTextView));
    expect(reader.textSelectionEnabled, isFalse, reason: '自動翻頁中');
    expect(reader.controlsVisible?.value, isFalse, reason: '選單已收起');
    expect(reader.onSelectionBlocked, isNotNull);

    const held = Duration(milliseconds: 600);
    final first = await tester.startGesture(centre);
    await tester.pump(held);
    await first.up(timeStamp: held);
    await rest(tester);

    expect(find.text('自動翻頁中不能選字'), findsOneWidget);
    expect(find.byType(SnackBar), findsOneWidget);

    final second = await tester.startGesture(centre);
    await tester.pump(held);
    await second.up(timeStamp: held);
    await rest(tester);

    expect(find.text('自動翻頁中不能選字'), findsOneWidget);
    expect(find.byType(SnackBar), findsOneWidget, reason: '同樣的提示不疊第二次');
    await showReaderMenu(tester);
    await tester.tap(find.byTooltip('結束自動翻頁'));
    await rest(tester);
    await tearDownApp(tester);
  });
}

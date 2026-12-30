import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/models/reading/highlight.dart';
import 'package:night_reader/features/reader/features/highlight/reader_highlight_sheet.dart';

import '../../support/tap_reach.dart';
import '../../support/opener.dart';
import '../../support/sheet_entrance.dart';
import '../../support/sheet_without_motion.dart';

void main() {
  final highlight = Highlight(
    id: 1,
    bookName: '書',
    chapterTitle: '第一章',
    quote: '燈下的字句',
  );

  Future<({List<Highlight> saved, List<Highlight> deleted})> pumpSheet(
    WidgetTester tester, {
    int? gap,
    int? stillGap,
  }) async {
    final saved = <Highlight>[];
    final deleted = <Highlight>[];
    await pumpOpener(
      tester,
      (context) => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        builder: (_) => ReaderHighlightSheet(
          highlight: highlight,
          onChanged: saved.add,
          onDelete: deleted.add,
        ),
      ),
    );
    await tester.tap(find.text('open'));
    if (gap != null) await expectCoveredEntrance(tester, '標註', gap: gap);
    if (stillGap != null) {
      await expectSkeletonWithoutMotion(tester, '標註', gap: stillGap);
    }
    await tester.pumpAndSettle();
    return (saved: saved, deleted: deleted);
  }

  for (final gap in kSheetFrameGaps) {
    testWidgets('每格隔 $gap 毫秒時，標註面板露出來的每一格都有骨架或內容', (tester) async {
      useSheetClock(Duration.zero);
      await pumpSheet(tester, gap: gap);
      expect(find.text('燈下的字句'), findsOneWidget);
    });
  }

  for (final gap in const [16, 50, 300]) {
    testWidgets('移除動畫、每格隔 $gap 毫秒時，標註面板露出來的第一格只畫骨架', (tester) async {
      removeAnimations(tester);
      await pumpSheet(tester, stillGap: gap);
      expect(find.text('燈下的字句'), findsOneWidget);
    });
  }

  testWidgets('picking a color or style saves right away; the note is saved '
      'once when the sheet closes', (tester) async {
    final (:saved, :deleted) = await pumpSheet(tester);
    expect(find.text('燈下的字句'), findsOneWidget);

    await tester.tap(find.bySemanticsLabel('綠'));
    await tester.pump();
    expect(saved.single.color, HighlightColor.green);

    await tester.tap(find.text('底線'));
    await tester.pump();
    expect(saved.last.style, HighlightStyle.underline);
    expect(saved.last.color, HighlightColor.green);

    await tester.enterText(find.byType(TextField), ' 想起外婆的墨盒 ');
    await tester.pump();
    expect(saved, hasLength(2), reason: '打字時不存');

    Navigator.of(tester.element(find.text('燈下的字句'))).pop();
    await tester.pumpAndSettle();
    expect(saved, hasLength(3));
    expect(saved.last.note, '想起外婆的墨盒');
    expect(saved.last.style, HighlightStyle.underline);
    expect(deleted, isEmpty);
  });

  testWidgets('leaving the app saves the note once; closing afterwards does '
      'not save it again', (tester) async {
    final (:saved, deleted: _) = await pumpSheet(tester);
    await tester.enterText(find.byType(TextField), '寫到一半切走');
    await tester.pump();

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump();
    expect(saved.single.note, '寫到一半切走');

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    Navigator.of(tester.element(find.text('燈下的字句'))).pop();
    await tester.pumpAndSettle();
    expect(saved, hasLength(1), reason: '沒再改就不重存');
  });

  testWidgets('刪除 hands over the highlight and does not save it back', (
    tester,
  ) async {
    final (:saved, :deleted) = await pumpSheet(tester);
    await tester.enterText(find.byType(TextField), '寫了一半');
    await tester.ensureVisible(find.text('刪除'));
    await tester.tap(find.text('刪除'));
    await tester.pumpAndSettle();
    expect(deleted.single.id, 1);
    expect(deleted.single.note, '寫了一半', reason: '復原時備忘也回來');
    expect(saved, isEmpty);
  });

  testWidgets('each color swatch reaches 7 past its 30 square on every side, '
      'so it is 44 square, and a tap there picks it', (tester) async {
    final (:saved, deleted: _) = await pumpSheet(tester);

    for (final color in HighlightColor.values) {
      final swatch = find.bySemanticsLabel(color.label);
      final rect = tester.getRect(swatch);
      expect(rect.size, const Size(30, 30), reason: color.label);
      final r = reach(tester, rect, swatch);
      expect(r.left, closeTo(7, 0.5), reason: color.label);
      expect(r.top, closeTo(7, 0.5), reason: color.label);
      expect(r.right, closeTo(7, 0.5), reason: color.label);
      expect(r.bottom, closeTo(7, 0.5), reason: color.label);
    }

    final blue = tester.getRect(find.bySemanticsLabel('藍'));
    await tester.tapAt(blue.topCenter - const Offset(0, 6));
    await tester.pump();
    expect(saved.single.color, HighlightColor.blue);
  });
}

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/about/licenses_page.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';

void main() {
  testWidgets('lists the packages in order and opens a license', (
    tester,
  ) async {
    final licenses = StreamController<LicenseEntry>();
    await tester.pumpWidget(
      MaterialApp(home: LicensesPage(licenses: () => licenses.stream)),
    );
    await tester.pump();

    // 還在讀：骨架，不放轉圈。
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.bySemanticsLabel('正在載入開源許可證'), findsOneWidget);

    licenses
      ..add(const LicenseEntryWithLineBreaks(['zeta'], 'Zeta license'))
      ..add(
        const LicenseEntryWithLineBreaks([
          'Alpha',
          'zeta',
        ], 'Alpha license\n\nSecond paragraph'),
      );
    await licenses.close();
    await tester.pumpAndSettle();

    final titles = tester
        .widgetList<GroupedRow>(find.byType(GroupedRow))
        .map((row) => row.title)
        .toList();
    expect(titles, ['Alpha', 'zeta']);

    await tester.tap(find.text('zeta'));
    await tester.pumpAndSettle();

    expect(find.text('Zeta license'), findsOneWidget);
    expect(find.text('Alpha license\n\nSecond paragraph'), findsOneWidget);
  });

  testWidgets('許可證載入失敗可重試，重新讀完能開啟套件', (tester) async {
    var attempts = 0;
    final retry = StreamController<LicenseEntry>();
    await tester.pumpWidget(
      MaterialApp(
        home: LicensesPage(
          licenses: () => ++attempts == 1
              ? Stream.error(const FormatException('broken'))
              : retry.stream,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('開源許可證載入失敗'), findsOneWidget);
    expect(find.text('資料格式不對'), findsOneWidget, reason: '寫出失敗的原因');
    await tester.tap(find.text('重試'));
    await tester.tap(find.text('重試'));
    await tester.pump();
    expect(find.bySemanticsLabel('正在載入開源許可證'), findsOneWidget);
    expect(find.text('重試'), findsNothing);
    retry.add(const LicenseEntryWithLineBreaks(['Alpha'], 'Alpha license'));
    await retry.close();
    await tester.pumpAndSettle();
    expect(attempts, 2);
    await tester.tap(find.text('Alpha'));
    await tester.pumpAndSettle();
    expect(find.text('Alpha license'), findsOneWidget);
  });
}

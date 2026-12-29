import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/about/licenses_page.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';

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

  Future<void> open(WidgetTester tester, Widget page) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute<void>(builder: (_) => page),
            ),
            child: const Text('開啟'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('開啟'));
  }

  testWidgets('套件很多時只建畫面附近的列，捲到底看得到最後一個', (tester) async {
    await open(
      tester,
      LicensesPage(
        licenses: () => Stream.fromIterable([
          for (var i = 0; i < 250; i++)
            LicenseEntryWithLineBreaks([
              '套件${'$i'.padLeft(3, '0')}',
            ], 'License $i'),
        ]),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('套件000'), findsOneWidget);
    expect(
      find.byType(GroupedRow, skipOffstage: false).evaluate().length,
      lessThan(60),
    );
    final position = tester
        .state<ScrollableState>(find.byType(Scrollable).last)
        .position;
    // 惰性清單的總長是估的，跳幾次才到真正的底。
    for (var i = 0; i < 5; i++) {
      position.jumpTo(position.maxScrollExtent);
      await tester.pump();
    }
    expect(find.text('套件249').hitTestable(), findsOneWidget);
  });

  testWidgets('授權全文很長：進頁先排的只到畫面底，換場後整份都在', (tester) async {
    final paragraphs = [
      for (var i = 0; i < 400; i++) '第 $i 段：可以自由使用、複製、修改與散布這份軟體。',
    ];
    await open(
      tester,
      PackageLicensePage(
        package: '甲',
        entries: [
          LicenseEntryWithLineBreaks(['甲'], paragraphs.join('\n\n')),
        ],
      ),
    );
    await tester.pump();
    final skeleton = tester.widget<GroupedListSkeleton>(
      find.byType(GroupedListSkeleton, skipOffstage: false),
    );
    final screen =
        tester.view.physicalSize.height / tester.view.devicePixelRatio;
    final drawn = skeleton.shapes.single.height;
    expect(drawn, greaterThan(screen), reason: '骨架畫滿畫面');
    expect(drawn, lessThan(screen * 4), reason: '不排整份');
    await tester.pumpAndSettle();
    expect(find.text(paragraphs.join('\n\n')), findsOneWidget);
    expect(
      tester
          .state<ScrollableState>(find.byType(Scrollable).last)
          .position
          .maxScrollExtent,
      greaterThan(screen * 5),
    );
  });
}

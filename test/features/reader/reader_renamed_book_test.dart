import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/dao/read_book_print_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/reading/read_book_print.dart';
import 'package:night_reader/core/read_books/opening_print.dart';
import 'package:night_reader/features/reader/text_view/reader_text_view.dart';

import '../../support/app_harness.dart';
import '../../support/chinese_dictionary.dart';
import '../../support/navigation_budget.dart';
import '../../support/novel_text.dart';

/// 打開以前用別的書名看過的小說：正文出來之後用底部提示寫出當時的書名，
/// 按過「知道了」就不再提（ADR 0103）。
void main() {
  setUpAll(loadChineseDictionary);

  final notice = find.text('看過《雨夜舊書鋪》，是同一本');

  Future<void> openBook(WidgetTester tester, {double textScale = 1}) async {
    setUpPhone(tester);
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.runAsync(() async {
      await setUpApp();
      await seedLibrary(content: novelText);
      await getIt<ReadBookPrintDao>().merge(
        ReadBookPrint(
          bookName: '雨夜舊書鋪',
          print: OpeningPrint.of([for (var i = 0; i < 5; i++) novelText(i)])
              .toBytes(),
          readAt: 1,
        ),
      );
    });
    await pumpApp(tester);
    await openReader(tester);
    await settle(tester, const Duration(seconds: 2));
  }

  testWidgets('提醒一次，按「知道了」之後再開不提', (tester) async {
    await openBook(tester);
    expect(notice, findsOneWidget);
    // 提示不擋閱讀：正文已經在畫面上。
    expect(find.byType(ReaderTextView), findsOneWidget);

    await tester.tap(find.widgetWithText(SnackBarAction, '知道了'));
    await settle(tester, const Duration(milliseconds: 700));
    expect(notice, findsNothing);
    final own = await tester.runAsync(
      () => getIt<ReadBookPrintDao>().get('夜雨聽書', '沈知秋'),
    );
    expect(own!.acknowledged, isTrue);

    await tester.binding.handlePopRoute();
    await settle(tester, const Duration(milliseconds: 1100));
    await openReader(tester);
    await settle(tester, const Duration(seconds: 2));
    expect(find.byType(ReaderTextView), findsOneWidget);
    expect(notice, findsNothing);
    await tearDownApp(tester);
  });

  testWidgets('沒按就收起的，下次開書再提；最大字級也放得下', (tester) async {
    await openBook(tester, textScale: 2);
    expect(notice, findsOneWidget);
    expect(tester.takeException(), isNull);
    await settle(tester, const Duration(seconds: 5));
    expect(notice, findsNothing);

    await tester.binding.handlePopRoute();
    await settle(tester, const Duration(milliseconds: 1100));
    await openReader(tester);
    await settle(tester, const Duration(seconds: 2));
    expect(notice, findsOneWidget);
    await tearDownApp(tester);
  });
}

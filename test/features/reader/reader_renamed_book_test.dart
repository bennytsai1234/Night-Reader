import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/dao/read_book_print_dao.dart';
import 'package:night_reader/core/database/dao/read_record_dao.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/models/reading/read_record.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/reading/read_book_print.dart';
import 'package:night_reader/core/read_books/opening_print.dart';
import 'package:night_reader/features/reader/screen/reader_page.dart';
import 'package:night_reader/features/reader/text_view/reader_text_view.dart';

import '../../support/app_harness.dart';
import '../../support/chinese_dictionary.dart';
import '../../support/navigation_budget.dart';
import '../../support/novel_text.dart';
import '../../support/reader_menu.dart';

/// 打開以前用別的書名看過的小說：正文出來之後用底部提示寫出當時的書名，
/// 按過「知道了」就不再提（ADR 0103）。
void main() {
  setUpAll(loadChineseDictionary);

  final notice = find.text('看過《雨夜舊書鋪》，是同一本');

  Future<void> openBook(
    WidgetTester tester, {
    double textScale = 1,
    bool waitForContent = false,
  }) async {
    setUpPhone(tester);
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.runAsync(() async {
      await setUpApp();
      await seedLibrary(content: waitForContent ? (_) => '暫存的短文。' : novelText);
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

  testWidgets('下載好時選單已打開，先讓讀者操作，收起後再提醒', (tester) async {
    await openBook(tester, waitForContent: true);
    expect(notice, findsNothing);
    await showReaderMenu(tester);
    await tester.runAsync(() async {
      final db = getIt<ReaderChapterContentDao>().attachedDatabase;
      for (var i = 0; i < 5; i++) {
        await db.customStatement(
          'UPDATE reader_chapter_contents SET content = ? WHERE chapterIndex = ?',
          [novelText(i), i],
        );
      }
    });
    await settle(tester, const Duration(seconds: 4));
    expect(notice, findsNothing);
    await tester.tapAt(tester.getCenter(find.byType(ReaderTextView)));
    await settle(tester, const Duration(seconds: 2));
    expect(notice, findsOneWidget);
    await tearDownApp(tester);
  });

  testWidgets('讀過的地圖開著時不提，打開時收起提醒，收起地圖後再提', (tester) async {
    await openBook(tester, waitForContent: true);
    expect(notice, findsNothing);
    Future<void> openMap() async {
      await showReaderMenu(tester);
      await openReaderAdvanced(tester);
      await tester.tap(find.text('讀過的地圖'));
      await settle(tester, const Duration(milliseconds: 1500));
      expect(find.bySemanticsLabel('讀過的地圖'), findsOneWidget);
    }

    await openMap();
    await tester.runAsync(() async {
      final db = getIt<ReaderChapterContentDao>().attachedDatabase;
      for (var i = 0; i < 5; i++) {
        await db.customStatement(
          'UPDATE reader_chapter_contents SET content = ? WHERE chapterIndex = ?',
          [novelText(i), i],
        );
      }
    });
    await settle(tester, const Duration(seconds: 4));
    expect(notice, findsNothing);
    await tester.binding.handlePopRoute();
    await settle(tester, const Duration(seconds: 3));
    expect(notice, findsOneWidget);
    // 提醒只需要當下判斷閱讀頁是否在最上層。之後從進階面板再開地圖，
    // 面板蓋上或退下時不應連底下的閱讀頁都重建。
    var rebuilds = 0;
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      previous?.call(element, builtOnce);
      if (element.widget is ReaderPage) rebuilds++;
    };
    try {
      await openMap();
      expect(notice, findsNothing);
      expect(rebuilds, 0);
    } finally {
      debugOnRebuildDirtyWidget = previous;
    }
    await tearDownApp(tester);
  });

  testWidgets('閱讀時間累計滿一分鐘，停在同一章也記得這本書', (tester) async {
    await openBook(tester);
    final prints = getIt<ReadBookPrintDao>();
    expect(await tester.runAsync(() => prints.get('夜雨聽書', '沈知秋')), isNull);
    // 模擬剛回到前景，上一段閱讀的時間已寫入。
    await tester.runAsync(
      () => getIt<ReadRecordDao>().upsert(
        ReadRecord(bookName: '夜雨聽書', readTime: 61),
      ),
    );
    await tester.pump(const Duration(minutes: 1));
    await settle(tester, const Duration(seconds: 1));
    final own = await tester.runAsync(() => prints.get('夜雨聽書', '沈知秋'));
    expect(own?.print, isNotEmpty);
    await tearDownApp(tester);
  });
}

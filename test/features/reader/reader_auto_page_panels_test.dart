import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source_switch/source_switch_service.dart';
import 'package:night_reader/features/book_detail/widgets/change_source_sheet.dart';
import 'package:night_reader/features/reader/book_map/reader_book_map.dart';
import 'package:night_reader/features/reader/screen/reader_controller_host.dart';
import 'package:night_reader/features/reader/screen/reader_page_shell.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';

import '../../support/app_harness.dart';
import '../../support/navigation_budget.dart'
    show goBack, installFakeSite, tearDownApp;
import '../../support/reader_menu.dart';
import 'book_map/book_map_book.dart';

/// 自動翻頁時打開面板：正文停在原處，面板與接著做的事都結束才繼續。
void main() {
  tearDown(() async => closeAppDatabase());

  const twoSeconds = Duration(seconds: 2);
  final sheet = find.byType(BottomSheet);

  // 別頁蓋著時閱讀器不在畫面上，照樣要找得到。
  ReaderControllerHost hostOf(WidgetTester tester) => tester
      .widget<ReaderBookMap>(find.byType(ReaderBookMap, skipOffstage: false))
      .host;

  ReaderLocation placeOf(WidgetTester tester) =>
      hostOf(tester).runtime!.captureVisibleLocation()!;

  Future<void> expectStill(
    WidgetTester tester,
    ReaderLocation place, {
    String? reason,
  }) async {
    await settle(tester, twoSeconds);
    expect(placeOf(tester), place, reason: reason ?? '正文停在打開面板時的位置');
  }

  Future<void> expectMoving(WidgetTester tester, {String? reason}) async {
    final before = placeOf(tester);
    await settle(tester, twoSeconds);
    expect(placeOf(tester), isNot(before), reason: reason ?? '接著往下捲');
  }

  /// 開書、開始自動翻頁，再叫出選單；傳回停住的位置。
  Future<ReaderLocation> startAndShowMenu(WidgetTester tester) async {
    await openMapBook(tester);
    await showReaderMenu(tester);
    await tester.tap(find.byTooltip('開始自動翻頁'));
    await waitForReaderMenu(tester, shown: false);
    await expectMoving(tester, reason: '自動翻頁有在跑');
    await showReaderMenu(tester);
    return placeOf(tester);
  }

  Future<void> closeMenu(WidgetTester tester) async {
    await tester.tapAt(const Offset(196, 420));
    await waitForReaderMenu(tester, shown: false);
  }

  Future<void> pickAdvanced(WidgetTester tester, String label) async {
    await openReaderAdvanced(tester);
    await tester.tap(find.descendant(of: sheet, matching: find.text(label)));
    await settle(tester, const Duration(milliseconds: 600));
  }

  for (final (name, button) in [
    ('排版', find.text('排版')),
    ('朗讀', find.text('朗讀')),
    ('替換規則', find.byTooltip('替換規則')),
  ]) {
    testWidgets('從選單開$name：正文不動，關掉面板與選單才接著捲', (tester) async {
      final place = await startAndShowMenu(tester);
      await tester.tap(button);
      await waitForReaderMenu(tester, shown: false);
      expect(sheet, findsOneWidget);
      await expectStill(tester, place);

      await goBack(tester);
      await waitForReaderMenu(tester, shown: true);
      await expectStill(tester, place, reason: '選單回來了，照樣停著');
      await closeMenu(tester);
      await expectMoving(tester);
      await tearDownApp(tester);
    });
  }

  for (final name in ['換源', '單章借源']) {
    testWidgets('從「進階」開$name：正文不動，取消就接著捲', (tester) async {
      final place = await startAndShowMenu(tester);
      await pickAdvanced(tester, name);
      expect(find.byType(ChangeSourceSheet), findsOneWidget);
      await expectStill(tester, place);

      await goBack(tester);
      await settle(tester, const Duration(milliseconds: 600));
      expect(sheet, findsNothing);
      await expectMoving(tester);
      await tearDownApp(tester);
    });
  }

  for (final (chapter, label) in [(6, '借源'), (7, '換源')]) {
    testWidgets('取不到某一章的提示旁按「$label」：正文不動，取消就接著捲', (tester) async {
      await openMapBook(tester, locked: {7});
      final host = hostOf(tester)..autoPage!.start();
      await expectMoving(tester, reason: '自動翻頁有在跑');
      host.runtime!.emitUserNotice('暫時取不到', chapterIndex: chapter);
      await settle(tester, const Duration(milliseconds: 600));
      await tester.tap(find.widgetWithText(SnackBarAction, label));
      final place = placeOf(tester);
      await expectStill(tester, place);
      expect(find.byType(ChangeSourceSheet), findsOneWidget);

      await goBack(tester);
      await settle(tester, const Duration(milliseconds: 600));
      await expectMoving(tester);
      await tearDownApp(tester);
    });
  }

  testWidgets('換源失敗：存下的是打開面板時的位置，關掉面板接著捲', (tester) async {
    final place = await startAndShowMenu(tester);
    await pickAdvanced(tester, '換源');
    await settle(tester, twoSeconds);
    const origin = 'https://b.test';
    final next = SearchBook(
      bookUrl: '$origin/book',
      name: mapBookName,
      author: '佚名',
      origin: origin,
      originName: '另一家',
    );
    // 書源沒有匯入，換不過去。
    final toc = SourceToc(next.toBook(), [
      BookChapter(
        url: '$origin/0',
        title: '第 1 章',
        bookUrl: next.bookUrl,
        index: 0,
      ),
    ]);
    ChangeSourceOutcome? outcome;
    unawaited(
      tester
          .widget<ChangeSourceSheet>(find.byType(ChangeSourceSheet))
          .onSelectSource!(next, toc)
          .then((value) => outcome = value),
    );
    for (var i = 0; i < 100 && outcome == null; i++) {
      await settleRound(tester, i);
    }
    expect(outcome?.success, isFalse);
    expect(hostOf(tester).book.charOffset, place.charOffset);
    await expectStill(tester, place, reason: '換不成，面板還開著');

    await goBack(tester);
    await settle(tester, const Duration(milliseconds: 600));
    await expectMoving(tester);
    await tearDownApp(tester);
  });

  testWidgets('重新取得本章：抓完才接著捲', (tester) async {
    final place = await startAndShowMenu(tester);
    // 三秒後才回覆，而且抓不到。
    await tester.runAsync(() async {
      await getIt<BookSourceDao>().upsertAll([
        BookSource.fromJson({
          'bookSourceUrl': kOrigin,
          'bookSourceName': '範例書閣',
          'ruleContent': {'content': 'id.content@html'},
        }),
      ]);
      await installFakeSite(latency: const Duration(seconds: 4));
    });
    await pickAdvanced(tester, '重新取得本章');
    expect(sheet, findsNothing);
    expect(find.text('正在重新取得本章…'), findsOneWidget);
    await expectStill(tester, place, reason: '還在抓');
    for (
      var i = 0;
      i < 100 && find.text('正在重新取得本章…').evaluate().isNotEmpty;
      i++
    ) {
      await settleRound(tester, i);
    }
    await expectMoving(tester);
    await tearDownApp(tester);
  });

  testWidgets('面板開著時推到別頁再回來：照樣停著，關掉面板就放開', (tester) async {
    final place = await startAndShowMenu(tester);
    await pickAdvanced(tester, '換源');
    final navigator = Navigator.of(tester.element(sheet));
    final panel = ModalRoute.of(tester.element(sheet))!;
    Future<void> pushPage() async {
      unawaited(
        navigator.push(
          MaterialPageRoute<void>(builder: (_) => const Text('別的頁')),
        ),
      );
      await settle(tester, const Duration(seconds: 1));
    }

    await pushPage();
    navigator.pop();
    await expectStill(tester, place, reason: '回到面板');

    // 面板在別頁底下被拿掉：回到正文才接著捲，不卡在暫停。
    await pushPage();
    navigator.removeRoute(panel);
    await expectStill(tester, place, reason: '別頁還蓋著');
    navigator.pop();
    await settle(tester, const Duration(seconds: 1));
    await expectMoving(tester);
    await tearDownApp(tester);
  });

  testWidgets('從選單開的面板在別頁底下被拿掉：回來不卡在暫停', (tester) async {
    final place = await startAndShowMenu(tester);
    await tester.tap(find.text('進階'));
    await waitForReaderMenu(tester, shown: false);
    final navigator = Navigator.of(tester.element(sheet));
    final panel = ModalRoute.of(tester.element(sheet))!;
    unawaited(
      navigator.push(
        MaterialPageRoute<void>(builder: (_) => const Text('別的頁')),
      ),
    );
    await settle(tester, const Duration(seconds: 1));
    navigator.removeRoute(panel);
    await expectStill(tester, place, reason: '別頁還蓋著');
    navigator.pop();
    await settle(tester, const Duration(seconds: 1));
    await expectMoving(tester);
    await tearDownApp(tester);
  });

  testWidgets('連開連關、選單沒開過就打開「進階」，關掉都接著捲', (tester) async {
    await startAndShowMenu(tester);
    for (var i = 0; i < 3; i++) {
      await tester.tap(find.text('排版'));
      await tester.pump(const Duration(milliseconds: 16));
      await goBack(tester);
      await waitForReaderMenu(tester, shown: true);
      await settle(tester, const Duration(milliseconds: 400));
      expect(sheet, findsNothing);
    }
    await closeMenu(tester);
    await expectMoving(tester);

    tester.widget<ReaderPageShell>(find.byType(ReaderPageShell)).onAdvanced();
    await settle(tester, const Duration(milliseconds: 600));
    expect(sheet, findsOneWidget);
    final place = placeOf(tester);
    await expectStill(tester, place);
    await goBack(tester);
    await settle(tester, const Duration(milliseconds: 600));
    expect(readerMenuAt(0), isTrue);
    await expectMoving(tester);
    await tearDownApp(tester);
  });

  testWidgets('面板開著時停掉自動翻頁：關掉面板不會自己又開始', (tester) async {
    final place = await startAndShowMenu(tester);
    await pickAdvanced(tester, '換源');
    hostOf(tester).autoPage!.stop();
    await goBack(tester);
    await settle(tester, const Duration(milliseconds: 600));
    expect(hostOf(tester).autoPage!.isRunning, isFalse);
    await expectStill(tester, place);
    await tearDownApp(tester);
  });
}

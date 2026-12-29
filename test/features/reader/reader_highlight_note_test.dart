import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/highlight_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/reading/highlight.dart';
import 'package:night_reader/features/reader/features/highlight/reader_highlight_sheet.dart';
import 'package:night_reader/features/reader/text_view/overlay/highlight_marks.dart';

import '../../support/app_harness.dart';
import '../../support/navigation_budget.dart';
import '../../support/settle_io.dart';

void main() {
  const note = '測試用舊備忘';
  const quote = '雨是從傍晚開始下的';
  final shares = <String>[];

  Future<void> start(WidgetTester tester) async {
    setUpPhone(tester);
    shares.clear();
    await tester.runAsync(() async {
      await setUpApp();
      await seedLibrary();
      await getIt<HighlightDao>().upsertAll([
        Highlight(
          id: 300,
          bookName: '夜雨聽書',
          bookAuthor: '沈知秋',
          chapterIndex: 2,
          chapterTitle: kChapterTitles[2],
          quote: quote,
          note: note,
        ),
      ]);
    });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('dev.fluttercommunity.plus/share'),
          (call) async {
            final args = call.arguments as Map;
            final file = File((args['paths'] as List).single as String);
            shares.add(file.readAsStringSync());
            return 'dev.fluttercommunity.plus/share/unavailable';
          },
        );
    await pumpApp(tester);
    await openReader(tester);
    await rest(tester);
  }

  Future<void> openMarks(WidgetTester tester) async {
    await showReaderMenu(tester);
    await tester.tap(find.text('目錄'));
    await rest(tester);
    await tester.tap(find.text('標註'));
    await rest(tester);
  }

  Future<void> editNote(
    WidgetTester tester,
    String next, {
    required String previous,
  }) async {
    final painted = find.byType(HighlightMarksOverlay);
    final row = tester
        .widget<HighlightMarksOverlay>(painted)
        .items
        .single
        .rows
        .first;
    await tester.tapAt(tester.getTopLeft(painted) + row.center);
    await rest(tester);
    expect(find.byType(ReaderHighlightSheet), findsOneWidget);
    final field = find.byType(TextField);
    expect(tester.widget<TextField>(field).controller!.text, previous);
    await tester.enterText(field, next);
    await tester.pump();
    Navigator.of(tester.element(find.byType(ReaderHighlightSheet))).pop();
    await rest(tester);
  }

  Future<void> allowWrites(WidgetTester tester, bool allow) async {
    await tester.runAsync(
      () => getIt<AppDatabase>().customStatement(
        allow
            ? 'DROP TRIGGER reject_note'
            : "CREATE TEMP TRIGGER reject_note BEFORE UPDATE ON highlights "
                  "BEGIN SELECT RAISE(ABORT, 'reject_note'); END",
      ),
    );
  }

  testWidgets('清空備忘寫入失敗不送舊檔，原頁重試成功後才匯出', (tester) async {
    await start(tester);
    try {
      await allowWrites(tester, false);
      await editNote(tester, '', previous: note);
      expect(find.textContaining('儲存標註失敗'), findsOneWidget);
      expect(
        (await tester.runAsync(getIt<HighlightDao>().getAll))!.single.note,
        note,
      );
      await openMarks(tester);
      await tester.tap(find.byTooltip('匯出'));
      await rest(tester);
      expect(shares, isEmpty);
      expect(find.textContaining('沒有匯出'), findsOneWidget);
      await allowWrites(tester, true);
      await tester.tap(find.text('重試儲存'));
      await rest(tester);
      expect(
        (await tester.runAsync(getIt<HighlightDao>().getAll))!.single.note,
        isEmpty,
      );
      expect(shares, isEmpty);
      await tester.tap(find.byTooltip('匯出'));
      // 匯出真的會寫檔，機器忙時照固定時間推進等不到。
      await pumpUntil(tester, () => shares.isNotEmpty, what: '分享出去的檔案');
      await rest(tester);
      expect(shares.single, contains(quote));
      expect(shares.single, isNot(contains(note)));
    } finally {
      await tearDownApp(tester);
    }
  });

  testWidgets('重開標註能接著改未存的草稿，重試寫入最新內容', (tester) async {
    await start(tester);
    try {
      await allowWrites(tester, false);
      await editNote(tester, '先寫下的草稿', previous: note);
      await editNote(tester, '最後的文字', previous: '先寫下的草稿');
      await allowWrites(tester, true);
      await tester.tap(find.text('重試儲存'));
      await rest(tester);
      expect(
        (await tester.runAsync(getIt<HighlightDao>().getAll))!.single.note,
        '最後的文字',
      );
    } finally {
      await tearDownApp(tester);
    }
  });

  testWidgets('重試儲存時標註已從別處刪除，舊草稿不能重建那一列', (tester) async {
    await start(tester);
    try {
      await allowWrites(tester, false);
      await editNote(tester, '未存草稿', previous: note);
      await allowWrites(tester, true);
      final dao = getIt<HighlightDao>();
      await tester.runAsync(() => dao.deleteByIds([300]));
      await tester.tap(find.text('重試儲存'));
      await rest(tester);
      expect((await tester.runAsync(dao.getAll))!, isEmpty);
    } finally {
      await tearDownApp(tester);
    }
  });
}

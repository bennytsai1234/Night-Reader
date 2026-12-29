import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_trace_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source_switch/source_switch_service.dart';
import 'package:night_reader/features/book_detail/widgets/change_source_sheet.dart';
import 'package:night_reader/features/reader/book_map/reader_book_map.dart';
import 'package:night_reader/features/reader/features/tts/reader_tts_segmenter.dart';

import '../../../support/app_harness.dart';
import '../../../support/device_network.dart';
import '../../../support/navigation_budget.dart' show tearDownApp;
import '../../../support/reader_menu.dart';
import 'book_map_book.dart';

/// 閱讀頁從選單換源，紀錄跟著走（ADR 0105）。
///
/// 自己一個檔：換源要等下載佇列載入，那個等待整個程序只有一份，同檔前一項
/// 測試的假時鐘停掉後就等不到。
void main() {
  tearDown(() async => closeAppDatabase());

  testWidgets('朗讀完一句馬上從選單換源，作者的寫法變了也不留在舊書上', (tester) async {
    await openMapBook(tester);
    await settle(tester, const Duration(seconds: 4));
    final host = tester.widget<ReaderBookMap>(find.byType(ReaderBookMap)).host;
    final content = host.runtime!.repository.cachedContent(12)!;
    final sentence = const ReaderTtsSegmenter()
        .segment(text: content.displayText, chapterIndex: 12, startOffset: 0)
        .last;

    const origin = 'https://b.test';
    final next = SearchBook(
      bookUrl: '$origin/book',
      name: mapBookName,
      author: '佚名 著',
      origin: origin,
      originName: '另一家',
    );
    final toc = SourceToc(next.toBook(), [
      for (var i = 0; i < 40; i++)
        BookChapter(
          url: '$origin/$i',
          title: '第 ${i + 1} 章',
          bookUrl: next.bookUrl,
          index: i,
        ),
    ]);
    await tester.runAsync(() async {
      await FakeWebsite(html: '<p>${mapChapterText(12)}</p>').install();
      await getIt<BookSourceDao>().upsert(
        BookSource(
          bookSourceUrl: origin,
          bookSourceName: '另一家',
          ruleContent: ContentRule(content: 'p@text'),
        ),
      );
    });
    await showReaderMenu(tester);
    await openReaderAdvanced(tester);
    await tester.tap(find.text('換源').last);
    await settle(tester, const Duration(milliseconds: 600));
    final sheet = tester.widget<ChangeSourceSheet>(
      find.byType(ChangeSourceSheet),
    );

    host.traceRecorder.heard(content, sentence);
    // 剛聽完的還在假時鐘裡寫，整段放進 runAsync 會互相等。
    ChangeSourceOutcome? outcome;
    unawaited(
      sheet.onSelectSource!(next, toc).then((value) => outcome = value),
    );
    for (var i = 0; i < 100 && outcome == null; i++) {
      await settleRound(tester, i);
    }
    expect(outcome?.success, isTrue, reason: outcome?.message);
    host.traceRecorder.heard(content, sentence);
    Navigator.of(tester.element(find.byType(ChangeSourceSheet))).pop();
    await settle(tester, const Duration(seconds: 5));

    final rows = (await tester.runAsync(getIt<ChapterTraceDao>().getAll))!;
    expect(rows.map((row) => row.bookAuthor).toSet(), {'佚名 著'});
    expect(
      rows.any(
        (row) =>
            row.heard.covers(sentence.startCharOffset, sentence.endCharOffset),
      ),
      isTrue,
    );
    await tearDownApp(tester);
  });
}

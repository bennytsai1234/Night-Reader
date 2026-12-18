// 全 App 探索「書籍詳情與目錄」區。
//
// 從書架長按進詳情、頁首按鈕（換源、加入書架的移出確認只按取消、更多選單開關）、
// 目錄（定位、正序倒序、搜尋）、目錄甩動與拖快速捲軸、目錄點一章進閱讀器、從詳情的
// 「繼續閱讀」進閱讀器，再一路返回書架。
//
// 順序有講究：頁首與目錄的按鈕捲出畫面後就找不到（測試的 finder 跳過捲出去的區塊），
// 所以按鈕類步驟都排在目錄甩動之前。
@Tags(['animation_survey'])
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/book_detail/book_detail_page.dart';
import 'package:night_reader/features/book_detail/widgets/book_info_toc_bar.dart';
import 'package:night_reader/features/book_detail/widgets/book_read_capsule.dart';
import 'package:night_reader/features/book_detail/widgets/change_source_sheet.dart';
import 'package:night_reader/features/bookshelf/bookshelf_page.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';

import '../../integration_test/reader_ready.dart' show visibleReaderBlocks;
import '../support/app_harness.dart';
import '../support/navigation_budget.dart';
import '../support/screenshot.dart';
import 'survey_support.dart';

const _area = 'book';

void main() {
  surveyTimeout();
  setUpAll(loadScreenshotFonts);

  testWidgets('survey: book', (tester) async {
    final detail = find.byType(BookDetailPage);
    final detailScroll = find.descendant(
      of: detail,
      matching: find.byType(CustomScrollView),
    );

    Future<void> step(
      String key,
      String label,
      Future<void> Function() action, {
      bool Function()? until,
      Future<void> Function(int frame)? onFrame,
      int minFrames = 0,
    }) => surveyStep(
      tester,
      area: _area,
      key: key,
      label: label,
      action: action,
      until: until,
      onFrame: onFrame,
      minFrames: minFrames,
    );

    await runSurvey(
      tester,
      launch: () => pumpAppAtSeedChapter(tester),
      steps: () async {
        await step(
          'book01',
          '書架長按「夜雨聽書」→打開書的選單',
          () => tester.longPress(find.text('夜雨聽書').first),
          until: surveySteady(() => find.text('書籍詳情').evaluate().isNotEmpty),
        );
        await step(
          'book02',
          '選單點「書籍詳情」→詳情頁進來',
          () => tester.tap(find.text('書籍詳情')),
          until: surveySteady(() => pageSettled(detail)),
        );
        final provider = tester
            .widget<BookInfoTocBar>(find.byType(BookInfoTocBar))
            .provider;
        expect(provider.book.bookUrl, kBookUrl);
        void titles(Iterable<String> expected) =>
            expect(provider.filteredChapters.map((c) => c.title), expected);
        titles(kChapterTitles);
        double offset() => tester
            .state<ScrollableState>(
              find
                  .descendant(
                    of: detailScroll,
                    matching: find.byType(Scrollable),
                  )
                  .first,
            )
            .position
            .pixels;
        await step(
          'book03',
          '頁首點「換源」→換源面板打開',
          () => tester.tap(find.text('換源')),
          until: surveySteady(
            () => find.byType(ChangeSourceSheet).evaluate().isNotEmpty,
          ),
        );
        await step(
          'book04',
          '換源面板關掉',
          () => goBack(tester),
          until: surveySteady(
            () => find.byType(ChangeSourceSheet).evaluate().isEmpty,
          ),
        );
        await step(
          'book05',
          '頁首點「已在書架」→移出書架的確認框打開',
          () => tester.tap(find.text('已在書架')),
          until: surveySteady(
            () => find.byType(AppAlert<bool>).evaluate().isNotEmpty,
          ),
        );
        await step(
          'book06',
          '確認框點「取消」（書留在書架）',
          () => tester.tap(
            find.descendant(
              of: find.byType(AppAlert<bool>),
              matching: find.text('取消'),
            ),
          ),
          until: surveySteady(
            () => find.byType(AppAlert<bool>).evaluate().isEmpty,
          ),
        );
        expect(provider.book.isInBookshelf, isTrue);
        await step(
          'book07',
          '頁首點「更多」→選單打開',
          () => tester.tap(find.byTooltip('更多')),
          until: surveySteady(() => find.text('換封面').evaluate().isNotEmpty),
        );
        await step(
          'book08',
          '選單關掉',
          () => goBack(tester),
          until: surveySteady(() => find.text('換封面').evaluate().isEmpty),
        );
        final initial = offset();
        await step('book10', '點「目錄」→捲到目錄', () => tester.tap(find.text('目錄')));
        expect(offset(), greaterThan(initial));
        await step(
          'book11',
          '點「目前正序」→改成倒序',
          () => tester.tap(find.byTooltip('目前正序')),
        );
        titles(kChapterTitles.reversed);
        await step(
          'book12',
          '點「目前倒序」→改回正序',
          () => tester.tap(find.byTooltip('目前倒序')),
        );
        titles(kChapterTitles);
        await step(
          'book13',
          '點「搜尋目錄」→搜尋框打開',
          () => tester.tap(find.byTooltip('搜尋目錄')),
          until: surveySteady(
            () => find.byType(AppAlert<void>).evaluate().isNotEmpty,
          ),
        );
        final matches = kChapterTitles
            .where((title) => title.contains('11'))
            .toList();
        await step(
          'book14',
          '搜尋框輸入「11」→目錄只剩相符的章',
          () => tester.enterText(
            find.descendant(
              of: find.byType(AppAlert<void>),
              matching: find.byType(EditableText),
            ),
            '11',
          ),
          until: surveySteady(
            () => provider.filteredChapters.length == matches.length,
          ),
        );
        titles(matches);
        await step(
          'book15',
          '搜尋框點「關閉」',
          () => tester.tap(
            find.descendant(
              of: find.byType(AppAlert<void>),
              matching: find.text('關閉'),
            ),
          ),
          until: surveySteady(
            () => find.byType(AppAlert<void>).evaluate().isEmpty,
          ),
        );
        titles(matches);
        await step(
          'book16',
          '點「清除目錄搜尋」',
          () => tester.tap(find.byTooltip('清除目錄搜尋')),
        );
        // 定位會把列表捲走，頁首與目錄的按鈕就看不到了，所以排在最後。
        titles(kChapterTitles);
        expect(provider.book.chapterIndex, 2);
        final beforeLocate = offset();
        await step(
          'book17',
          '點「定位目前閱讀章節」',
          () => tester.tap(find.byTooltip('定位目前閱讀章節')),
        );
        expect(offset(), greaterThan(beforeLocate));
        final current = find.text(kChapterTitles[provider.book.chapterIndex]);
        expect(current.hitTestable(), findsOneWidget);
        expect(
          tester.getCenter(find.text('目前')).dy,
          closeTo(tester.getCenter(current).dy, 4),
        );
        final beforeFling = offset();
        await step(
          'book18',
          '目錄內甩動',
          () => tester.fling(detailScroll, const Offset(0, -700), 3000),
        );
        expect(offset(), greaterThan(beforeFling));
        if (chapterThumb.hitTestable().evaluate().isEmpty) {
          await tester.drag(detailScroll, const Offset(0, -48));
          await tester.pump();
        }
        expect(chapterThumb.hitTestable(), findsOneWidget);
        final beforeThumb = offset();
        await step(
          'book19',
          '拖目錄快速捲軸',
          () async {},
          onFrame: dragOnFrames(
            tester,
            from: () => tester.getCenter(chapterThumb.hitTestable()),
            delta: const Offset(0, 120),
          ),
          minFrames: 14,
        );
        expect(offset(), greaterThan(beforeThumb));
        final target = find.textContaining('書頁之間').hitTestable().first;
        final destination = kChapterTitles.indexOf(
          tester.widget<Text>(target).data!,
        );
        expect(destination, greaterThan(provider.book.chapterIndex));
        void checkReader() {
          final reader = readerRuntimeOf(tester);
          expect(reader.state.visibleLocation.chapterIndex, destination);
          expect(
            reader.chapters[destination].url,
            '${kBookUrl}c$destination.html',
          );
          expect(visibleReaderBlocks(), isNotEmpty);
        }

        await step(
          'book20',
          '目錄點一章→閱讀器開在那一章',
          () => tester.tap(target),
          until: surveySteady(readerSettled),
        );
        checkReader();
        await step(
          'book21',
          '閱讀器返回詳情',
          () => goBack(tester),
          until: surveySteady(() => pageSettled(detail)),
        );
        expect(provider.book.chapterIndex, destination);
        await step(
          'book22',
          '詳情點「繼續閱讀」→閱讀器打開',
          () => tester.tap(find.byType(BookReadCapsule)),
          until: surveySteady(readerSettled),
        );
        checkReader();
        await step(
          'book23',
          '閱讀器返回詳情',
          () => goBack(tester),
          until: surveySteady(() => pageSettled(detail)),
        );
        await step(
          'book24',
          '詳情返回書架',
          () => goBack(tester),
          until: surveySteady(() => pageSettled(find.byType(BookshelfPage))),
        );
      },
    );
  });
}

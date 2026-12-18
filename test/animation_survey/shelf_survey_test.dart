// 全 App 探索「書架」區。書架上 26 本（6 本加 20 本），操作照書架上
// 的每一個按鈕、選單項目與多選工具列；不刪書、不刪書源。
@Tags(['animation_survey'])
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/bookshelf/bookshelf_page.dart';
import 'package:night_reader/features/bookshelf/bookshelf_provider.dart';
import 'package:night_reader/features/bookshelf/widgets/bookshelf_book_tiles.dart';
import 'package:night_reader/features/book_detail/book_detail_page.dart';
import 'package:night_reader/features/search/search_page.dart';
import 'package:provider/provider.dart';

import '../support/app_harness.dart';
import '../support/navigation_budget.dart';
import '../support/screenshot.dart';
import 'survey_support.dart';

const _area = 'shelf';

/// 書架的捲動區（書架頁裡的第一個可捲動的東西）。
Finder get _shelfScroll => find
    .descendant(
      of: find.byType(BookshelfPage),
      matching: find.byType(Scrollable),
    )
    .first;

/// 點頁首的圖示按鈕（同 `app_screens_test.dart` 的 tapTooltip）。
Future<void> _tooltip(WidgetTester tester, String tooltip) {
  final byTooltip = find.byTooltip(tooltip);
  return tester.tap(
    byTooltip.evaluate().isNotEmpty
        ? byTooltip.last
        : find.bySemanticsLabel(tooltip).last,
  );
}

/// 點畫面上的文字（選單、工具列、對話框的按鈕）；選單與對話框在最上層，取最後一個。
Future<void> _text(WidgetTester tester, String text) =>
    tester.tap(find.text(text).last);

Future<void> _longPressBook(WidgetTester tester) =>
    tester.longPress(find.text('夜雨聽書').first);

Future<void> _tapBook(WidgetTester tester, String name) =>
    tester.tap(find.text(name).first);

/// 點選單外面關掉（選單的遮罩點了就關，不選任何項目）。
Future<void> _dismiss(WidgetTester tester) =>
    tester.tapAt(const Offset(196, 780));

/// 批次檢查更新進行中（工具列的進度字樣，或結束後的整理中）。
bool _batchBusy() =>
    find.textContaining('正在檢查更新').evaluate().isNotEmpty ||
    find.textContaining('正在整理更新結果').evaluate().isNotEmpty;

/// 單本檢查更新進行中（長按選單那一本，底下的提示列）。
bool _singleCheckBusy() => find.textContaining('正在檢查《').evaluate().isNotEmpty;

Future<void> _steps(WidgetTester tester) async {
  var n = 0;
  Future<void> step(
    String label,
    Future<void> Function() action, {
    Future<void> Function(int frame)? onFrame,
    int minFrames = 0,
    bool Function()? until,
  }) {
    n++;
    return surveyStep(
      tester,
      area: _area,
      key: 'shelf${n.toString().padLeft(2, '0')}',
      label: label,
      action: action,
      onFrame: onFrame,
      minFrames: minFrames,
      until: until,
    );
  }

  Future<void> none() async {}
  Future<void> openArrange() => _tooltip(tester, '整理書架');
  Future<void> openAdd() => _tooltip(tester, '加入書籍');
  Future<void> openBookMenu() => _longPressBook(tester);

  final shelf = tester
      .element(find.byType(BookshelfPage))
      .read<BookshelfProvider>();
  final urls = shelf.books.map((b) => b.bookUrl).toSet();
  expect(urls, hasLength(26));
  void checkBooks() =>
      expect(shelf.books.map((b) => b.bookUrl), unorderedEquals(urls));
  void selected(int count) => expect(find.text('已選 $count 本'), findsOneWidget);
  void exited() => expect(find.textContaining('已選 '), findsNothing);
  double offset() =>
      tester.state<ScrollableState>(_shelfScroll).position.pixels;
  expect(shelf.isGridView, isTrue);
  expect(shelf.unifiedCovers, isFalse);

  // 捲動：甩、慢拖、再甩回頂（顯示順序從最近閱讀開始，第一本在最上面）。
  await step(
    '書架：往上甩',
    () => tester.fling(_shelfScroll, const Offset(0, -900), 4000),
  );
  expect(offset(), greaterThan(0));
  await step(
    '書架：往下甩回頂',
    () => tester.fling(_shelfScroll, const Offset(0, 900), 4000),
  );
  expect(offset(), closeTo(0, 0.5));
  await step(
    '書架：慢慢往上拖',
    none,
    onFrame: dragOnFrames(
      tester,
      from: () => tester.getCenter(find.byType(BookshelfPage)),
      delta: const Offset(0, -300),
    ),
    minFrames: 14,
  );
  expect(offset(), greaterThan(0));
  await step(
    '書架：往下甩回頂',
    () => tester.fling(_shelfScroll, const Offset(0, 900), 4000),
  );
  expect(offset(), closeTo(0, 0.5));

  // 網格與列表。
  await step('整理書架：打開', openArrange);
  await step('切換成列表', () => _text(tester, '列表'));
  expect(shelf.isGridView, isFalse);
  expect(find.byType(BookshelfListCard), findsWidgets);
  await step('整理書架：打開', openArrange);
  await step('切換成網格', () => _text(tester, '網格'));
  expect(shelf.isGridView, isTrue);
  expect(find.byType(BookshelfGridTile), findsWidgets);

  // 統一封面：打開、再關回去（全域設定，還原才不影響之後的重跑）。
  await step('整理書架：打開', openArrange);
  await step('統一封面：打開', () => _text(tester, '統一封面'));
  expect(shelf.unifiedCovers, isTrue);
  await step('整理書架：打開', openArrange);
  await step('統一封面：關回去', () => _text(tester, '統一封面'));
  expect(shelf.unifiedCovers, isFalse);

  // 排序：每一項各選一次（最後以預設的「最近閱讀」收尾）。
  for (final mode in ['書名', '作者', '更新時間', '加入時間', '自訂排序', '最近閱讀']) {
    await step('整理書架：打開', openArrange);
    await step('整理書架：排序與篩選', () => _text(tester, '排序與篩選'));
    await step('排序：$mode', () => _text(tester, mode));
    expect(shelf.sortMode.label, mode);
    checkBooks();
    final books = shelf.books;
    for (var i = 1; i < books.length; i++) {
      final a = books[i - 1], b = books[i];
      switch (shelf.sortMode) {
        case BookshelfSortMode.author:
          expect(a.author.compareTo(b.author), lessThanOrEqualTo(0));
        case BookshelfSortMode.bookName:
          expect(a.name.compareTo(b.name), lessThanOrEqualTo(0));
        case BookshelfSortMode.recentRead:
          expect(a.durChapterTime, greaterThanOrEqualTo(b.durChapterTime));
        case BookshelfSortMode.custom:
          expect(a.order, lessThanOrEqualTo(b.order));
        default:
          break;
      }
    }
  }

  // 整理選單與加入選單：點外面關掉、進搜尋頁再返回、開網址匯入對話框再取消。
  await step('整理書架：打開', openArrange);
  expect(find.text('排序與篩選').hitTestable(), findsOneWidget);
  await step('整理書架：點外面關掉', () => _dismiss(tester));
  expect(find.text('排序與篩選'), findsNothing);
  await step('加入書籍：打開', openAdd);
  expect(find.text('從網址匯入書架').hitTestable(), findsOneWidget);
  await step('加入書籍：點外面關掉', () => _dismiss(tester));
  expect(find.text('從網址匯入書架'), findsNothing);
  await step('加入書籍：打開', openAdd);
  await step('搜尋書籍：進搜尋頁', () => _text(tester, '搜尋書籍'));
  expect(pageSettled(find.byType(SearchPage)), isTrue);
  await step('搜尋頁：返回書架', () => goBack(tester));
  expect(pageSettled(find.byType(BookshelfPage)), isTrue);
  await step('加入書籍：打開', openAdd);
  await step('從網址匯入書架：開對話框', () => _text(tester, '從網址匯入書架'));
  expect(find.text('取消').hitTestable(), findsOneWidget);
  await step('網址對話框：取消', () => _text(tester, '取消'));
  checkBooks();

  // 長按書籍的選單：點外面關掉、看詳情再返回、自動檢查更新關掉再開回來、
  // 檢查更新（單本）。
  await step('長按書籍：開選單', openBookMenu);
  expect(find.text('書籍詳情').hitTestable(), findsOneWidget);
  await step('書籍選單：點外面關掉', () => _dismiss(tester));
  expect(find.text('書籍詳情'), findsNothing);
  await step('長按書籍：開選單', openBookMenu);
  await step('書籍選單：書籍詳情', () => _text(tester, '書籍詳情'));
  expect(
    tester.widget<BookDetailPage>(find.byType(BookDetailPage)).book?.bookUrl,
    kBookUrl,
  );
  await step('詳情：返回書架', () => goBack(tester));
  expect(pageSettled(find.byType(BookshelfPage)), isTrue);
  await step('長按書籍：開選單', openBookMenu);
  await step('書籍選單：自動檢查更新關掉', () => _text(tester, '自動檢查更新'));
  expect(
    shelf.books.firstWhere((b) => b.bookUrl == kBookUrl).canUpdate,
    isFalse,
  );
  await step('長按書籍：開選單', openBookMenu);
  await step('書籍選單：自動檢查更新開回來', () => _text(tester, '自動檢查更新'));
  expect(
    shelf.books.firstWhere((b) => b.bookUrl == kBookUrl).canUpdate,
    isTrue,
  );
  await step('長按書籍：開選單', openBookMenu);
  var sawCheck = false;
  await step(
    '書籍選單：檢查更新（單本）',
    () => _text(tester, '檢查更新'),
    until: () {
      final busy = _singleCheckBusy();
      sawCheck |=
          busy ||
          find
              .textContaining(RegExp('《夜雨聽書》(有 |沒有新章節|檢查更新)'))
              .evaluate()
              .isNotEmpty;
      return sawCheck && surveyQuiet() && !busy;
    },
  );
  expect(sawCheck, isTrue);
  expect(_singleCheckBusy(), isFalse);

  // 多選（從長按選單進入，夜雨聽書已選）：點星河彼岸、移出書架開確認框再取消、
  // 全選、全不選、各點一本、工具列檢查更新（批次結束時自動退出多選）。
  await step('長按書籍：開選單', openBookMenu);
  await step('書籍選單：選取', () => _text(tester, '選取'));
  selected(1);
  await step('多選：點星河彼岸', () => _tapBook(tester, '星河彼岸'));
  selected(2);
  await step('工具列：移出書架，開確認框', () => _text(tester, '移出書架'));
  await step('確認框：取消', () => _text(tester, '取消'));
  selected(2);
  checkBooks();
  await step('多選：全選', () => _text(tester, '全選'));
  selected(26);
  await step('多選：全不選', () => _text(tester, '全不選'));
  selected(0);
  await step('多選：點夜雨聽書', () => _tapBook(tester, '夜雨聽書'));
  selected(1);
  await step('多選：點星河彼岸', () => _tapBook(tester, '星河彼岸'));
  selected(2);
  var started = false;
  void batch() {
    if (shelf.updatingCount == 2) started = true;
  }

  shelf.addListener(batch);
  await step(
    '工具列：檢查更新（批次）',
    () => _text(tester, '檢查更新'),
    until: () => surveyQuiet() && !_batchBusy(),
  );

  shelf.removeListener(batch);
  expect(started, isTrue);
  expect(shelf.updatingCount, 0);
  exited();
  checkBooks();

  // 整理選單的「選取」：進多選、點一本、按完成退出。
  await step('整理書架：打開', openArrange);
  await step('整理書架：選取', () => _text(tester, '選取'));
  selected(0);
  await step('多選：點夜雨聽書', () => _tapBook(tester, '夜雨聽書'));
  selected(1);
  await step('多選：完成退出', () => _text(tester, '完成'));
  exited();

  // 再從整理選單進多選，用返回鍵退出。
  await step('整理書架：打開', openArrange);
  await step('整理書架：選取', () => _text(tester, '選取'));
  selected(0);
  await step('多選：返回鍵退出', () => goBack(tester));
  exited();

  var refreshed = false;
  void refresh() {
    if (shelf.checkingShelf.value) refreshed = true;
  }

  shelf.checkingShelf.addListener(refresh);
  await step(
    '書架：下拉檢查更新',
    none,
    onFrame: dragOnFrames(
      tester,
      from: () => const Offset(196, 300),
      delta: const Offset(0, 400),
    ),
    minFrames: 14,
    until: () => refreshed && surveyQuiet(),
  );
  shelf.checkingShelf.removeListener(refresh);
  expect(refreshed, isTrue);
  // 畫面已停穩，背景查書還得等資料庫回覆。這段不計入手勢動畫。
  final waited = Stopwatch()..start();
  while (shelf.checkingShelf.value &&
      waited.elapsed < const Duration(seconds: 30)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
  expect(shelf.checkingShelf.value, isFalse, reason: '下拉後書架更新未完成');
  checkBooks();
}

void main() {
  surveyTimeout();
  setUpAll(loadScreenshotFonts);

  testWidgets('survey: shelf', (tester) async {
    await runSurvey(
      tester,
      prefs: {'bookshelf_is_grid': true, 'bookshelf_unified_covers': false},
      seed: () => seedMoreBooks(20),
      steps: () => _steps(tester),
    );
  });
}

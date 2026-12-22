import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/features/book_detail/book_detail_page.dart';
import 'package:night_reader/features/book_detail/book_detail_provider.dart';
import 'package:night_reader/features/book_detail/widgets/book_info_toc_bar.dart';
import 'package:night_reader/features/book_detail/widgets/page_color_cover.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/skeleton/painted_when.dart';
import 'package:provider/provider.dart';

class _FakeBookDao extends Fake implements BookDao {
  _FakeBookDao(this.book);

  final Book book;

  @override
  Future<Book?> getByUrl(String url) async => book;

  @override
  Future<void> upsert(Book book) async {}

  @override
  Future<bool> saveCover(Book book, {required BookRevision revision}) async =>
      true;
}

class _FakeChapterDao extends Fake implements ChapterDao {
  _FakeChapterDao(this._chapters);

  final List<BookChapter> _chapters;

  @override
  Future<List<BookChapter>> getByBook(String bookUrl) async => _chapters;
}

class _FakeSourceDao extends Fake implements BookSourceDao {
  @override
  Future<BookSource?> getByUrl(String url) async => null;
}

const _bookUrl = 'https://s.example/book/1';

void main() {
  void register<T extends Object>(T instance) {
    final getIt = GetIt.instance;
    if (getIt.isRegistered<T>()) getIt.unregister<T>();
    getIt.registerSingleton<T>(instance);
  }

  /// 開一本三百章、讀到第 [current] 個（章名「第 current+1 章」）的書，
  /// 捲到目錄：目錄組標題停在頁首下方，畫面上是開頭那十幾章。
  Future<void> openAtToc(WidgetTester tester, {required int current}) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final book = Book(
      bookUrl: _bookUrl,
      origin: 'https://s.example',
      name: '夜讀測試書',
      author: '某作者',
      chapterIndex: current,
    )..isInBookshelf = true;
    register<BookDao>(_FakeBookDao(book));
    register<ChapterDao>(
      _FakeChapterDao([
        for (var i = 0; i < 300; i++)
          BookChapter(
            url: '$_bookUrl/$i',
            title: '第${i + 1}章',
            bookUrl: _bookUrl,
            index: i,
          ),
      ]),
    );
    register<BookSourceDao>(_FakeSourceDao());
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: BookDetailPage(book: book),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('目錄'));
    await tester.pumpAndSettle();
  }

  BookDetailProvider provider(WidgetTester tester) =>
      Provider.of<BookDetailProvider>(
        tester.element(find.byType(BookInfoTocBar)),
        listen: false,
      );

  ScrollPosition position(WidgetTester tester) => tester
      .state<ScrollableState>(
        find
            .descendant(
              of: find.byType(CustomScrollView),
              matching: find.byType(Scrollable),
            )
            .first,
      )
      .position;

  /// 捲回頁頂再點「目錄」：定位鈕在目錄組標題上，跟著清單捲走。
  Future<void> backToToc(WidgetTester tester) async {
    position(tester).jumpTo(0);
    await tester.pumpAndSettle();
    await tester.tap(find.text('目錄'));
    await tester.pumpAndSettle();
  }

  Finder locateButton() => find.byTooltip('定位目前閱讀章節');

  double cover(WidgetTester tester) =>
      tester.widget<PageColorCover>(find.byType(PageColorCover)).opacity.value;

  /// 包著內容的那一層：蓋滿時不畫。
  bool contentShown(WidgetTester tester) => tester
      .widget<PaintedWhen>(
        find
            .ancestor(
              of: find.byType(CustomScrollView),
              matching: find.byType(PaintedWhen),
            )
            .last,
      )
      .shown;

  double scrollOffset(WidgetTester tester) => position(tester).pixels;

  /// 目前這章停在玻璃頁首下方、整列在畫面裡，標著「目前」。
  void expectLandedOn(WidgetTester tester, String title) {
    final row = tester.getRect(find.text(title));
    final headerBottom = AppGlass.headerBottomOf(0);
    expect(row.top, greaterThanOrEqualTo(headerBottom));
    expect(row.bottom, lessThan(780 / 2));
    final tag = tester.getRect(find.text('目前'));
    expect(tag.center.dy, moreOrLessEquals(row.center.dy, epsilon: 4));
    expect(find.text(title).hitTestable(), findsOneWidget);
  }

  /// 快速捲軸的拖曳鈕跟著跳過去：再捲 1 像素，它幾乎不動。
  Future<void> expectThumbFollows(WidgetTester tester) async {
    await tester.pumpAndSettle();
    final thumb = find.bySemanticsLabel('快速捲動目錄');
    final before = tester.getRect(thumb).top;
    position(tester).jumpTo(position(tester).pixels + 1);
    await tester.pump();
    await tester.pump();
    expect(tester.getRect(thumb).top, moreOrLessEquals(before, epsilon: 2));
    await tester.pumpAndSettle();
  }

  /// 一幀一幀推進到停下，記下每一幀的頁面底色濃度。
  Future<List<double>> pumpThrough(WidgetTester tester) async {
    final values = <double>[];
    for (var i = 0; i < 120 && tester.binding.hasScheduledFrame; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      values.add(cover(tester));
    }
    return values;
  }

  testWidgets('a far chapter: the page color covers the list, the list jumps '
      'under it, then the cover lifts with the row already in place', (
    tester,
  ) async {
    await openAtToc(tester, current: 200);
    final before = scrollOffset(tester);

    await tester.tap(locateButton());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    // 淡入途中清單不動，也還看得到、點得到。
    expect(cover(tester), inExclusiveRange(0, 1));
    expect(scrollOffset(tester), before);
    expect(contentShown(tester), isTrue);

    // 推到內容又畫出來的那一幀：清單已經跳好，之後掀開時不再動。
    var hidden = false;
    Rect? firstShown;
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      if (!contentShown(tester)) {
        hidden = true;
        expect(cover(tester), 1);
      } else if (hidden) {
        firstShown = tester.getRect(find.text('第201章'));
        break;
      }
    }
    expect(hidden, isTrue, reason: '內容沒有在蓋滿時藏起來');
    expect(firstShown, isNotNull);
    expect(cover(tester), 1);

    await tester.pumpAndSettle();
    expect(cover(tester), 0);
    expect(tester.getRect(find.text('第201章')), firstShown);
    expectLandedOn(tester, '第201章');
    await expectThumbFollows(tester);
  });

  testWidgets('pressing again while covering is ignored, and locate works '
      'again after a run finishes or a scroll cancels it', (tester) async {
    await openAtToc(tester, current: 200);

    await tester.tap(locateButton());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(locateButton());
    final values = await pumpThrough(tester);
    // 一路淡到蓋滿再淡掉，中途沒有被第二下打斷倒回。
    final peak = values.indexOf(1);
    expect(peak, greaterThan(0));
    for (var i = 1; i < values.length; i++) {
      if (i <= peak) {
        expect(values[i], greaterThanOrEqualTo(values[i - 1]));
      } else {
        expect(values[i], lessThanOrEqualTo(values[i - 1]));
      }
    }
    expectLandedOn(tester, '第201章');

    // 捲開之後再定位一次。
    await backToToc(tester);
    expect(find.text('第201章'), findsNothing);
    await tester.tap(locateButton());
    await tester.pumpAndSettle();
    expectLandedOn(tester, '第201章');

    // 蓋上途中開始捲動：照原速度淡回，不跳。
    await backToToc(tester);
    final offset = scrollOffset(tester);
    await tester.tap(locateButton());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final reached = cover(tester);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -40));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    final fading = cover(tester);
    expect(fading, inExclusiveRange(0, reached));
    await tester.pumpAndSettle();
    expect(cover(tester), 0);
    expect(contentShown(tester), isTrue);
    expect(find.text('第201章'), findsNothing);
    expect(scrollOffset(tester), inExclusiveRange(offset, offset + 41));

    // 取消之後照樣定位得了。
    await tester.tap(locateButton());
    await tester.pumpAndSettle();
    expectLandedOn(tester, '第201章');
  });

  testWidgets('while a search has no match, locating clears it and lands on '
      'the chapter', (tester) async {
    await openAtToc(tester, current: 200);
    final detail = provider(tester);
    detail.setSearchQuery('沒有這一章');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.text('找不到相符章節'), findsOneWidget);

    await tester.tap(locateButton());
    await tester.pumpAndSettle();
    expect(find.text('找不到相符章節'), findsNothing);
    expect(detail.hasActiveTocSearch, isFalse);
    expectLandedOn(tester, '第201章');
  });

  testWidgets('a chapter outside the list says so without covering, and the '
      'list stays tappable', (tester) async {
    await openAtToc(tester, current: 999);

    await tester.tap(locateButton());
    final values = await pumpThrough(tester);
    expect(values.every((v) => v == 0), isTrue);
    expect(find.text('目前閱讀章節不在目錄中'), findsOneWidget);
    expect(contentShown(tester), isTrue);
    expect(find.text('第3章').hitTestable(), findsOneWidget);
    await tester.pumpAndSettle();
  });

  testWidgets('with animations disabled it jumps at once', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await openAtToc(tester, current: 200);

    await tester.tap(locateButton());
    await tester.pump();
    await tester.pump();
    expect(cover(tester), 0);
    expectLandedOn(tester, '第201章');
    await expectThumbFollows(tester);
  });

  testWidgets('a chapter within a screen still scrolls there without '
      'covering', (tester) async {
    await openAtToc(tester, current: 20);
    final before = scrollOffset(tester);

    await tester.tap(locateButton());
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final midway = scrollOffset(tester);
    final values = await pumpThrough(tester);
    final after = scrollOffset(tester);
    expect(values.every((v) => v == 0), isTrue);
    expect(midway, inExclusiveRange(before, after));
    expectLandedOn(tester, '第21章');
  });
}

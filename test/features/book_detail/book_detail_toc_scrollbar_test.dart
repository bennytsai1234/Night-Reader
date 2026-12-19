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
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/lists/grouped_section.dart';

class _FakeBookDao extends Fake implements BookDao {
  _FakeBookDao(this.book);

  final Book book;

  @override
  Future<Book?> getByUrl(String url) async => book;

  @override
  Future<void> upsert(Book book) async {}

  @override
  Future<void> saveCover(Book book) async {}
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

  Finder thumb() => find.bySemanticsLabel('快速捲動目錄');

  /// 玻璃頁首下緣：拖捲軸跳過去的那一列停在這裡。
  double headerBottom(WidgetTester tester) => AppGlass.headerBottomOf(
    MediaQuery.paddingOf(tester.element(find.byType(CustomScrollView))).top,
  );

  /// 蓋著頁首下緣上面一點的那一列（目錄的列序）。
  int rowAtHeader(WidgetTester tester) {
    final line = headerBottom(tester) - 1;
    for (final element in find.byType(GroupedSliceItem).evaluate()) {
      final box = element.renderObject! as RenderBox;
      final top = box.localToGlobal(Offset.zero).dy;
      if (top <= line && line < top + box.size.height) {
        return (element.widget as GroupedSliceItem).index;
      }
    }
    fail('頁首下緣沒有目錄的列');
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 200 && tester.binding.hasScheduledFrame; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
  }

  testWidgets('甩動目錄後接著拖捲軸：一像素一像素往下拖，頁首下的列只往前、'
      '第一下不往回跳', (tester) async {
    await openAtToc(tester, current: 0);
    await tester.fling(
      find.byType(CustomScrollView),
      const Offset(0, -700),
      3000,
    );
    await settle(tester);
    final before = rowAtHeader(tester);

    final gesture = await tester.startGesture(tester.getCenter(thumb()));
    await tester.pump(const Duration(milliseconds: 16));
    final rows = <int>[];
    for (var i = 0; i < 8; i++) {
      await gesture.moveBy(const Offset(0, 1));
      await tester.pump(const Duration(milliseconds: 16));
      rows.add(rowAtHeader(tester));
    }
    await gesture.up();
    await tester.pumpAndSettle();

    expect(rows.first, inInclusiveRange(before, before + 1), reason: '$rows');
    for (var i = 1; i < rows.length; i++) {
      expect(rows[i], greaterThanOrEqualTo(rows[i - 1]), reason: '$rows');
    }
  });

  testWidgets('按住捲軸不動或來回微動：清單停在原處，不漂', (tester) async {
    await openAtToc(tester, current: 0);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -1500));
    await settle(tester);

    // 第一次按下會把清單對齊到整列；之後同一個位置再按，清單不動。
    for (var round = 0; round < 3; round++) {
      final gesture = await tester.startGesture(tester.getCenter(thumb()));
      await tester.pump(const Duration(milliseconds: 16));
      await gesture.moveBy(const Offset(0, 0.2));
      await tester.pump(const Duration(milliseconds: 16));
      await gesture.moveBy(const Offset(0, -0.2));
      await tester.pump(const Duration(milliseconds: 16));
      await gesture.up();
      await tester.pumpAndSettle();
      if (round == 0) continue;
      final offset = position(tester).pixels;
      final gesture2 = await tester.startGesture(tester.getCenter(thumb()));
      await tester.pump(const Duration(milliseconds: 16));
      await gesture2.moveBy(const Offset(0, 0.2));
      await tester.pump(const Duration(milliseconds: 16));
      expect(position(tester).pixels, offset);
      await gesture2.up();
      await tester.pumpAndSettle();
    }
  });

  testWidgets('拖到底捲到最後，拖到頂第一章停在頁首下方', (tester) async {
    await openAtToc(tester, current: 0);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -1500));
    await settle(tester);

    var gesture = await tester.startGesture(tester.getCenter(thumb()));
    await gesture.moveBy(const Offset(0, 2000));
    await tester.pump(const Duration(milliseconds: 16));
    final p = position(tester);
    expect(p.pixels, p.maxScrollExtent);
    expect(find.text('第300章').hitTestable(), findsOneWidget);
    await gesture.up();
    await tester.pumpAndSettle();

    gesture = await tester.startGesture(tester.getCenter(thumb()));
    await gesture.moveBy(const Offset(0, -2000));
    await tester.pump(const Duration(milliseconds: 16));
    expect(rowAtHeader(tester), 0);
    await gesture.up();
    await tester.pumpAndSettle();
  });
}

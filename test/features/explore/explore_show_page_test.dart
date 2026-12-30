import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/storage/bookshelf_state_tracker.dart';
import 'package:night_reader/shared/widgets/book/book_cover_widget.dart';
import 'package:night_reader/features/explore/explore_book_details.dart';
import 'package:night_reader/features/explore/explore_show_page.dart';
import 'package:night_reader/features/explore/explore_show_provider.dart';
import 'package:night_reader/features/explore/widgets/explore_book_item.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/book/toc_volume_row.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';
import 'package:night_reader/shared/widgets/skeleton/cover_reveal.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';
import 'package:night_reader/shared/widgets/skeleton/painted_when.dart';
import 'package:provider/provider.dart';
import 'package:night_reader/features/search/hidden_books.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/screen.dart';

const _origin = 'https://s.example';

class _FakeSourceDao extends Fake implements BookSourceDao {
  @override
  Future<BookSource?> getByUrl(String url) async =>
      BookSource(bookSourceUrl: _origin, bookSourceName: '書源');
}

class _FakeBookDao extends Fake implements BookDao {
  @override
  Future<List<({String bookUrl, String origin, String name})>>
  getBookshelfKeys() async => const [];
}

void main() {
  setUp(() {
    if (getIt.isRegistered<BookSourceDao>()) getIt.unregister<BookSourceDao>();
    getIt.registerSingleton<BookSourceDao>(_FakeSourceDao());
  });
  tearDown(() => getIt.unregister<BookSourceDao>());

  SearchBook listed(int i) => SearchBook(
    bookUrl: '$_origin/book/$i',
    name: '書$i',
    // 第 2 本清單上沒有作者，也沒有分類與字數。
    author: i == 2 ? null : '作者$i',
    intro: '這是第$i本書的簡介。',
    latestChapterTitle: '第${100 + i}章',
    origin: _origin,
  );

  final calls = <String, Completer<ExploreBookExtras>>{};
  setUp(calls.clear);

  /// 打開「玄幻」這個分類：每一頁的書由 [books] 給，補抓的字數與封面沒另外
  /// 給時由 [calls] 放行。
  Future<void> pumpCategory(
    WidgetTester tester,
    ExploreBookLoader books, {
    ExploreExtrasLoader? extras,
  }) {
    useScreen(tester, const Size(1080, 2340), 3);
    return tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: ChangeNotifierProvider(
          create: (_) => ExploreShowProvider(
            sourceUrl: _origin,
            exploreUrl: '$_origin/category/1',
            exploreName: '玄幻',
            entrance: Future<void>.value(),
            bookshelfTracker: BookshelfStateTracker(bookDao: _FakeBookDao()),
            exploreLoader: books,
            extrasLoader:
                extras ??
                (source, book, {cancelToken}) =>
                    (calls[book.bookUrl] = Completer()).future,
          ),
          child: const ExploreShowView(exploreName: '玄幻'),
        ),
      ),
    );
  }

  Future<void> pumpList(WidgetTester tester) async {
    await pumpCategory(
      tester,
      (source, url, {page, cancelToken}) async =>
          page == 1 ? [for (var i = 0; i < 30; i++) listed(i)] : [],
    );
    await tester.pumpAndSettle();
  }

  /// 書單要等 [gate] 才回來；回來 [count] 本。
  Future<Completer<void>> pumpGated(WidgetTester tester, int count) async {
    final gate = Completer<void>();
    await pumpCategory(
      tester,
      (source, url, {page, cancelToken}) async {
        await gate.future;
        return page == 1 ? [for (var i = 0; i < count; i++) listed(i)] : [];
      },
      extras: (source, book, {cancelToken}) async =>
          (coverUrl: '', wordCount: ''),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    return gate;
  }

  testWidgets('大字級下整頁只剩隱藏列，展開和放回仍能操作', (tester) async {
    SharedPreferences.setMockInitialValues({});
    if (getIt.isRegistered<HiddenBooks>()) {
      await getIt.unregister<HiddenBooks>();
    }
    getIt.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
    addTearDown(() async {
      await getIt.unregister<HiddenBooks>();
      await getIt.unregister<SharedPreferences>();
    });
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await pumpCategory(
      tester,
      (source, url, {page, cancelToken}) async => [listed(2)],
    );
    await tester.pumpAndSettle();
    await tester.longPress(find.text('書2'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('隱藏'));
    await tester.pumpAndSettle();
    expect(find.byType(ExploreBookItem), findsNothing);
    expect(find.text('這個分類目前沒有內容'), findsNothing);
    await tester.tap(find.byType(TocVolumeRow));
    await tester.pumpAndSettle();
    await tester.tap(find.text('放回'));
    await tester.pumpAndSettle();
    await tester.pump();
    expect(find.byType(ExploreBookItem), findsOneWidget);
    expect(find.byType(TocVolumeRow), findsNothing);
    // 點別處收起的「復原」還會留一段時間等著合併。
    await tester.pump(AppNotice.duration);
  });

  testWidgets('隱藏一本後，下面的書沿用原本那一列，只是往上補', (tester) async {
    SharedPreferences.setMockInitialValues({});
    if (getIt.isRegistered<HiddenBooks>()) {
      await getIt.unregister<HiddenBooks>();
    }
    getIt.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
    addTearDown(() async {
      await getIt.unregister<HiddenBooks>();
      await getIt.unregister<SharedPreferences>();
    });
    await pumpCategory(
      tester,
      (source, url, {page, cancelToken}) async =>
          page == 1 ? [for (var i = 0; i < 30; i++) listed(i)] : [],
      extras: (source, book, {cancelToken}) async =>
          (coverUrl: '', wordCount: ''),
    );
    await tester.pumpAndSettle();
    State row(int i) => tester.state(
      find.ancestor(
        of: find.text('書$i'),
        matching: find.byType(CoverRevealSlot),
      ),
    );
    Widget card(int i) => tester.widget(
      find.ancestor(
        of: find.text('書$i'),
        matching: find.byType(ExploreBookItem),
      ),
    );
    final before = [for (var i = 1; i < 6; i++) row(i)];
    final cards = [for (var i = 1; i < 6; i++) card(i)];
    final top = tester.getTopLeft(find.text('書0'));
    await tester.longPress(find.text('書0'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('隱藏'));
    await tester.pumpAndSettle();
    expect(find.text('書0'), findsNothing);
    expect([for (var i = 1; i < 6; i++) row(i)], before);
    // 書沒變，那一列的內容也不必重建。
    expect([for (var i = 1; i < 6; i++) card(i)], cards);
    expect(tester.getTopLeft(find.text('書1')), top);

    // 放回時原本的列也不重建。
    await tester.tap(find.text('復原'));
    await tester.pumpAndSettle();
    await tester.pump();
    expect(tester.getTopLeft(find.text('書0')), top);
    expect([for (var i = 1; i < 6; i++) row(i)], before);
    expect([for (var i = 1; i < 6; i++) card(i)], cards);
    await tester.pump(AppNotice.duration);
  });

  testWidgets('重新整理回來同一本書時沿用原本那一列，封面不重新淡入', (tester) async {
    await pumpCategory(
      tester,
      (source, url, {page, cancelToken}) async =>
          page == 1 ? [for (var i = 0; i < 30; i++) listed(i)] : [],
      extras: (source, book, {cancelToken}) async =>
          (coverUrl: '', wordCount: ''),
    );
    await tester.pumpAndSettle();
    State row() => tester.state(
      find.ancestor(
        of: find.text('書0'),
        matching: find.byType(CoverRevealSlot),
      ),
    );
    final before = row();
    unawaited(
      tester
          .element(find.byType(ExploreBookItem).first)
          .read<ExploreShowProvider>()
          .refresh(),
    );
    await tester.pumpAndSettle();
    await tester.pump();
    expect(row(), same(before));
  });

  /// 畫面上骨架的每一塊（方塊與照字畫的條）。
  int skeletonMarks(WidgetTester tester) =>
      find.byType(SkeletonBox).evaluate().length +
      find.byType(SkeletonShapes).evaluate().length;

  testWidgets('書名折兩行、比佔位高的列：從看得到的第一格起，每一列的位置都不動', (tester) async {
    final gate = Completer<void>();
    await pumpCategory(
      tester,
      (source, url, {page, cancelToken}) async {
        await gate.future;
        return page == 1
            ? [
                for (var i = 0; i < 30; i++)
                  listed(i)..name = '書$i・${'很長的書名' * 6}',
              ]
            : [];
      },
      extras: (source, book, {cancelToken}) async =>
          (coverUrl: '', wordCount: ''),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    final names = find.textContaining(RegExp(r'^書\d+・'));
    gate.complete();
    final placed = <String, double>{};
    var hiddenFrames = 0;
    for (var i = 0; i < 90; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      for (final row in names.evaluate()) {
        if (!row.findAncestorWidgetOfExactType<PaintedWhen>()!.shown) {
          hiddenFrames++;
          continue;
        }
        final name = (row.widget as Text).data!;
        final top = tester.getTopLeft(find.byWidget(row.widget)).dy;
        expect(top, placed[name] ??= top, reason: '第 $i 格 $name');
      }
    }
    expect(hiddenFrames, greaterThan(0), reason: '列是在還看不到時分幾格建的');
    expect(placed.length, greaterThan(4));
  });

  testWidgets('還不知道有哪些書：載入中留白，書到了直接換成書單', (tester) async {
    final gate = await pumpGated(tester, 30);
    expect(skeletonMarks(tester), 0);
    expect(find.text('這個分類目前沒有內容'), findsNothing);

    gate.complete();
    // 書到了、等封面、換場，一路都不長出骨架。
    for (var i = 0; i < 90; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(skeletonMarks(tester), 0, reason: '第 $i 格');
    }
    await tester.pumpAndSettle();
    expect(find.text('書0'), findsOneWidget);
  });

  testWidgets('書單是空的：讀完才出空狀態', (tester) async {
    final gate = await pumpGated(tester, 0);
    expect(find.text('這個分類目前沒有內容'), findsNothing);
    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('這個分類目前沒有內容'), findsOneWidget);
    expect(skeletonMarks(tester), 0);
  });

  Finder row(int i) => find.ancestor(
    of: find.text('書$i'),
    matching: find.byType(ExploreBookItem),
  );

  testWidgets('rows show the cover and word count fetched from the detail '
      'page, without an intro', (tester) async {
    await pumpList(tester);
    expect(find.text('這是第0本書的簡介。'), findsNothing);
    expect(find.text('作者0'), findsOneWidget);

    // 只取畫出來的那幾本，同時最多四本。
    expect(calls, hasLength(ExploreBookDetails.maxConcurrent));
    expect(calls.keys, everyElement(startsWith('$_origin/book/')));

    final height = tester.getSize(row(0)).height;
    final otherRow = tester.widget(row(1));
    calls['$_origin/book/0']!.complete((
      coverUrl: '$_origin/cover/0.jpg',
      wordCount: '12.3萬字',
    ));
    await tester.pump();
    await tester.pump();

    expect(find.text('作者0 · 12.3萬字'), findsOneWidget);
    expect(
      tester
          .widget<BookCoverWidget>(
            find.descendant(of: row(0), matching: find.byType(BookCoverWidget)),
          )
          .coverUrl,
      '$_origin/cover/0.jpg',
    );
    // 補到的那一列版面不動，其他列沒有重建。
    expect(tester.getSize(row(0)).height, height);
    expect(tester.widget(row(1)), same(otherRow));
    await tester.pumpAndSettle();
  });

  testWidgets('only rows on screen are fetched; rows scrolled away while '
      'queued are not', (tester) async {
    await pumpList(tester);
    // 畫面上的第 0–3 本先送出；清單預先建好的畫面外的列不算畫出來。
    final viewport = tester.getRect(find.byType(Scrollable).first);
    for (final url in calls.keys) {
      final i = int.parse(url.split('/').last);
      expect(tester.getRect(row(i)).overlaps(viewport), isTrue, reason: url);
    }

    // 捲到下面，排隊中的前幾本已經不在畫面上；放行一個名額時不送它們。
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -900));
    await tester.pump();
    calls['$_origin/book/0']!.complete((coverUrl: '', wordCount: ''));
    await tester.pumpAndSettle();
    expect(calls.length, greaterThan(ExploreBookDetails.maxConcurrent));
    for (final url in calls.keys.skip(ExploreBookDetails.maxConcurrent)) {
      final i = int.parse(url.split('/').last);
      expect(
        tester
            .getRect(row(i))
            .overlaps(tester.getRect(find.byType(Scrollable).first)),
        isTrue,
        reason: '$url 送出時在畫面上',
      );
    }
  });

  testWidgets('a row with nothing for the meta line still keeps its place', (
    tester,
  ) async {
    await pumpList(tester);
    final before = tester.getSize(row(2)).height;
    calls['$_origin/book/2']!.complete((coverUrl: '', wordCount: '850字'));
    await tester.pumpAndSettle();
    expect(find.text('850字'), findsOneWidget);
    expect(tester.getSize(row(2)).height, before);
  });

  testWidgets('the last row does not move when the end of the list arrives', (
    tester,
  ) async {
    final secondPage = Completer<List<SearchBook>>();
    await pumpCategory(
      tester,
      (source, url, {page, cancelToken}) async => page == 1
          ? [for (var i = 0; i < 30; i++) listed(i)]
          : secondPage.future,
    );
    await tester.pumpAndSettle();
    final position = tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position;
    // 捲到底：轉圈列出現並開始載入下一頁。
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -6000));
    // 手勢放開後的慣性第一格才開始走，再一格收住。
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(position.pixels, position.maxScrollExtent);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    final maxBefore = position.maxScrollExtent;
    final before = tester.getTopLeft(row(29));
    final header = find.byType(GlassNavHeader).evaluate().single;
    final headerWidget = header.widget;
    final slots = find.byType(CoverRevealSlot).evaluate().toList();
    final slotWidgets = [for (final slot in slots) slot.widget];
    // 下一頁沒有新書：到底了，轉圈列換成同高的空白，捲動範圍不變。
    secondPage.complete(const []);
    await tester.pump();
    await tester.pump();
    // 頁首與已經在畫面上的書都沒變，不跟著重建。
    expect(header.widget, same(headerWidget));
    expect([for (final slot in slots) slot.widget], slotWidgets);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(position.maxScrollExtent, maxBefore);
    expect(tester.getTopLeft(row(29)), before);
    await tester.pumpAndSettle();
  });
}

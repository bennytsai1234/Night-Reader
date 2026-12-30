import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/sync/settings_sync.dart';
import 'package:night_reader/shared/widgets/book/book_cover_widget.dart';
import 'package:night_reader/shared/widgets/book/default_book_cover.dart';
import 'package:night_reader/features/bookshelf/bookshelf_provider.dart';
import 'package:night_reader/features/bookshelf/widgets/bookshelf_book_tiles.dart';
import 'package:night_reader/shared/shelf_look.dart';
import 'package:night_reader/shared/widgets/painted_ahead.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/cover_colors.dart';
import '../../support/shelf_fakes.dart';

class _FakeBookSourceDao extends Fake implements BookSourceDao {}

class _FakeChapterDao extends Fake implements ChapterDao {}

void main() {
  const cover = 'https://s.example/cover.jpg';
  final books = [
    Book(
      bookUrl: 'u1',
      origin: 'o',
      name: '甲',
      coverUrl: cover,
      isInBookshelf: true,
    ),
  ];

  late BookshelfProvider provider;

  Future<void> setUpShelf(
    Map<String, Object> prefs, {
    List<Book>? shelf,
  }) async {
    await GetIt.instance.reset();
    SharedPreferences.setMockInitialValues(prefs);
    GetIt.instance
      ..registerSingleton<SharedPreferences>(
        await SharedPreferences.getInstance(),
      )
      ..registerSingleton<BookDao>(ShelfBookDao(shelf ?? books))
      ..registerSingleton<BookSourceDao>(_FakeBookSourceDao())
      ..registerSingleton<ChapterDao>(_FakeChapterDao());
    provider = BookshelfProvider(
      keepBookDownloaded: (url, {hasNewChapters = false}) async {},
    );
  }

  tearDown(() async {
    provider.dispose();
    UnifiedCovers.enabled.value = UnifiedCovers.defaultEnabled;
    ShelfLook.mergedList.value = false;
    await GetIt.instance.reset();
  });

  Future<void> pumpShelf(WidgetTester tester) =>
      pumpBookshelf(tester, provider);

  String? tileCover(WidgetTester tester) =>
      tester.widget<BookCoverWidget>(find.byType(BookCoverWidget)).coverUrl;

  testWidgets('沒設定過時統一封面開著', (tester) async {
    await setUpShelf({});
    await pumpShelf(tester);

    expect(provider.unifiedCovers, isTrue);
    expect(tileCover(tester), isNull);
  });

  testWidgets('統一封面打勾後書架改畫預設封面，取消後換回書的封面', (tester) async {
    await setUpShelf({'bookshelf_unified_covers': false});
    await pumpShelf(tester);
    expect(tileCover(tester), cover);

    await tester.tap(find.byTooltip('整理書架'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('統一封面'));
    await tester.pumpAndSettle();

    expect(provider.unifiedCovers, isTrue);
    expect(tileCover(tester), isNull);
    expect(
      GetIt.instance<SharedPreferences>().getBool('bookshelf_unified_covers'),
      isTrue,
    );

    provider.setUnifiedCovers(false);
    await tester.pumpAndSettle();
    expect(tileCover(tester), cover);
  });

  testWidgets('列表併成一面在整理選單切換並存下來，另一台同步過來時跟著換', (tester) async {
    await setUpShelf({'bookshelf_is_grid': false});
    await pumpShelf(tester);
    expect(ShelfLook.mergedList.value, isFalse);

    await tester.tap(find.byTooltip('整理書架'));
    await tester.pumpAndSettle();
    expect(find.textContaining('試用'), findsNothing);
    await tester.tap(find.text('列表併成一面'));
    await tester.pumpAndSettle();

    final prefs = GetIt.instance<SharedPreferences>();
    expect(ShelfLook.mergedList.value, isTrue);
    expect(prefs.getBool(PreferKey.shelfMergedList), isTrue);
    expect(SettingsSync.keys, contains(PreferKey.shelfMergedList));

    // 另一台改回預設（偏好設定移除），同步套用過來。
    await prefs.remove(PreferKey.shelfMergedList);
    SettingsSync.applied.value++;
    await tester.pumpAndSettle();
    expect(ShelfLook.mergedList.value, isFalse);
  });

  testWidgets('重開 App 時沿用上次的統一封面設定', (tester) async {
    await setUpShelf({'bookshelf_unified_covers': true});
    await pumpShelf(tester);

    expect(provider.unifiedCovers, isTrue);
    expect(tileCover(tester), isNull);
  });

  testWidgets('同名、作者不同的兩本書，預設封面各照自己在書架上的位置', (tester) async {
    final sameName = [
      Book(
        bookUrl: 'a',
        origin: 'o',
        name: '同名書',
        author: '甲',
        isInBookshelf: true,
      ),
      Book(
        bookUrl: 'b',
        origin: 'o',
        name: '同名書',
        author: '乙',
        isInBookshelf: true,
      ),
    ];
    await setUpShelf({}, shelf: sameName);
    await pumpShelf(tester);

    final tiles = tester
        .widgetList<BookCoverWidget>(find.byType(BookCoverWidget))
        .map((cover) => cover.bookUrl)
        .toList();
    expect(tiles, unorderedEquals(['a', 'b']));
    expect({ShelfLook.positionOf('a'), ShelfLook.positionOf('b')}, {0.0, 1.0});
  });

  /// 八本書，最近閱讀的順序和書名順序相反。
  List<Book> eight() => [
    for (var i = 0; i < 8; i++)
      Book(
        bookUrl: 'b$i',
        origin: 'o',
        name: 'B$i',
        durChapterTime: i + 1,
        isInBookshelf: true,
      ),
  ];

  /// 交叉淡化的每一格：淡出中的 [old] 顏色一直是 [before]，淡入的 [fresh] 從
  /// 看得到的第一格起就是停下來之後的顏色。
  Future<void> expectFadeKeepsColors(
    WidgetTester tester, {
    required Finder old,
    required Finder fresh,
    required Finder settled,
    required Map<String, int> before,
  }) async {
    final arriving = <Map<String, int>>[];
    var leaving = 0;
    while (true) {
      await tester.pump(const Duration(milliseconds: 16));
      final views =
          find.byType(GridView).evaluate().length +
          find.byType(ListView).evaluate().length;
      if (views < 2) break;
      final colors = await coverColors(tester, within: old);
      expect(colors, before, reason: '淡出的第 $leaving 格');
      leaving++;
      // 看不出來的那幾格先分批畫（[PaintedAhead]），露出來才算。
      final fade = tester.widget<FadeTransition>(
        find.ancestor(of: fresh, matching: find.byType(FadeTransition)).first,
      );
      if (fade.opacity.value <= PaintedAhead.unseen) continue;
      arriving.add(await coverColors(tester, within: fresh));
    }
    expect(leaving, greaterThan(5));
    expect(arriving, isNotEmpty);
    await tester.pumpAndSettle();
    final after = await coverColors(tester, within: settled);
    for (final colors in arriving) {
      expect(colors, after);
    }
    for (final MapEntry(key: url, value: color) in before.entries) {
      if (after[url] case final now?) expect(now, isNot(color));
    }
  }

  for (final grid in [true, false]) {
    final view = grid ? GridView : ListView;
    final other = grid ? ListView : GridView;

    testWidgets('換排序：淡出中的舊書架留著原來的顏色，新的一露出來就是新順序：'
        '${grid ? '網格' : '列表'}', (tester) async {
      tester.view.physicalSize = const Size(1200, 2700);
      addTearDown(tester.view.reset);
      await setUpShelf({'bookshelf_is_grid': grid}, shelf: eight());
      await pumpShelf(tester);
      final before = await coverColors(tester);
      expect(before, hasLength(8));

      unawaited(provider.setSortMode(BookshelfSortMode.bookName));
      while (find.byType(view).evaluate().length < 2) {
        await tester.pump();
      }
      expect(
        await coverColors(tester, within: find.byType(view).first),
        before,
      );
      await expectFadeKeepsColors(
        tester,
        old: find.byType(view).at(0),
        fresh: find.byType(view).at(1),
        settled: find.byType(view),
        before: before,
      );
    });

    testWidgets('換檢視途中順序變了：淡出中的舊書架留著原來的顏色：'
        '${grid ? '網格換列表' : '列表換網格'}', (tester) async {
      tester.view.physicalSize = const Size(1200, 2700);
      addTearDown(tester.view.reset);
      await setUpShelf({'bookshelf_is_grid': grid}, shelf: eight());
      await pumpShelf(tester);
      final before = await coverColors(tester);
      expect(before, hasLength(8));

      provider.setGridView(!grid);
      await tester.pump();
      // 建好、還沒開始淡時，書架讀到全部反過來的閱讀時間。
      final dao = GetIt.instance<BookDao>() as ShelfBookDao;
      for (final (i, book) in eight().indexed) {
        dao.shelf[i] = book.copyWith(durChapterTime: 20 - i);
      }
      await provider.loadBooks();
      expect(provider.shownBooks.first.bookUrl, 'b0');
      await expectFadeKeepsColors(
        tester,
        old: find.byType(view),
        fresh: find.byType(other),
        settled: find.byType(other),
        before: before,
      );
    });

    testWidgets('順序變了，預設封面馬上照新的位置換顏色：${grid ? '網格' : '列表'}', (tester) async {
      tester.view.physicalSize = const Size(1200, 2700);
      addTearDown(tester.view.reset);
      Book shelved(String name, int read) => Book(
        bookUrl: name,
        origin: 'o',
        name: name,
        durChapterTime: read,
        isInBookshelf: true,
      );
      final shelf = [
        shelved('甲', 4),
        shelved('乙', 3),
        shelved('丙', 2),
        shelved('丁', 1),
      ];
      await setUpShelf({'bookshelf_is_grid': grid}, shelf: shelf);
      await pumpShelf(tester);

      Future<void> check(String action) async {
        await tester.pumpAndSettle();
        await expectFreshCoverColors(tester, provider, reason: action);
      }

      // 剛讀過的書移到最前面。
      final dao = GetIt.instance<BookDao>() as ShelfBookDao;
      dao.shelf[3] = shelved('丁', 9);
      await provider.loadBooks();
      expect(provider.shownBooks.first.name, '丁');
      await check('移到最前面');

      dao.shelf.add(shelved('戊', 10));
      await provider.loadBooks();
      expect(provider.shownBooks, hasLength(5));
      await check('加入新書');

      await provider.setSortMode(BookshelfSortMode.bookName);
      await check('換排序');
    });

    testWidgets('同一本書的內容原地改掉，書卡重建時照新的畫：${grid ? '網格' : '列表'}', (tester) async {
      await setUpShelf({});
      final book = Book(
        bookUrl: 'u',
        origin: 'o',
        name: '甲',
        coverUrl: cover,
        chapterIndex: 1,
        durChapterTime: 1,
        totalChapterNum: 10,
      );
      Future<void> pumpCard() => tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 200,
                height: 400,
                child: grid
                    ? BookshelfGridTile(book: book)
                    : BookshelfListCard(book: book),
              ),
            ),
          ),
        ),
      );
      double progress() => tester
          .widget<FractionallySizedBox>(
            find.descendant(
              of: find.byType(BookshelfProgressLine),
              matching: find.byType(FractionallySizedBox),
            ),
          )
          .widthFactor!;
      await pumpCard();
      expect(progress(), 0.2);

      const newCover = 'https://s.example/new.jpg';
      book
        ..chapterIndex = 4
        ..coverUrl = newCover;
      await pumpCard();
      expect(progress(), 0.5);
      expect(tileCover(tester), newCover);

      book.totalChapterNum = 5;
      await pumpCard();
      expect(progress(), 1);
    });
  }
}

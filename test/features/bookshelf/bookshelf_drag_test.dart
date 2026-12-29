// 書架拖動排序：列表與網格、哪一種排序都能拖；不是自訂的拖完改成自訂。

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_group_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_group.dart';
import 'package:night_reader/core/utils/app_event_bus.dart';
import 'package:night_reader/features/bookshelf/bookshelf_page.dart';
import 'package:night_reader/features/bookshelf/bookshelf_provider.dart';
import 'package:night_reader/features/bookshelf/widgets/bookshelf_book_tiles.dart';
import 'package:night_reader/shared/navigation/app_route_observer.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';
import 'package:night_reader/shared/widgets/book/book_cover_widget.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/drag_reorder.dart';
import '../../support/haptics.dart';

/// 每次讀都是新的物件，和資料庫一樣。
class _FakeBookDao extends Fake implements BookDao {
  List<Book> shelf = [];

  /// 寫入等它完成；完成前讀到的還是舊的順序。
  Future<void>? gate;
  Object? failure;

  bool failNextRead = false;
  @override
  Future<List<Book>> getInBookshelf() async {
    if (failNextRead) {
      failNextRead = false;
      throw StateError('書單暫時讀不到');
    }
    return [for (final book in shelf) book.copyWith()];
  }

  @override
  Future<T> transaction<T>(
    Future<T> Function() action, {
    bool requireNew = false,
  }) => action();

  @override
  Future<List<Book>> getShelfOrder() => getInBookshelf();

  @override
  Future<void> updateOrders(Map<String, int> orders) async {
    await gate;
    if (failure case final failure?) throw failure;
    for (final book in shelf) {
      book.order = orders[book.bookUrl] ?? book.order;
    }
  }
}

class _FakeGroupDao extends Fake implements BookGroupDao {
  @override
  Future<List<BookGroup>> getAll() async => [
    BookGroup(groupId: 1, groupName: '追更'),
  ];
}

class _FakeBookSourceDao extends Fake implements BookSourceDao {
  @override
  Stream<bool> watchHasAny() => Stream.value(true);
}

class _FakeChapterDao extends Fake implements ChapterDao {}

void main() {
  late BookshelfProvider provider;
  late _FakeBookDao dao;

  /// 書一、書二……最近閱讀的順序是一、二、三……；原本存的自訂順序是反的。
  Book book(int i, int count) => Book(
    bookUrl: 'u$i',
    origin: 'o',
    name: '書$i',
    durChapterTime: 1000 - i,
    order: 100 + count - i,
    group: i.isEven ? 1 : 0,
  )..isInBookshelf = true;

  BookshelfProvider open() => BookshelfProvider(
    keepBookDownloaded: (url, {hasNewChapters = false}) async {},
  );

  Future<void> pumpShelf(
    WidgetTester tester, {
    int count = 6,
    bool grid = false,
    BookshelfSortMode? sort,
    Size size = const Size(400, 800),
    bool merged = false,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await GetIt.instance.reset();
    SharedPreferences.setMockInitialValues({
      'bookshelf_is_grid': grid,
      PreferKey.bookshelfSort: ?sort?.index,
    });
    GetIt.instance
      ..registerSingleton<SharedPreferences>(
        await SharedPreferences.getInstance(),
      )
      ..registerSingleton<BookDao>(
        dao = _FakeBookDao()
          ..shelf = [for (var i = 1; i <= count; i++) book(i, count)],
      )
      ..registerSingleton<BookGroupDao>(_FakeGroupDao())
      ..registerSingleton<BookSourceDao>(_FakeBookSourceDao())
      ..registerSingleton<ChapterDao>(_FakeChapterDao());
    provider = open()..setMergedList(merged);
    if (sort != null) await provider.setSortMode(sort);
    addTearDown(() async {
      provider.setMergedList(false);
      provider.dispose();
      await GetIt.instance.reset();
    });
    await tester.pumpWidget(
      MaterialApp(
        navigatorObservers: [appRouteObserver],
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: ChangeNotifierProvider<BookshelfProvider>.value(
          value: provider,
          child: const BookshelfPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder card(int i) => find.byWidgetPredicate(
    (widget) => switch (widget) {
      BookshelfListCard(:final book) => book.bookUrl == 'u$i',
      BookshelfGridTile(:final book) => book.bookUrl == 'u$i',
      _ => false,
    },
  );
  Offset at(WidgetTester tester, int i) => tester.getCenter(card(i));

  List<String> shelf() => [for (final book in provider.books) book.bookUrl];
  List<String> urls(List<int> order) => [for (final i in order) 'u$i'];

  /// 畫面上由左而右、由上而下的順序。
  List<String> painted(WidgetTester tester) {
    final spots = [
      for (final element
          in find
              .byWidgetPredicate(
                (widget) =>
                    widget is BookshelfListCard || widget is BookshelfGridTile,
              )
              .evaluate())
        (
          url: switch (element.widget) {
            BookshelfListCard(:final book) => book.bookUrl,
            BookshelfGridTile(:final book) => book.bookUrl,
            _ => '',
          },
          at: tester.getTopLeft(find.byWidget(element.widget)),
        ),
    ];
    spots.sort((a, b) {
      final row = a.at.dy.compareTo(b.at.dy);
      return row != 0 ? row : a.at.dx.compareTo(b.at.dx);
    });
    return [for (final spot in spots) spot.url];
  }

  for (final (name, grid, merged) in [
    ('列表', false, false),
    ('併成一面的列表', false, true),
    ('網格', true, false),
  ]) {
    group(name, () {
      testWidgets('自訂排序拖到後面、拖到前面，重開還在', (tester) async {
        await pumpShelf(
          tester,
          grid: grid,
          merged: merged,
          sort: BookshelfSortMode.custom,
        );
        expect(shelf(), urls([6, 5, 4, 3, 2, 1]));
        await dragToReorder(
          tester,
          at(tester, 6),
          at(tester, 2) + const Offset(0, 8),
        );
        await tester.pumpAndSettle();
        expect(shelf(), urls([5, 4, 3, 2, 6, 1]));
        await dragToReorder(
          tester,
          at(tester, 1),
          at(tester, 4) - const Offset(0, 8),
        );
        await tester.pumpAndSettle();
        expect(shelf(), urls([5, 1, 4, 3, 2, 6]));
        expect(painted(tester), shelf());
        expect(find.text('已改成自訂排序'), findsNothing);

        final reopened = open();
        await reopened.firstLoad;
        expect([
          for (final book in reopened.books) book.bookUrl,
        ], urls([5, 1, 4, 3, 2, 6]));
        reopened.dispose();
      });

      testWidgets('不是自訂排序也能拖：照畫面順序改成自訂，可以復原', (tester) async {
        await pumpShelf(tester, grid: grid, merged: merged);
        final stored = {for (final book in dao.shelf) book.bookUrl: book.order};
        await dragToReorder(
          tester,
          at(tester, 1),
          at(tester, 4) + const Offset(0, 8),
        );
        // 只有一份清單：書放在定位，不整頁交叉淡化。
        expect(card(2), findsOneWidget);
        await tester.pumpAndSettle();
        expect(provider.sortMode, BookshelfSortMode.custom);
        expect(shelf(), urls([2, 3, 4, 1, 5, 6]));
        expect(painted(tester), shelf());
        expect(find.text('已改成自訂排序'), findsOneWidget);
        final prefs = await SharedPreferences.getInstance();
        expect(
          prefs.getInt(PreferKey.bookshelfSort),
          BookshelfSortMode.custom.index,
        );

        await tester.tap(find.text('復原'));
        await tester.pumpAndSettle();
        expect(provider.sortMode, BookshelfSortMode.recentRead);
        expect(shelf(), urls([1, 2, 3, 4, 5, 6]));
        expect(painted(tester), shelf());
        expect({
          for (final book in dao.shelf) book.bookUrl: book.order,
        }, stored);
        expect(
          prefs.getInt(PreferKey.bookshelfSort),
          BookshelfSortMode.recentRead.index,
        );
      });

      testWidgets('拿起來沒移動就放開，開長按選單、排序不變', (tester) async {
        await pumpShelf(tester, grid: grid, merged: merged);
        final haptics = recordHaptics(tester);
        final gesture = await pickUp(tester, at(tester, 2));
        await gesture.up();
        await tester.pumpAndSettle();
        expect(find.text('書籍詳情'), findsOneWidget);
        expect(haptics, ['HapticFeedbackType.mediumImpact']);
        expect(provider.sortMode, BookshelfSortMode.recentRead);
      });

      testWidgets('多選時不能拖，讀屏照樣能移', (tester) async {
        final semantics = tester.ensureSemantics();
        await pumpShelf(tester, grid: grid, merged: merged);
        await tester.longPress(card(1));
        await tester.pumpAndSettle();
        await tester.tap(find.text('選取'));
        await tester.pumpAndSettle();
        await dragToReorder(tester, at(tester, 5), at(tester, 2));
        await tester.pumpAndSettle();
        expect(shelf(), urls([1, 2, 3, 4, 5, 6]));
        expect(provider.sortMode, BookshelfSortMode.recentRead);

        moveDownBySemantics(tester, card(2));
        await tester.pumpAndSettle();
        expect(shelf(), urls([1, 3, 2, 4, 5, 6]));
        semantics.dispose();
      });

      testWidgets('分組裡只看到一部分時，照整個書架的順序存', (tester) async {
        await pumpShelf(tester, count: 8, grid: grid, merged: merged);
        provider.setGroupFilter(1);
        await tester.pumpAndSettle();
        expect(painted(tester), urls([2, 4, 6, 8]));
        await dragToReorder(
          tester,
          at(tester, 8),
          at(tester, 4) - const Offset(0, 8),
        );
        await tester.pumpAndSettle();
        expect(painted(tester), urls([2, 8, 4, 6]));
        expect(shelf(), urls([1, 2, 3, 8, 4, 5, 6, 7]));
      });

      testWidgets('寫入途中書架重讀，畫面不跳回去', (tester) async {
        await pumpShelf(tester, grid: grid, merged: merged);
        final gate = Completer<void>();
        dao.gate = gate.future;
        await dragToReorder(
          tester,
          at(tester, 1),
          at(tester, 4) + const Offset(0, 8),
        );
        unawaited(provider.loadBooks());
        await tester.pumpAndSettle(const Duration(milliseconds: 16));
        expect(shelf(), urls([2, 3, 4, 1, 5, 6]));
        expect(painted(tester), shelf());
        gate.complete();
        await tester.pumpAndSettle();
        expect(painted(tester), urls([2, 3, 4, 1, 5, 6]));
      });

      testWidgets('沒存成就回到原本的排法並說明原因', (tester) async {
        await pumpShelf(tester, grid: grid, merged: merged);
        dao.failure = StateError('disk full');
        await dragToReorder(
          tester,
          at(tester, 1),
          at(tester, 4) + const Offset(0, 8),
        );
        await tester.pumpAndSettle();
        expect(provider.sortMode, BookshelfSortMode.recentRead);
        expect(painted(tester), urls([1, 2, 3, 4, 5, 6]));
        expect(find.textContaining('調整順序失敗'), findsOneWidget);
      });

      testWidgets('上百本時拖到畫面外會自動捲，放下後停在那裡', (tester) async {
        await pumpShelf(tester, count: 120, grid: grid, merged: merged);
        final from = at(tester, 1);
        final gesture = await pickUp(tester, from);
        await moveFinger(tester, gesture, from, const Offset(200, 780));
        for (var i = 0; i < 90; i++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
        await gesture.up();
        // 放開時正在走的最後一小步捲完。
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pump();
        final position = tester
            .state<ScrollableState>(
              find.ancestor(
                of: card(shelf().indexOf('u1') + 1).first,
                matching: find.byType(Scrollable),
              ),
            )
            .position;
        final offset = position.pixels;
        expect(offset, greaterThan(200));
        await tester.pumpAndSettle();
        expect(position.pixels, offset, reason: '改成自訂排序也不跳回頂端');
        expect(shelf().indexOf('u1'), greaterThan(8));
        expect(provider.sortMode, BookshelfSortMode.custom);
      });
    });
  }

  Future<void> dragIntoCustomOrder(
    WidgetTester tester, {
    Future<void>? gate,
  }) async {
    await pumpShelf(tester);
    dao.gate = gate;
    await dragToReorder(
      tester,
      at(tester, 1),
      at(tester, 4) + const Offset(0, 8),
    );
    await tester.pumpAndSettle();
    expect(painted(tester), urls([2, 3, 4, 1, 5, 6]));
    expect(find.text('復原'), gate == null ? findsOneWidget : findsNothing);
  }

  Future<void> moveThirdToFront(WidgetTester tester) async {
    await dragToReorder(
      tester,
      at(tester, 3),
      at(tester, 2) - const Offset(0, 8),
    );
    await tester.pumpAndSettle();
    expect(painted(tester), urls([3, 2, 4, 1, 5, 6]));
  }

  testWidgets('排序失敗有提示，補讀成功時撤回提示，套用選擇的順序', (tester) async {
    await pumpShelf(tester);
    await tester.tap(find.byTooltip('整理書架'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('排序與篩選').last);
    await tester.pumpAndSettle();
    dao.failNextRead = true;
    await tester.tap(find.text('自訂排序').last);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    final retry = find.text('排序更新失敗，請再選一次');
    expect(retry, findsOneWidget);
    expect(painted(tester), urls([1, 2, 3, 4, 5, 6]));
    await provider.loadBooks();
    await tester.pumpAndSettle();
    expect(provider.sortMode, BookshelfSortMode.custom);
    expect(painted(tester), urls([6, 5, 4, 3, 2, 1]));
    expect(retry, findsNothing);
  });

  for (final saving in [false, true]) {
    testWidgets('收到同址換源時立即收回復原，不等重讀，仍在寫入 $saving', (tester) async {
      final gate = saving ? Completer<void>() : null;
      await dragIntoCustomOrder(tester, gate: gate?.future);
      Future<void> switched(String url) async {
        AppEventBus().fire(
          AppEventBus.bookSwitched,
          data: BookSwitchedEvent(fromBookUrl: url, toBookUrl: url),
        );
        await tester.pumpAndSettle();
      }

      await switched('其他書');
      if (!saving) expect(find.text('復原'), findsOneWidget);
      await switched('u5');
      expect(find.text('復原'), findsNothing);
      dao.failNextRead = true;
      if (gate == null) {
        await provider.loadBooks();
      } else {
        gate.complete();
      }
      await tester.pumpAndSettle();
      expect(provider.loadErrorMessage, isNotNull);
      expect(find.text('復原'), findsNothing);
    });
  }

  for (final change in ['章數', '同址換源', '換源改址', '序號']) {
    testWidgets('背景更新$change，只有仍有效的復原留在畫面上', (tester) async {
      await dragIntoCustomOrder(tester);
      final edited = dao.shelf[4];
      if (change == '章數') {
        edited.totalChapterNum++;
      } else if (change == '序號') {
        edited.order = 10;
      } else {
        final url = change == '同址換源' ? 'u5' : 'u9';
        dao.shelf[4] = edited.copyWith(bookUrl: url, origin: '新來源');
        AppEventBus().fire(
          AppEventBus.bookSwitched,
          data: BookSwitchedEvent(fromBookUrl: 'u5', toBookUrl: url),
        );
      }
      AppEventBus().fire(AppEventBus.upBookshelf);
      await tester.pumpAndSettle();
      await provider.loaded;
      await tester.pumpAndSettle();
      final undo = find.text('復原');
      if (change == '章數') {
        await tester.tap(undo);
        await tester.pumpAndSettle();
        expect(provider.sortMode, BookshelfSortMode.recentRead);
        expect(painted(tester), urls([1, 2, 3, 4, 5, 6]));
        expect(provider.books[4].totalChapterNum, edited.totalChapterNum);
      } else {
        expect(undo, findsNothing);
        expect(find.text('已改成自訂排序'), findsNothing);
        expect(provider.sortMode, BookshelfSortMode.custom);
      }
    });
  }

  testWidgets('第二次放下就收起第一次的復原，重開保留兩次移動', (tester) async {
    await dragIntoCustomOrder(tester);
    final gate = Completer<void>();
    dao.gate = gate.future;
    await moveThirdToFront(tester);
    expect(find.text('復原'), findsNothing);
    gate.complete();
    await tester.pumpAndSettle();
    final order = urls([3, 2, 4, 1, 5, 6]);
    expect(painted(tester), order);
    expect(find.text('已改成自訂排序'), findsNothing);
    expect(find.text('復原'), findsNothing);
    final reopened = open();
    addTearDown(reopened.dispose);
    await reopened.firstLoad;
    expect(reopened.sortMode, BookshelfSortMode.custom);
    expect(reopened.books.map((book) => book.bookUrl), order);
  });

  testWidgets('取消第二次拖動仍能復原第一次', (tester) async {
    await dragIntoCustomOrder(tester);
    final from = at(tester, 3);
    final gesture = await pickUp(tester, from);
    await moveFinger(tester, gesture, from, at(tester, 2));
    await gesture.cancel();
    await tester.pumpAndSettle();
    await tester.tap(find.text('復原'));
    await tester.pumpAndSettle();
    expect(provider.sortMode, BookshelfSortMode.recentRead);
    expect(painted(tester), urls([1, 2, 3, 4, 5, 6]));
  });

  testWidgets('再拖動不會收掉後來的其他提示', (tester) async {
    await dragIntoCustomOrder(tester);
    AppNotice.of(tester.element(find.byType(BookshelfPage))).show('已複製');
    await tester.pumpAndSettle();
    await moveThirdToFront(tester);
    expect(find.text('已複製'), findsOneWidget);
    expect(find.text('復原'), findsNothing);
  });

  testWidgets('已換回其他排序，不再顯示改成自訂排序的提示', (tester) async {
    await dragIntoCustomOrder(tester);
    await provider.setSortMode(BookshelfSortMode.recentRead);
    await tester.pumpAndSettle();
    expect(painted(tester), urls([1, 2, 3, 4, 5, 6]));
    expect(find.text('復原'), findsNothing);
  });

  for (final saving in [false, true]) {
    testWidgets('${saving ? '儲存中' : '提示出現後'}離開書架，下一頁和回來後都沒有舊的復原', (
      tester,
    ) async {
      final gate = saving ? Completer<void>() : null;
      await dragIntoCustomOrder(tester, gate: gate?.future);
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      unawaited(
        navigator.push(
          MaterialPageRoute<void>(builder: (_) => const Scaffold()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('復原'), findsNothing);
      navigator.pop();
      await tester.pumpAndSettle();
      gate?.complete();
      await tester.pumpAndSettle();
      expect(find.text('復原'), findsNothing);
    });
  }

  testWidgets('列表拖好的順序，換成網格一樣', (tester) async {
    await pumpShelf(tester);
    await dragToReorder(
      tester,
      at(tester, 5),
      at(tester, 2) - const Offset(0, 8),
    );
    await tester.pumpAndSettle();
    final order = urls([1, 5, 2, 3, 4, 6]);
    expect(painted(tester), order);
    provider.setGridView(true);
    await tester.pumpAndSettle();
    expect(painted(tester), order);
    await dragToReorder(tester, at(tester, 1), at(tester, 2));
    await tester.pumpAndSettle();
    expect(painted(tester), urls([5, 2, 1, 3, 4, 6]));
    provider.setGridView(false);
    await tester.pumpAndSettle();
    expect(painted(tester), urls([5, 2, 1, 3, 4, 6]));
  });

  testWidgets('平板橫拿的多欄網格也放得準', (tester) async {
    await pumpShelf(tester, count: 10, grid: true, size: const Size(1200, 800));
    expect(at(tester, 4).dy, at(tester, 1).dy, reason: '一列四本');
    await dragToReorder(tester, at(tester, 1), at(tester, 7));
    await tester.pumpAndSettle();
    expect(painted(tester), urls([2, 3, 4, 5, 6, 7, 1, 8, 9, 10]));
  });

  testWidgets('拿起後同網址換了書源，放掉舊拖動，仍能重新拖新書', (tester) async {
    await pumpShelf(tester);
    final from = at(tester, 3);
    final to = at(tester, 2) - const Offset(0, 8);
    final held = await pickUp(tester, from);
    await moveFinger(tester, held, from, to);
    dao.shelf[2].origin = 'another';
    await provider.loadBooks();
    await tester.pump();
    await held.up();
    await tester.pumpAndSettle();
    expect(shelf(), urls([1, 2, 3, 4, 5, 6]));
    expect(provider.sortMode, BookshelfSortMode.recentRead);
    await dragToReorder(tester, at(tester, 3), to);
    await tester.pumpAndSettle();
    expect(shelf(), urls([1, 3, 2, 4, 5, 6]));
  });

  for (final grid in [false, true]) {
    // 封面元件留著，舊封面才能畫到新書源的那一張好為止。
    testWidgets('同網址換書源時留著書卡，網格 $grid', (tester) async {
      await pumpShelf(tester, grid: grid);
      Element cover() => tester.element(
        find.descendant(
          of: find.byKey(const ValueKey('u3')),
          matching: find.byType(BookCoverWidget),
        ),
      );
      final before = cover();
      dao.shelf[2].origin = 'another';
      await provider.loadBooks();
      await tester.pumpAndSettle();
      expect(provider.books[2].origin, 'another');
      expect(cover(), same(before));
    });
  }

  testWidgets('拖動途中不重建書架', (tester) async {
    await pumpShelf(tester, grid: true);
    final from = at(tester, 1);
    final gesture = await pickUp(tester, from);
    await tester.pump(const Duration(milliseconds: 300));
    final rebuilt = <Type>{};
    debugOnRebuildDirtyWidget = (element, _) =>
        rebuilt.add(element.widget.runtimeType);
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    await moveFinger(tester, gesture, from, at(tester, 6), steps: 20);
    debugOnRebuildDirtyWidget = null;
    expect(rebuilt, isEmpty);
    await gesture.up();
    await tester.pumpAndSettle();
  });
}

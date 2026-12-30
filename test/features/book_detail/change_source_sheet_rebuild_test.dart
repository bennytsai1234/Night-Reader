import 'dart:async';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/search_book_dao.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source/book_source_service.dart';
import 'package:night_reader/features/book_detail/source/book_detail_change_source_provider.dart';
import 'package:night_reader/features/book_detail/widgets/book_detail_change_source_item.dart';
import 'package:night_reader/features/book_detail/widgets/change_source_sheet.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/lists/group_filter_bar.dart';
import 'package:night_reader/shared/widgets/lists/search_field.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';

import '../../support/opener.dart';
import 'change_source_sites.dart';

/// 每個書源等 [gate] 打開才回。
class _GatedSites extends BookSourceService with ChapterListSites {
  final _gates = <String, Completer<void>>{};

  Completer<void> gate(String origin) =>
      _gates.putIfAbsent(origin, Completer.new);

  @override
  Future<List<SearchBook>> searchBooks(
    BookSource source,
    String key, {
    int page = 1,
    bool Function(String name, String author)? filter,
    bool Function(int size)? shouldBreak,
    CancelToken? cancelToken,
  }) async {
    await gate(source.bookSourceUrl).future;
    return [
      SearchBook(
        bookUrl: '${source.bookSourceUrl}/book',
        name: '夜雨聽書',
        author: '沈知秋',
        origin: source.bookSourceUrl,
        originName: source.bookSourceName,
        originOrder: source.customOrder,
      ),
    ];
  }
}

void main() {
  // 換源會載入繁簡字典（asset），要有測試用的 binding。
  TestWidgetsFlutterBinding.ensureInitialized();

  final book = Book(
    bookUrl: 'https://mine.example/book',
    origin: 'https://mine.example',
    name: '夜雨聽書',
    author: '沈知秋',
    isInBookshelf: true,
  );
  const sources = [
    'https://a.example',
    'https://b.example',
    'https://c.example',
  ];

  /// 三個書源、照 [entrance] 等滑入播完的那一份。
  Future<BookDetailChangeSourceProvider> openSources(
    WidgetTester tester,
    _GatedSites sites,
    Future<void> entrance,
  ) async => (await tester.runAsync(() async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final sourceDao = BookSourceDao(db);
    for (final (i, url) in sources.indexed) {
      await sourceDao.upsert(
        BookSource(
          bookSourceUrl: url,
          bookSourceName: url,
          bookSourceGroup: '分組$i',
          customOrder: i,
        ),
      );
    }
    return BookDetailChangeSourceProvider(
      book,
      entrance: entrance,
      service: sites,
      sourceDao: sourceDao,
      searchBookDao: SearchBookDao(db),
      bookDao: BookDao(db),
    );
  }))!;

  testWidgets('分組讀到、搜尋開始、書源一個個找到書時，沒變的部分不重建', (tester) async {
    tester.view
      ..physicalSize = const Size(400, 1000)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final sites = _GatedSites();
    final entrance = Completer<void>();
    final provider = await openSources(tester, sites, entrance.future);
    ChangeSourceSheet.createProvider = (_) => provider;
    addTearDown(() => ChangeSourceSheet.createProvider = null);
    final picked = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: Scaffold(
          body: ChangeSourceSheet(
            book: book,
            onSelectSource: (selection, _) async {
              picked.add(selection.origin);
              return (success: false, message: '');
            },
          ),
        ),
      ),
    );
    await tester.pump();

    final rebuilt = <String>[];
    addTearDown(() => debugOnRebuildDirtyWidget = null);

    /// 做完 [action]、畫下一格，途中重建了哪幾塊（新建的不算）。
    Future<void> after(void Function() action, bool Function() done) async {
      rebuilt.clear();
      final built = tester.allElements.toSet();
      debugOnRebuildDirtyWidget = (element, _) {
        if (built.add(element)) return;
        switch (element.widget) {
          case SheetHeader():
            rebuilt.add('頁首');
          case GroupFilterBar<String?>():
            rebuilt.add('分組');
          case SearchField():
            rebuilt.add('篩選框');
          case BookDetailChangeSourceItem(:final isCurrent, :final searchBook):
            rebuilt.add(isCurrent ? '目前書源' : searchBook.origin);
        }
      };
      action();
      for (var i = 0; i < 50 && !done(); i++) {
        await tester.runAsync(pumpEventQueue);
        await tester.pump();
      }
      debugOnRebuildDirtyWidget = null;
      expect(done(), isTrue);
    }

    Finder row(String origin) => find.byWidgetPredicate(
      (w) => w is BookDetailChangeSourceItem && w.searchBook.origin == origin,
    );

    await after(entrance.complete, () => sites._gates.length == 3);
    expect(find.text('分組2'), findsOneWidget);
    expect(rebuilt, ['分組']);

    await after(
      () => sites.gate(sources[1]).complete(),
      () => row(sources[1]).evaluate().isNotEmpty,
    );
    expect(find.text('共 1 個來源'), findsOneWidget);
    expect(rebuilt, isEmpty);

    /// 每一列在不在最上面、最下面（決定圓角與分隔線）。
    Map<String, (bool, bool)> ends() => {
      for (final (i, result) in provider.filteredResults.indexed)
        result.origin: (i == 0, i == provider.filteredResults.length - 1),
    };
    // 回應快的排前面，後到的可能插在任何位置：只有圓角、分隔線變了的列重建。
    List<String> reshaped(Map<String, (bool, bool)> before) => [
      for (final MapEntry(:key, :value) in ends().entries)
        if (before[key] case final old? when old != value) key,
    ];

    var before = ends();
    await after(
      () => sites.gate(sources[2]).complete(),
      () => row(sources[2]).evaluate().isNotEmpty,
    );
    expect(rebuilt, unorderedEquals(reshaped(before)));

    before = ends();
    await after(
      () => sites.gate(sources[0]).complete(),
      () => !provider.isSearching,
    );
    expect(find.text('共 3 個來源'), findsOneWidget);
    // 搜完另外只有頁首的轉圈換成重新搜尋。
    expect(rebuilt, unorderedEquals(['頁首', ...reshaped(before)]));

    // 搬過位置的列點下去還是自己。
    for (final source in sources) {
      await tester.tap(row(source));
      await tester.pump();
    }
    expect(picked, sources);
  });

  testWidgets('面板還在畫面外的那一格只建頁首，露出來時整塊都在', (tester) async {
    final provider = await openSources(
      tester,
      _GatedSites(),
      Completer<void>().future,
    );
    ChangeSourceSheet.createProvider = (_) => provider;
    addTearDown(() => ChangeSourceSheet.createProvider = null);
    await pumpOpener(
      tester,
      (context) => AppBottomSheet.showCustom<void>(
        context: context,
        isScrollControlled: true,
        builder: (_) => ChangeSourceSheet(
          book: book,
          onSelectSource: (_, _) async => (success: false, message: ''),
        ),
      ),
      theme: buildAppTheme(AppStyle.paper, Brightness.light),
    );
    await tester.tap(find.text('open'));
    await tester.pump();
    final sheet = find.byType(ChangeSourceSheet);
    final bottom = tester.getBottomLeft(find.byType(Navigator).first).dy;
    expect(tester.getTopLeft(sheet).dy, greaterThanOrEqualTo(bottom));
    expect(find.byType(SheetHeader), findsOneWidget);
    expect(find.byType(SearchField), findsNothing);
    expect(find.byType(BookDetailChangeSourceItem), findsNothing);
    final size = tester.getSize(sheet);

    await tester.pump();
    expect(find.byType(SearchField), findsOneWidget);
    expect(find.byType(BookDetailChangeSourceItem), findsOneWidget);
    expect(tester.getSize(sheet), size);
    // 還沒開始搜尋，進度條一直在轉。
    await tester.pump(const Duration(seconds: 1));
  });
}

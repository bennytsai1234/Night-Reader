import 'dart:async';
import 'dart:ui' show Tristate;

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/search_book_dao.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source/book_source_service.dart';
import 'package:night_reader/features/book_detail/source/book_detail_change_source_provider.dart';
import 'package:night_reader/features/book_detail/widgets/book_detail_change_source_item.dart';
import 'package:night_reader/features/book_detail/widgets/change_source_sheet.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';

import 'change_source_sites.dart';

/// 每個書源都搜到同一本，網址是 `書源/book`；[rewrite] 裡的書源的詳情規則
/// 把網址改成 `書源/real`。
class _Sites extends BookSourceService with ChapterListSites {
  _Sites({this.rewrite = const {}});

  final Set<String> rewrite;

  @override
  Future<Book> getBookInfo(
    BookSource source,
    Book book, {
    CancelToken? cancelToken,
  }) async => rewrite.contains(source.bookSourceUrl)
      ? book.copyWith(bookUrl: '${source.bookSourceUrl}/real')
      : book;

  @override
  Future<List<SearchBook>> searchBooks(
    BookSource source,
    String key, {
    int page = 1,
    bool Function(String name, String author)? filter,
    bool Function(int size)? shouldBreak,
    CancelToken? cancelToken,
  }) async => [
    SearchBook(
      bookUrl: '${source.bookSourceUrl}/book',
      name: '夜雨聽書',
      author: '沈知秋',
      origin: source.bookSourceUrl,
      originName: source.bookSourceName,
    ),
  ];
}

/// [shelf] 有值時讀書架改用它（讀不到、讀得慢）。
class _Books extends BookDao {
  _Books(super.db);

  Future<List<({String bookUrl, String origin, String name})>> Function()?
  shelf;

  @override
  Future<List<({String bookUrl, String origin, String name})>>
  getBookshelfKeys() => shelf?.call() ?? super.getBookshelfKeys();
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
  const shelved = 'https://shelved.example';
  const free = 'https://free.example';

  late AppDatabase db;
  late _Books books;

  Future<void> shelve(String url, String origin) => books.upsert(
    Book(
      bookUrl: url,
      origin: origin,
      name: '夜雨聽書',
      author: '沈知秋',
      isInBookshelf: true,
    ),
  );

  /// 書架上有這本，和 [shelved] 書源的同一本；搜完回傳清單的資料。
  Future<BookDetailChangeSourceProvider> search({
    Set<String> rewrite = const {},
  }) async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final sourceDao = BookSourceDao(db);
    for (final (i, url) in [shelved, free, book.origin].indexed) {
      await sourceDao.upsert(
        BookSource(bookSourceUrl: url, bookSourceName: url, customOrder: i),
      );
    }
    books = _Books(db);
    await books.upsert(book);
    await shelve('$shelved/book', shelved);
    final provider = BookDetailChangeSourceProvider(
      book,
      service: _Sites(rewrite: rewrite),
      sourceDao: sourceDao,
      searchBookDao: SearchBookDao(db),
      bookDao: books,
      autoStart: false,
    );
    await provider.startSearch();
    return provider;
  }

  SearchBook result(BookDetailChangeSourceProvider provider, String origin) =>
      provider.filteredResults.firstWhere((r) => r.origin == origin);

  test('同一本已在書架上的書源標出來，其他不標；重新搜尋時重讀書架', () async {
    final provider = await search();
    addTearDown(provider.dispose);
    expect(provider.isOnShelf(result(provider, shelved)), isTrue);
    expect(provider.isOnShelf(result(provider, free)), isFalse);
    // 這本自己（網址相同）不算。
    expect(provider.isOnShelf(book.toSearchBook()), isFalse);

    await shelve('$free/book', free);
    await provider.refreshSearch();
    expect(provider.isOnShelf(result(provider, free)), isTrue);
  });

  test('詳情規則改寫網址時照改寫後的網址判斷（換源寫的是這個）', () async {
    final provider = await search(rewrite: {shelved, free});
    addTearDown(provider.dispose);
    // 書架上的是搜尋結果的網址，換過去寫的是改寫後的網址：換得過去。
    expect(provider.isOnShelf(result(provider, shelved)), isFalse);

    await shelve('$free/real', free);
    await provider.startSearch();
    expect(provider.isOnShelf(result(provider, free)), isTrue);
  });

  test('重讀書架讀不到時不標，不沿用上一輪', () async {
    final provider = await search();
    addTearDown(provider.dispose);
    expect(provider.isOnShelf(result(provider, shelved)), isTrue);

    books.shelf = () async => throw StateError('讀不到');
    await provider.startSearch();
    expect(provider.isOnShelf(result(provider, shelved)), isFalse);
  });

  test('被新一輪取代的搜尋晚讀完書架，不蓋掉新一輪的', () async {
    final provider = await search();
    addTearDown(provider.dispose);
    final stale =
        Completer<List<({String bookUrl, String origin, String name})>>();
    books.shelf = () => stale.future;
    final first = provider.startSearch();
    await pumpEventQueue();

    books.shelf = null;
    await provider.startSearch();
    expect(provider.isOnShelf(result(provider, shelved)), isTrue);

    stale.complete(const []);
    await first;
    expect(provider.isOnShelf(result(provider, shelved)), isTrue);
  });

  testWidgets('字級放大時已在書架上的列不溢出', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: Scaffold(
          body: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(2)),
            child: SizedBox(
              width: 316,
              child: BookDetailChangeSourceItem(
                searchBook: SearchBook(
                  bookUrl: '$shelved/book',
                  name: '夜雨聽書',
                  author: '沈知秋',
                  origin: shelved,
                  originName: '名字很長很長的一個書源',
                ),
                chapterCount: 123456,
                onShelf: true,
              ),
            ),
          ),
        ),
      ),
    );
    expect(find.text('已在書架上'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('換源進行中清單各列一起變灰、點不動，沒換成就恢復', (tester) async {
    final provider = (await tester.runAsync(search))!;
    ChangeSourceSheet.createProvider = (_) => provider;
    addTearDown(() => ChangeSourceSheet.createProvider = null);
    final switching = Completer<ChangeSourceOutcome>();
    var picked = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: Scaffold(
          body: ChangeSourceSheet(
            book: book,
            onSelectSource: (_, _) {
              picked++;
              return switching.future;
            },
          ),
        ),
      ),
    );
    await tester.pump();
    final rows = find.byWidgetPredicate(
      (w) => w is BookDetailChangeSourceItem && !w.isCurrent,
    );
    List<bool> dimmed() => [
      for (final row in rows.evaluate())
        row.findAncestorWidgetOfExactType<DisabledDim>()?.disabled ?? false,
    ];
    expect(dimmed(), [false, false]);

    final freeRow = find.byWidgetPredicate(
      (w) => w is BookDetailChangeSourceItem && w.searchBook.origin == free,
    );
    Tristate enabled() =>
        tester.getSemantics(freeRow).flagsCollection.isEnabled;
    expect(enabled(), Tristate.isTrue);
    await tester.tap(freeRow);
    await tester.pump();
    expect(find.text('正在切換來源…'), findsOneWidget);
    expect(dimmed(), [true, true]);
    expect(enabled(), Tristate.isFalse);
    await tester.tap(freeRow, warnIfMissed: false);
    expect(picked, 1);

    switching.complete((success: false, message: '換不過去'));
    await tester.pump();
    await tester.pump();
    expect(dimmed(), [false, false]);
    expect(enabled(), Tristate.isTrue);
  });

  for (final borrow in [false, true]) {
    testWidgets(borrow ? '借源面板不標已在書架上，照樣能點' : '換源清單標出已在書架上的書源，點了不換', (
      tester,
    ) async {
      final provider = (await tester.runAsync(search))!;
      ChangeSourceSheet.createProvider = (_) => provider;
      addTearDown(() => ChangeSourceSheet.createProvider = null);
      final selected = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: Scaffold(
            body: borrow
                ? ChangeSourceSheet(
                    book: book,
                    borrow: ChapterBorrow(
                      chapter: BookChapter(title: '第一章', bookUrl: book.bookUrl),
                      borrowFrom: (_, _, _, _) async {},
                    ),
                  )
                : ChangeSourceSheet(
                    book: book,
                    onSelectSource: (selection, _) async {
                      selected.add(selection.origin);
                      return (success: false, message: '');
                    },
                  ),
          ),
        ),
      );
      await tester.pump();

      Finder row(String origin) => find.byWidgetPredicate(
        (w) => w is BookDetailChangeSourceItem && w.searchBook.origin == origin,
      );
      Finder label(String origin) =>
          find.descendant(of: row(origin), matching: find.text('已在書架上'));
      expect(label(shelved), borrow ? findsNothing : findsOneWidget);
      expect(label(free), findsNothing);
      expect(find.text('已在書架上'), borrow ? findsNothing : findsOneWidget);
      expect(
        tester.widget<BookDetailChangeSourceItem>(row(shelved)).onShelf,
        !borrow,
      );
      if (borrow) return;

      await tester.tap(row(shelved));
      await tester.pump();
      expect(selected, isEmpty);
      await tester.tap(row(free));
      await tester.pump();
      expect(selected, [free]);
    });
  }
}

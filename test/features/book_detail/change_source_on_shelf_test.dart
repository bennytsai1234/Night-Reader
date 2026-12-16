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
import 'package:night_reader/shared/theme/custom_app_theme.dart';

import 'change_source_sites.dart';

/// 每個書源都搜到同一本，網址是 `書源/book`。
class _Sites extends BookSourceService with ChapterListSites {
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

  /// 書架上有這本，和 [shelved] 書源的同一本；搜完回傳清單的資料。
  Future<BookDetailChangeSourceProvider> search() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final sourceDao = BookSourceDao(db);
    for (final (i, url) in [shelved, free, book.origin].indexed) {
      await sourceDao.upsert(
        BookSource(bookSourceUrl: url, bookSourceName: url, customOrder: i),
      );
    }
    final books = BookDao(db);
    await books.upsert(book);
    await books.upsert(
      Book(
        bookUrl: '$shelved/book',
        origin: shelved,
        name: '夜雨聽書',
        author: '沈知秋',
        isInBookshelf: true,
      ),
    );
    final provider = BookDetailChangeSourceProvider(
      book,
      service: _Sites(),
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

    await BookDao(db).upsert(
      Book(
        bookUrl: '$free/book',
        origin: free,
        name: '夜雨聽書',
        author: '沈知秋',
        isInBookshelf: true,
      ),
    );
    await provider.refreshSearch();
    expect(provider.isOnShelf(result(provider, free)), isTrue);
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

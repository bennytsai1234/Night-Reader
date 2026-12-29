import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/features/search/search_model.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/chinese_dictionary.dart';

/// 搜尋結果逐個書源併入時只重算有變動的書名；結果要和一次全部分組相同。
void main() {
  setUpAll(loadChineseDictionary);
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    GetIt.instance.registerSingleton<BookSourceDao>(BookSourceDao(db));
    addTearDown(() async {
      await GetIt.instance.reset();
      await db.close();
    });
  });

  SearchBook book(String origin, String name, String? author) => SearchBook(
    bookUrl: '$origin/$name',
    name: name,
    author: author,
    origin: origin,
    originName: origin,
  );

  String describe(SearchBook card) =>
      '${card.name}/${card.author}/${card.origins.join(',')}';

  test('merging source by source gives the same cards as grouping at once', () {
    final batches = [
      [book('a', '系統', null), book('a', '修仙系統', '甲')],
      // 書名只有一位作者：缺作者的同名書併進去。
      [book('b', '系統', '甲'), book('b', '劍俠', null)],
      // 出現第二位作者：缺作者的書退出，自成一張。
      [book('c', '系統', '乙'), book('c', '修仙系统', '甲')],
      [book('d', '劍俠', null), book('d', '超級系統', '丙')],
    ];
    final model = SearchModel(callback: const _SilentCallback());
    for (final batch in batches) {
      model.mergeForTest(batch, '系統', false);
    }

    final atOnce = SearchModel.cardsOf(
      [for (final batch in batches) ...batch],
      '系統',
      false,
    );
    expect(
      model.searchBooksForTest.map(describe).toList(),
      atOnce.map(describe).toList(),
    );
    expect(
      atOnce.where((card) => card.name == '系統').map((card) => card.author),
      containsAll(['甲', '乙', null]),
    );
  });

  // 接著搜下一頁沿用分好組的結果：和整批重新分組的卡、來源與排序相同。
  test('the next page joins the cards already grouped', () async {
    final pages = {
      'a': [
        [book('a', '系統', null), book('a', '修仙系統', '甲')],
        [book('a', '系統外傳', '甲'), book('a', '系統', null)],
      ],
      'b': [
        [book('b', '系統', '甲'), book('b', '劍俠', null)],
        [
          // 同一個書源的另一本《系統》，網址不同。
          SearchBook(
            bookUrl: 'b/另一本系統',
            name: '系統',
            author: '乙',
            origin: 'b',
            originName: 'b',
          ),
          book('b', '修仙系统', '甲'),
        ],
      ],
    };
    final model = SearchModel(
      callback: const _SilentCallback(),
      persist: false,
      loader: (source, key, {cancelToken, page = 1}) async =>
          pages[source.bookSourceUrl]![page - 1],
    );
    final sources = [
      for (final url in pages.keys)
        BookSource(bookSourceUrl: url, bookSourceName: url),
    ];
    await model.searchSources(
      key: 'night',
      sources: sources,
      precisionSearch: false,
    );
    expect(model.holdsResults, isTrue);
    await model.searchSources(
      key: 'night',
      sources: sources,
      precisionSearch: false,
      initialResults: null,
      pages: {for (final url in pages.keys) url: 2},
    );

    final atOnce = SearchModel.cardsOf(
      [
        for (final page in [0, 1])
          for (final url in pages.keys) ...pages[url]![page],
      ],
      'night',
      false,
    );
    expect(
      model.searchBooksForTest.map(describe).toList(),
      atOnce.map(describe).toList(),
    );
    expect(atOnce, hasLength(6));
  });

  // 同一個書源回的兩本書：網址只差路徑的大小寫（/book/A、/book/a）是兩本
  // 不同的書，不當成重複；網址完全相同的才是同一本回了兩次。
  test('two books whose addresses differ only in case are both kept', () {
    SearchBook at(String path, String name, String author) => SearchBook(
      bookUrl: 'https://Site.example$path',
      name: name,
      author: author,
      origin: 'a',
      originName: 'a',
    );
    final model = SearchModel(callback: const _SilentCallback());
    model.mergeForTest(
      [
        at('/book/A', '作品甲', '甲'),
        at('/book/a', '作品乙', '乙'),
        at('/book/a', '作品乙', '乙'),
      ],
      '作品',
      false,
    );

    expect(model.searchBooksForTest.map((card) => card.name).toList()..sort(), [
      '作品乙',
      '作品甲',
    ]);
  });
}

class _SilentCallback implements SearchModelCallback {
  const _SilentCallback();

  @override
  void noSuchMethod(Invocation invocation) {}
}

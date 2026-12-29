import 'dart:async';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/constant/source_wait.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/search_book_dao.dart';
import 'package:night_reader/core/engine/web_book/book_list_entry.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/chapter_alignment.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/source/book_source_service.dart';
import 'package:night_reader/features/book_detail/source/book_detail_change_source_provider.dart';

import 'change_source_sites.dart';
import '../../support/chinese_dictionary.dart';

/// 繁體站與簡體站各只認得自己那種寫法，都只回這本書。
class _SingleScriptSites extends BookSourceService with ChapterListSites {
  final searchedKeys = <String>[];

  @override
  Future<List<SearchBook>> searchBooks(
    BookSource source,
    String key, {
    int page = 1,
    bool Function(String name, String author)? filter,
    bool Function(int size)? shouldBreak,
    CancelToken? cancelToken,
  }) async {
    searchedKeys.add(key);
    final origin = source.bookSourceUrl;
    final (name, author) = origin == _twSite
        ? ('長歌', '青燈說書人')
        : ('长歌', '青灯说书人');
    if (key != name || filter != null && !filter(name, author)) return [];
    return [
      SearchBook(
        bookUrl: '$origin/book',
        name: name,
        author: author,
        origin: origin,
        originName: origin,
      ),
    ];
  }
}

/// 繁簡兩站都搜得到這本書，[broken] 的目錄抓不到。
class _BrokenTocSites extends _SingleScriptSites {
  _BrokenTocSites(this.broken);

  final Set<String> broken;

  @override
  int chapterCountFor(String origin) => broken.contains(origin) ? 0 : 10;
}

/// 同一個書源搜到兩本同名、作者不同的書。
class _TwoAuthors extends BookSourceService with ChapterListSites {
  _TwoAuthors({this.shared = false});
  final bool shared;

  @override
  Future<List<SearchBook>> searchBooks(
    BookSource source,
    String key, {
    int page = 1,
    bool Function(String name, String author)? filter,
    bool Function(int size)? shouldBreak,
    CancelToken? cancelToken,
  }) async {
    final origin = source.bookSourceUrl;
    if (origin != _twSite || key != '長歌') return [];
    final results = [
      SearchBook(
        bookUrl: '$origin/book',
        name: '長歌',
        author: '青燈說書人',
        origin: origin,
        originName: origin,
      ),
      SearchBook(
        bookUrl: '$origin/other',
        name: '長歌',
        author: '別人',
        origin: origin,
        originName: origin,
      ),
    ];
    final matches = results.where(
      (result) => filter == null || filter(result.name, result.author ?? ''),
    );
    if (!shared) return matches.toList();
    // 沒有獨立連結的兩位作者共用書單網址。每次搜尋只交回第一筆相符的。
    if (matches.isEmpty) return [];
    return [
      BookListEntry.restored(
        matches.last..bookUrl = '$origin/list',
        missingLink: true,
      ),
    ];
  }
}

/// 簡體站用簡體書名馬上找到，用繁體書名卻一直沒回應。
class _HangsOnTraditionalName extends _SingleScriptSites {
  @override
  Future<List<SearchBook>> searchBooks(
    BookSource source,
    String key, {
    int page = 1,
    bool Function(String name, String author)? filter,
    bool Function(int size)? shouldBreak,
    CancelToken? cancelToken,
  }) {
    if (key == '長歌') return Completer<List<SearchBook>>().future;
    return super.searchBooks(
      source,
      key,
      filter: filter,
      shouldBreak: shouldBreak,
      cancelToken: cancelToken,
    );
  }
}

/// 每個書源的搜尋都停著，等測試放行（回沒有結果）。
class _GatedSites extends BookSourceService with ChapterListSites {
  final gates = <String, Completer<List<SearchBook>>>{};

  @override
  Future<List<SearchBook>> searchBooks(
    BookSource source,
    String key, {
    int page = 1,
    bool Function(String name, String author)? filter,
    bool Function(int size)? shouldBreak,
    CancelToken? cancelToken,
  }) => gates
      .putIfAbsent(source.bookSourceUrl, Completer<List<SearchBook>>.new)
      .future;
}

/// 搜尋快取讀不出來（資料庫出錯）。
class _BrokenSearchBookDao extends SearchBookDao {
  _BrokenSearchBookDao(super.db);

  @override
  Future<List<SearchBook>> getByNames(Iterable<String> names) =>
      Future.error(StateError('資料庫壞了'));
}

const _twSite = 'https://tw.example';
const _cnSite = 'https://cn.example';

void main() {
  late AppDatabase db;
  late BookSourceDao sourceDao;
  late SearchBookDao searchBookDao;

  setUpAll(loadChineseDictionary);

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    sourceDao = BookSourceDao(db);
    searchBookDao = SearchBookDao(db);
    for (final url in [_twSite, _cnSite]) {
      await sourceDao.upsert(
        BookSource.fromJson({'bookSourceName': url, 'bookSourceUrl': url}),
      );
    }
  });

  tearDown(() => db.close());

  /// [book] 的換源面板；[cache] 是搜尋結果的存檔，[timeout] 是一個書源最多
  /// 等多久。
  BookDetailChangeSourceProvider changeSourceOf(
    Book book,
    BookSourceService service, {
    SearchBookDao? cache,
    Duration? timeout,
  }) {
    final provider = BookDetailChangeSourceProvider(
      book,
      service: service,
      sourceDao: sourceDao,
      searchBookDao: cache ?? searchBookDao,
      bookDao: BookDao(db),
      sourceSearchTimeout:
          timeout ?? const Duration(seconds: sourceWaitSeconds),
      autoStart: false,
    );
    addTearDown(provider.dispose);
    return provider;
  }

  Future<BookDetailChangeSourceProvider> searchFor(
    Book book,
    BookSourceService service,
  ) async {
    final provider = changeSourceOf(book, service);
    await provider.startSearch();
    return provider;
  }

  test('a book opened from a traditional site finds the simplified-site '
      'source', () async {
    final service = _SingleScriptSites();
    final provider = await searchFor(
      Book(
        bookUrl: '$_twSite/book',
        origin: _twSite,
        name: '長歌',
        author: '青燈說書人',
      ),
      service,
    );

    expect(provider.allResults.map((r) => r.origin), [_cnSite]);
    expect(service.searchedKeys, containsAll(['長歌', '长歌']));
  });

  test('找到書、目錄卻抓不到的書源算失敗，不說成沒有這本書', () async {
    final book = Book(
      bookUrl: 'https://mine.example/book',
      origin: 'https://mine.example',
      name: '長歌',
      author: '青燈說書人',
    );

    final all = await searchFor(book, _BrokenTocSites({_twSite, _cnSite}));
    expect(all.allResults, isEmpty);
    expect(all.status, '搜尋完成，但所有書源都失敗');

    final one = await searchFor(book, _BrokenTocSites({_twSite}));
    expect(one.allResults.map((r) => r.origin), [_cnSite]);
    expect(one.status, '搜尋完成 (1 個書源失敗)');
  });

  test('校驗作者預設關，打開才只列作者相同的', () async {
    final provider = await searchFor(
      Book(
        bookUrl: 'https://mine.example/book',
        origin: 'https://mine.example',
        name: '長歌',
        author: '青燈說書人',
      ),
      _TwoAuthors(),
    );

    expect(provider.checkAuthor, isFalse);
    expect(
      provider.allResults.map((r) => r.author),
      containsAll(['青燈說書人', '別人']),
    );

    provider.checkAuthor = true;
    await provider.startSearch();
    expect(provider.allResults.map((r) => r.author), ['青燈說書人']);
  });

  test('同一書單共用網址，打開校驗作者後用新選的那本抓目錄', () async {
    final provider = await searchFor(
      Book(
        bookUrl: 'https://mine.example/book',
        origin: 'https://mine.example',
        name: '長歌',
        author: '青燈說書人',
      ),
      _TwoAuthors(shared: true),
    );
    final first = provider.allResults.single;
    expect(provider.tocOf(first)?.book.author, '別人');
    provider.checkAuthor = true;
    await provider.startSearch();
    final selected = provider.allResults.single;
    expect(selected.bookUrl, first.bookUrl);
    expect(selected.author, '青燈說書人');
    expect(provider.tocOf(selected)?.book.author, selected.author);
  });

  test('a book opened from a simplified site finds the traditional-site '
      'source', () async {
    final provider = await searchFor(
      Book(
        bookUrl: '$_cnSite/book',
        origin: _cnSite,
        name: '长歌',
        author: '青灯说书人',
      ),
      _SingleScriptSites(),
    );

    expect(provider.allResults.map((r) => r.origin), [_twSite]);
  });

  test(
    'a search that cannot read the cache stops searching and says why',
    () async {
      final provider = changeSourceOf(
        Book(
          bookUrl: '$_twSite/book',
          origin: _twSite,
          name: '長歌',
          author: '青燈說書人',
        ),
        _SingleScriptSites(),
        cache: _BrokenSearchBookDao(db),
      );
      // 面板右上角的「重新搜尋」。
      await provider.refreshSearch();
      expect(provider.isSearching, isFalse);
      expect(provider.status, startsWith('搜尋失敗'));
    },
  );

  test('the panel counts sources the way the search page does', () async {
    final service = _GatedSites();
    final provider = changeSourceOf(
      Book(
        bookUrl: 'https://mine.example/book',
        origin: 'https://mine.example',
        name: '長歌',
        author: '青燈說書人',
      ),
      service,
    );

    Future<void> until(bool Function() condition) async {
      for (var i = 0; i < 200 && !condition(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(condition(), isTrue);
    }

    final searching = provider.startSearch();
    await until(() => provider.isSearching && service.gates.length == 2);
    expect(provider.status, '正在搜尋 0/2');

    service.gates[_twSite]!.complete(const []);
    await until(() => provider.status == '正在搜尋 1/2');

    service.gates[_cnSite]!.complete(const []);
    await searching;
    expect(provider.isSearching, isFalse);
  });

  test('one name timing out keeps what the other name found', () async {
    final provider = changeSourceOf(
      Book(
        bookUrl: '$_twSite/book',
        origin: _twSite,
        name: '長歌',
        author: '青燈說書人',
      ),
      _HangsOnTraditionalName(),
      timeout: const Duration(milliseconds: 30),
    );

    await provider.startSearch();

    expect(provider.allResults.map((r) => r.origin), [_cnSite]);
  });

  test('switching to the other script keeps the chapter being read', () {
    final toc = [
      for (final (i, title) in ['序章 少年', '第一章 惊蛰', '第二章 开门'].indexed)
        BookChapter(url: '$_cnSite/c/$i', title: title, index: i),
    ];

    expect(
      alignChapterIndex(
        oldIndex: 2,
        oldTitle: '第一章 驚蟄',
        oldTotalCount: 4,
        newChapters: toc,
      ),
      1,
    );
  });

  test('stored search results in the other script show up first', () async {
    await searchBookDao.insertList([
      SearchBook(
        bookUrl: '$_cnSite/book',
        name: '长歌',
        author: '青灯说书人',
        origin: _cnSite,
        originName: _cnSite,
      ),
      SearchBook(
        bookUrl: '$_cnSite/other',
        name: '长歌',
        author: '别人',
        origin: _cnSite,
        originName: _cnSite,
      ),
    ]);
    final provider = changeSourceOf(
      Book(
        bookUrl: '$_twSite/book',
        origin: _twSite,
        name: '長歌',
        author: '青燈說書人',
      ),
      _SingleScriptSites(),
    );

    final search = provider.startSearch();
    await pumpEventQueue();
    expect(provider.allResults.map((r) => r.bookUrl), ['$_cnSite/book']);
    await search;
  });
}

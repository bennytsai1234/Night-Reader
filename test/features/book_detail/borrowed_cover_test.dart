import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/ai_find_dao.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/search_book_dao.dart';
import 'package:night_reader/core/database/dao/search_keyword_dao.dart';
import 'package:night_reader/core/engine/web_book/book_list_entry.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source/book_source_service.dart';
import 'package:night_reader/core/source_switch/source_switch_service.dart';
import 'package:night_reader/core/storage/book_cover_storage_service.dart';
import 'package:night_reader/core/storage/source_cover_loader.dart';
import 'package:night_reader/core/utils/app_event_bus.dart';
import 'package:night_reader/features/book_detail/book_detail_provider.dart';
import 'package:night_reader/features/search/search_provider.dart';
import 'package:night_reader/shared/widgets/book/default_book_cover.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/book_detail_fakes.dart';
import '../../support/chinese_dictionary.dart';
import '../../support/cover_site.dart';
import '../../support/picture_bytes.dart';
import '../../support/settle_io.dart';

const _a = 'https://a.example';
const _b = 'https://b.example';
const _c = 'https://c.example';
const _bookUrl = '$_a/book';
const CoverRef _own = (url: '$_a/own.jpg', origin: _a);
const CoverRef _borrowed = (url: '$_b/borrowed.jpg', origin: _b);
const CoverRef _other = (url: '$_c/other.png', origin: _c);

/// 甲書源：詳情頁有沒有自己的封面照 [cover]。
class _Source extends BookSourceService {
  String? cover;

  @override
  Future<String> getContent(
    BookSource source,
    Book book,
    BookChapter chapter, {
    String? nextChapterUrl,
    int? pageConcurrency,
    CancelToken? cancelToken,
  }) async => '假書籍的測試正文。' * 30;

  @override
  Future<Book> getBookInfo(
    BookSource source,
    Book book, {
    CancelToken? cancelToken,
  }) async => book.copyWith(coverUrl: cover);

  @override
  Future<List<BookChapter>> getChapterList(
    BookSource source,
    Book book, {
    int? chapterLimit,
    int? pageConcurrency,
    CancelToken? cancelToken,
    bool requireComplete = false,
  }) async => numberedChapters(book.bookUrl, 3);
}

/// 搜尋卡上畫的是別的書源給的封面：點進詳情是同一張，每一次抓圖都照給圖的
/// 書源，存好後就是這本書自己的封面檔。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late Directory dir;
  late CoverSite site;
  late _Source source;
  final opened = <BookDetailProvider>[];

  /// 離開詳情頁。
  void close(BookDetailProvider provider) {
    opened.remove(provider);
    provider.dispose();
  }

  final pasted = (url: _own.url, origin: '');
  late Map<CoverRef, Uint8List> bytesOf;
  setUpAll(() async {
    bytesOf = {
      _own: await solidPng(2, 2),
      _borrowed: await solidPng(3, 3),
      _other: await solidPng(4, 4),
    };
  });

  setUp(() async {
    await GetIt.instance.reset();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    GetIt.instance.registerSingleton<BookSourceDao>(db.bookSourceDao);
    for (final origin in [_a, _b, _c]) {
      await db.bookSourceDao.upsert(CoverSite.source(origin));
    }
    SourceCoverLoader.clearSourcesForTest();
    dir = Directory.systemTemp.createTempSync('night_reader_borrowed_cover_');
    CachedNetworkImageProvider.defaultCacheManager = site = CoverSite(dir)
      ..images.addAll(bytesOf)
      ..images[pasted] = bytesOf[_own]!;
    source = _Source()..cover = _own.url;
    // 要看得到書架上的書自己的封面。
    UnifiedCovers.enabled.value = false;
  });

  tearDown(() async {
    UnifiedCovers.enabled.value = UnifiedCovers.defaultEnabled;
    opened.toList().forEach(close);
    await pumpEventQueue();
    await db.close();
    dir.deleteSync(recursive: true);
    await GetIt.instance.reset();
  });

  /// 甲沒有封面、乙有的合併卡。
  SearchBook card({CoverRef? own}) => SearchBook.aggregate([
    SearchBook(
      bookUrl: _bookUrl,
      name: '書名',
      author: '作者',
      origin: _a,
      latestChapterTitle: '第9章',
      coverUrl: own?.url,
    ),
    SearchBook(
      bookUrl: '$_b/book',
      name: '書名',
      author: '作者',
      origin: _b,
      coverUrl: _borrowed.url,
    ),
  ]);

  Future<BookDetailProvider> open({
    Object? openedCard,
    CoverRef? cover,
    BookCoverStorageService? storage,
    bool preview = false,
  }) async {
    final provider = BookDetailProvider(
      AggregatedSearchBook(
        book: openedCard ?? card(own: cover?.origin == _a ? cover : null),
        sources: const [],
      ),
      entrance: Future<void>.value(),
      cover: cover,
      coverStorage: storage,
      bookDao: db.bookDao,
      chapterDao: db.chapterDao,
      sourceDao: db.bookSourceDao,
      chapterContentDao: db.readerChapterContentDao,
      service: source,
      sourceSwitchService: SourceSwitchService(
        service: source,
        sourceDao: db.bookSourceDao,
        assetRetirer: BookCoverStorageService().handoffSourceSwitchAssets,
      ),
      downloadService: IdleDownloads(),
    );
    opened.add(provider);
    await waitUntil(
      () => preview ? !provider.isLoading : provider.hasReadyWorld,
    );
    return provider;
  }

  Future<Book> stored() async => (await db.bookDao.getByUrl(_bookUrl))!;

  /// 存好的封面檔；[not] 是已經不要的那一個。
  Future<File> storedFile({File? not}) async {
    String? path;
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (path == null || path == not?.path) {
      if (DateTime.now().isAfter(deadline)) fail('封面沒有存好');
      await Future<void>.delayed(const Duration(milliseconds: 5));
      path = (await stored()).coverLocalPath;
    }
    return File(path);
  }

  Future<SearchProvider> runSearch(
    List<SearchBook> Function(String origin, int page) load,
  ) async {
    loadChineseDictionary();
    SharedPreferences.setMockInitialValues({});
    GetIt.instance
      ..registerSingleton<SharedPreferences>(
        await SharedPreferences.getInstance(),
      )
      ..registerSingleton<BookDao>(db.bookDao)
      ..registerSingleton<SearchBookDao>(db.searchBookDao)
      ..registerSingleton<SearchKeywordDao>(db.searchKeywordDao)
      ..registerSingleton<AiFindDao>(db.aiFindDao);
    final search = SearchProvider(
      entrance: Future<void>.value(),
      searchLoader: (s, key, {page = 1, cancelToken}) async =>
          load(s.bookSourceUrl, page),
    );
    addTearDown(() async {
      search.dispose();
      await pumpEventQueue();
    });
    await search.ready;
    await search.search('試讀');
    return search;
  }

  for (final manual in [false, true]) {
    test('共用書單網址時，後開的書不能讀寫前一本的資料與圖（手選圖 $manual）', () async {
      const second = (url: '$_a/second.png', origin: _a);
      site.images[second] = await solidPng(5, 5);
      BookListEntry row(String author, CoverRef cover) =>
          BookListEntry.restored(
            SearchBook(
              bookUrl: _bookUrl,
              name: '試讀',
              author: author,
              origin: _a,
              originName: _a,
              latestChapterTitle: '第3章',
              coverUrl: cover.url,
            ),
            missingLink: true,
          );
      final search = await runSearch(
        (origin, _) => origin == _a ? [row('甲', _own), row('乙', second)] : [],
      );
      final first = search.results.singleWhere((book) => book.author == '甲');
      final next = search.results.singleWhere((book) => book.author == '乙');
      search.rememberOpenedCard(first, shown: _own);
      final a = await open(openedCard: first, cover: _own);
      await storedFile();
      if (manual) {
        expect(
          (await a.updateCover(
            _other.url,
            origin: _other.origin,
            displayed: bytesOf[_other],
          )).success,
          isTrue,
        );
      }
      await pumpEventQueue();
      final previous = await stored();
      final original = a.cover;
      close(a);
      expect(search.covers.of(first), original);
      source.cover = second.url;
      search.rememberOpenedCard(next, shown: second);
      final b = await open(openedCard: next, cover: second, preview: true);
      await pumpEventQueue();
      expect(b.book.author, '乙');
      expect(b.cover, second);
      expect(b.allChapters, isEmpty);
      expect(b.sourceIssueMessage, contains('獨立連結'));
      expect((await b.setInBookshelf(true)).success, isFalse);
      expect((await b.updateCover('')).success, isFalse);
      expect(search.covers.of(next), second);
      expect(search.covers.of(first), original);
      final after = await stored();
      expect(after.toJson(), previous.toJson());
      expect(await File(after.coverLocalPath!).readAsBytes(), bytesOf[_own]);
      if (manual) {
        expect(
          await File(after.customCoverLocalPath!).readAsBytes(),
          bytesOf[_other],
        );
      }
      final again = await open(openedCard: first, cover: original);
      expect(again.book.author, '甲');
      expect(again.allChapters, hasLength(3));
    });
  }

  group('書源沒給獨立連結，架上的書再從搜尋點開', () {
    BookListEntry shared(String? author) => BookListEntry.restored(
      SearchBook(
        bookUrl: _bookUrl,
        name: '試讀',
        author: author,
        origin: _a,
        originName: _a,
        latestChapterTitle: '第9章',
        coverUrl: _own.url,
      ),
      missingLink: true,
    );
    final named = SearchBook(
      bookUrl: '$_b/book',
      name: '試讀',
      author: '甲',
      origin: _b,
      originName: _b,
    );

    Future<void> shelve(SearchBook card) async {
      final provider = await open(openedCard: card, cover: _own);
      expect((await provider.setInBookshelf(true)).success, isTrue);
      await storedFile();
      close(provider);
    }

    for (final namedFirst in [true, false]) {
      test('別的書源補的作者${namedFirst ? '這次沒回來' : '後來才回來'}，仍是架上那本', () async {
        var withNamed = namedFirst;
        final search = await runSearch(
          (origin, _) => switch (origin) {
            _a => [shared(null)],
            _b when withNamed => [named],
            _ => [],
          },
        );
        expect(search.results.single.author, namedFirst ? '甲' : isNull);
        await shelve(search.results.single);

        withNamed = !namedFirst;
        await search.search('試讀');
        expect(search.results.single.author, namedFirst ? isNull : '甲');
        final again = await open(openedCard: search.results.single);

        expect(again.isInBookshelf, isTrue);
        expect(again.allChapters, hasLength(3));
      });
    }

    test('讀者改過作者就認不出，但指得出架上那本', () async {
      final search = await runSearch(
        (origin, _) => origin == _a ? [shared('甲')] : [],
      );
      final card = search.results.single;
      await shelve(card);
      final edited = await open(openedCard: card);
      edited.beginInfoEdit();
      expect(
        (await edited.updateBookInfo('試讀', '甲（訂正）', '', '')).success,
        isTrue,
      );
      close(edited);

      final again = await open(openedCard: card, preview: true);

      expect(again.sharedShelfBook?.author, '甲（訂正）');
      expect(again.sourceIssueMessage, contains('《試讀》（甲（訂正））'));
      expect((await stored()).author, '甲（訂正）');
    });

    for (final hasCover in [true, false]) {
      test('按「打開」看完架上那本再返回，${hasCover ? '有圖' : '沒圖'}的另一本卡片不換圖', () async {
        const second = (url: '$_a/second.png', origin: _a);
        site.images[second] = await solidPng(5, 5);
        final another = BookListEntry.restored(
          SearchBook(
            bookUrl: _bookUrl,
            name: '試讀外傳',
            author: '乙',
            origin: _a,
            originName: _a,
            coverUrl: hasCover ? second.url : null,
          ),
          missingLink: true,
        );
        final search = await runSearch(
          (origin, _) => origin == _a ? [shared('甲'), another] : [],
        );
        SearchBook card(String name) =>
            search.results.singleWhere((book) => book.name == name);
        await shelve(card('試讀'));
        final kept = await open(openedCard: card('試讀'), cover: _own);
        expect(
          (await kept.updateCover(
            _other.url,
            origin: _other.origin,
            displayed: bytesOf[_other],
          )).success,
          isTrue,
        );
        close(kept);
        await search.search('試讀');

        final before = search.covers.of(card('試讀外傳'));
        expect(before, hasCover ? second : isNull);
        search.rememberOpenedCard(card('試讀外傳'), shown: before);
        final preview = await open(
          openedCard: card('試讀外傳'),
          cover: before,
          preview: true,
        );
        close(await open(openedCard: preview.sharedShelfBook));
        close(preview);
        await pumpEventQueue();

        expect(search.covers.of(card('試讀外傳')), before);
      });
    }

    test('代表書換成沒寫作者的這筆，同一張卡手選的圖仍沿用', () async {
      final search = await runSearch(
        (origin, page) => switch ((origin, page)) {
          (_b, 1) => [named],
          (_a, 1) => [
            SearchBook(
              bookUrl: '$_a/other',
              name: '試讀續篇',
              author: '乙',
              origin: _a,
              originName: _a,
            ),
          ],
          (_a, 2) => [shared(null)],
          _ => [],
        },
      );
      SearchBook current() => search.results.singleWhere((b) => b.name == '試讀');
      final first = current();
      search.rememberOpenedCard(first, shown: null);
      final opened = await open(openedCard: first);
      expect(
        (await opened.updateCover(
          _other.url,
          origin: _other.origin,
          displayed: bytesOf[_other],
        )).success,
        isTrue,
      );
      await pumpEventQueue();
      final chosen = opened.cover!;
      close(opened);

      await search.loadMorePages();
      final next = current();
      expect(next.origin, _a);
      search.rememberOpenedCard(next, shown: chosen);
      final book = (await open(openedCard: next, cover: chosen)).book;

      expect(book.author, '未知');
      expect(
        await File(book.customCoverLocalPath!).readAsBytes(),
        bytesOf[_other],
      );
    });
  });

  test('接著搜換了代表書源，手選圖存成自己的副本，上架、重開與恢復預設都可用', () async {
    SearchBook row(String origin, int chapter, CoverRef cover) => SearchBook(
      bookUrl: '$origin/book',
      name: '試讀',
      author: '甲',
      origin: origin,
      originName: origin,
      latestChapterTitle: '第$chapter章',
      coverUrl: cover.url,
    );
    final search = await runSearch(
      (origin, page) => switch ((origin, page)) {
        (_a, 1) => [row(_a, 3, _own)],
        (_b, 1) => [
          SearchBook(
            bookUrl: '$_b/other',
            name: '試讀續篇',
            author: '乙',
            origin: _b,
            originName: _b,
          ),
        ],
        (_b, 2) => [row(_b, 9, _borrowed)],
        _ => [],
      },
    );
    SearchBook current() => search.results.singleWhere((b) => b.name == '試讀');
    final first = current();
    expect(first.origin, _a);
    search.rememberOpenedCard(first, shown: _own);
    final a = await open(openedCard: first, cover: _own);
    await storedFile();
    expect(
      (await a.updateCover(
        _other.url,
        origin: _other.origin,
        displayed: bytesOf[_other],
      )).success,
      isTrue,
    );
    await pumpEventQueue();
    final chosen = a.cover!;
    final firstFile = File(a.book.customCoverLocalPath!);
    close(a);

    await search.loadMorePages();
    final next = current();
    expect(next.origin, _b);
    expect(search.covers.of(next), chosen);
    search.rememberOpenedCard(next, shown: chosen);
    source.cover = _borrowed.url;
    final b = await open(openedCard: next, cover: chosen);
    expect(b.book.customCoverLocalPath, isNotNull);
    final ownFile = File(b.book.customCoverLocalPath!);
    expect(ownFile.path, isNot(firstFile.path));
    expect(b.cover, (url: 'local://${ownFile.path}', origin: _b));
    expect(await ownFile.readAsBytes(), bytesOf[_other]);
    expect((await b.setInBookshelf(true)).success, isTrue);
    close(b);
    final saved = (await db.bookDao.getByUrl(next.bookUrl))!;
    expect(saved.customCoverLocalPath, ownFile.path);
    expect(saved.customCoverUrl, Uri.file(ownFile.path).toString());
    expect(saved.isInBookshelf, isTrue);
    final reopened = await open(openedCard: next);
    expect(reopened.cover, (url: 'local://${ownFile.path}', origin: _b));
    expect((await reopened.updateCover('')).success, isTrue);
    // 書源的封面在背景存檔，存好改畫存下的那一份；等存好才核對。
    await waitUntil(() => reopened.book.coverLocalPath != null, '書源的封面存好');
    final restored = reopened.book.coverLocalPath!;
    expect(reopened.book.customCoverLocalPath, isNull);
    expect(reopened.cover, (url: 'local://$restored', origin: _b));
    expect(await File(restored).readAsBytes(), bytesOf[_borrowed]);
    expect(search.covers.of(next), isIn([_own, _borrowed]));
    expect(await ownFile.exists(), isFalse);
    expect(await firstFile.readAsBytes(), bytesOf[_other]);
  });

  test('沒有從同張搜尋卡點開，即使拿到別本書合法的手選圖路徑也不能沿用', () async {
    final a = await open(cover: _own);
    await storedFile();
    expect(
      (await a.updateCover(
        _other.url,
        origin: _other.origin,
        displayed: bytesOf[_other],
      )).success,
      isTrue,
    );
    final chosen = a.cover!;
    final other = SearchBook(
      bookUrl: '$_b/book',
      name: '書名',
      author: '作者',
      origin: _b,
      coverUrl: _borrowed.url,
    );
    source.cover = _borrowed.url;
    final b = await open(openedCard: other, cover: chosen);
    expect(b.book.customCoverLocalPath, isNull);
    expect(b.cover, isNot(chosen));
    await waitUntil(() => b.book.coverLocalPath != null);
  });

  test('詳情畫同一張，照給圖的書源抓；加入書架、重開後還是它', () async {
    final provider = await open(cover: _borrowed);
    expect(provider.cover, _borrowed);
    final file = await storedFile();
    expect(await file.readAsBytes(), bytesOf[_borrowed]);
    expect(site.asked.toSet(), {_borrowed});
    expect((await stored()).coverUrl, _own.url, reason: '書上的網址只記自己書源的');
    expect((await provider.setInBookshelf(true)).success, isTrue);
    close(provider);

    final again = await open();
    await pumpEventQueue();
    expect(again.isInBookshelf, isTrue);
    expect(again.cover?.url, 'local://${file.path}');
    expect((await stored()).coverLocalPath, file.path);
    expect(site.asked.toSet(), {_borrowed}, reason: '不拿自己書源的蓋掉');
  });

  for (final url in ['$_a/search.jpg', "@js:'$_a/computed.jpg'"]) {
    test('同一書源給的搜尋圖和詳情圖不同，加入書架重開仍是搜尋圖（$url）', () async {
      final search = (url: url, origin: _a);
      final png = await solidPng(5, 5);
      site.images[search] = png;
      final provider = await open(cover: search);
      expect(provider.cover, search);
      final file = await storedFile();
      expect((await stored()).coverUrl, _own.url);
      expect((await provider.setInBookshelf(true)).success, isTrue);
      close(provider);
      final again = await open();
      expect(again.cover?.url, 'local://${file.path}');
      expect(await file.readAsBytes(), png);
      expect(site.asked.toSet(), {search});
    });
  }

  test('存好的檔沒了，回到這本書自己的封面', () async {
    await open(cover: _borrowed);
    final file = await storedFile();
    await db.bookDao.saveJoinedShelf(
      await stored()
        ..isInBookshelf = true,
    );
    await file.delete();

    final again = await open();
    await waitUntil(() => site.asked.contains(_own));
    await waitUntil(
      () => again.cover?.url != 'local://${file.path}',
      '換回自己的封面',
    );
    expect(await (await storedFile(not: file)).readAsBytes(), bytesOf[_own]);
  });

  test('給圖的書源載不到時改用這本書自己的，不把乙的網址記成甲的', () async {
    site.images.remove(_borrowed);
    final provider = await open(cover: _borrowed);
    provider.coverFailed(_borrowed);
    expect(provider.cover, _own);

    expect(await (await storedFile()).readAsBytes(), bytesOf[_own]);
    expect(
      site.asked,
      everyElement(anyOf(_own, _borrowed)),
      reason: '沒有照甲抓乙的網址',
    );
    expect((await stored()).coverUrl, _own.url);
  });

  test('已經在書架上、選過封面的，照原本的畫', () async {
    await db.bookDao.upsert(
      Book(bookUrl: _bookUrl, origin: _a, name: '書名', author: '作者')
        ..coverUrl = _own.url
        ..isInBookshelf = true,
    );
    expect((await open(cover: _borrowed)).cover?.origin, _a);
    expect(site.asked, isNot(contains(_borrowed)));
  });

  test('換封面選別的書源的：照它抓好存進手機，恢復預設回到原本那張', () async {
    final events = <BookCoverEvent>[];
    final sub = AppEventBus()
        .onName(AppEventBus.bookCover)
        .listen((event) => events.add(event.data as BookCoverEvent));
    addTearDown(sub.cancel);
    final openedCard = card();
    final provider = await open(cover: _borrowed, openedCard: openedCard);
    final before = await storedFile();

    final result = await provider.updateCover(
      _other.url,
      origin: _other.origin,
    );
    expect(result.success, isTrue);
    expect(site.asked.toSet(), {_borrowed, _other});
    final chosen = (await stored()).customCoverLocalPath!;
    expect(await File(chosen).readAsBytes(), bytesOf[_other]);
    expect((await stored()).customCoverUrl, Uri.file(chosen).toString());
    expect(provider.cover?.url, 'local://$chosen');
    await pumpEventQueue();
    expect(events.last.chosen, isTrue);
    expect(events.last.searchCard, same(openedCard));
    expect(events.last.cover, 'local://$chosen');

    // 重開不會把同一個檔再存一份。
    close(provider);
    final again = await open();
    await pumpEventQueue();
    expect((await stored()).customCoverLocalPath, chosen);

    expect((await again.updateCover('')).success, isTrue);
    expect(again.cover?.url, 'local://${before.path}');
    await pumpEventQueue();
    expect(events.last.chosen, isFalse);
  });

  final loginPage = Uint8List.fromList(
    utf8.encode('<html>sign in to see this cover</html>'),
  );

  test('換封面已有顯示過的原圖，離線也能存下並保留原本的網址', () async {
    final provider = await open(cover: _borrowed);
    await storedFile();
    site.images.clear();
    final result = await provider.updateCover(
      _own.url,
      origin: _own.origin,
      displayed: bytesOf[_own],
    );

    expect(result.success, isTrue);
    final chosen = await stored();
    expect(chosen.customCoverUrl, _own.url);
    expect(
      await File(chosen.customCoverLocalPath!).readAsBytes(),
      bytesOf[_own],
    );
    expect(site.asked, isNot(contains(_own)));
  });

  test('換封面拿到登入頁，保留原本的自訂圖和書庫紀錄', () async {
    final provider = await open(cover: _borrowed);
    await storedFile();
    expect(
      (await provider.updateCover(_own.url, origin: _own.origin)).success,
      isTrue,
    );
    final previous = (await stored()).customCoverLocalPath!;
    site.images[_other] = loginPage;
    final result = await provider.updateCover(
      _other.url,
      origin: _other.origin,
    );

    expect(result.success, isFalse);
    expect(result.message, contains('封面'));
    expect((await stored()).customCoverLocalPath, previous);
    expect(provider.cover?.url, 'local://$previous');
    expect(await File(previous).readAsBytes(), bytesOf[_own]);
  });

  for (final edit in [false, true]) {
    test('手填另一個網站的網址不帶書源標頭，編輯資訊 $edit', () async {
      final provider = await open(cover: _borrowed);
      await storedFile();
      final manual = (url: _other.url, origin: '');
      site.images[manual] = bytesOf[_other]!;
      site.asked.clear();
      if (edit) provider.beginInfoEdit();
      final result = edit
          ? await provider.updateBookInfo('書名', '作者', '', manual.url)
          : await provider.updateCover(manual.url);
      expect(result.success, isTrue);
      expect(site.asked, [manual]);
      final chosen = await stored();
      expect(chosen.customCoverUrl, manual.url);
      expect(
        await File(chosen.customCoverLocalPath!).readAsBytes(),
        bytesOf[_other],
      );
    });
  }

  for (final chosen in [_own, _borrowed]) {
    test('換源後仍顯示讀者選的圖，不拿新書源重抓舊網址（${chosen.origin}）', () async {
      final detail = await open(cover: _borrowed);
      await storedFile();
      expect((await detail.setInBookshelf(true)).success, isTrue);
      final bytes = bytesOf[chosen]!;
      final result = await detail.updateCover(
        chosen.url,
        origin: chosen.origin,
        displayed: bytes,
      );
      expect(result.success, isTrue);
      site.asked.clear();
      final candidate = SearchBook(
        bookUrl: '$_c/book',
        name: '書名',
        author: '作者',
        origin: _c,
        originName: '丙',
      );
      final switched = await detail.changeSource(
        candidate,
        toc: SourceToc(
          candidate.toBook(),
          numberedChapters(candidate.bookUrl, 3),
        ),
      );
      expect(switched.success, isTrue, reason: switched.message);
      await waitUntil(() => detail.book.origin == _c);
      final changed = (await db.bookDao.getByUrl(candidate.bookUrl))!;
      await BookCoverStorageService().ensureDisplayCoverStored(changed);
      expect(site.asked.where((image) => image.url == chosen.url), isEmpty);
      expect(await File(changed.customCoverLocalPath!).readAsBytes(), bytes);
    });
  }

  test('同網址又傳回壞圖，貼網址也不會蓋掉手機上已存好的圖', () async {
    final provider = await open(cover: _borrowed);
    await storedFile();
    expect((await provider.updateCover(_own.url)).success, isTrue);
    final before = (await stored()).customCoverLocalPath!;
    // 保留圖片開頭和完整尺寸資訊，沒有後面的圖像內容。
    site.images[pasted] = Uint8List.sublistView(bytesOf[_own]!, 0, 33);

    final result = await provider.updateCover(_own.url);
    expect(result.success, isFalse);
    expect(result.message, contains('封面'));
    expect((await stored()).customCoverLocalPath, before);
    expect(await File(before).readAsBytes(), bytesOf[_own]);
  });

  test('同網址換新圖，書庫拒絕寫入時舊檔仍是原圖', () async {
    final provider = await open(cover: _borrowed);
    await storedFile();
    expect(
      (await provider.updateCover(_other.url, origin: _other.origin)).success,
      isTrue,
    );
    final original = (await stored()).customCoverLocalPath!;
    site.images[_other] = await solidPng(20, 16);
    await db.customStatement('''
      CREATE TRIGGER reject_cover BEFORE UPDATE OF customCoverUrl ON books
      BEGIN SELECT RAISE(ABORT, 'no space'); END
    ''');

    final result = await provider.updateCover(
      _other.url,
      origin: _other.origin,
    );
    expect(result.success, isFalse);
    expect(result.message, contains('失敗'));
    expect(provider.cover?.url, 'local://$original');
    expect((await stored()).customCoverLocalPath, original);
    expect(await File(original).readAsBytes(), bytesOf[_other]);
  });

  test('相簿圖片存不進手機，保留原封面和相簿圖片', () async {
    final provider = await open(cover: _borrowed);
    final previous = await storedFile();
    final photo = await File('${dir.path}/photo.png')
        .writeAsBytes(bytesOf[_own]!);
    final files = IOOverrides.current ?? _Files();
    final result = await IOOverrides.runZoned(
      () => provider.updateCover(photo.uri.toString()),
      createFile: (path) {
        if (path.startsWith(previous.parent.path)) {
          throw const FileSystemException('no space');
        }
        return files.createFile(path);
      },
    );

    expect(result.success, isFalse);
    expect(result.message, contains('存'));
    expect((await stored()).customCoverUrl ?? '', isEmpty);
    expect(provider.cover, _borrowed);
    expect(await previous.readAsBytes(), bytesOf[_borrowed]);
    expect(await photo.readAsBytes(), bytesOf[_own]);
  });

  test('編輯資訊填了無法顯示的封面，也不會換掉原本的自訂圖', () async {
    final provider = await open(cover: _borrowed);
    await storedFile();
    expect((await provider.updateCover(_own.url)).success, isTrue);
    final previous = (await stored()).customCoverLocalPath!;
    const invalid = (url: '$_a/broken.jpg', origin: '');
    site.images[invalid] = loginPage;
    provider.beginInfoEdit();
    final result = await provider.updateBookInfo('書名', '作者', '', invalid.url);

    expect(result.success, isFalse);
    expect(result.message, contains('封面'));
    final book = await stored();
    expect(book.customCoverUrl, _own.url);
    expect(book.customCoverLocalPath, previous);
    expect(await File(previous).readAsBytes(), bytesOf[_own]);
  });

  test('自動補圖也要能顯示才存，同一來源同一網址的舊檔仍能讀', () async {
    final provider = await open(cover: _borrowed);
    final previous = await storedFile();
    site.images[_borrowed] = loginPage;

    final storage = BookCoverStorageService();
    final requests = site.asked.length;
    final reused = await storage.storePickedCover(
      provider.book,
      _borrowed,
      displayed: bytesOf[_borrowed],
    );
    expect(reused, previous.path);
    expect(site.asked, hasLength(requests));
    final path = await storage.storePickedCover(provider.book, _borrowed);
    expect(path, isNull);
    expect((await stored()).coverLocalPath, previous.path);
    expect(await previous.readAsBytes(), bytesOf[_borrowed]);
  });

  test('自動補圖期間書被移出後原址重加，不把舊圖指給新書', () async {
    final storage = _HeldCover();
    final provider = await open(cover: _borrowed, storage: storage);
    await storage.ready.future;
    final book = await stored();
    await db.bookDao.deleteByUrl(_bookUrl);
    await db.bookDao.upsert(book.copyWith(name: '新書'));
    storage.resume.complete();
    await pumpEventQueue();

    expect((await stored()).coverLocalPath, isNull);
    expect(provider.book.coverLocalPath, isNull);
  });

  test('選的封面讀不到時說失敗，原本的封面不動', () async {
    site.images.remove(_other);
    final provider = await open(cover: _borrowed);
    await storedFile();

    final result = await provider.updateCover(
      _other.url,
      origin: _other.origin,
    );
    expect(result.success, isFalse);
    expect(provider.cover, _borrowed);
    expect((await stored()).customCoverUrl ?? '', isEmpty);
  });
}

final class _Files extends IOOverrides {}

/// 圖片已經下載，等候書庫寫入。
class _HeldCover extends Fake implements BookCoverStorageService {
  final ready = Completer<void>();
  final resume = Completer<void>();

  @override
  Future<String?> storePickedCover(
    Book book,
    CoverRef cover, {
    Uint8List? displayed,
  }) async {
    final path = await BookCoverStorageService().storePickedCover(book, cover);
    expect(path, isNotNull);
    ready.complete();
    await resume.future;
    return path;
  }
}

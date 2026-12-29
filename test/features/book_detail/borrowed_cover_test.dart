import 'dart:io';
import 'dart:typed_data';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source/book_source_service.dart';
import 'package:night_reader/core/storage/source_cover_loader.dart';
import 'package:night_reader/core/utils/app_event_bus.dart';
import 'package:night_reader/features/book_detail/book_detail_provider.dart';
import 'package:night_reader/shared/widgets/book/default_book_cover.dart';

import '../../support/book_detail_fakes.dart';
import '../../support/cover_site.dart';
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
  }) async => numberedChapters(_bookUrl, 3);
}

/// 搜尋卡上畫的是別的書源給的封面：點進詳情是同一張，每一次抓圖都照給圖的
/// 書源，存好後就是這本書自己的封面檔。
void main() {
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

  final bytesOf = {
    _own: Uint8List.fromList([1]),
    _borrowed: Uint8List.fromList([2, 2]),
    _other: Uint8List.fromList([3, 3, 3]),
  };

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
      ..images.addAll(bytesOf);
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
  SearchBook card() => SearchBook.aggregate([
    SearchBook(
      bookUrl: _bookUrl,
      name: '書名',
      author: '作者',
      origin: _a,
      latestChapterTitle: '第9章',
    ),
    SearchBook(
      bookUrl: '$_b/book',
      name: '書名',
      author: '作者',
      origin: _b,
      coverUrl: _borrowed.url,
    ),
  ]);

  Future<BookDetailProvider> open({CoverRef? cover}) async {
    final provider = BookDetailProvider(
      AggregatedSearchBook(book: card(), sources: const []),
      entrance: Future<void>.value(),
      cover: cover,
      bookDao: db.bookDao,
      chapterDao: db.chapterDao,
      sourceDao: db.bookSourceDao,
      chapterContentDao: db.readerChapterContentDao,
      service: source,
      downloadService: IdleDownloads(),
    );
    opened.add(provider);
    await waitUntil(() => provider.hasReadyWorld);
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
    final provider = await open(cover: _borrowed);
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

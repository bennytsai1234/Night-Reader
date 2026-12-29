import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/utils/app_event_bus.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/reading/bookmark.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/storage/book_cover_storage_service.dart';
import 'package:night_reader/core/storage/book_storage_service.dart';
import 'package:night_reader/features/book_detail/book_detail_provider.dart';

import '../../support/book_detail_fakes.dart';

/// 從詳情開的閱讀器換了源，回到詳情時（[BookDetailProvider.reloadAfterReading]）
/// 詳情改顯示換源後的書。閱讀器的部分照它寫進資料庫的結果模擬。
void main() {
  late AppDatabase db;

  setUp(() => db = AppDatabase.forTesting(NativeDatabase.memory()));
  tearDown(() => db.close());

  const oldUrl = 'https://old.example/book/1';
  const newUrl = 'https://new.example/book/9';

  Book bookAt(
    String url,
    String origin, {
    required bool inShelf,
    String? intro,
  }) => Book(
    bookUrl: url,
    origin: origin,
    originName: origin,
    name: '測試書',
    author: '作者',
    intro: intro,
  )..isInBookshelf = inShelf;

  Future<BookDetailProvider> openDetail({
    String? intro,
    Book? book,
    BookCoverStorageService? coverStorage,
    BookStorageService? storage,
  }) async {
    final source =
        book ??
        bookAt(oldUrl, 'https://old.example', inShelf: false, intro: intro);
    await db.chapterDao.insertChapters(numberedChapters(source.bookUrl, 3));
    final provider = BookDetailProvider(
      AggregatedSearchBook(book: source, sources: []),
      entrance: Future<void>.value(),
      bookDao: db.bookDao,
      chapterDao: db.chapterDao,
      sourceDao: db.bookSourceDao,
      chapterContentDao: db.readerChapterContentDao,
      downloadService: IdleDownloads(),
      coverStorage: coverStorage,
      bookStorageService: storage,
    );
    addTearDown(provider.dispose);
    while (!provider.hasReadyWorld) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(provider.totalChapterCount, 3);
    return provider;
  }

  /// 閱讀器換源的寫入：舊的那筆刪掉、新的寫進去，再發出換源事件。
  Future<void> switchInReader({required bool keepNew}) async {
    await db.bookDao.deleteByUrl(oldUrl);
    await db.chapterDao.deleteByBook(oldUrl);
    if (keepNew) {
      await db.bookDao.upsert(
        bookAt(newUrl, 'https://new.example', inShelf: true),
      );
      await db.chapterDao.insertChapters(numberedChapters(newUrl, 5));
    }
    AppEventBus().fire(
      AppEventBus.bookSwitched,
      data: const BookSwitchedEvent(fromBookUrl: oldUrl, toBookUrl: newUrl),
    );
    await Future<void>.delayed(Duration.zero);
  }

  test(
    'a source switched in the reader shows when the reader closes',
    () async {
      final provider = await openDetail();

      await switchInReader(keepNew: true);
      // 閱讀器還蓋著時不動。
      expect(provider.book.bookUrl, oldUrl);

      await provider.reloadAfterReading();
      expect(provider.book.bookUrl, newUrl);
      expect(provider.book.origin, 'https://new.example');
      expect(provider.isInBookshelf, isTrue);
      expect(provider.totalChapterCount, 5);
    },
  );

  test('a switched book the reader did not keep leaves the old one '
      'showing off the shelf', () async {
    final provider = await openDetail();

    await switchInReader(keepNew: false);
    await provider.reloadAfterReading();
    expect(provider.book.bookUrl, oldUrl);
    expect(provider.isInBookshelf, isFalse);
    expect(provider.totalChapterCount, 3);
  });

  test('a switch of another book is ignored', () async {
    final provider = await openDetail();

    AppEventBus().fire(
      AppEventBus.bookSwitched,
      data: const BookSwitchedEvent(
        fromBookUrl: 'https://other.example/book/2',
        toBookUrl: newUrl,
      ),
    );
    await Future<void>.delayed(Duration.zero);
    await provider.reloadAfterReading();
    expect(provider.book.bookUrl, oldUrl);
  });

  test(
    'editing book info and cover refreshes the bookshelf once per save',
    () async {
      var refreshes = 0;
      final subscription = AppEventBus()
          .onName(AppEventBus.upBookshelf)
          .listen((_) => refreshes++);
      addTearDown(subscription.cancel);
      final provider = await openDetail();

      provider.beginInfoEdit();
      // 沒有成功儲存時，不要求書架重讀。
      final rejected = await provider.updateBookInfo('  ', '作者', '', '');
      expect(rejected.success, isFalse);
      await Future<void>.delayed(Duration.zero);
      expect(refreshes, 0);

      final edited = await provider.updateBookInfo('新書名', '新作者', '新簡介', '');
      expect(edited.success, isTrue);
      await Future<void>.delayed(Duration.zero);
      expect(refreshes, 1);
      expect((await db.bookDao.getByUrl(oldUrl))?.name, '新書名');
      expect((await db.bookDao.getByUrl(oldUrl))?.author, '新作者');

      final covered = await provider.updateCover('');
      expect(covered.success, isTrue);
      await Future<void>.delayed(Duration.zero);
      expect(refreshes, 2);

      // 原本就會通知書架的自動檢查更新開關仍然照常運作。
      final updateCheck = await provider.setCanUpdate(false);
      expect(updateCheck.success, isTrue);
      await Future<void>.delayed(Duration.zero);
      expect(refreshes, 3);
    },
  );

  test(
    'saving a cover keeps what a background update check just wrote',
    () async {
      final provider = await openDetail();
      // 背景檢查更新寫回新的章數與最新章節，詳情手上那份還是舊的。
      final checked = (await db.bookDao.getByUrl(oldUrl))!
        ..totalChapterNum = 12
        ..latestChapterTitle = '第十二章';
      await db.bookDao.upsert(checked);

      final covered = await provider.updateCover('');
      expect(covered.success, isTrue);

      final stored = (await db.bookDao.getByUrl(oldUrl))!;
      expect(stored.customCoverUrl, '');
      expect(stored.totalChapterNum, 12);
      expect(stored.latestChapterTitle, '第十二章');
    },
  );

  test(
    'editing book info keeps what a background update check just wrote',
    () async {
      final provider = await openDetail();
      final checked = (await db.bookDao.getByUrl(oldUrl))!
        ..totalChapterNum = 12
        ..latestChapterTitle = '第十二章';
      await db.bookDao.upsert(checked);

      final edited = await provider.updateBookInfo('新書名', '作者', '', '');
      expect(edited.success, isTrue);

      final stored = (await db.bookDao.getByUrl(oldUrl))!;
      expect(stored.name, '新書名');
      expect(stored.totalChapterNum, 12);
      expect(stored.latestChapterTitle, '第十二章');
    },
  );

  test(
    'editing book info keeps the custom tag that is no longer shown',
    () async {
      final source = bookAt(oldUrl, 'https://old.example', inShelf: true)
        ..customTag = '想看';
      await db.bookDao.saveJoinedShelf(source);
      final provider = await openDetail(book: source);
      provider.beginInfoEdit();

      final edited = await provider.updateBookInfo('新書名', '作者', '', '');
      expect(edited.success, isTrue);
      expect(provider.book.customTag, '想看');
      expect((await db.bookDao.getByUrl(oldUrl))?.customTag, '想看');
    },
  );

  test('在書籍詳情移出又加回來，加入書架的時間重新算', () async {
    final book = bookAt(oldUrl, 'https://old.example', inShelf: true)
      ..syncTime = 77;
    await db.bookDao.upsert(book);
    final provider = await openDetail(
      book: book,
      storage: BookStorageService(
        bookDao: db.bookDao,
        chapterDao: db.chapterDao,
      ),
    );
    expect((await provider.setInBookshelf(false)).success, isTrue);
    final before = DateTime.now().millisecondsSinceEpoch;
    expect((await provider.setInBookshelf(true)).success, isTrue);
    expect(
      (await db.bookDao.getByUrl(oldUrl))!.syncTime,
      greaterThanOrEqualTo(before),
    );
  });

  group('編輯資訊時書已移出書架', () {
    BookStorageService storage() => BookStorageService(
      bookDao: db.bookDao,
      chapterDao: db.chapterDao,
      contentDao: db.readerChapterContentDao,
    );

    Future<BookDetailProvider> openShelved() async {
      final book = bookAt(oldUrl, 'https://old.example', inShelf: true);
      await db.bookDao.saveJoinedShelf(book);
      return openDetail(book: book);
    }

    test('不儲存、不把書加回來，說明原因', () async {
      final provider = await openShelved();
      await db.bookmarkDao.upsertAll([
        Bookmark(id: 1, bookName: '測試書', bookAuthor: '作者'),
      ]);
      provider.beginInfoEdit();
      await storage().discardBook((await db.bookDao.getByUrl(oldUrl))!);
      var refreshes = 0;
      final subscription = AppEventBus()
          .onName(AppEventBus.upBookshelf)
          .listen((_) => refreshes++);
      addTearDown(subscription.cancel);

      final result = await provider.updateBookInfo('新書名', '新作者', '', '');
      await pumpEventQueue();

      expect((result.success, result.message), (false, '這本書已移出書架'));
      expect(await db.bookDao.getAll(), isEmpty);
      expect((await db.bookmarkDao.getAll()).single.bookName, '測試書');
      expect(provider.book.name, '測試書');
      expect(refreshes, 0);
    });

    test('移出後又加回同一個網址：舊表單不寫到後來加的那本', () async {
      final provider = await openShelved();
      provider.beginInfoEdit();
      await pumpEventQueue();
      await storage().discardBook((await db.bookDao.getByUrl(oldUrl))!);
      final again = bookAt(oldUrl, 'https://old.example', inShelf: true)
        ..name = '另一本';
      await db.bookDao.saveJoinedShelf(again);

      final result = await provider.updateBookInfo('新書名', '新作者', '', '');

      expect((result.success, result.message), (false, '這本書已移出書架'));
      expect((await db.bookDao.getAll()).single.name, '另一本');
    });

    test('和同步移出同時發生：不論誰先，書都不會回來', () async {
      // 移出開始之後隔幾輪才按儲存，兩邊的寫入交錯在不同的地方。
      for (var turns = 0; turns < 12; turns++) {
        final provider = await openShelved();
        final stored = (await db.bookDao.getByUrl(oldUrl))!;

        provider.beginInfoEdit();
        final removing = storage().discardBook(stored);
        await pumpEventQueue(times: turns);
        await provider.updateBookInfo('新書名', '新作者', '', '');
        await removing;

        expect(await db.bookDao.getAll(), isEmpty, reason: '隔 $turns 輪');
      }
    });
  });

  test('adding to the shelf keeps the table of contents an update check '
      'just stored', () async {
    final provider = await openDetail();
    // 詳情開著時檢查更新換了目錄：第 3 章被拿掉、多了兩章。
    await db.chapterDao.deleteByBook(oldUrl);
    final newer = [
      for (final (i, id) in const ['c0', 'c1', 'c3', 'c4'].indexed)
        BookChapter(url: '$oldUrl/$id', title: id, bookUrl: oldUrl, index: i),
    ];
    await db.chapterDao.insertChapters(newer);

    final added = await provider.setInBookshelf(true);
    expect(added.success, isTrue);

    final stored = await db.chapterDao.getByBook(oldUrl);
    expect([for (final c in stored) c.url], [for (final c in newer) c.url]);
    expect((await db.bookDao.getByUrl(oldUrl))!.isInBookshelf, isTrue);
  });

  // 同 Legado（BookInfoEditActivity）：簡介欄和書源的一樣就不算自訂，書源的
  // 簡介不被蓋掉。預填的是整理過的簡介，只改書名時也不能把它固定下來。
  test('the intro becomes the reader\'s own only when it is edited', () async {
    const sourceIntro = '<div>第一段<br />第二段</div>';
    final provider = await openDetail(intro: sourceIntro);
    final prefilled = provider.book.getShownIntro();
    Future<Book?> stored() => db.bookDao.getByUrl(oldUrl);

    await provider.updateBookInfo('新書名', '作者', prefilled, '');
    expect((await stored())?.intro, sourceIntro);
    expect((await stored())?.customIntro ?? '', isEmpty);

    await provider.updateBookInfo('新書名', '作者', '我寫的簡介', '');
    expect((await stored())?.intro, sourceIntro);
    expect((await stored())?.customIntro, '我寫的簡介');

    await provider.updateBookInfo('新書名', '作者', '', '');
    expect((await stored())?.customIntro ?? '', isEmpty);
    expect(provider.book.getShownIntro(), '第一段\n第二段');
  });

  test('a source edited elsewhere is read again on return', () async {
    await db.bookSourceDao.upsert(
      BookSource(bookSourceUrl: 'https://old.example', bookSourceName: '舊名字'),
    );
    final provider = await openDetail();
    expect(provider.currentSource?.bookSourceName, '舊名字');

    // 書源編輯頁存檔只寫進資料庫。
    await db.bookSourceDao.upsert(
      BookSource(bookSourceUrl: 'https://old.example', bookSourceName: '新名字'),
    );
    await provider.reloadSource();

    // 下次開編輯頁拿到的是存過的規則，不會蓋掉剛才的修改。
    expect(provider.currentSource?.bookSourceName, '新名字');
  });

  /// 別處（書源編輯、AI 修復、同步、合併重複書源）把 `https://old.example`
  /// 換成 `https://moved.example`：資料庫裡的書源、書與正文都搬好了才發。
  Future<void> moveSourceElsewhere() async {
    await db.bookSourceDao.upsert(
      BookSource(bookSourceUrl: 'https://moved.example', bookSourceName: '搬家後'),
    );
    await db.bookDao.moveOrigin(
      'https://old.example',
      'https://moved.example',
      toName: '搬家後',
    );
    await db.readerChapterContentDao.saveContent(
      contentKey: 'moved-c0',
      origin: 'https://moved.example',
      bookUrl: oldUrl,
      chapterUrl: '$oldUrl/c0',
      chapterIndex: 0,
      content: '已下載的第一章',
      updatedAt: 1,
    );
    AppEventBus().fire(
      AppEventBus.sourceMoved,
      data: const SourceMovedEvent(
        fromUrl: 'https://old.example',
        toUrl: 'https://moved.example',
      ),
    );
  }

  Future<void> settle() async {
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  test('a source moved elsewhere while the detail is open: the detail reads '
      'the new source and the downloads under it', () async {
    await db.bookSourceDao.upsert(
      BookSource(bookSourceUrl: 'https://old.example', bookSourceName: '舊名字'),
    );
    final provider = await openDetail();
    expect(provider.cacheStatus.storedChapterCount, 0);

    await moveSourceElsewhere();
    await settle();

    expect(provider.book.origin, 'https://moved.example');
    expect(provider.book.originName, '搬家後');
    expect(provider.currentSource?.bookSourceUrl, 'https://moved.example');
    expect(provider.cacheStatus.storedChapterCount, 1);
  });

  test('a source moved before the detail finished loading: the detail '
      'still ends on the new source', () async {
    await db.bookSourceDao.upsert(
      BookSource(bookSourceUrl: 'https://old.example', bookSourceName: '舊名字'),
    );
    final entrance = Completer<void>();
    final book = bookAt(oldUrl, 'https://old.example', inShelf: false);
    await db.chapterDao.insertChapters(numberedChapters(oldUrl, 3));
    final provider = BookDetailProvider(
      AggregatedSearchBook(book: book, sources: []),
      entrance: entrance.future,
      bookDao: db.bookDao,
      chapterDao: db.chapterDao,
      sourceDao: db.bookSourceDao,
      chapterContentDao: db.readerChapterContentDao,
      downloadService: IdleDownloads(),
    );
    addTearDown(provider.dispose);

    // 還沒進資料庫的搜尋結果：資料庫搬不到它，只有手上這本知道。
    await moveSourceElsewhere();
    await settle();
    entrance.complete();
    while (!provider.hasReadyWorld) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    await settle();

    expect(provider.book.origin, 'https://moved.example');
    expect(provider.currentSource?.bookSourceUrl, 'https://moved.example');
    expect(
      (await db.bookDao.getByUrl(oldUrl))?.origin,
      'https://moved.example',
    );
  });

  test('書源改了類型，回來後這本書跟著換類別（ADR 0053）', () async {
    await db.bookSourceDao.upsert(
      BookSource(bookSourceUrl: 'https://old.example', bookSourceName: '書源'),
    );
    final provider = await openDetail();
    expect(provider.book.bookKind, BookSourceKind.novel);

    // 書源編輯頁把類型改成有聲。
    await db.bookSourceDao.upsert(
      BookSource(
        bookSourceUrl: 'https://old.example',
        bookSourceName: '書源',
        bookSourceType: 1,
      ),
    );
    await provider.reloadSource();

    expect(provider.book.bookKind, BookSourceKind.audio);
  });

  test('換封面：後選的封面先存好，先選的晚到也不蓋回去', () async {
    final covers = _Covers();
    final provider = await openDetail(coverStorage: covers);

    final first = provider.updateCover('https://img.example/a.jpg');
    final second = provider.updateCover('https://img.example/b.jpg');
    // 等的時候關掉自動檢查更新。
    await provider.setCanUpdate(false);
    covers.finish('https://img.example/b.jpg');
    expect((await second).success, isTrue);
    expect(provider.book.customCoverUrl, 'https://img.example/b.jpg');

    covers.finish('https://img.example/a.jpg');
    expect((await first).success, isFalse);
    expect(provider.book.customCoverUrl, 'https://img.example/b.jpg');
    expect(provider.book.canUpdate, isFalse);
  });

  for (final inEditor in [false, true]) {
    test('${inEditor ? '編輯資訊' : ''}換封面等待期間同一網址已換成新圖，先前的選擇不能蓋回去', () async {
      final covers = _Covers();
      final provider = await openDetail(coverStorage: covers);
      final book = provider.book
        ..customCoverUrl = 'https://img.example/old.jpg'
        ..customCoverLocalPath = '/covers/old.jpg';
      await db.bookDao.upsert(book);

      const url = 'https://img.example/slow.jpg';
      if (inEditor) provider.beginInfoEdit();
      final saving = inEditor
          ? provider.updateBookInfo('改過的書名', '作者', '', url)
          : provider.updateCover(url);
      await db.bookDao.upsert(
        book.copyWith()..customCoverLocalPath = '/covers/new.jpg',
      );
      await pumpEventQueue();
      covers.finish(url);

      expect((await saving).success, isFalse);
      final stored = (await db.bookDao.getByUrl(oldUrl))!;
      expect(stored.name, '測試書');
      expect(stored.customCoverUrl, book.customCoverUrl);
      expect(stored.customCoverLocalPath, '/covers/new.jpg');
    });
  }

  test('換封面等下載時書被移出書架：下載完不把書寫回書架', () async {
    await db.bookDao.upsert(
      bookAt(oldUrl, 'https://old.example', inShelf: true),
    );
    final covers = _Covers();
    final provider = await openDetail(coverStorage: covers);
    expect(provider.isInBookshelf, isTrue);

    final saving = provider.updateCover('https://img.example/a.jpg');
    // 等封面下載的時候，書在別處被移出書架（書架多選、別台同步刪除）。
    await db.bookDao.deleteByUrl(oldUrl);
    covers.finish('https://img.example/a.jpg');
    final result = await saving;
    expect(result.success, isFalse);
    expect(result.message, contains('書'));
    expect(await db.bookDao.getByUrl(oldUrl), isNull);
  });

  group('確認移出的視窗開著時，書換了網址', () {
    /// 換檔或換源的寫入：舊的那筆刪掉、新的寫進去，再發出通知。
    Future<void> moveBook(String from, String to) async {
      final book = (await db.bookDao.getByUrl(from))!;
      await db.transaction(() async {
        await db.bookDao.deleteByUrl(from);
        await db.bookDao.upsert(book.copyWith(bookUrl: to));
      });
      AppEventBus().fire(
        AppEventBus.bookSwitched,
        data: BookSwitchedEvent(fromBookUrl: from, toBookUrl: to),
      );
    }

    Future<BookDetailProvider> openShelfDetail() async {
      final book = bookAt(oldUrl, 'https://old.example', inShelf: true);
      await db.bookDao.upsert(book);
      final provider = await openDetail(
        book: book,
        storage: BookStorageService(
          bookDao: db.bookDao,
          chapterDao: db.chapterDao,
        ),
      );
      expect(provider.isInBookshelf, isTrue);
      return provider;
    }

    test('換了兩次才按確認：書真的移出', () async {
      final provider = await openShelfDetail();
      await moveBook(oldUrl, 'https://middle.example/book/5');
      await moveBook('https://middle.example/book/5', newUrl);

      final result = await provider.setInBookshelf(false);

      expect(result.success, isTrue);
      expect(result.message, '已移出書架');
      expect(await db.bookDao.getAll(), isEmpty);
    });

    test('從閱讀器回來已經換成新的那本，再移出', () async {
      final provider = await openShelfDetail();
      await moveBook(oldUrl, newUrl);
      await Future<void>.delayed(Duration.zero);
      await provider.reloadAfterReading();
      expect(provider.isInBookshelf, isTrue);

      final result = await provider.setInBookshelf(false);

      expect(result.message, '已移出書架');
      expect(await db.bookDao.getAll(), isEmpty);
    });

    test('書早就不在書架上：照樣說已移出書架', () async {
      final provider = await openShelfDetail();
      await db.bookDao.deleteByUrl(oldUrl);

      final result = await provider.setInBookshelf(false);

      expect(result.success, isTrue);
      expect(result.message, '已移出書架');
    });
  });
}

/// 存封面要等下載：照網址各自放行。
class _Covers implements BookCoverStorageService {
  final Map<String, Completer<void>> _pending = {};

  void finish(String url) => _pending[url]!.complete();

  @override
  Future<void> ensureDisplayCoverStored(Book book) async {
    final url = book.customCoverUrl;
    if (url == null || url.isEmpty) return;
    await (_pending[url] = Completer<void>()).future;
    book.customCoverLocalPath = '/covers/${Uri.parse(url).pathSegments.last}';
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/database/dao/search_book_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/engine/app_event_bus.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/models/source/base_source.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/source/book_source_service.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:night_reader/core/storage/book_chapter_files.dart';
import 'package:night_reader/core/storage/book_cover_storage_service.dart';
import 'package:night_reader/core/utils/cache_manager.dart';
import 'package:night_reader/core/models/source/source_cache_keys.dart';
import 'package:night_reader/core/sync/source_sync.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // 同一個網站換子網域：登入資料跟著搬（換到別的網站見下面那則）。
  const oldUrl = 'https://www.oldsite.test';
  const newUrl = 'https://m.oldsite.test';
  late AppDatabase db;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await GetIt.instance.reset();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    registerDatabase(db);
  });

  tearDown(() async {
    await db.close();
    await GetIt.instance.reset();
  });

  test('editing a source URL moves its books, downloaded chapters, search '
      'results and login with it', () async {
    await getIt<BookSourceDao>().upsert(
      BookSource(bookSourceUrl: oldUrl, bookSourceName: '舊名'),
    );
    await getIt<BookDao>().upsert(
      Book(
        bookUrl: '$oldUrl/book/1',
        name: '甲書',
        origin: oldUrl,
        originName: '舊名',
        isInBookshelf: true,
      ),
    );
    final contentDao = ReaderChapterContentDao(db);
    String keyAt(String origin) => ReaderChapterContentDao.contentKey(
      origin: origin,
      bookUrl: '$oldUrl/book/1',
      chapterUrl: '$oldUrl/book/1/c1',
    );
    await contentDao.saveContent(
      contentKey: keyAt(oldUrl),
      origin: oldUrl,
      bookUrl: '$oldUrl/book/1',
      chapterUrl: '$oldUrl/book/1/c1',
      chapterIndex: 0,
      content: '已下載的第一章',
      updatedAt: 1,
    );
    await getIt<SearchBookDao>().upsert(
      SearchBook(
        bookUrl: '$oldUrl/book/2',
        name: '乙書',
        origin: oldUrl,
        originName: '舊名',
      ),
    );
    final cache = CacheManager();
    await cache.put(
      SourceCacheKeys.protect('userInfo_$oldUrl'),
      '{"user":"讀者"}',
    );
    await cache.put(SourceCacheKeys.protect('v_${oldUrl}_token'), 'abc');

    await BookSourceService().saveEditedSource(
      BookSource(bookSourceUrl: newUrl, bookSourceName: '新名'),
      previousUrl: oldUrl,
    );

    expect(await getIt<BookSourceDao>().getByUrl(oldUrl), isNull);
    final book = (await getIt<BookDao>().getByUrl('$oldUrl/book/1'))!;
    expect(book.origin, newUrl, reason: '書架上的書指向新網址');
    expect(book.originName, '新名');
    expect(await getIt<BookSourceDao>().getByUrl(book.origin), isNotNull);
    expect(
      await contentDao.getContent(contentKey: keyAt(newUrl)),
      '已下載的第一章',
      reason: '已下載的章節照新網址讀得到',
    );
    expect(await contentDao.getContent(contentKey: keyAt(oldUrl)), isNull);
    final search = await getIt<SearchBookDao>().getByNames(['乙書']);
    expect(search.single.origin, newUrl);
    expect(
      await cache.get(SourceCacheKeys.protect('userInfo_$newUrl')),
      '{"user":"讀者"}',
    );
    expect(
      await cache.get(SourceCacheKeys.protect('userInfo_$oldUrl')),
      isNull,
    );
    expect(
      await cache.get(SourceCacheKeys.protect('v_${newUrl}_token')),
      'abc',
    );
    expect(
      await cache.get(SourceCacheKeys.protect('v_${oldUrl}_token')),
      isNull,
    );
    // 同步時別台照這份紀錄搬。
    expect(SourceMoves(await SharedPreferences.getInstance()).read(), {
      newUrl: [oldUrl],
    });
  });

  test('editing a source URL tells the open pages, after the files moved; '
      'keeping the URL says nothing', () async {
    await getIt<BookSourceDao>().upsert(
      BookSource(bookSourceUrl: oldUrl, bookSourceName: '舊名'),
    );
    final moves = <SourceMovedEvent>[];
    final subscription = AppEventBus()
        .onName(AppEventBus.sourceMoved)
        .listen((event) => moves.add(event.data as SourceMovedEvent));
    addTearDown(subscription.cancel);

    await BookSourceService().saveEditedSource(
      BookSource(bookSourceUrl: oldUrl, bookSourceName: '改名'),
      previousUrl: oldUrl,
    );
    await pumpEventQueue();
    expect(moves, isEmpty);

    await BookSourceService().saveEditedSource(
      BookSource(bookSourceUrl: newUrl, bookSourceName: '新名'),
      previousUrl: oldUrl,
    );
    await pumpEventQueue();
    expect(
      [for (final move in moves) (move.fromUrl, move.toUrl)],
      [(oldUrl, newUrl)],
    );
  });

  group('the book folder (downloaded comic chapters, audio, illustrations, '
      'stored cover) moves with the source', () {
    late Directory root;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('source_move_files');
      AppStoragePaths.useRoots((
        documents: root.path,
        support: root.path,
        temporary: root.path,
      ));
    });

    tearDown(() => root.delete(recursive: true));

    /// 書源 [origin] 上的一本書，書本資料夾裡有一話下載好的 CBZ 與存好的封面。
    Future<(Book, Directory)> comicWithFiles(String origin) async {
      final book = Book(
        bookUrl: 'https://comic.example/book/1',
        name: '丙漫畫',
        origin: origin,
        type: 2,
        isInBookshelf: true,
      );
      final dir = await AppStoragePaths.bookAssetDir(
        BookCoverStorageService.bookStorageKey(book),
        ensureExists: true,
      );
      final chapters = Directory('${dir.path}/${BookChapterFiles.folderName}')
        ..createSync(recursive: true);
      File('${chapters.path}/c1.cbz').writeAsBytesSync([1, 2, 3]);
      final cover = File('${dir.path}/cover-x.jpg')..writeAsBytesSync([4]);
      book.coverLocalPath = cover.path;
      await getIt<BookDao>().upsert(book);
      return (book, dir);
    }

    Future<void> expectMoved(Directory oldDir) async {
      final book = (await getIt<BookDao>().getByUrl(
        'https://comic.example/book/1',
      ))!;
      expect((await BookChapterFiles.downloaded(book)).keys, ['c1']);
      expect(File(book.coverLocalPath!).existsSync(), isTrue);
      expect(oldDir.existsSync(), isFalse, reason: '舊的資料夾不留在手機裡');
    }

    test('when its URL is edited', () async {
      await getIt<BookSourceDao>().upsert(
        BookSource(bookSourceUrl: oldUrl, bookSourceName: '舊名'),
      );
      final (_, oldDir) = await comicWithFiles(oldUrl);

      await BookSourceService().saveEditedSource(
        BookSource(bookSourceUrl: newUrl, bookSourceName: '新名'),
        previousUrl: oldUrl,
      );

      await expectMoved(oldDir);
    });

    test('when a duplicate source is merged into another', () async {
      for (final url in [oldUrl, newUrl]) {
        await getIt<BookSourceDao>().upsert(
          BookSource(bookSourceUrl: url, bookSourceName: url),
        );
      }
      final (_, oldDir) = await comicWithFiles(oldUrl);

      await BookSourceService().mergeSources([oldUrl], newUrl);

      await expectMoved(oldDir);
    });
  });

  // 照 Legado 不把登入資料帶到別的網站（ADR 0054）：書照搬，讀者重新登入；
  // 書源編輯與同步搬書源都走這裡，多台手機一致。
  test(
    'moving a source to another site moves its books but not its login',
    () async {
      const elsewhere = 'https://othersite.test';
      await getIt<BookSourceDao>().upsert(
        BookSource(bookSourceUrl: oldUrl, bookSourceName: '舊'),
      );
      final cache = CacheManager();
      await cache.put(SourceCacheKeys.protect('userInfo_$oldUrl'), '帳密');
      await cache.put(SourceCacheKeys.protect('v_${oldUrl}_token'), 't');

      await BookSourceService().saveEditedSource(
        BookSource(bookSourceUrl: elsewhere, bookSourceName: '新'),
        previousUrl: oldUrl,
      );

      expect(await getIt<BookSourceDao>().getByUrl(elsewhere), isNotNull);
      expect(
        await cache.get(SourceCacheKeys.protect('userInfo_$elsewhere')),
        isNull,
      );
      expect(
        await cache.get(SourceCacheKeys.protect('v_${elsewhere}_token')),
        isNull,
      );
      expect(
        await cache.get(SourceCacheKeys.protect('userInfo_$oldUrl')),
        '帳密',
        reason: '舊網址的留著，還原時用得到',
      );
    },
  );

  test('rule variables of another source whose URL starts with this one are '
      'left alone', () async {
    const nested = '${oldUrl}_child';
    for (final url in [oldUrl, nested]) {
      await getIt<BookSourceDao>().upsert(
        BookSource(bookSourceUrl: url, bookSourceName: url),
      );
    }
    final cache = CacheManager();
    await cache.put(SourceCacheKeys.protect('v_${oldUrl}_token'), '這個書源的');
    await cache.put(SourceCacheKeys.protect('v_${nested}_token'), '另一個書源的');

    await BookSourceService().saveEditedSource(
      BookSource(bookSourceUrl: newUrl, bookSourceName: '新名'),
      previousUrl: oldUrl,
    );

    expect(
      await cache.get(SourceCacheKeys.protect('v_${newUrl}_token')),
      '這個書源的',
    );
    expect(
      await cache.get(SourceCacheKeys.protect('v_${nested}_token')),
      '另一個書源的',
    );
    expect(
      await cache.get(SourceCacheKeys.protect('v_${newUrl}_child_token')),
      isNull,
    );
  });

  test(
    'when saving to the database fails, the login stays where it was',
    () async {
      final cache = CacheManager();
      await cache.put(
        SourceCacheKeys.protect('userInfo_$oldUrl'),
        '{"user":"讀者"}',
      );
      await cache.put(SourceCacheKeys.protect('v_${oldUrl}_token'), 'abc');

      await expectLater(
        BaseSource.moveCachedIdentity(
          oldUrl,
          newUrl,
          commit: () async => throw StateError('資料庫寫不進去'),
        ),
        throwsStateError,
      );

      expect(
        await cache.get(SourceCacheKeys.protect('userInfo_$oldUrl')),
        '{"user":"讀者"}',
      );
      expect(
        await cache.get(SourceCacheKeys.protect('v_${oldUrl}_token')),
        'abc',
      );
      expect(
        await cache.get(SourceCacheKeys.protect('userInfo_$newUrl')),
        isNull,
        reason: '複製的刪掉',
      );
      expect(
        await cache.get(SourceCacheKeys.protect('v_${newUrl}_token')),
        isNull,
      );
    },
  );

  test('changing the URL and the type together moves the books and changes '
      'their kind (ADR 0053)', () async {
    await getIt<BookSourceDao>().upsert(
      BookSource(bookSourceUrl: oldUrl, bookSourceName: '舊名'),
    );
    await getIt<BookDao>().upsert(
      Book(bookUrl: '$oldUrl/book/1', name: '甲書', origin: oldUrl),
    );

    await getIt<BookSourceDao>().saveEdited(
      BookSource(
        bookSourceUrl: newUrl,
        bookSourceName: '新名',
        bookSourceType: 2,
      ),
      previousUrl: oldUrl,
    );

    final book = (await getIt<BookDao>().getByUrl('$oldUrl/book/1'))!;
    expect(book.origin, newUrl);
    expect(book.bookKind, BookSourceKind.comic);
  });

  // 編輯頁開著時書源被刪掉或併進同網站的另一個（外部匯入、同步）：存檔
  // 不把它寫回來，告訴使用者沒有存——寫回來的下次合併又隨它刪掉。
  group('a source deleted while it was being edited is not saved back', () {
    test('with the same URL', () async {
      await getIt<BookSourceDao>().upsert(
        BookSource(bookSourceUrl: oldUrl, bookSourceName: '舊名'),
      );
      final edited = (await getIt<BookSourceDao>().getByUrl(oldUrl))!
        ..ruleContent = ContentRule(content: '新的正文規則');
      await getIt<BookSourceDao>().deleteByUrl(oldUrl);

      await expectLater(
        BookSourceService().saveEditedSource(
          edited,
          previousUrl: oldUrl,
          editedFrom: oldUrl,
        ),
        throwsA(isA<SourceGoneException>()),
      );
      expect(await getIt<BookSourceDao>().getByUrl(oldUrl), isNull);
    });

    test('with a new URL', () async {
      await getIt<BookSourceDao>().upsert(
        BookSource(bookSourceUrl: oldUrl, bookSourceName: '舊名'),
      );
      final edited = (await getIt<BookSourceDao>().getByUrl(oldUrl))!
        ..bookSourceUrl = newUrl;
      await getIt<BookSourceDao>().deleteByUrl(oldUrl);

      await expectLater(
        BookSourceService().saveEditedSource(
          edited,
          previousUrl: oldUrl,
          editedFrom: oldUrl,
        ),
        throwsA(isA<SourceGoneException>()),
      );
      expect(await getIt<BookSourceDao>().getByUrl(newUrl), isNull);
    });

    // 同步照另一台搬書源：這台的舊網址書源可能已經刪了、只剩書記著它。
    test('but a move from sync still saves', () async {
      await getIt<BookDao>().upsert(
        Book(
          bookUrl: '$oldUrl/book/1',
          name: '甲書',
          origin: oldUrl,
          originName: '舊名',
          isInBookshelf: true,
        ),
      );

      await BookSourceService().saveEditedSource(
        BookSource(bookSourceUrl: newUrl, bookSourceName: '新名'),
        previousUrl: oldUrl,
      );
      expect(await getIt<BookSourceDao>().getByUrl(newUrl), isNotNull);
      expect(
        (await getIt<BookDao>().getByUrl('$oldUrl/book/1'))?.origin,
        newUrl,
      );
    });
  });

  test('saving without changing the URL leaves the books alone', () async {
    await getIt<BookSourceDao>().upsert(
      BookSource(bookSourceUrl: oldUrl, bookSourceName: '舊名'),
    );
    await getIt<BookDao>().upsert(
      Book(bookUrl: '$oldUrl/book/1', name: '甲書', origin: oldUrl),
    );

    await BookSourceService().saveEditedSource(
      BookSource(bookSourceUrl: oldUrl, bookSourceName: '改了名'),
      previousUrl: oldUrl,
    );

    expect(
      (await getIt<BookSourceDao>().getByUrl(oldUrl))!.bookSourceName,
      '改了名',
    );
    expect((await getIt<BookDao>().getByUrl('$oldUrl/book/1'))!.origin, oldUrl);
  });

  test('merging duplicate sources of one site moves their books and search '
      'results to the one kept, joins their own groups, keeps its login, and '
      'deletes the duplicates', () async {
    const keep = 'https://site.example#a';
    const dupB = 'https://site.example#b';
    const dupC = 'https://site.example#c';
    final dao = getIt<BookSourceDao>();
    await dao.upsert(
      BookSource(
        bookSourceUrl: keep,
        bookSourceName: '甲',
        bookSourceGroup: '常用',
      ),
    );
    await dao.upsert(
      BookSource(
        bookSourceUrl: dupB,
        bookSourceName: '乙',
        bookSourceGroup: '收藏,$abnormalSourceGroupTag',
      ),
    );
    await dao.upsert(BookSource(bookSourceUrl: dupC, bookSourceName: '丙'));
    await getIt<BookDao>().upsert(
      Book(bookUrl: 'https://site.example/book/1', name: '甲書', origin: dupB),
    );
    await getIt<SearchBookDao>().upsert(
      SearchBook(
        bookUrl: 'https://site.example/book/2',
        name: '乙書',
        origin: dupC,
        originName: '丙',
      ),
    );
    final cache = CacheManager();
    await cache.put(SourceCacheKeys.protect('userInfo_$keep'), '{"user":"甲"}');
    await cache.put(SourceCacheKeys.protect('userInfo_$dupB'), '{"user":"乙"}');
    await SourceMoves(await SharedPreferences.getInstance())
        .record(from: 'https://old.example', to: keep);

    await BookSourceService().mergeSources([dupB, dupC], keep);

    expect(await dao.getByUrl(dupB), isNull);
    expect(await dao.getByUrl(dupC), isNull);
    final kept = (await dao.getByUrl(keep))!;
    expect(kept.bookSourceGroup, '常用,收藏', reason: '校驗標記不併過去');
    final book = (await getIt<BookDao>().getByUrl(
      'https://site.example/book/1',
    ))!;
    expect(book.origin, keep);
    expect(book.originName, '甲');
    final search = await getIt<SearchBookDao>().getByNames(['乙書']);
    expect(search.single.origin, keep);
    expect(
      await cache.get(SourceCacheKeys.protect('userInfo_$keep')),
      '{"user":"甲"}',
    );
    expect(await cache.get(SourceCacheKeys.protect('userInfo_$dupB')), isNull);
    expect(SourceMoves(await SharedPreferences.getInstance()).read(), {
      keep: ['https://old.example', dupB, dupC],
    });
  });

  test('nothing is merged once the source to keep is gone', () async {
    final dao = getIt<BookSourceDao>();
    await dao.upsert(
      BookSource(bookSourceUrl: 'https://site.example#b', bookSourceName: '乙'),
    );

    final merged = await BookSourceService().mergeSources([
      'https://site.example#b',
    ], 'https://site.example#a');

    expect(merged, isEmpty);
    expect(await dao.getByUrl('https://site.example#b'), isNotNull);
    expect(await dao.getByUrl('https://site.example#a'), isNull, reason: '不復活');
  });
}

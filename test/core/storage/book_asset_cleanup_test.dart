import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart'
    show ApplyInterceptor, QueryExecutor, QueryInterceptor, TransactionExecutor;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/local_book/local_book_service.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:night_reader/core/storage/book_asset_cleanup.dart';
import 'package:night_reader/core/storage/book_cover_storage_service.dart';
import 'package:night_reader/core/storage/book_storage_service.dart';
import 'package:night_reader/core/storage/books_in_use.dart';
import 'package:night_reader/core/storage/pending_book_removals.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import '../../support/path_providers.dart';

/// 用平台回覆的時機，控制開書落在找暫存位置的途中。
class _SlowTempPath extends RootPaths {
  _SlowTempPath(super.root);

  final asked = Completer<void>();
  final resume = Completer<void>();

  @override
  Future<String?> getTemporaryPath() async {
    if (!asked.isCompleted) {
      asked.complete();
      await resume.future;
    }
    return super.getTemporaryPath();
  }
}

/// 查到書不在之後，[book] 才加回書架。
class _RejoinAfterLookup extends BookDao {
  _RejoinAfterLookup(super.db, this.book);

  final Book book;

  @override
  Future<Book?> getByUrl(String url) async {
    final found = await super.getByUrl(url);
    if (found == null) await upsert(book);
    return found;
  }
}

/// 補清讀完每本書的封面位置之後，[then] 才做別的事。讀的時候在交易裡的話，
/// 寫資料庫的要等那筆交易做完，不在這裡等它。
class _AfterReadingCovers extends QueryInterceptor {
  _AfterReadingCovers(this.then);

  final Future<void> Function() then;
  Future<void>? work;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    final rows = await executor.runSelect(statement, args);
    if (work == null && statement.contains('customCoverUrl FROM books')) {
      final running = work = Zone.root.run(then);
      if (executor is! TransactionExecutor) await running;
    }
    return rows;
  }
}

void main() {
  late Directory root;
  late AppDatabase db;
  late BookAssetCleanup cleanup;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    root = await Directory.systemTemp.createTemp('book_assets');
    final previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = RootPaths(root.path);
    addTearDown(() => PathProviderPlatform.instance = previous);
    cleanup = BookAssetCleanup(db.bookDao);
  });
  tearDown(() async {
    await db.close();
    await root.delete(recursive: true);
  });

  Future<File> asset(Book book, String path) async {
    final dir = await AppStoragePaths.bookAssetDir(
      BookCoverStorageService.bookStorageKey(book),
    );
    final file = File(p.join(dir.path, path));
    await file.create(recursive: true);
    return file.writeAsString('保留的內容');
  }

  test('只回收無主的受管舊資料夾，更新或引用中的附件及不明檔案留著', () async {
    final gone = await asset(Book(bookUrl: 'gone'), 'chapters/${'1' * 40}.mp3');
    final book = Book(bookUrl: 'active', isInBookshelf: true);
    final owned = await asset(book, 'chapters/${'2' * 40}.mp3');
    final linked = await asset(
      Book(bookUrl: 'old'),
      'custom-cover-${'c' * 40}.png',
    );
    final unused = await asset(book, 'custom-cover-${'d' * 40}.jpg');
    final unknown = await asset(Book(bookUrl: 'unknown'), 'notes.txt');
    final defaultCover = await asset(book, 'cover-${'e' * 40}.jpg');
    book.customCoverLocalPath = linked.path;
    await db.bookDao.upsert(book);
    final later = DateTime.now().add(const Duration(days: 2));
    await cleanup.sweep();
    expect(await gone.exists(), isTrue);
    final holder = BooksInUse.hold('open');
    try {
      await cleanup.sweep(now: later);
      expect(await gone.exists(), isTrue);
    } finally {
      holder.release();
    }
    final owner = Object();
    await LocalBookService.claimPlace(p.join(root.path, 'joining'), owner);
    try {
      await cleanup.sweep(now: later);
      expect(await gone.exists(), isTrue);
    } finally {
      LocalBookService.releasePlaces(owner);
    }
    await cleanup.sweep(now: later);
    await cleanup.sweep(now: later);
    expect(await gone.exists(), isFalse);
    expect(await unused.exists(), isFalse);
    for (final file in [owned, linked, unknown, defaultCover]) {
      expect(await file.readAsString(), '保留的內容');
    }
  });

  test('書架上有沒有書源的書，其他過期附件照樣回收，它自己的留著', () async {
    final sourceless = Book(bookUrl: 'local', origin: '', isInBookshelf: true);
    await db.bookDao.upsert(sourceless);
    final kept = await asset(sourceless, 'chapters/${'3' * 40}.mp3');
    final gone = await asset(Book(bookUrl: 'gone'), 'chapters/${'1' * 40}.mp3');

    await cleanup.sweep(now: DateTime.now().add(const Duration(days: 2)));

    expect(await gone.exists(), isFalse);
    expect(await kept.readAsString(), '保留的內容');
  });

  test('移出的書，封面還被別本用編碼過的檔案網址指著：附件留著', () async {
    final removed = Book(bookUrl: 'removed', origin: 's');
    final file = await asset(removed, 'cover-${'a' * 40}.jpg');
    final name = p.basename(file.parent.path);
    // 資料夾名稱中間有一個字寫成百分比編碼，解開後是同一個檔。
    final code = name.codeUnitAt(12).toRadixString(16);
    final encoded = '${name.substring(0, 12)}%$code${name.substring(13)}';
    final url = file.uri.toString().replaceFirst(name, encoded);
    expect(File(Uri.parse(url).toFilePath()).path, file.path);
    await db.bookDao.upsert(
      Book(bookUrl: 'other', origin: 's', coverUrl: url, isInBookshelf: true),
    );

    final removals = PendingBookRemovals(db.bookDao);
    await removals.finish(await removals.record(removed));

    expect(await file.exists(), isTrue);
  });

  test('補刪附件途中同一本書又加回書架：附件留著', () async {
    final book = Book(bookUrl: 'back', origin: 's', isInBookshelf: true);
    final file = await asset(book, 'cover-${'a' * 40}.jpg');
    final removals = PendingBookRemovals(_RejoinAfterLookup(db, book));

    await removals.finish(await removals.record(book));

    expect((await db.bookDao.getByUrl('back'))?.isInBookshelf, isTrue);
    expect(await file.exists(), isTrue);
  });

  test('補清讀完書單才加回書架、存進新檔：新檔留著', () async {
    final book = Book(bookUrl: 'back', origin: '', isInBookshelf: true);
    const chapter = 'chapters/3333333333333333333333333333333333333333.mp3';
    late final AppDatabase db;
    final rejoin = _AfterReadingCovers(() async {
      await db.bookDao.upsert(book);
      await asset(book, chapter);
    });
    db = AppDatabase.forTesting(NativeDatabase.memory().interceptWith(rejoin));
    addTearDown(db.close);
    final old = await asset(book, 'cover-${'a' * 40}.jpg');
    final removals = PendingBookRemovals(db.bookDao);

    await removals.finish(await removals.record(book));
    await rejoin.work;

    expect((await db.bookDao.getByUrl('back'))?.isInBookshelf, isTrue);
    final saved = File(p.join(old.parent.path, chapter));
    expect(await saved.readAsString(), '保留的內容');
    // 搬走的那份已經刪掉，沒有留在暫存。
    final trash = Directory(
      p.join(
        (await AppStoragePaths.temporaryDir()).path,
        'retired_book_assets',
      ),
    );
    expect(await trash.list().isEmpty, isTrue);
  });

  test('補清途中書又被打開：附件留著，關書後再清', () async {
    final book = Book(bookUrl: 'back', origin: 's');
    late final BookInUse holder;
    final reopened = _AfterReadingCovers(
      () async => holder = BooksInUse.hold(book.bookUrl),
    );
    final db = AppDatabase.forTesting(
      NativeDatabase.memory().interceptWith(reopened),
    );
    addTearDown(db.close);
    final file = await asset(book, 'cover-${'a' * 40}.jpg');
    final removals = PendingBookRemovals(db.bookDao);
    await removals.record(book);

    await removals.retry();
    addTearDown(holder.release);
    expect(await file.exists(), isTrue);
    holder.release();
    await removals.retry();

    expect(await file.exists(), isFalse);
    expect(
      await db.customSelect('SELECT id FROM pending_book_removals').get(),
      isEmpty,
    );
  });

  for (final retry in [true, false]) {
    test('${retry ? '補清' : '過期清理'}等暫存位置時打開書，保留音檔到關書後', () async {
      final book = Book(bookUrl: 'back', origin: 's');
      final file = await asset(book, 'chapters/${'1' * 40}.mp3');
      final paths = _SlowTempPath(root.path);
      PathProviderPlatform.instance = paths;
      final removals = PendingBookRemovals(db.bookDao);
      if (retry) await removals.record(book);

      Future<void> clean() => retry
          ? removals.retry()
          : cleanup.sweep(now: DateTime.now().add(const Duration(days: 2)));
      Future<int> pending() async =>
          (await db.customSelect('SELECT id FROM pending_book_removals').get())
              .length;

      final running = clean();
      await paths.asked.future.timeout(const Duration(seconds: 5));
      final holder = BooksInUse.hold(book.bookUrl);
      addTearDown(holder.release);
      paths.resume.complete();
      await running;
      expect(await file.readAsString(), '保留的內容');
      expect(await pending(), retry ? 1 : 0);
      final temp = await AppStoragePaths.temporaryDir();
      final trash = Directory(p.join(temp.path, 'retired_book_assets'));
      expect(await trash.list().isEmpty, isTrue);

      holder.release();
      await clean();
      expect(await file.exists(), isFalse);
      expect(await pending(), 0);
    });
  }

  for (final manual in [false, true]) {
    test(manual ? '詳情開著時主動移出，照常清理' : '開機才找到的試讀書在清理中又開啟，關書後再收附件', () async {
      final book = Book(
        bookUrl: 'sample',
        origin: 'source',
        isInBookshelf: manual,
      );
      await db.bookDao.upsert(book);
      final cover = await asset(book, 'cover-${'a' * 40}.jpg');
      final picture = await asset(book, 'images/${'1' * 40}');
      final paths = _SlowTempPath(root.path);
      PathProviderPlatform.instance = paths;
      final storage = BookStorageService(
        bookDao: db.bookDao,
        chapterDao: db.chapterDao,
        contentDao: db.readerChapterContentDao,
        downloadDao: db.downloadDao,
      );
      Future<int> pending() async =>
          (await db.customSelect('SELECT id FROM pending_book_removals').get())
              .length;

      final before = manual ? BooksInUse.hold(book.bookUrl) : null;
      final running = manual
          ? storage.removeFromShelf(() => book.bookUrl)
          : storage.discardUnshelvedBooks();
      await paths.asked.future.timeout(const Duration(seconds: 5));
      final holder = before ?? BooksInUse.hold(book.bookUrl);
      addTearDown(holder.release);
      paths.resume.complete();
      await running;

      expect(await cover.exists(), !manual);
      expect(await picture.exists(), !manual);
      expect(await pending(), manual ? 0 : 1);
      holder.release();
      await storage.discardUnshelvedBooks();
      expect(await cover.exists(), isFalse);
      expect(await picture.exists(), isFalse);
      expect(await pending(), 0);
    });
  }

  test('移出沒有附件的書，不讀整個書架的封面', () async {
    final reads = _AfterReadingCovers(() async {});
    final db = AppDatabase.forTesting(
      NativeDatabase.memory().interceptWith(reads),
    );
    addTearDown(db.close);
    final removals = PendingBookRemovals(db.bookDao);
    final book = Book(bookUrl: 'no-files', origin: 's');
    await removals.finish(await removals.record(book));

    expect(reads.work, isNull);
    expect(
      await db.customSelect('SELECT id FROM pending_book_removals').get(),
      isEmpty,
    );
  });

  test('自動補圖成功才回收換下的圖，其他書仍共用時保留', () async {
    final book = Book(bookUrl: 'active', isInBookshelf: true);
    final old = await asset(book, 'cover-picked-${'a' * 40}.png');
    final next = await asset(book, 'cover-${'b' * 40}.png');
    book.coverLocalPath = old.path;
    final changed = book.copyWith()..coverLocalPath = next.path;
    await db.bookDao.upsert(changed);
    await db.bookDao.upsert(Book(bookUrl: 'other', coverLocalPath: old.path));

    await cleanup.replacedCover(book, changed);
    expect(await old.exists(), isTrue);
    await db.bookDao.deleteByUrl('other');
    await cleanup.replacedCover(book, changed);
    expect(await old.exists(), isFalse);
    expect(await next.exists(), isTrue);
  });

  test('回收寫到一半的舊封面，只刪夜讀的暫存檔', () async {
    final book = Book(bookUrl: 'active', isInBookshelf: true);
    await db.bookDao.upsert(book);
    final name = 'cover-picked-${'a' * 40}.png';
    final pending = await asset(book, '$name.123.456.tmp');
    final elsewhere = await asset(book, '.update/$name.123.456.tmp');
    final unknown = await asset(book, 'notes.png.123.456.tmp');
    final original = await asset(book, name);
    await cleanup.sweep();
    expect(await pending.exists(), isTrue);
    await cleanup.sweep(now: DateTime.now().add(const Duration(days: 2)));
    expect(await pending.exists(), isFalse);
    expect(await elsewhere.exists(), isTrue);
    expect(await unknown.exists(), isTrue);
    expect(await original.exists(), isTrue);
  });

  test('舊書附件裡有捷徑時不跟到外面，也不動這份資料夾', () async {
    final book = Book(bookUrl: 'old');
    final file = await asset(book, 'chapters/${'1' * 40}.cbz');
    final outside = await File(p.join(root.path, 'picture'))
        .writeAsString('相片');
    await Link(p.join(file.parent.path, 'link')).create(outside.path);
    await cleanup.sweep(now: DateTime.now().add(const Duration(days: 2)));
    expect(await outside.readAsString(), '相片');
    expect(await file.exists(), isTrue);
  }, skip: Platform.isWindows);

  test('只回收選圖回傳的暫存，保留相簿原圖、同目錄其他檔和沒有存成功的選圖', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final cache = await AppStoragePaths.temporaryDir();
    final album = await Directory(p.join(root.path, 'album')).create();
    final saved = await asset(
      Book(bookUrl: 'book'),
      'custom-cover-${'5' * 40}.jpg',
    );
    final picker = await Directory(
      p.join(cache.path, 'fe31c277-7fc2-4e7b-9797-4b4ddc44aa0d'),
    ).create(recursive: true);
    final picked = await File(p.join(picker.path, 'photo.png'))
        .writeAsString('暫存');
    final other = await File(p.join(picker.path, 'other.jpg'))
        .writeAsString('保留');
    final original = await File(p.join(album.path, 'photo.png'))
        .writeAsString('原圖');
    final book = Book(bookUrl: 'book', customCoverUrl: picked.uri.toString());
    await BookAssetCleanup.releasePickerCopy(picked.path, book);
    expect(await picked.exists(), isTrue);
    book.customCoverLocalPath = saved.path;
    await BookAssetCleanup.releasePickerCopy(picked.path, book);
    expect(await picked.exists(), isFalse);
    expect(await other.exists(), isTrue);
    book.customCoverUrl = original.uri.toString();
    await BookAssetCleanup.releasePickerCopy(original.path, book);
    expect(await original.readAsString(), '原圖');
    expect(await saved.exists(), isTrue);
  });

  test('iPhone 選圖只刪這次回傳的專用暫存，其他檔案留著', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final saved = await asset(
      Book(bookUrl: 'book'),
      'custom-cover-${'7' * 40}.jpg',
    );
    final book = Book(bookUrl: 'book', customCoverLocalPath: saved.path);
    for (final name in [
      'image_picker_${p.basename(root.path)}.jpg',
      '${p.basename(root.path)}.jpg',
    ]) {
      final temp = File(p.join(Directory.systemTemp.path, name));
      await temp.create(exclusive: true);
      addTearDown(() async {
        if (await temp.exists()) await temp.delete();
      });
      book.customCoverUrl = temp.uri.toString();
      await BookAssetCleanup.releasePickerCopy(temp.path, book);
      expect(await temp.exists(), !name.startsWith('image_picker_'));
    }
  });
  test('轉換電子書被關掉，只清過期中間檔，已轉好的正文、索引和更新紀錄保留', () async {
    final book = Book(bookUrl: 'epub', origin: 'local', isInBookshelf: true);
    await db.bookDao.upsert(book);
    final files = [
      for (final name in [
        'epub-text.txt.1000.23.tmp',
        'epub-text.txt.1000.23.tmp.prefix.tmp',
        'epub-text.txt.1000.23.tmp.blank.tmp',
        '.update/epub-chapters.json.1001.3.tmp',
      ])
        await asset(book, name),
    ];
    final keep = [
      for (final name in [
        'epub-text.txt',
        'epub-chapters.json',
        'note.tmp',
        '.update/epub-text.txt',
      ])
        await asset(book, name),
    ];
    await cleanup.sweep();
    for (final file in files) {
      expect(await file.exists(), isTrue);
    }
    await cleanup.sweep(now: DateTime.now().add(const Duration(days: 2)));
    for (final file in files) {
      expect(await file.exists(), isFalse);
    }
    for (final file in keep) {
      expect(await file.exists(), isTrue);
    }
  });
}

import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/constant/book_type.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/database/dao/download_dao.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/download/download_service.dart';
import 'package:night_reader/core/local_book/local_book_service.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/download_task.dart';
import 'package:night_reader/core/source_switch/source_switch_operation_lease.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:night_reader/core/storage/book_cover_storage_service.dart';
import 'package:night_reader/core/storage/book_storage_service.dart';
import 'package:night_reader/core/storage/books_in_use.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import '../../support/path_providers.dart';

final class _FileSystem extends IOOverrides {}

class _BusyFile extends Fake implements File {
  _BusyFile(this.file);
  final File file;
  @override
  String get path => file.path;
  @override
  Future<bool> exists() => file.exists();
  @override
  Future<FileStat> stat() => file.stat();
  @override
  Future<FileSystemEntity> delete({bool recursive = false}) async =>
      throw const FileSystemException('File busy');
}

class _BusyDirectory extends Fake implements Directory {
  _BusyDirectory(this.dir);
  final Directory dir;
  @override
  String get path => dir.path;
  @override
  Directory get parent => dir.parent;
  @override
  Future<bool> exists() => dir.exists();
  @override
  Future<FileStat> stat() => dir.stat();
  @override
  Future<Directory> rename(String newPath) async =>
      throw const FileSystemException('Directory busy');
  @override
  Stream<FileSystemEntity> list({
    bool recursive = false,
    bool followLinks = true,
  }) => dir.list(recursive: recursive, followLinks: followLinks);
  @override
  Future<FileSystemEntity> delete({bool recursive = false}) async =>
      throw const FileSystemException('Directory busy');
}

void main() {
  late AppDatabase db;
  late Directory root;
  late BookDao books;
  late ChapterDao chapters;
  late ReaderChapterContentDao contents;
  late DownloadDao downloads;

  setUp(() async {
    await GetIt.instance.reset();
    root = await Directory.systemTemp.createTemp('book_storage_test');
    PathProviderPlatform.instance = RootPaths(root.path);
    db = AppDatabase.forTesting(NativeDatabase.memory());
    books = BookDao(db);
    chapters = ChapterDao(db);
    contents = ReaderChapterContentDao(db);
    downloads = DownloadDao(db);
  });

  tearDown(() async {
    await db.close();
    await root.delete(recursive: true);
  });

  Future<void> addBook(String url, {required bool onShelf}) async {
    await books.upsert(
      Book(
        bookUrl: url,
        origin: 'https://source.example',
        name: url,
        isInBookshelf: onShelf,
      ),
    );
  }

  Future<void> addChapter(
    String bookUrl, {
    String origin = 'https://source.example',
  }) async {
    final chapterUrl = '$bookUrl/c1';
    await chapters.insertChapters([
      BookChapter(url: chapterUrl, title: '第一章', bookUrl: bookUrl, index: 0),
    ]);
    await contents.saveContent(
      contentKey: ReaderChapterContentDao.contentKey(
        origin: origin,
        bookUrl: bookUrl,
        chapterUrl: chapterUrl,
      ),
      origin: origin,
      bookUrl: bookUrl,
      chapterUrl: chapterUrl,
      chapterIndex: 0,
      content: '正文',
      updatedAt: 1,
    );
  }

  Future<List<String>> contentBooks() async => [
    for (final row in await db.select(db.readerChapterContents).get())
      '${row.origin} ${row.bookUrl}',
  ];

  test('刪書最後一步失敗，原來的書、目錄、正文、下載和已開始的讀寫都保留', () async {
    const url = 'kept';
    await addBook(url, onShelf: true);
    await addChapter(url);
    await downloads.upsert(DownloadTask(bookUrl: url, bookName: '保留'));
    final before = await books.revisionOf(url);
    final book = (await books.getByUrl(url))!;
    await db.customStatement("""
      CREATE TRIGGER deny_delete BEFORE DELETE ON books
      BEGIN SELECT RAISE(ABORT, 'deny_delete'); END
    """);
    final storage = BookStorageService(
      bookDao: books,
      chapterDao: chapters,
      contentDao: contents,
      downloadDao: downloads,
    );
    await expectLater(
      storage.discardBook(book),
      throwsA(predicate((e) => '$e'.contains('deny_delete'))),
    );
    expect(await books.getByUrl(url), isNotNull);
    expect(await chapters.getByBook(url), hasLength(1));
    expect(await contentBooks(), ['https://source.example kept']);
    expect((await downloads.getAll()).single.bookUrl, url);
    expect(await books.revisionOf(url), before);
    await books.writeIfCurrent(
      before,
      () => books.updateProgress(url, 0, '第一章', 31),
    );
    expect((await books.getByUrl(url))!.charOffset, 31);
  });

  test('書已經刪掉、書的資料夾刪不動：照樣算移出了，原檔接著刪', () async {
    AppStoragePaths.useRoots((
      documents: p.join(root.path, 'docs'),
      support: p.join(root.path, 'support'),
      temporary: p.join(root.path, 'temp'),
    ));
    final file = File(
      p.join((await AppStoragePaths.localBooksDir()).path, '夜航.txt'),
    );
    await file.create(recursive: true);
    final book = Book(
      bookUrl: 'local://${file.path}',
      origin: BookType.localOrigin,
      name: '夜航',
      isInBookshelf: true,
    );
    await books.upsert(book);
    final assets = await AppStoragePaths.bookAssetDir(
      BookCoverStorageService.bookStorageKey(book),
      ensureExists: true,
    );
    final storage = BookStorageService(bookDao: books, chapterDao: chapters);

    final files = IOOverrides.current ?? _FileSystem();
    await IOOverrides.runZoned(
      () => storage.removeFromShelf(() => book.bookUrl),
      createDirectory: (path) => path == assets.path
          ? _BusyDirectory(assets)
          : files.createDirectory(path),
    );

    expect(await books.getAll(), isEmpty);
    expect(await file.exists(), isFalse);
    expect(await assets.exists(), isTrue);
  });

  group('移出後補清', () {
    late Book book;
    late File copy;
    late File cover;
    Future<void> reopen() async {
      await db.close();
      db = AppDatabase.forTesting(
        NativeDatabase(File(p.join(root.path, 'db'))),
      );
      books = BookDao(db);
      chapters = ChapterDao(db);
    }

    BookStorageService service() =>
        BookStorageService(bookDao: books, chapterDao: chapters);

    Future<void> removeWhileBusy() {
      final files = IOOverrides.current ?? _FileSystem();
      // 在換掉之前取得，不然又會繞回替身。
      final assets = cover.parent;
      return IOOverrides.runZoned(
        () => service().removeFromShelf(() => book.bookUrl),
        createDirectory: (path) => path == assets.path
            ? _BusyDirectory(assets)
            : files.createDirectory(path),
        createFile: (path) =>
            path == copy.path ? _BusyFile(copy) : files.createFile(path),
      );
    }

    setUp(() async {
      AppStoragePaths.useRoots((
        documents: p.join(root.path, 'docs'),
        support: p.join(root.path, 'support'),
        temporary: p.join(root.path, 'temp'),
      ));
      await reopen();
      copy = File(
        p.join(
          (await AppStoragePaths.localBooksDir(ensureExists: true)).path,
          '甲.txt',
        ),
      );
      await copy.writeAsString('原來的書');
      book = Book(
        bookUrl: 'local://${copy.path}',
        origin: BookType.localOrigin,
        isInBookshelf: true,
      );
      final assets = await AppStoragePaths.bookAssetDir(
        BookCoverStorageService.bookStorageKey(book),
        ensureExists: true,
      );
      cover = File(p.join(assets.path, 'cover.jpg'));
      await cover.writeAsString('封面');
      await books.upsert(book);
    });

    test('移出成功但檔案被占用，重開後刪掉副本和附件，重複清理不再刪同名新檔', () async {
      await removeWhileBusy();
      expect(await books.getAll(), isEmpty);
      expect(await copy.exists(), isTrue);
      expect(await cover.exists(), isTrue);
      await reopen();
      await service().discardUnshelvedBooks();
      expect(await copy.exists(), isFalse);
      expect(await cover.exists(), isFalse);
      await copy.writeAsString('新檔');
      await service().discardUnshelvedBooks();
      expect(await copy.readAsString(), '新檔');
    });

    for (final changed in [true, false]) {
      test(
        changed ? '移出漫畫後原地改寫一話，重開時只補刪沒有變動的話' : '移出漫畫遇到檔案被占用，重開能逐一補刪並移除空資料夾',
        () async {
          final folder = await Directory(p.join(copy.parent.path, '漫畫'))
              .create();
          final first = await File(p.join(folder.path, '${'1' * 64}.cbz'))
              .writeAsString('舊內容');
          final second = await File(p.join(folder.path, '${'2' * 64}.cbz'))
              .writeAsString('第二話');
          final comic = book.copyWith(
            bookUrl: 'local://${folder.path}',
            type: BookType.image,
          );
          await books.upsert(comic);
          final files = IOOverrides.current ?? _FileSystem();
          await IOOverrides.runZoned(
            () => service().removeFromShelf(() => comic.bookUrl),
            createDirectory: (path) => path == folder.path
                ? _BusyDirectory(folder)
                : files.createDirectory(path),
            createFile: (path) => path == first.path
                ? _BusyFile(first)
                : path == second.path
                ? _BusyFile(second)
                : files.createFile(path),
          );
          expect(await books.getByUrl(comic.bookUrl), isNull);
          expect(await first.exists(), isTrue);
          expect(await second.exists(), isTrue);
          if (changed) {
            final rootTime = await folder.stat();
            await first.writeAsString('新內容');
            await first.setLastModified(
              rootTime.modified.add(const Duration(seconds: 10)),
            );
            expect((await folder.stat()).modified, rootTime.modified);
          }
          await reopen();
          await service().discardUnshelvedBooks();
          expect(await second.exists(), isFalse);
          expect(await folder.exists(), changed);
          if (changed) expect(await first.readAsString(), '新內容');
          expect(
            await db.customSelect('SELECT * FROM pending_book_removals').get(),
            isEmpty,
          );
        },
      );
    }

    test('移出本機漫畫不沿捷徑，也不會刪掉未經匯入的檔案', () async {
      final dir = await Directory(p.join(copy.parent.path, '漫畫')).create();
      final foreign = await File(p.join(dir.path, '讀者備註.txt'))
          .writeAsString('要保留');
      final link = await Link(p.join(dir.path, '${'a' * 64}.cbz'))
          .create(copy.path);
      final chapter = await File(p.join(dir.path, '${'b' * 64}.cbz'))
          .writeAsString('一話');
      final comic = book.copyWith(
        bookUrl: 'local://${dir.path}',
        type: BookType.image,
      );
      await books.upsert(comic);
      await service().removeFromShelf(() => comic.bookUrl);
      await service().discardUnshelvedBooks();
      expect(await foreign.readAsString(), '要保留');
      expect(await link.exists(), isTrue);
      expect(await copy.exists(), isTrue);
      expect(await chapter.exists(), isFalse);
    }, skip: Platform.isWindows);

    test('重試時正在匯入同檔，並重新加入書架，保留附件和副本', () async {
      await removeWhileBusy();
      await reopen();
      final owner = Object();
      await LocalBookService.claimPlace(copy.path, owner);
      try {
        await service().discardUnshelvedBooks();
        expect(await copy.exists(), isTrue);
        expect(await cover.exists(), isTrue);
        await books.upsert(book);
      } finally {
        LocalBookService.releasePlaces(owner);
      }
      await service().discardUnshelvedBooks();
      expect(await copy.exists(), isTrue);
      expect(await cover.exists(), isTrue);
    });

    test('別本書正在使用舊封面，舊副本又被換掉，都不能刪', () async {
      await removeWhileBusy();
      await copy.writeAsString('換了檔案，原來的路徑');
      await books.upsert(
        Book(
          bookUrl: 'other',
          customCoverLocalPath: cover.path,
          isInBookshelf: true,
        ),
      );
      await service().discardUnshelvedBooks();
      expect(await copy.exists(), isTrue);
      expect(await cover.exists(), isTrue);
    });

    test('補清遇到正在開的書，關書後再清', () async {
      await removeWhileBusy();
      final held = BooksInUse.hold(book.bookUrl);
      try {
        await service().discardUnshelvedBooks();
        expect(await copy.exists(), isTrue);
      } finally {
        held.release();
      }
      await service().discardUnshelvedBooks();
      expect(await copy.exists(), isFalse);
    });

    test('舊版書指到外部原檔或經過資料夾捷徑，不碰使用者的檔案', () async {
      final outside = await File(p.join(root.path, '外部.txt'))
          .writeAsString('我的原檔');
      final link = Link(p.join(copy.parent.path, '捷徑'));
      await link.create(root.path);
      for (final path in [outside.path, p.join(link.path, '外部.txt')]) {
        final old = book.copyWith(bookUrl: 'local://$path');
        await books.upsert(old);
        await service().removeFromShelf(() => old.bookUrl);
        await service().discardUnshelvedBooks();
        expect(await outside.exists(), isTrue);
      }
    }, skip: Platform.isWindows);

    test('書的本機副本也可能是另一筆舊紀錄的原檔，最後一本移除才刪', () async {
      final other = book.copyWith(bookUrl: copy.path);
      await books.upsert(other);
      await service().discardBook(book);
      expect(await copy.exists(), isTrue);
      await service().discardBook(other);
      expect(await copy.exists(), isFalse);
    });
  });

  test('正要移出時書剛好換了網址：移出換過去的那一本', () async {
    await addBook('old', onShelf: true);
    await addChapter('old');
    var current = 'old';
    final storage = _BeforeDiscard(books, chapters, () async {
      if (current == 'new') return;
      await books.deleteByUrl('old');
      await addBook('new', onShelf: true);
      current = 'new';
    });

    await storage.removeFromShelf(() => current);

    expect(await books.getAll(), isEmpty);
  });

  test('書一直移不掉：丟出錯誤，不當成移出了', () async {
    await addBook('busy', onShelf: true);
    final storage = _NeverDiscards(books, chapters);

    await expectLater(
      storage.removeFromShelf(() => 'busy'),
      throwsA(isA<BookNotRemovedException>()),
    );

    expect(await books.getByUrl('busy'), isNotNull);
  });

  test('books off the shelf are discarded with their chapters, content and '
      'downloads; data of no shelf book goes too, open books stay', () async {
    await addBook('shelf', onShelf: true);
    await addChapter('shelf');
    // 換過書源前留下的正文：鍵含舊書源網址，再也讀不到。
    await addChapter('shelf', origin: 'https://old-source.example');
    await addBook('preview', onShelf: false);
    await addChapter('preview');
    await downloads.upsert(DownloadTask(bookUrl: 'preview', bookName: '暫存'));
    // 書早就不在資料庫裡，正文、目錄與下載任務還在。
    await addChapter('gone');
    await downloads.upsert(DownloadTask(bookUrl: 'gone', bookName: '已刪'));
    // 正在書籍詳情或閱讀器裡開著的試讀。
    await addBook('open', onShelf: false);
    await addChapter('open');
    final open = BooksInUse.hold('open');
    addTearDown(open.release);

    await BookStorageService(
      bookDao: books,
      chapterDao: chapters,
      contentDao: contents,
      downloadDao: downloads,
    ).discardUnshelvedBooks();

    expect(
      (await books.getAll()).map((book) => book.bookUrl),
      unorderedEquals(['shelf', 'open']),
    );
    expect(
      await contentBooks(),
      unorderedEquals([
        'https://source.example shelf',
        'https://source.example open',
      ]),
    );
    expect(await chapters.getByBook('shelf'), hasLength(1));
    expect(await chapters.getByBook('open'), hasLength(1));
    expect(await chapters.getByBook('preview'), isEmpty);
    expect(await chapters.getByBook('gone'), isEmpty);
    expect(await downloads.getAll(), isEmpty);
  });

  test('沒有書源的書在書架上，清理不刪它的正文', () async {
    await books.upsert(
      Book(bookUrl: 'sourceless', origin: '', name: '甲', isInBookshelf: true),
    );
    await addChapter('sourceless', origin: '');
    await addChapter('sourceless', origin: 'https://old-source.example');

    await BookStorageService(
      bookDao: books,
      chapterDao: chapters,
      contentDao: contents,
      downloadDao: downloads,
    ).discardUnshelvedBooks();

    expect(await contentBooks(), [' sourceless']);
    expect(await chapters.getByBook('sourceless'), hasLength(1));
  });

  // 開 App 清理還在跑，讀者就把書加進書架並開始下載。
  test('清理途中剛加入書架的書，下載任務留著，沒有書的任務照樣拿掉', () async {
    await downloads.upsert(DownloadTask(bookUrl: 'gone', bookName: '已刪'));
    for (final read in [1, 2]) {
      await BookStorageService(
        bookDao: books,
        chapterDao: chapters,
        contentDao: contents,
        downloadDao: _JoinBeforeRead(db, read, 'joined$read'),
      ).discardUnshelvedBooks();
      expect(
        (await downloads.getAll()).map((task) => task.bookUrl),
        contains('joined$read'),
      );
    }
    expect(
      (await downloads.getAll()).map((task) => task.bookUrl),
      isNot(contains('gone')),
    );
  });

  test('停下沒有書的下載時，那本書正好加入書架：任務留著繼續下載', () async {
    await downloads.upsert(DownloadTask(bookUrl: 'late', bookName: '乙'));
    final service = _JoinWhileStopping(db, 'late');

    await BookStorageService(
      bookDao: books,
      chapterDao: chapters,
      contentDao: contents,
      downloadDao: downloads,
      downloadService: service,
    ).discardUnshelvedBooks();

    expect((await downloads.getAll()).single.bookUrl, 'late');
    expect(service.released, isTrue);
  });
}

/// 清理讀下載佇列的前（[order] 為 1）或後（2），[url] 加入書架並排入下載。
class _JoinBeforeRead extends DownloadDao {
  _JoinBeforeRead(super.db, this.order, this.url);

  final int order;
  final String url;

  Future<void> _join() async {
    await attachedDatabase.bookDao.upsert(
      Book(
        bookUrl: url,
        origin: 'https://source.example',
        name: url,
        isInBookshelf: true,
      ),
    );
    await upsert(DownloadTask(bookUrl: url, bookName: url));
  }

  @override
  Future<List<DownloadTask>> getAll() async {
    if (order == 1) await _join();
    final tasks = await super.getAll();
    if (order == 2) await _join();
    return tasks;
  }
}

/// 等下載停住的期間 [url] 加入書架。
class _JoinWhileStopping extends Fake implements DownloadService {
  _JoinWhileStopping(this.db, this.url);

  final AppDatabase db;
  final String url;
  bool released = false;

  @override
  Future<SourceSwitchOperationLease> quiesceForSourceSwitch(Book book) async {
    await db.bookDao.upsert(
      Book(
        bookUrl: url,
        origin: 'https://source.example',
        name: url,
        isInBookshelf: true,
      ),
    );
    return _Lease(this, book.bookUrl);
  }

  @override
  Future<void> retireBook(String bookUrl) async {
    await quiesceForSourceSwitch(Book(bookUrl: bookUrl));
    await db.downloadDao.deleteByUrl(bookUrl);
  }
}

class _Lease implements SourceSwitchOperationLease {
  _Lease(this.service, this.url);

  final _JoinWhileStopping service;
  final String url;

  @override
  Future<void> retireInTransaction(AppDatabase db) =>
      db.downloadDao.deleteByUrl(url);

  @override
  void committed() {}

  @override
  void rolledBack() => service.released = true;
}

/// 查到書之後、刪之前先做 [before]。
class _BeforeDiscard extends BookStorageService {
  _BeforeDiscard(BookDao books, ChapterDao chapters, this.before)
    : super(bookDao: books, chapterDao: chapters);

  final Future<void> Function() before;

  @override
  Future<bool> discardBook(
    Book book, {
    bool Function(Book stored)? keepIf,
  }) async {
    await before();
    return super.discardBook(book, keepIf: keepIf);
  }
}

/// 每次要刪時書都剛好換了一本。
class _NeverDiscards extends BookStorageService {
  _NeverDiscards(BookDao books, ChapterDao chapters)
    : super(bookDao: books, chapterDao: chapters);

  @override
  Future<bool> discardBook(
    Book book, {
    bool Function(Book stored)? keepIf,
  }) async => false;
}

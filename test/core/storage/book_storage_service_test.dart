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
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/download_task.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:night_reader/core/storage/book_cover_storage_service.dart';
import 'package:night_reader/core/storage/book_storage_service.dart';
import 'package:night_reader/core/storage/books_in_use.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.root);

  final String root;

  @override
  Future<String?> getApplicationDocumentsPath() async => p.join(root, 'docs');

  @override
  Future<String?> getApplicationSupportPath() async => p.join(root, 'support');

  @override
  Future<String?> getTemporaryPath() async => p.join(root, 'temp');
}

/// 書的資料夾刪不掉（檔案被占用、刪的途中又寫進新檔）。
class _AssetsStuck implements BookCoverStorageService {
  @override
  Future<void> deleteBookAssets(Book book) async =>
      throw const FileSystemException('Directory not empty');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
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
    PathProviderPlatform.instance = _Paths(root.path);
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
    final storage = BookStorageService(
      bookDao: books,
      chapterDao: chapters,
      coverStorage: _AssetsStuck(),
    );

    await storage.removeFromShelf(() => book.bookUrl);

    expect(await books.getAll(), isEmpty);
    expect(await file.exists(), isFalse);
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

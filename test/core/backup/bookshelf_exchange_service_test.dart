import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/backup/bookshelf_exchange_service.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/reading/bookmark.dart';
import 'package:night_reader/core/models/book/reader_chapter_content.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source/book_source_service.dart';
import 'package:night_reader/core/download/download_executor.dart';
import 'package:night_reader/core/network/network_service.dart';
import 'package:night_reader/core/storage/book_illustration_storage.dart';

import '../../support/temp_roots.dart';

/// 照書名、作者搜得到的書：每個書源各自有哪幾本（書名、作者）。
class _Library extends BookSourceService {
  _Library(this.books);

  final Map<String, List<(String, String)>> books;
  final searched = <String>[];

  @override
  Future<List<SearchBook>> preciseSearch(
    BookSource source,
    String name,
    String author, {
    CancelToken? cancelToken,
  }) async {
    searched.add('${source.bookSourceUrl} $name');
    return [
      for (final (bookName, bookAuthor) in books[source.bookSourceUrl] ?? [])
        if (bookName == name && bookAuthor == author)
          SearchBook(
            bookUrl: '${source.bookSourceUrl}/$name',
            name: name,
            author: author,
            origin: source.bookSourceUrl,
            originName: source.bookSourceName,
          ),
    ];
  }

  @override
  Future<Book> getBookInfo(
    BookSource source,
    Book book, {
    CancelToken? cancelToken,
  }) async => book.copyWith(intro: '${source.bookSourceName}的簡介');
}

/// 夜讀匯出的書架檔，沒帶書源。
String _shelfFile({
  required List<Object?> books,
  required List<Object?> chapters,
  required List<Object?> contents,
}) => jsonEncode({
  'kind': 'night_reader.bookshelf',
  'version': 1,
  'books': books,
  'chapters': chapters,
  'chapterContents': contents,
  'sources': [],
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  const origin = 'https://shelf-file.example';
  const url = '$origin/book/1';

  Future<void> openPhone() async {
    await GetIt.instance.reset();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    await NetworkService().init(ephemeral: true);
    GetIt.instance
      ..registerSingleton<BookDao>(BookDao(db))
      ..registerSingleton<ChapterDao>(ChapterDao(db))
      ..registerSingleton<BookSourceDao>(BookSourceDao(db))
      ..registerSingleton<ReaderChapterContentDao>(ReaderChapterContentDao(db))
      ..registerSingleton<NetworkService>(NetworkService());
  }

  setUp(openPhone);

  tearDown(() async {
    await db.close();
    await GetIt.instance.reset();
  });

  String key(int chapter) => ReaderChapterContentDao.contentKey(
    origin: origin,
    bookUrl: url,
    chapterUrl: '$url/$chapter',
  );

  List<BookChapter> toc(List<String> titles) => [
    for (final (i, title) in titles.indexed)
      BookChapter(url: '$url/$i', title: title, bookUrl: url, index: i),
  ];

  test(
    'a book already on this shelf keeps its progress, group, cover, '
    'chapters and downloaded text when a bookshelf file has it too',
    () async {
      final books = BookDao(db);
      final contents = ReaderChapterContentDao(db);
      await books.upsert(
        Book(
          bookUrl: url,
          origin: origin,
          name: '夜航',
          isInBookshelf: true,
          chapterIndex: 5,
          durChapterTitle: '第五章',
          group: 4,
          customCoverUrl: 'https://img.example/mine.jpg',
        ),
      );
      await ChapterDao(db)
          .insertChapters(toc(['序', '一', '二', '三', '四', '第五章', '第六章']));
      await contents.saveContent(
        contentKey: key(3),
        origin: origin,
        bookUrl: url,
        chapterUrl: '$url/3',
        chapterIndex: 3,
        content: '已下載的第三章',
        updatedAt: 1,
      );
      // 另一台很久以前匯出的書架檔：讀到第 1 章、第 3 章是抓失敗的紀錄。
      final file = _shelfFile(
        books: [
          Book(
            bookUrl: url,
            origin: origin,
            name: '夜航',
            isInBookshelf: true,
            chapterIndex: 1,
            durChapterTitle: '一',
          ).toJson(),
        ],
        chapters: [
          for (final c in toc(['序', '一', '二', '三'])) c.toJson(),
        ],
        contents: [
          ReaderChapterContentEntry(
            contentKey: key(3),
            origin: origin,
            bookUrl: url,
            chapterUrl: '$url/3',
            chapterIndex: 3,
            status: ReaderChapterContentStatus.failed,
            failureMessage: '抓不到',
            updatedAt: 2,
          ).toJson(),
        ],
      );

      final result = await BookshelfExchangeService().importFromText(file);

      expect(result.summary, '1 本已經在書架上，照這台的留著');
      final book = (await books.getByUrl(url))!;
      expect(book.chapterIndex, 5);
      expect(book.group, 4);
      expect(book.customCoverUrl, 'https://img.example/mine.jpg');
      expect(await ChapterDao(db).titlesByBook(url), hasLength(7));
      expect(await contents.hasReadyContent(contentKey: key(3)), isTrue);
    },
  );

  test('a new book from the file joins the shelf with its chapters and only '
      'its downloaded text', () async {
    final file = _shelfFile(
      books: [
        Book(
          bookUrl: url,
          origin: origin,
          name: '夜航',
          chapterIndex: 1,
        ).toJson(),
      ],
      chapters: [
        for (final c in toc(['序', '一'])) c.toJson(),
      ],
      contents: [
        for (final (i, status) in [
          ReaderChapterContentStatus.ready,
          ReaderChapterContentStatus.failed,
        ].indexed)
          ReaderChapterContentEntry(
            contentKey: key(i),
            origin: origin,
            bookUrl: url,
            chapterUrl: '$url/$i',
            chapterIndex: i,
            status: status,
            content: status == ReaderChapterContentStatus.ready ? '序文' : null,
            updatedAt: 1,
          ).toJson(),
      ],
    );

    await BookshelfExchangeService().importFromText(file);

    final book = (await BookDao(db).getByUrl(url))!;
    expect(book.isInBookshelf, isTrue);
    expect(book.chapterIndex, 1);
    expect(await ChapterDao(db).titlesByBook(url), ['序', '一']);
    final contents = ReaderChapterContentDao(db);
    expect(await contents.hasReadyContent(contentKey: key(0)), isTrue);
    expect(
      await contents.getEntriesByBookUrls([url]),
      hasLength(1),
      reason: '抓失敗的紀錄不寫進來',
    );
  });

  String fileWith(Book book, List<String> titles) => _shelfFile(
    books: [book.toJson()],
    chapters: [for (final c in toc(titles)) c.toJson()],
    contents: [],
  );

  test('a book on this shelf without a TOC gets the file\'s', () async {
    await BookDao(db).upsert(
      Book(bookUrl: url, origin: origin, name: '夜航', isInBookshelf: true),
    );

    await BookshelfExchangeService().importFromText(
      fileWith(Book(bookUrl: url, origin: origin, name: '夜航'), ['序', '一']),
    );

    expect(await ChapterDao(db).titlesByBook(url), ['序', '一']);
  });

  test('a book only opened in its details here (not on the shelf) joins the '
      'shelf with the file\'s progress and TOC together', () async {
    await BookDao(
      db,
    ).upsert(Book(bookUrl: url, origin: origin, name: '夜航', chapterIndex: 0));
    await ChapterDao(db).insertChapters(toc(['甲', '乙', '丙', '丁']));

    await BookshelfExchangeService().importFromText(
      fileWith(
        Book(
          bookUrl: url,
          origin: origin,
          name: '夜航',
          chapterIndex: 2,
          durChapterTitle: '二',
        ),
        ['序', '一', '二'],
      ),
    );

    final book = (await BookDao(db).getByUrl(url))!;
    expect(book.isInBookshelf, isTrue);
    expect(book.chapterIndex, 2);
    expect(await ChapterDao(db).titlesByBook(url), ['序', '一', '二']);
  });

  test('已在架上的書補目錄，照本機的反轉設定重新編號，插章後仍續讀原章', () async {
    await db.bookDao.upsert(
      Book(
        bookUrl: url,
        origin: origin,
        name: '書',
        isInBookshelf: true,
        chapterIndex: 1,
        durChapterTitle: '二',
        charOffset: 42,
        progressTime: 300,
        durChapterTime: 400,
        readConfig: ReadConfig(reverseToc: true),
      ),
    );
    final file = fileWith(Book(bookUrl: url, origin: origin, name: '書'), [
      '二',
      '一',
      '序',
    ]);
    final result = await BookshelfExchangeService().importFromText(file);

    expect(result.chapters, 3);
    expect(await db.chapterDao.titlesByBook(url), ['序', '一', '二']);
    final saved = (await db.bookDao.getByUrl(url))!;
    expect(saved.getReverseToc(), isTrue);
    expect(saved.chapterIndex, 2);
    expect(saved.charOffset, 42);
    expect(saved.progressTime, 300);
    expect(saved.durChapterTime, 400);
  });

  test('匯入沒帶目錄的書，既有章節照新設定翻轉並按章名續讀，舊書籤保留原方向', () async {
    final old = Book(bookUrl: url, origin: origin, name: '書');
    await db.bookDao.upsert(old);
    await db.chapterDao.insertChapters(toc(['四', '三', '二', '一']));
    await db.bookmarkDao.upsertAll([
      Bookmark(id: 1, bookName: '書', chapterIndex: 2),
    ]);
    final incoming = old.copyWith(
      readConfig: ReadConfig(reverseToc: true),
      chapterIndex: 0,
      durChapterTitle: '二',
      charOffset: 10,
    );
    await BookshelfExchangeService().importFromText(fileWith(incoming, []));
    expect(await db.chapterDao.titlesByBook(url), ['一', '二', '三', '四']);
    final saved = (await db.bookDao.getByUrl(url))!;
    expect(saved.getReverseToc(), isTrue);
    expect(saved.chapterIndex, 1);
    expect(saved.charOffset, 10);
    expect((await db.bookmarkDao.getAll()).single.tocReversed, isFalse);
  });

  test('匯入取代暫存書後，之前開著的詳情不能寫回舊書', () async {
    final old = Book(bookUrl: url, origin: origin, name: '舊資料');
    await db.bookDao.upsert(old);
    final revision = await db.bookDao.revisionOf(url);
    await BookshelfExchangeService().importFromText(
      fileWith(old.copyWith(name: '新資料'), ['第一章']),
    );

    await db.bookDao.writeIfCurrent(revision, () => db.bookDao.upsert(old));
    expect((await db.bookDao.getByUrl(url))!.name, '新資料');
  });

  test('匯入目錄失敗時，書與舊目錄一起保留，可以再匯入', () async {
    final old = Book(bookUrl: url, origin: origin, name: '舊資料');
    await db.bookDao.upsert(old);
    await db.chapterDao.insertChapters(toc(['原本的章']));
    final revision = await db.bookDao.revisionOf(url);
    final file = fileWith(old.copyWith(name: '新資料'), ['第一章', '第二章']);
    await db.customStatement("""
      CREATE TEMP TRIGGER reject_toc BEFORE INSERT ON chapters
      WHEN NEW.title = '第二章'
      BEGIN SELECT RAISE(ABORT, 'reject_toc'); END
    """);
    final service = BookshelfExchangeService();
    await expectLater(
      service.importFromText(file),
      throwsA(predicate((e) => e.toString().contains('reject_toc'))),
    );
    expect((await db.bookDao.getByUrl(url))!.name, '舊資料');
    expect(await db.chapterDao.titlesByBook(url), ['原本的章']);
    expect(await db.bookDao.revisionOf(url), revision);

    await db.customStatement('DROP TRIGGER reject_toc');
    final result = await service.importFromText(file);
    expect(result.books, 1);
    expect(await db.chapterDao.titlesByBook(url), ['第一章', '第二章']);
  });

  test('舊版只有章節的檔案仍能匯入', () async {
    final result = await BookshelfExchangeService().importFromText(
      jsonEncode([
        for (final c in toc(['序', '一'])) c.toJson(),
      ]),
    );
    expect(result.books, 0);
    expect(result.chapters, 2);
    expect(await db.chapterDao.titlesByBook(url), ['序', '一']);
  });

  test('書架檔裡只有空白的章節不當成已下載的正文', () async {
    await useTempRoots();
    ReaderChapterContentEntry entry(int i, String text) =>
        ReaderChapterContentEntry(
          contentKey: key(i),
          origin: origin,
          bookUrl: url,
          chapterUrl: '$url/$i',
          chapterIndex: i,
          status: ReaderChapterContentStatus.ready,
          content: text,
          updatedAt: 1,
        );

    await BookshelfExchangeService().importFromText(
      _shelfFile(
        books: [Book(bookUrl: url, origin: origin, name: '甲').toJson()],
        chapters: [
          for (final c in toc(['一', '二'])) c.toJson(),
        ],
        contents: [entry(0, ' \u3000\n').toJson(), entry(1, '正文').toJson()],
      ),
    );

    final dao = ReaderChapterContentDao(db);
    expect(await dao.getEntry(contentKey: key(0)), isNull);
    expect(await dao.getContent(contentKey: key(1)), '正文');
  });

  // 書架檔帶正文、不帶圖檔：有插圖的書要排插圖補抓，離線才看得到圖。
  test('text with illustrations from the file is marked for the shelf '
      'download to fetch its pictures', () async {
    await useTempRoots();
    final book = Book(bookUrl: url, origin: origin, name: '有圖');
    ReaderChapterContentEntry entry(int i, String text) =>
        ReaderChapterContentEntry(
          contentKey: key(i),
          origin: origin,
          bookUrl: url,
          chapterUrl: '$url/$i',
          chapterIndex: i,
          status: ReaderChapterContentStatus.ready,
          content: text,
          updatedAt: 1,
        );
    final file = _shelfFile(
      books: [book.toJson()],
      chapters: [
        for (final c in toc(['一', '二'])) c.toJson(),
      ],
      contents: [
        entry(0, '前文\n<img src="https://i.example/1.png">\n後文').toJson(),
        entry(1, '沒有圖').toJson(),
      ],
    );

    await BookshelfExchangeService().importFromText(file);

    expect(await BookIllustrationStorage.isUnfetched(book), isTrue);
    // 書架檔是別台做的：補抓插圖只對書源同一個網站帶登入資料。
    expect(await BookIllustrationStorage.isFromSource(book), isFalse);
    expect(await chaptersWithUntriedIllustrations(book), {'$url/0'});

    // 之後別的來源再留記號，外來的記號不會被洗掉。
    await BookIllustrationStorage.markUnfetched(book);
    expect(await BookIllustrationStorage.isFromSource(book), isFalse);

    // 都試過了：兩個記號一起刪掉。
    await File(
      BookIllustrationStorage.missingPathFor(
        await BookIllustrationStorage.dirFor(book),
        'https://i.example/1.png',
      ),
    ).create(recursive: true);
    expect(await chaptersWithUntriedIllustrations(book), isEmpty);
    expect(await BookIllustrationStorage.isUnfetched(book), isFalse);
    expect(await BookIllustrationStorage.isFromSource(book), isTrue);
  });

  test('書架匯出算進中文和跳脫字元，超出一個位元組保留舊檔且不留半成品', () async {
    await useTempRoots();
    final book = Book(
      bookUrl: url,
      origin: origin,
      name: '日記 "一"',
      isInBookshelf: true,
    );
    await BookDao(db).upsert(book);
    await ChapterDao(db).insertChapters(toc(['序']));
    await ReaderChapterContentDao(db).saveContent(
      contentKey: key(0),
      origin: origin,
      bookUrl: url,
      chapterUrl: '$url/0',
      chapterIndex: 0,
      content: '起點\n「內容」\\\u0000🌏' * 5000,
      updatedAt: 1,
    );
    final service = BookshelfExchangeService();
    final file = await service.exportBookshelf();
    final bytes = await file.readAsBytes();
    expect(bytes.length, greaterThan(utf8.decode(bytes).length));
    final exact = await service.exportBookshelf(maxBytes: bytes.length);
    expect(await exact.readAsBytes(), bytes);

    final previous = await service.exportBookshelf(books: const []);
    expect(jsonDecode(await previous.readAsString()), isEmpty);
    final before = await previous.readAsBytes();
    for (final limit in [bytes.length - 1, bytes.length ~/ 2, 64]) {
      await expectLater(
        service.exportBookshelf(maxBytes: limit),
        throwsA(isA<ResourceLimitException>()),
      );
      expect(await previous.readAsBytes(), before);
      expect(await previous.parent.list().map((e) => e.path).toList(), [
        previous.path,
      ]);
    }
  });

  test('跨多批的目錄和正文都能讀回，只帶本書同來源的已下載正文', () async {
    await useTempRoots();
    const count = 513;
    final chapters = toc([for (var i = 0; i < count; i++) '第$i 章']);
    await BookDao(db).upsert(
      Book(bookUrl: url, origin: origin, name: '甲', isInBookshelf: true),
    );
    await ChapterDao(db).insertChapters(chapters);
    final contents = ReaderChapterContentDao(db);
    await db.transaction(() async {
      for (var i = 0; i < count + 3; i++) {
        await contents.saveContent(
          contentKey: key(i),
          origin: i == count ? '$origin/別的來源' : origin,
          bookUrl: i == count + 1 ? '$url/別本書' : url,
          chapterUrl: '$url/$i',
          chapterIndex: i,
          status: i == count + 2
              ? ReaderChapterContentStatus.failed
              : ReaderChapterContentStatus.ready,
          content: '第$i 段 ' * 500,
          updatedAt: i + 1,
        );
      }
    });
    final file = await BookshelfExchangeService().exportBookshelf();
    final saved = (await BookshelfExchangeService.parse(
      await file.readAsString(),
    ))!;
    expect(saved.chapters.map((c) => c.title), chapters.map((c) => c.title));
    expect(saved.contents, hasLength(count));
    expect(
      saved.contents.map((e) => e.contentKey),
      unorderedEquals(List.generate(count, key)),
    );
    for (final entry in saved.contents) {
      expect(entry.content, '第${entry.chapterIndex} 段 ' * 500);
    }
  });

  group('和 Legado 互通（K11）', () {
    BookSource source(String url, {int order = 0, bool enabled = true}) =>
        BookSource(
          bookSourceUrl: url,
          bookSourceName: url.split('//').last,
          enabled: enabled,
          customOrder: order,
        );

    test('匯出的書架是 Legado 讀得懂的陣列：每本有書名、作者、簡介，夜讀自己的'
        '目錄、正文與書源跟著那本書', () async {
      await BookSourceDao(db).upsert(source(origin));
      final book = Book(
        bookUrl: url,
        origin: origin,
        name: '夜航',
        author: '某人',
        intro: '一段簡介',
        isInBookshelf: true,
        chapterIndex: 1,
      );
      await BookDao(db).upsert(book);
      await ChapterDao(db).insertChapters(toc(['序', '一']));
      await ReaderChapterContentDao(db).saveContent(
        contentKey: key(0),
        origin: origin,
        bookUrl: url,
        chapterUrl: '$url/0',
        chapterIndex: 0,
        content: '序文',
        updatedAt: 1,
      );
      await useTempRoots();

      final file = await BookshelfExchangeService().exportBookshelf();
      final exported = jsonDecode(await file.readAsString());

      // Legado `importBookshelfByJson`：一定要是陣列，每一筆讀 name、author。
      expect(exported, isA<List<Object?>>());
      final entry = (exported as List).single as Map<String, dynamic>;
      expect(entry['name'], '夜航');
      expect(entry['author'], '某人');
      expect(entry['intro'], '一段簡介');

      // 夜讀匯回來：書、目錄、正文與書源都在。
      await db.close();
      await openPhone();
      final result = await BookshelfExchangeService().importFromText(
        await file.readAsString(),
      );

      expect(result.books, 1);
      final imported = (await BookDao(db).getByUrl(url))!;
      expect(imported.isInBookshelf, isTrue);
      expect(imported.chapterIndex, 1);
      expect(await ChapterDao(db).titlesByBook(url), ['序', '一']);
      expect(
        await ReaderChapterContentDao(db).hasReadyContent(contentKey: key(0)),
        isTrue,
      );
      expect(await BookSourceDao(db).getByUrl(origin), isNotNull);
    });

    test('Legado 匯出的書架照書名、作者在啟用的書源裡找，加第一個找到的', () async {
      final sources = BookSourceDao(db);
      await sources.upsert(source('https://a.example', order: 2));
      await sources.upsert(source('https://b.example', order: 1));
      await sources.upsert(
        source('https://off.example', order: 0, enabled: false),
      );
      await BookDao(db).upsert(
        Book(
          bookUrl: 'https://mine.example/1',
          origin: 'https://mine.example',
          name: '已在書架',
          author: '甲',
          isInBookshelf: true,
        ),
      );
      final library = _Library({
        'https://a.example': [('夜航', '某人'), ('只在甲', '乙')],
        'https://b.example': [('夜航', '某人')],
        'https://off.example': [('沒啟用', '丙')],
      });
      final progress = <(int, int)>[];

      final result = await BookshelfExchangeService(sourceService: library)
          .importFromText(
            jsonEncode([
              {'name': '夜航', 'author': '某人', 'intro': ''},
              {'name': '只在甲', 'author': '乙', 'intro': null},
              {'name': '已在書架', 'author': '甲', 'intro': ''},
              {'name': '沒啟用', 'author': '丙', 'intro': ''},
              {'name': '', 'author': '無名', 'intro': ''},
            ]),
            onSearchProgress: (done, total) => progress.add((done, total)),
          );

      final shelf = {
        for (final book in await BookDao(db).getInBookshelf()) book.name: book,
      };
      // 兩個書源都有時照書源排序，先加排前面的。
      expect(shelf['夜航']!.origin, 'https://b.example');
      expect(shelf['夜航']!.intro, 'b.example的簡介');
      expect(shelf['只在甲']!.origin, 'https://a.example');
      expect(shelf.keys, unorderedEquals(['夜航', '只在甲', '已在書架']));
      expect(result.books, 2);
      expect(result.alreadyOnShelf, 1);
      expect(result.notFound, ['沒啟用']);
      expect(result.summary, '已匯入 2 本書，1 本已經在書架上，照這台的留著，1 本找不到：沒啟用');
      expect(progress.last, (3, 3));
      expect(
        library.searched.where((s) => s.startsWith('https://off.example')),
        isEmpty,
      );
    });

    test('依書名搜尋得到同網址的書時，保留這台已加入的資料', () async {
      await db.bookSourceDao.upsert(source(origin));
      final local = Book(
        bookUrl: '$origin/新書名',
        origin: origin,
        name: '我改過的書名',
        author: '甲',
        chapterIndex: 8,
        isInBookshelf: true,
      );
      await db.bookDao.upsert(local);
      final library = _Library({
        origin: [('新書名', '甲')],
      });
      final result = await BookshelfExchangeService(sourceService: library)
          .importFromText(
            jsonEncode([
              {'name': '新書名', 'author': '甲'},
            ]),
          );
      expect(result.alreadyOnShelf, 1);
      expect(result.books, 0);
      final saved = (await db.bookDao.getByUrl(local.bookUrl))!;
      expect(saved.name, local.name);
      expect(saved.chapterIndex, 8);
    });

    test('取消時停在兩本之間，找到的留著', () async {
      await BookSourceDao(db).upsert(source('https://a.example'));
      final cancel = CancelToken();
      final library = _Library({
        'https://a.example': [('一', ''), ('二', '')],
      });

      final result = await BookshelfExchangeService(sourceService: library)
          .importFromText(
            jsonEncode([
              {'name': '一', 'author': ''},
              {'name': '二', 'author': ''},
            ]),
            onSearchProgress: (done, _) {
              if (done == 1) cancel.cancel();
            },
            cancelToken: cancel,
          );

      expect(result.books, 1);
      expect((await BookDao(db).getInBookshelf()).map((b) => b.name), ['一']);
    });

    // 從別處拿到的檔：替換規則、書源與其他 JSON 不當成書架，什麼都不寫。
    for (final (label, rows) in [
      (
        '替換規則',
        [
          {'name': '去廣告', 'pattern': '廣告', 'replacement': ''},
        ],
      ),
      (
        '有作者的替換規則',
        [
          {'name': '去廣告', 'author': '某人', 'regex': '廣告'},
        ],
      ),
      (
        '書源',
        [
          {'bookSourceUrl': 'https://s.example', 'bookSourceName': '某站'},
        ],
      ),
      (
        '有書名、作者的書源',
        [
          {'name': '夜航', 'author': '某人', 'bookSourceUrl': 'https://s.example'},
        ],
      ),
      (
        '夾了一筆替換規則的書架',
        [
          {'name': '夜航', 'author': '某人', 'intro': ''},
          {'name': '去廣告', 'author': '', 'pattern': '廣告'},
        ],
      ),
      (
        '舊物件格式裡夾了替換規則',
        {
          'books': [
            {'bookUrl': 'https://s.example/1', 'name': '夜航', 'author': ''},
            {'name': '去廣告', 'author': '', 'pattern': '廣告'},
          ],
        },
      ),
      (
        '書的網址是空的',
        [
          {'bookUrl': null, 'name': '夜航', 'author': '某人'},
        ],
      ),
      (
        '沒有作者欄位',
        [
          {'name': '夜航', 'intro': ''},
        ],
      ),
    ]) {
      test('$label不是書架檔，什麼都不匯入', () async {
        await BookSourceDao(db).upsert(source('https://a.example'));
        final library = _Library({
          'https://a.example': [('夜航', '某人'), ('去廣告', ''), ('去廣告', '某人')],
        });

        final result = await BookshelfExchangeService(sourceService: library)
            .importFromText(jsonEncode(rows));

        expect(result.summary, isNull);
        expect(library.searched, isEmpty);
        expect(await BookDao(db).getInBookshelf(), isEmpty);
        expect(await BookSourceDao(db).getByUrl('https://s.example'), isNull);
      });
    }

    test('匯出不帶這台的東西：本地書只有書名、作者、簡介，網路書不帶本機封面'
        '路徑與書、章節的變數', () async {
      await BookSourceDao(db).upsert(source(origin));
      await BookDao(db).upsert(
        Book(
          bookUrl: url,
          origin: origin,
          name: '夜航',
          author: '某人',
          isInBookshelf: true,
          coverUrl: 'https://img.example/c.jpg',
          coverLocalPath: '/data/本機封面.jpg',
          customCoverUrl: 'file:///sdcard/相簿封面.jpg',
          customCoverLocalPath: '/data/本機自訂封面.jpg',
          variable: '{"書的變數":"1"}',
        ),
      );
      await ChapterDao(db).insertChapters([
        BookChapter(
          url: '$url/0',
          title: '序',
          bookUrl: url,
          variable: '{"章節的變數":"1"}',
        ),
      ]);
      await BookDao(db).upsert(
        Book(
          bookUrl: '/sdcard/本機檔.txt',
          origin: 'local',
          name: '本地',
          author: '某人',
          intro: '原簡介',
          customIntro: '自己寫的簡介',
          isInBookshelf: true,
          coverLocalPath: '/data/本地封面.jpg',
          fileFingerprint: 'abc',
        ),
      );
      await useTempRoots();

      final file = await BookshelfExchangeService().exportBookshelf();
      final text = await file.readAsString();

      for (final local in [
        '本機封面',
        '相簿封面',
        '本機自訂封面',
        '書的變數',
        '章節的變數',
        '本機檔',
        '本地封面',
        'fileFingerprint',
      ]) {
        expect(text, isNot(contains(local)), reason: local);
      }
      final rows = (jsonDecode(text) as List).cast<Map<String, dynamic>>();
      final localRow = rows.singleWhere((row) => row['name'] == '本地');
      // 同 Legado `exportBookshelf`：簡介是顯示的那一份。
      expect(localRow, {'name': '本地', 'author': '某人', 'intro': '自己寫的簡介'});
      final webRow = rows.singleWhere((row) => row['name'] == '夜航');
      expect(webRow['coverUrl'], 'https://img.example/c.jpg');
      expect(webRow['bookUrl'], url);
      expect((webRow['chapters'] as List).single['title'], '序');
    });

    test('同一個書源只匯出一份，匯入時算不重複的書源', () async {
      await BookSourceDao(db).upsert(source(origin));
      for (final i in [1, 2]) {
        await BookDao(db).upsert(
          Book(
            bookUrl: '$origin/book/$i',
            origin: origin,
            name: '書$i',
            isInBookshelf: true,
          ),
        );
      }
      await useTempRoots();

      final file = await BookshelfExchangeService().exportBookshelf();
      final rows = (jsonDecode(await file.readAsString()) as List)
          .cast<Map<String, dynamic>>();

      expect(rows.where((row) => row['source'] != null), hasLength(1));

      // 舊版匯出的檔每本都帶一份同樣的書源；這台已有同一個網址的不換，重複的
      // 也只寫一次。
      final fromFile = source(origin)..lastUpdateTime = 2000;
      final old = [
        for (final row in rows) {...row, 'source': fromFile.toJson()},
      ];
      final result = await BookshelfExchangeService().importFromText(
        jsonEncode(old),
      );
      expect(result.sources, 0);
      expect(result.summary, isNot(contains('個書源')));
    });
  });

  group('書架檔的書源', () {
    BookSource source({
      String name = '這台',
      int type = 0,
      int order = 0,
      bool enabled = true,
      int lastUpdateTime = 0,
      String searchUrl = 'https://mine.example/s',
    }) => BookSource(
      bookSourceUrl: origin,
      bookSourceName: name,
      bookSourceType: type,
      customOrder: order,
      enabled: enabled,
      lastUpdateTime: lastUpdateTime,
      searchUrl: searchUrl,
    );

    // 檔案裡的一本書帶著它的書源。
    String fileWithSource(BookSource source, {int bookType = 0}) => jsonEncode([
      {
        ...Book(
          bookUrl: url,
          origin: origin,
          name: '夜航',
          type: bookType,
        ).toJson(),
        'source': source.toJson(),
      },
    ]);

    test('這台的書源比較新時不換成檔案裡的，新加的書照這台的類型', () async {
      final dao = BookSourceDao(db);
      await dao.upsert(
        source(
          type: BookSourceKind.comic.bookType,
          order: 5,
          enabled: false,
          lastUpdateTime: 2000,
        ),
      );

      final result = await BookshelfExchangeService().importFromText(
        fileWithSource(
          source(
            name: '檔案',
            type: BookSourceKind.novel.bookType,
            order: 9,
            lastUpdateTime: 1000,
            searchUrl: 'https://file.example/s',
          ),
        ),
      );

      final stored = (await dao.getByUrl(origin))!;
      expect(stored.bookSourceName, '這台');
      expect(stored.searchUrl, 'https://mine.example/s');
      expect(stored.enabled, isFalse);
      expect(stored.customOrder, 5);
      expect(stored.bookSourceType, BookSourceKind.comic.bookType);
      expect(
        (await BookDao(db).getByUrl(url))!.bookKind,
        BookSourceKind.comic,
        reason: '新加的書照這台的書源類型',
      );
      expect(result.sources, 0, reason: '書源沒有寫進去，不算匯入');
    });

    test('更新時間一樣時書源也不換', () async {
      final dao = BookSourceDao(db);
      await dao.upsert(source(lastUpdateTime: 1000));

      final result = await BookshelfExchangeService().importFromText(
        fileWithSource(
          source(
            name: '檔案',
            lastUpdateTime: 1000,
            searchUrl: 'https://file.example/s',
          ),
        ),
      );

      expect((await dao.getByUrl(origin))!.bookSourceName, '這台');
      expect(result.sources, 0);
    });

    test('檔案裡的書源比較新時也不換；新加的書照這台的類型', () async {
      final dao = BookSourceDao(db);
      await dao.upsert(
        source(
          type: BookSourceKind.comic.bookType,
          order: 5,
          enabled: false,
          lastUpdateTime: 1000,
        ),
      );

      final result = await BookshelfExchangeService().importFromText(
        fileWithSource(
          source(
            name: '檔案',
            type: BookSourceKind.novel.bookType,
            order: 9,
            lastUpdateTime: 2000,
            searchUrl: 'https://file.example/s',
          ),
          bookType: BookSourceKind.novel.bookType,
        ),
      );

      final stored = (await dao.getByUrl(origin))!;
      expect(stored.bookSourceName, '這台');
      expect(stored.searchUrl, 'https://mine.example/s');
      expect(stored.enabled, isFalse);
      expect(stored.customOrder, 5);
      expect(stored.bookSourceType, BookSourceKind.comic.bookType);
      expect((await BookDao(db).getByUrl(url))!.bookKind, BookSourceKind.comic);
      expect(result.sources, 0);
    });

    test('這台沒有的書源照檔案寫進去', () async {
      final result = await BookshelfExchangeService().importFromText(
        fileWithSource(
          source(
            name: '檔案',
            type: BookSourceKind.comic.bookType,
            order: 3,
            lastUpdateTime: 1000,
          ),
          bookType: BookSourceKind.comic.bookType,
        ),
      );

      final stored = (await BookSourceDao(db).getByUrl(origin))!;
      expect(stored.bookSourceName, '檔案');
      expect(stored.bookSourceType, BookSourceKind.comic.bookType);
      expect(stored.customOrder, 3);
      expect((await BookDao(db).getByUrl(url))!.bookKind, BookSourceKind.comic);
      expect(result.sources, 1);
    });
  });

  group('外來的書架檔', () {
    test('檔案裡的本地書與它的目錄、正文都略過', () async {
      const localUrl = 'local:///另一台/books/本地.txt';
      const chapterUrl = '$localUrl/0';
      final text = jsonEncode([
        {
          ...Book(
            bookUrl: localUrl,
            origin: 'local',
            name: '本地',
            author: '某人',
            isInBookshelf: true,
          ).toJson(),
          'chapters': [
            BookChapter(
              url: chapterUrl,
              title: '第一章',
              bookUrl: localUrl,
              index: 0,
            ).toJson(),
          ],
          'chapterContents': [
            ReaderChapterContentEntry(
              contentKey: ReaderChapterContentDao.contentKey(
                origin: 'local',
                bookUrl: localUrl,
                chapterUrl: chapterUrl,
              ),
              origin: 'local',
              bookUrl: localUrl,
              chapterUrl: chapterUrl,
              chapterIndex: 0,
              status: ReaderChapterContentStatus.ready,
              content: '正文',
              updatedAt: 1,
            ).toJson(),
          ],
        },
      ]);

      final result = await BookshelfExchangeService().importFromText(text);

      expect(result.books, 0);
      expect(result.chapters, 0);
      expect(result.contents, 0);
      expect(await BookDao(db).getByUrl(localUrl), isNull);
      expect(await ChapterDao(db).getByBook(localUrl), isEmpty);
    });

    test('書架檔網址只接受 http、https', () async {
      await expectLater(
        BookshelfExchangeService().fetchText('file:///etc/passwd'),
        throwsA(isA<FormatException>()),
      );
    });
  });
}

extension on BookshelfExchangeService {
  /// 解析並匯入書架檔 [text]。
  Future<BookshelfImportResult> importFromText(
    String text, {
    void Function(int done, int total)? onSearchProgress,
    CancelToken? cancelToken,
  }) async => importFile(
    await BookshelfExchangeService.parse(text),
    onSearchProgress: onSearchProgress,
    cancelToken: cancelToken,
  );
}

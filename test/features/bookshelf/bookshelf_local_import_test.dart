import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/engine/app_event_bus.dart';
import 'package:night_reader/core/local_book/txt_parser.dart';
import 'package:night_reader/features/bookshelf/bookshelf_page.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source_switch/source_switch_service.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:night_reader/core/storage/book_cover_storage_service.dart';
import 'package:night_reader/features/bookshelf/bookshelf_provider.dart';
import 'package:night_reader/features/bookshelf/local_book_update_prompt.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../test_helper.dart';

class _DirPathProvider extends PathProviderPlatform {
  _DirPathProvider(this.path);

  final String path;

  @override
  Future<String?> getApplicationDocumentsPath() async => path;

  @override
  Future<String?> getApplicationSupportPath() async => p.join(path, 'support');
}

class _UnreadableShelf extends BookDao {
  _UnreadableShelf(super.db);

  @override
  Future<List<Book>> getInBookshelf() async => throw StateError('讀不到書架');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late BookDao bookDao;
  late Directory documents;
  late Directory picked;
  late BookshelfProvider provider;

  setUpAll(() async {
    await GetIt.instance.reset();
    setupTestDI();
    SharedPreferences.setMockInitialValues(<String, Object>{});
    db = AppDatabase.forTesting(NativeDatabase.memory());
    bookDao = BookDao(db);
    GetIt.instance
      ..registerSingleton<SharedPreferences>(
        await SharedPreferences.getInstance(),
      )
      ..registerSingleton<BookDao>(bookDao)
      ..registerSingleton<BookSourceDao>(BookSourceDao(db))
      ..registerSingleton<ChapterDao>(ChapterDao(db));
    documents = await Directory.systemTemp.createTemp('bookshelf_import_docs');
    picked = await Directory.systemTemp.createTemp('bookshelf_import_picked');
    final previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _DirPathProvider(documents.path);
    addTearDown(() => PathProviderPlatform.instance = previous);
  });

  tearDownAll(() async {
    await db.close();
    await GetIt.instance.reset();
    await documents.delete(recursive: true);
    await picked.delete(recursive: true);
  });

  setUp(() async {
    await db.delete(db.books).go();
    await db.delete(db.chapters).go();
    provider = BookshelfProvider();
  });

  tearDown(() => provider.dispose());

  Future<String> pick(String name, String content) async {
    final file = File(p.join(picked.path, name));
    await file.writeAsString(content);
    return file.path;
  }

  test('一次加入好幾個檔：其中一個匯入失敗，其他的照樣加入書架', () async {
    final first = await pick('甲.txt', '第一章 開始\n內容');
    final missing = p.join(picked.path, '乙.txt');
    final third = await pick('丙.txt', '第一章 開始\n另一本');

    final result = await provider.importLocalBookPaths([first, missing, third]);

    expect(result.added, 2);
    expect(result.failed, ['乙：讀寫檔案失敗']);
    final shelf = await bookDao.getInBookshelf();
    expect(shelf.map((book) => book.name), containsAll(['甲', '丙']));
    expect(shelf, hasLength(2));
  });

  test('加入書架上已經有的檔：不算新加的，說是已在書架', () async {
    final path = await pick('甲.txt', '第一章 開始\n內容');
    final other = await pick('丙.txt', '第一章 開始\n另一本');
    await provider.importLocalBookPaths([path]);

    final again = await provider.importLocalBookPaths([path]);
    expect(again.added, 0);
    expect(again.existing, ['甲']);
    expect(again.failed, isEmpty);
    expect(
      localBookImportMessage(
        added: again.added,
        failed: again.failed,
        existing: again.existing,
      ),
      '《甲》已在書架',
    );

    final mixed = await provider.importLocalBookPaths([path, other]);
    expect(mixed.added, 1);
    expect(mixed.existing, ['甲']);
    expect(await bookDao.getInBookshelf(), hasLength(2));
  });

  test('書架讀不出來時說明失敗，不會一直停在載入中', () async {
    GetIt.instance.unregister<BookDao>();
    GetIt.instance.registerSingleton<BookDao>(_UnreadableShelf(db));
    addTearDown(() {
      GetIt.instance.unregister<BookDao>();
      GetIt.instance.registerSingleton<BookDao>(bookDao);
    });
    final broken = BookshelfProvider();
    addTearDown(broken.dispose);

    await expectLater(
      broken.importLocalBookPaths([await pick('甲.txt', '第一章 開始\n內容')]),
      throwsStateError,
    );
    expect(broken.isLoading, isFalse);
  });

  test('多選匯入失敗的檔名後面帶原因', () async {
    final path = await pick('太大.txt', '第一章 開始\n${'字' * 1000}');
    final previous = TxtParser.debugMaxFileBytes;
    TxtParser.debugMaxFileBytes = 1024;
    addTearDown(() => TxtParser.debugMaxFileBytes = previous);

    final result = await provider.importLocalBookPaths([path]);

    expect(result.added, 0);
    expect(result.failed.single, startsWith('太大：'));
    expect(result.failed.single, contains('檔案太大'));
    expect(
      localBookImportMessage(added: result.added, failed: result.failed),
      contains('太大：檔案太大'),
    );
  });

  test('多選匯入每一本做完都回報進度，失敗的那一本也算做完', () async {
    final first = await pick('甲.txt', '第一章 開始\n內容');
    final missing = p.join(picked.path, '乙.txt');
    final progress = <(int, int)>[];

    final result = await provider.importLocalBookPaths([
      first,
      missing,
    ], onProgress: (done, total) => progress.add((done, total)));

    expect(result.added, 1);
    expect(result.failed, ['乙：讀寫檔案失敗']);
    expect(progress, [(0, 2), (1, 2), (2, 2)]);
  });

  test('同名、同格式、內容不同的檔照提示框的回答更新同一本', () async {
    await provider.importLocalBookPaths([await pick('連載.txt', '第一章 開始\n內容')]);
    final asked = <String>[];

    final result = await provider.importLocalBookPaths(
      [await pick('連載.txt', '第一章 開始\n內容\n第二章 新的\n新內容')],
      askUpdate: (existing) async {
        asked.add(existing.name);
        return true;
      },
    );

    expect(asked, ['連載']);
    expect(result.added, 1);
    final shelf = await bookDao.getInBookshelf();
    expect(shelf, hasLength(1));
    expect(shelf.single.totalChapterNum, 2);
  });

  group('確認移出的視窗開著時，書換了網址', () {
    /// 還原另一台的備份：書指著這台寫不進去的位置，原檔不在這台。傳回書現在
    /// 的網址。
    Future<String> importLost(String name, {String? text}) async {
      final before = {for (final book in await bookDao.getAll()) book.bookUrl};
      await provider.importLocalBookPath(
        await pick(name, '第一章 開始\n${text ?? name}'),
      );
      final book = (await bookDao.getInBookshelf()).singleWhere(
        (book) => !before.contains(book.bookUrl),
      );
      final blocked = File(p.join(documents.path, 'blocked'))
        ..writeAsStringSync('不是資料夾');
      final lost = 'local://${p.join(blocked.path, name)}';
      await bookDao.deleteByUrl(book.bookUrl);
      await bookDao.upsert(book.copyWith(bookUrl: lost));
      await File(book.bookUrl.replaceFirst('local://', '')).delete();
      await provider.loadBooks();
      return lost;
    }

    /// 從別的 App 再開一次同一個檔：書換到新檔案。
    Future<void> openAgain(String name) async {
      expect(
        await provider.importLocalBookPath(await pick(name, '第一章 開始\n$name')),
        isTrue,
      );
    }

    /// 書又換了網址（換源也走這條）。
    Future<void> switchUrl(String from, String to) async {
      final book = (await bookDao.getByUrl(from))!;
      await bookDao.deleteByUrl(from);
      await bookDao.upsert(book.copyWith(bookUrl: to));
      AppEventBus().fire(
        AppEventBus.bookSwitched,
        data: BookSwitchedEvent(fromBookUrl: from, toBookUrl: to),
      );
      await provider.loadBooks();
    }

    String elsewhere(String name) =>
        'local://${p.join(documents.path, 'elsewhere', name)}';

    Future<List<String>> shelfNames() async => [
      for (final book in await bookDao.getInBookshelf()) book.name,
    ];

    test('換到新檔案後才按確認：書移出了，新檔案也不留', () async {
      final lost = await importLost('甲.txt');
      await openAgain('甲.txt');
      final moved = (await bookDao.getInBookshelf()).single.bookUrl;
      expect(moved, isNot(lost));

      await provider.deleteBook(lost);

      expect(await bookDao.getAll(), isEmpty);
      expect(provider.books, isEmpty);
      expect(await File(moved.replaceFirst('local://', '')).exists(), isFalse);
    });

    test('多選：換到新檔案的和沒換的都移出，沒選的留著', () async {
      final first = await importLost('甲.txt');
      final second = await importLost('乙.txt');
      await provider.importLocalBookPath(await pick('己.txt', '第一章 開始\n己'));
      await provider.importLocalBookPath(await pick('庚.txt', '第一章 開始\n庚'));
      final third = (await bookDao.getInBookshelf())
          .singleWhere((book) => book.name == '己')
          .bookUrl;
      await openAgain('甲.txt');
      await openAgain('乙.txt');

      await provider.deleteBooks({first, second, third});

      expect(await shelfNames(), ['庚']);
    });

    test('換了好幾次，或換回原本的網址：移出的都是那一本', () async {
      final lost = await importLost('甲.txt');
      await openAgain('甲.txt');
      final moved = (await bookDao.getInBookshelf()).single.bookUrl;
      await switchUrl(moved, elsewhere('second.txt'));
      await switchUrl(elsewhere('second.txt'), elsewhere('third.txt'));
      await provider.deleteBook(lost);
      expect(await bookDao.getAll(), isEmpty);

      final other = await importLost('乙.txt');
      await switchUrl(other, elsewhere('away.txt'));
      await switchUrl(elsewhere('away.txt'), other);
      await provider.deleteBook(other);
      expect(await bookDao.getAll(), isEmpty);
    });

    test('原本的網址後來是另一本書，它又被移出了：不會移出換走的那一本', () async {
      final first = await importLost('甲.txt');
      await switchUrl(first, elsewhere('moved.txt'));
      final other = await importLost('甲.txt', text: '另一本');
      expect(other, first);
      await bookDao.deleteByUrl(other);

      await provider.deleteBook(other);

      expect(
        [for (final book in await bookDao.getAll()) book.bookUrl],
        [elsewhere('moved.txt')],
      );
    });

    for (final coverFails in [false, true]) {
      test('換源剛寫好、封面還在搬${coverFails ? '，後來搬失敗' : ''}：'
          '這時按確認也移出，不留封面檔', () async {
        const from = 'https://old.example/book/1';
        final covers = BookCoverStorageService();
        final old = Book(
          bookUrl: from,
          origin: 'https://old.example',
          name: '夜航',
          author: '某人',
          customCoverUrl: 'https://img.example/a.jpg',
          isInBookshelf: true,
        );
        Future<Directory> assetsOf(Book book) => AppStoragePaths.bookAssetDir(
          BookCoverStorageService.bookStorageKey(book),
        );
        final cover = File(p.join((await assetsOf(old)).path, 'custom.jpg'));
        await cover.create(recursive: true);
        old.customCoverLocalPath = cover.path;
        await bookDao.upsert(old);
        await provider.loadBooks();
        final next = old.copyWith(
          bookUrl: 'https://new.example/book/9',
          origin: 'https://new.example',
        );
        final chapter = BookChapter(
          url: 'https://new.example/book/9/1',
          title: '第一章',
          bookUrl: next.bookUrl,
        );
        final moving = Completer<void>();
        final finish = Completer<void>();
        final switching =
            SourceSwitchService(
              assetRetirer: (previous, migrated) async {
                moving.complete();
                await finish.future;
                if (coverFails) throw const FileSystemException('搬不動');
                await covers.handoffSourceSwitchAssets(previous, migrated);
              },
            ).commitSwitch(
              old,
              PreparedSourceSwitch(
                searchBook: SearchBook(
                  bookUrl: next.bookUrl,
                  name: next.name,
                  origin: next.origin,
                ),
                migratedBook: next,
                source: BookSource(bookSourceUrl: next.origin),
                chapters: [chapter],
                targetChapterIndex: 0,
                validatedContent: '船在夜裡出港，霧從海上來，燈塔的燈還亮著。' * 5,
              ),
              bookDao: bookDao,
            );
        await moving.future;

        await provider.deleteBook(from);

        expect(await bookDao.getAll(), isEmpty);
        finish.complete();
        expect(await switching, isTrue);
        expect(await bookDao.getAll(), isEmpty);
        expect(await (await assetsOf(next)).exists(), isFalse);
      });
    }

    test('書早就不在書架上：什麼都不做，也不算失敗', () async {
      final lost = await importLost('甲.txt');
      await provider.importLocalBookPath(await pick('乙.txt', '第一章 開始\n乙'));
      await bookDao.deleteByUrl(lost);

      await provider.deleteBook(lost);

      expect(await shelfNames(), ['乙']);
    });
  });

  testWidgets('更新的提示框：按「更新」是更新，按「另加一本」或關掉是另加', (tester) async {
    final answers = <bool>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => answers.add(
              await askLocalBookUpdate(
                context,
                Book(bookUrl: 'local://連載.txt', name: '連載', author: '某人'),
              ),
            ),
            child: const Text('匯入'),
          ),
        ),
      ),
    );

    for (final label in ['更新', '另加一本']) {
      await tester.tap(find.text('匯入'));
      await tester.pumpAndSettle();
      expect(find.text('更新《連載》？'), findsOneWidget);
      // 同名的只會有一本（多本時不問），寫上作者分得出是哪一本。
      expect(find.textContaining('作者：某人'), findsOneWidget);
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    expect(answers, [true, false]);
  });

  test('匯入結果的說法：全成功、部分失敗、全失敗、已在書架', () {
    expect(localBookImportMessage(added: 1, failed: const []), '已加入書架');
    expect(localBookImportMessage(added: 3, failed: const []), '已加入 3 本');
    expect(
      localBookImportMessage(added: 2, failed: const ['乙', '丙']),
      '已加入 2 本，2 本失敗：乙、丙',
    );
    expect(
      localBookImportMessage(added: 0, failed: const ['乙', '丙']),
      '匯入失敗：乙、丙',
    );
    expect(
      localBookImportMessage(added: 0, failed: const [], existing: const ['甲']),
      '《甲》已在書架',
    );
    expect(
      localBookImportMessage(
        added: 0,
        failed: const [],
        existing: const ['甲', '乙'],
      ),
      '《甲》、《乙》已在書架',
    );
    expect(
      localBookImportMessage(added: 2, failed: const [], existing: const ['甲']),
      '已加入 2 本，《甲》已在書架',
    );
    expect(
      localBookImportMessage(
        added: 1,
        failed: const ['乙'],
        existing: const ['甲'],
      ),
      '已加入 1 本，1 本失敗：乙；《甲》已在書架',
    );
  });
}

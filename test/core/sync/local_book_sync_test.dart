import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/local_book/local_book_fingerprint.dart';
import 'package:night_reader/core/local_book/txt_parser.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/storage/book_storage_service.dart';
import 'package:night_reader/core/storage/temp_files.dart';
import 'package:night_reader/core/models/source/book_source_logic.dart';
import 'package:night_reader/core/local_book/local_book_service.dart';
import 'package:night_reader/core/comic/local_comic_service.dart';
import 'package:night_reader/core/sync/local_book_sync.dart';
import 'package:night_reader/core/sync/progress_sync.dart';
import 'package:night_reader/core/sync/sync_base_storage.dart';
import 'package:night_reader/core/sync/sync_records.dart';
import 'package:night_reader/core/sync/sync_service.dart';
import 'package:night_reader/core/sync/sync_settings.dart';
import 'package:night_reader/core/sync/sync_store.dart';
import 'package:night_reader/core/utils/big5.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../features/comic_reader/comic_test_pages.dart';
import '../../support/sync_store_blobs.dart';
import '../../support/path_providers.dart';

/// 記在記憶體裡的同步空間；版本是寫入次數。
class _MemoryStore with SyncStoreBlobs implements SyncStore {
  final Map<String, (String, int)> files = {};

  @override
  Future<void> check() async {}

  @override
  Future<SyncFile?> read(String name) async {
    final file = files[name];
    return file == null ? null : SyncFile(file.$1, version: '${file.$2}');
  }

  @override
  Future<String?> version(String name) async {
    final file = files[name];
    return file == null ? null : '${file.$2}';
  }

  /// 寫入前先跑它（模擬別台同時寫入）；傳回 null 時照常寫。
  Future<void> Function(String name)? beforeWrite;

  /// 傳原檔前先跑它，拿到這次傳輸的取消訊號（模擬網路慢、傳到一半）。
  Future<void> Function(String name, Future<void>? cancel)? beforeTransfer;

  /// 下載時檔案收進哪裡。
  final List<String> receivedAt = [];

  @override
  Future<void> upload(String name, String path, {Future<void>? cancel}) async {
    await beforeTransfer?.call(name, cancel);
    await super.upload(name, path, cancel: cancel);
  }

  @override
  Future<bool> download(
    String name,
    String path, {
    required int maxBytes,
    required String tooLarge,
    Future<void>? cancel,
  }) async {
    receivedAt.add(path);
    await beforeTransfer?.call(name, cancel);
    return super.download(
      name,
      path,
      maxBytes: maxBytes,
      tooLarge: tooLarge,
      cancel: cancel,
    );
  }

  @override
  Future<void> write(
    String name,
    String content, {
    String? ifVersion,
    bool ifAbsent = false,
  }) async {
    await beforeWrite?.call(name);
    final current = files[name];
    if (ifAbsent && current != null) throw const SyncConflict();
    if (ifVersion != null && '${current?.$2}' != ifVersion) {
      throw const SyncConflict();
    }
    files[name] = (content, (current?.$2 ?? 0) + 1);
  }

  Map<String, SyncRecord> get records => files[LocalBookSync.fileName] == null
      ? {}
      : SyncDocument.decode(files[LocalBookSync.fileName]!.$1).records;
}

class _Phone {
  _Phone(this.store, this.root)
    : db = AppDatabase.forTesting(NativeDatabase.memory()),
      paths = RootPaths(root.path) {
    books = BookDao(db);
    chapters = ChapterDao(db);
    bases = SyncBaseStorage(
      directory: () async => Directory(p.join(root.path, 'sync')),
    );
    sync = SyncService(
      settings: SyncSettings(),
      bases: bases,
      storeFactory: (_, _, _) => store,
      bookDao: books,
      chapterDao: chapters,
      database: db,
      kinds: (service) => [
        ProgressSync(
          bookDao: books,
          chapterDao: chapters,
          isOpen: service.isBookOpen,
        ),
      ],
    );
  }

  final _MemoryStore store;
  final Directory root;
  final AppDatabase db;
  final RootPaths paths;
  late final BookDao books;
  late final ChapterDao chapters;
  late final SyncBaseStorage bases;
  late final SyncService sync;

  /// 之後的檔案操作用這台的 App 資料夾。
  void use() => PathProviderPlatform.instance = paths;

  LocalBookSync localBooks({ChapterDao? chapterDao}) {
    use();
    return LocalBookSync(
      store: store,
      bases: bases,
      bookDao: books,
      chapterDao: chapterDao ?? chapters,
      storage: BookStorageService(bookDao: books, chapterDao: chapters),
    );
  }

  /// 選一個檔匯入（同書架的「匯入本地書」）。
  Future<Book> import(String name, String content) async {
    use();
    final picked = File(p.join(root.path, 'picked', name));
    await picked.parent.create(recursive: true);
    await picked.writeAsString(content);
    return (await LocalBookService().addToShelf(
      picked.path,
      bookDao: books,
      chapterDao: chapters,
    ))!;
  }

  Future<List<Book>> shelf() async => [
    for (final book in await books.getInBookshelf())
      if (book.isLocal) book,
  ];

  /// 模擬還原另一台手機的備份：書與目錄指著 [url]，原檔不在這台。
  Future<void> moveBook(Book book, String url) async {
    final list = await chapters.getByBook(book.bookUrl);
    await db.transaction(() async {
      await books.deleteByUrl(book.bookUrl);
      await books.upsert(book.copyWith(bookUrl: url));
      await chapters.deleteByBook(book.bookUrl);
      await chapters.insertChapters([
        for (final chapter in list)
          chapter.copyWith(bookUrl: url, url: '$url#${chapter.index}'),
      ]);
    });
  }

  Future<LocalBookSyncResult> syncLocalBooks() async {
    final session = localBooks();
    return session.run(await session.plan());
  }
}

const String _novel = '第一章 夜航\n船在夜裡出港。\n第二章 霧\n霧從海上來。\n第三章 燈塔\n燈還亮著。\n';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);

  late _MemoryStore store;
  late _Phone a;
  late _Phone b;
  late PathProviderPlatform previousPaths;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    previousPaths = PathProviderPlatform.instance;
    store = _MemoryStore();
    final temp = await Directory.systemTemp.createTemp('nr-local-book-sync');
    a = _Phone(store, Directory(p.join(temp.path, 'a')));
    b = _Phone(store, Directory(p.join(temp.path, 'b')));
    addTearDown(() async {
      PathProviderPlatform.instance = previousPaths;
      await LocalBookService().closeOpenFile();
      await a.db.close();
      await b.db.close();
      await temp.delete(recursive: true);
    });
  });

  group('fingerprint', () {
    test('the same file under another name is the same book', () async {
      final first = await a.import('夜航.txt', _novel);
      final again = await a.import('夜航 (下載).txt', _novel);

      expect(first.fileFingerprint, hasLength(64));
      expect(again.bookUrl, first.bookUrl);
      expect(await a.shelf(), hasLength(1));
    });

    test('another file with the name of a book whose original is missing is '
        'a new book; it does not take the old book\'s place', () async {
      // 還原備份帶回了書、沒帶回原檔。
      final first = await a.import('夜航.txt', _novel);
      await File(LocalBookService.filePathOf(first)).delete();

      final other = await a.import('夜航.txt', '第一章 別的書\n不一樣的內容。\n');

      expect(other.bookUrl, isNot(first.bookUrl));
      expect(await a.shelf(), hasLength(2));
      expect(await File(LocalBookService.filePathOf(first)).exists(), isFalse);
    });

    test('books imported before this version get a fingerprint; progress, '
        'bookmarks and the book itself stay where they were', () async {
      final imported = await a.import('夜航.txt', _novel);
      final print = imported.fileFingerprint!;
      // 退回這一版以前的樣子：沒有指紋，讀到第三章。
      await a.db.customStatement(
        'UPDATE books SET fileFingerprint = NULL, chapterIndex = 2, '
        "charOffset = 3, durChapterTitle = '第三章 燈塔'",
      );
      expect((await a.books.getByUrl(imported.bookUrl))!.fileFingerprint, null);

      expect(await fillLocalBookFingerprints(a.books), 1);

      final moved = (await a.books.getByUrl(imported.bookUrl))!;
      expect(moved.fileFingerprint, print);
      expect(moved.chapterIndex, 2);
      expect(moved.charOffset, 3);
      expect(await a.chapters.titlesByBook(imported.bookUrl), hasLength(3));
    });

    test('writing back a book read before its fingerprint was filled keeps '
        'the fingerprint', () async {
      final imported = await a.import('夜航.txt', _novel);
      final stale = imported.copyWith()..fileFingerprint = null;

      await a.books.upsert(stale..charOffset = 9);

      final saved = (await a.books.getByUrl(imported.bookUrl))!;
      expect(saved.charOffset, 9);
      expect(saved.fileFingerprint, imported.fileFingerprint);
    });

    test('progress follows the file, not its name', () async {
      final mine = await a.import('夜航.txt', _novel);
      await a.books.updateProgress(mine.bookUrl, 2, '第三章 燈塔', 4);
      // 另一台自己匯入同一個檔，檔名不同。
      final theirs = await b.import('別的名字.txt', _novel);
      expect(theirs.name, isNot(mine.name));

      a.use();
      await a.sync.syncAll();
      b.use();
      await b.sync.syncAll();

      final read = (await b.books.getByUrl(theirs.bookUrl))!;
      expect(read.chapterIndex, 2);
      expect(read.charOffset, 4);
      expect(
        store.files['progress.json']!.$1,
        contains('local:${mine.fileFingerprint}'),
      );
    });
  });

  group('plan', () {
    final mine = '1' * 64;
    final both = '2' * 64;
    final theirs = '3' * 64;
    final removedHere = '4' * 64;
    final keptHere = '5' * 64;
    final updated = '6' * 64;
    final old = '7' * 64;
    final again = '8' * 64;
    final lost = '9' * 64;
    final orphan = 'a' * 64;
    final addedLater = 'b' * 64;
    final addedEarlier = 'c' * 64;
    final gone = 'd' * 64;
    final pdf = 'e' * 64;
    const shelfBook = LocalShelfBook(
      name: '夜航',
      author: '本地',
      extension: 'txt',
      size: 2048,
      addedTime: 100,
      path: '/books/夜航.txt',
      bookUrls: ['local:///books/夜航.txt'],
    );
    SyncRecord alive(int time) => SyncRecord(
      time: time,
      data: const {'name': '霧', 'author': '某人', 'ext': 'epub', 'size': 4096},
    );
    SyncRecord goneAt(int time) =>
        SyncRecord(time: time, data: const {}, deleted: true);
    SyncBaseEntry synced(int time) =>
        SyncBaseEntry(local: 'txt', remote: 'txt', time: time);
    List<(LocalBookAction, String)> tasksOf(LocalBookSyncPlan plan) => [
      for (final task in plan.tasks) (task.action, task.fingerprint),
    ];

    test('a book only on this phone is uploaded; one only in the cloud is '
        'downloaded; one on both needs nothing', () {
      final plan = planLocalBookSync(
        local: {mine: shelfBook, both: shelfBook},
        remote: {theirs: alive(50), both: alive(60)},
        base: const {},
      );

      expect(tasksOf(plan), [
        (LocalBookAction.upload, mine),
        (LocalBookAction.download, theirs),
      ]);
      expect(plan.bytesOf(LocalBookAction.upload), 2048);
      expect(plan.bytesOf(LocalBookAction.download), 4096);
      expect(plan.settled.keys, [both]);
    });

    test('a synced book removed here is deleted from the cloud; removed on '
        'the other phone it leaves this shelf', () {
      // 這台加進書架的時間是 100，另一台 120 移出。
      final plan = planLocalBookSync(
        local: {keptHere: shelfBook},
        remote: {removedHere: alive(50), keptHere: goneAt(120)},
        base: {removedHere: synced(50), keptHere: synced(60)},
      );

      expect(tasksOf(plan), [
        (LocalBookAction.removeHere, keptHere),
        (LocalBookAction.deleteRemote, removedHere),
      ]);
    });

    // 讀者在這台把書更新成新版的檔（L12）：書還是同一本，指紋換成新檔的。
    test('a book updated to a new file here sends the new file and deletes '
        'the old one; the other phone swaps its copy for the new one', () {
      final here = planLocalBookSync(
        local: {updated: shelfBook},
        remote: {old: alive(50)},
        base: {old: synced(50)},
      );
      expect(tasksOf(here), [
        (LocalBookAction.upload, updated),
        (LocalBookAction.deleteRemote, old),
      ]);

      // 另一台：舊檔 100 加入書架，這台 120 同步時刪掉雲端的舊檔、傳了新檔。
      final there = planLocalBookSync(
        local: {old: shelfBook},
        remote: {old: goneAt(120), updated: alive(120)},
        base: {old: synced(50)},
      );
      expect(tasksOf(there), [
        (LocalBookAction.download, updated),
        (LocalBookAction.removeHere, old),
      ]);
    });

    test('a book added again here after this phone deleted it from the cloud '
        'goes up again', () {
      final plan = planLocalBookSync(
        local: {again: shelfBook},
        remote: {again: goneAt(80)},
        base: {again: synced(50)},
      );
      expect(tasksOf(plan), [(LocalBookAction.upload, again)]);
    });

    test('a book whose file is missing here is downloaded back', () {
      final plan = planLocalBookSync(
        local: {
          lost: const LocalShelfBook(
            name: '夜航',
            author: '本地',
            extension: 'txt',
            size: 0,
            hasFile: false,
            addedTime: 100,
            path: '/books/夜航.txt',
            bookUrls: ['local:///books/夜航.txt'],
          ),
        },
        remote: {lost: alive(50)},
        base: {lost: synced(50)},
      );
      expect(tasksOf(plan), [(LocalBookAction.download, lost)]);
      expect(plan.settled, isEmpty);
    });

    test('a file sent up whose record never made it, then removed here, is '
        'deleted from the cloud', () {
      final plan = planLocalBookSync(
        local: const {},
        remote: const {},
        base: {orphan: synced(0)},
      );
      expect(tasksOf(plan), [(LocalBookAction.deleteRemote, orphan)]);
      expect(plan.tasks.single.extension, 'txt');
    });

    test('a book re-uploaded after this phone removed it comes back', () {
      final plan = planLocalBookSync(
        local: const {},
        remote: {again: alive(90)},
        base: {again: synced(50)},
      );
      expect(tasksOf(plan), [(LocalBookAction.download, again)]);
    });

    test('a book never synced here and removed elsewhere: whichever came '
        'later wins', () {
      final plan = planLocalBookSync(
        local: {addedLater: shelfBook, addedEarlier: shelfBook},
        // 加進書架的時間是 100。
        remote: {addedLater: goneAt(80), addedEarlier: goneAt(120)},
        base: const {},
      );
      expect(tasksOf(plan), [
        (LocalBookAction.upload, addedLater),
        (LocalBookAction.removeHere, addedEarlier),
      ]);
    });

    test('deleted or unreadable cloud records with no book here need '
        'nothing', () {
      final plan = planLocalBookSync(
        local: const {},
        remote: {
          gone: goneAt(50),
          pdf: const SyncRecord(time: 1, data: {'ext': 'pdf', 'name': 'x'}),
        },
        base: const {},
      );
      expect(plan.isEmpty, isTrue);
    });
  });

  group('外來的紀錄', () {
    test('書的指紋或任何一話的指紋格式不對時，雲端那筆整筆丟掉', () async {
      final valid = 'a' * 64;
      store.files[LocalBookSync.fileName] = (
        SyncDocument({
          '../../escape': const SyncRecord(
            time: 1,
            data: {'name': '壞', 'author': '', 'ext': 'txt', 'size': 1},
          ),
          valid: const SyncRecord(
            time: 1,
            data: {
              'name': '漫畫',
              'author': '',
              'ext': 'comic',
              'size': 1,
              'chapters': [
                ['../../../壞', '第一話'],
              ],
            },
          ),
        }).encode(),
        1,
      );

      final plan = await a.localBooks().plan();

      expect(plan.isEmpty, isTrue);
    });

    test('還原備份帶回指紋格式不對的本地書：不排同步、也不拿它拼檔名', () async {
      await a.books.upsert(
        Book(
          bookUrl: 'local://${p.join(a.root.path, 'docs', '壞.txt')}',
          origin: 'local',
          name: '壞',
          isInBookshelf: true,
          fileFingerprint: '../../壞',
        ),
      );

      final plan = await a.localBooks().plan();

      expect(plan.isEmpty, isTrue);
    });
  });

  group('two phones', () {
    test('上傳中的暫存即使已過期，啟動補掃也要留到同步用完', () async {
      await a.import('同步中.txt', _novel);
      var checked = false;
      store.beforeTransfer = (name, cancel) async {
        final temp = Directory(p.join(a.root.path, 'temp'));
        final pending = Directory(p.join(temp.path, 'local_book_sync'))
            .listSync()
            .single;
        await TempFiles.sweep(
          root: temp,
          now: DateTime.now().add(const Duration(days: 2)),
        );
        expect(pending.existsSync(), isTrue);
        checked = true;
      };
      final result = await a.syncLocalBooks();
      expect(result.failures, isEmpty);
      expect(checked, isTrue);
      expect(store.blobs, hasLength(1));
    });

    test('加入一本讓清單超限時不傳原檔、不改上次紀錄，下一次還能同步', () async {
      await a.import('測試卷一.txt', _novel);
      expect((await a.syncLocalBooks()).failures, isEmpty);
      final before = store.files[LocalBookSync.fileName]!;
      final oldFiles = store.blobs.keys.toList();
      final added = await a.import('測試卷二.txt', '第一章 起頭\n換了一本書。\n');
      store.maxDataFileBytes = before.$1.length + 60;
      final result = await a.syncLocalBooks();
      expect(result.failures.single.reason, contains('太大'));
      expect(store.files[LocalBookSync.fileName], before);
      expect(store.blobs.keys, oldFiles);
      expect(
        await a.bases.read(LocalBookSync.kind),
        isNot(contains(added.fileFingerprint)),
      );
      final retry = await a.localBooks().plan();
      expect(
        retry.of(LocalBookAction.upload).single.fingerprint,
        added.fileFingerprint,
      );
      store.maxDataFileBytes = 4096;
      expect((await a.localBooks().run(retry)).failures, isEmpty);
      expect(store.blobs, hasLength(2));
    });

    test('a book uploaded on one phone joins the other shelf with its '
        'progress; the file goes up once, compressed', () async {
      final mine = await a.import('夜航.txt', _novel);
      await a.books.updateProgress(mine.bookUrl, 1, '第二章 霧', 2);
      a.use();
      await a.sync.syncAll();

      final upload = await a.localBooks().plan();
      expect(upload.of(LocalBookAction.upload), hasLength(1));
      expect(
        upload.bytesOf(LocalBookAction.upload),
        File(LocalBookService.filePathOf(mine)).lengthSync(),
      );
      final result = await a.localBooks().run(upload);
      expect(result.failures, isEmpty);
      final fileName = LocalBookSync.originalName(mine.fileFingerprint!, 'txt');
      expect(store.blobs.keys, [fileName]);
      expect(
        gzip.decode(store.blobs[fileName]!),
        File(LocalBookService.filePathOf(mine)).readAsBytesSync(),
      );
      expect(store.records[mine.fileFingerprint]!.data['name'], '夜航');
      // 再按一次沒有事要做，不再傳。
      expect((await a.localBooks().plan()).isEmpty, isTrue);

      final download = await b.localBooks().plan();
      expect(download.of(LocalBookAction.download), hasLength(1));
      expect((await b.localBooks().run(download)).failures, isEmpty);
      b.use();
      await b.sync.syncAll();

      final shelf = await b.shelf();
      expect(shelf, hasLength(1));
      expect(shelf.single.name, '夜航');
      expect(shelf.single.fileFingerprint, mine.fileFingerprint);
      expect(shelf.single.chapterIndex, 1);
      expect(shelf.single.charOffset, 2);
      expect((await b.localBooks().plan()).isEmpty, isTrue);
    });

    // L12：讀者在一台把書更新成新版的檔，書還是同一本，指紋換成新檔的。
    Future<Book> updateOn(_Phone phone, String content) async {
      phone.use();
      final picked = File(p.join(phone.root.path, 'picked', '夜航.txt'));
      await picked.writeAsString(content);
      return (await LocalBookService().addToShelf(
        picked.path,
        bookDao: phone.books,
        chapterDao: phone.chapters,
        askUpdate: (_) async => true,
      ))!;
    }

    const updatedNovel = '序言一段。\n$_novel第四章 歸港\n天亮了。\n';

    test('a book updated here reaches the other phone at the position this '
        'phone reads it', () async {
      final mine = await a.import('夜航.txt', _novel);
      expect((await a.syncLocalBooks()).failures, isEmpty);
      expect((await b.syncLocalBooks()).failures, isEmpty);
      await a.books.updateProgress(mine.bookUrl, 2, '第三章 燈塔', 1);
      final updated = await updateOn(a, updatedNovel);
      expect(updated.durChapterTitle, '第三章 燈塔');

      // 這台按「同步本地書」（走同步服務，同「備份與同步」的按鈕）。
      a.use();
      final session = (await a.sync.localBooks())!;
      expect((await session.run(await session.plan())).failures, isEmpty);
      expect((await b.syncLocalBooks()).failures, isEmpty);
      b.use();
      await b.sync.syncAll();

      final shelf = await b.shelf();
      expect(shelf.single.fileFingerprint, updated.fileFingerprint);
      expect(shelf.single.durChapterTitle, '第三章 燈塔');
      expect(shelf.single.charOffset, 1);
    });

    test('the old file stays in the cloud until the new one is up', () async {
      final mine = await a.import('夜航.txt', _novel);
      expect((await a.syncLocalBooks()).failures, isEmpty);
      final updated = await updateOn(a, updatedNovel);
      final newName = LocalBookSync.originalName(
        updated.fileFingerprint!,
        'txt',
      );
      final oldName = LocalBookSync.originalName(mine.fileFingerprint!, 'txt');
      store.failingBlobs[newName] = const SyncStoreException.file('傳不上去');

      final failed = await a.syncLocalBooks();

      expect(failed.failures.map((f) => f.task.action), [
        LocalBookAction.upload,
      ]);
      expect(store.records[mine.fileFingerprint]!.deleted, isFalse);
      expect(store.blobs.keys, contains(oldName));
      // 另一台這時按，舊的那本留著。
      expect((await b.syncLocalBooks()).failures, isEmpty);
      expect((await b.shelf()).single.fileFingerprint, mine.fileFingerprint);

      store.failingBlobs.clear();
      expect((await a.syncLocalBooks()).failures, isEmpty);
      expect(store.records[mine.fileFingerprint]!.deleted, isTrue);
      expect(store.blobs.keys, [newName]);
    });

    test('TXT 的編碼跟著小紀錄到另一台，下載後照它解碼、分章', () async {
      final mine = await a.import('夜航.txt', _novel);
      a.use();
      await LocalBookService().changeCharset(
        (await a.books.getByUrl(mine.bookUrl))!,
        'GBK',
        bookDao: a.books,
        chapterDao: a.chapters,
      );
      final upload = await a.localBooks().plan();
      expect(upload.of(LocalBookAction.upload), hasLength(1));
      expect((await a.localBooks().run(upload)).failures, isEmpty);
      final data = store.records[mine.fileFingerprint!]!.data;
      expect(data['charset'], 'GBK');
      // 舊版只讀這幾個欄位；紀錄多一欄也不會出錯。
      expect(data['name'], '夜航');
      expect(data['ext'], 'txt');
      expect(data['size'], greaterThan(0));

      final download = await b.localBooks().plan();
      expect(download.of(LocalBookAction.download), hasLength(1));
      expect((await b.localBooks().run(download)).failures, isEmpty);
      final theirs = (await b.shelf()).single;
      expect(theirs.charset, 'GBK');
      expect(theirs.totalChapterNum, greaterThan(0));
    });

    test('舊版寫的小紀錄沒有編碼欄位，下載照自動偵測', () async {
      a.use();
      final dir = Directory(p.join(a.root.path, 'picked'))
        ..createSync(recursive: true);
      final path = p.join(dir.path, '舊紀錄.txt');
      File(path)
          .writeAsBytesSync(Big5.encode('第一章 開始\n這是正文。\n第二章 結束\n這是正文。\n'));
      final mine = (await LocalBookService().addToShelf(
        path,
        bookDao: a.books,
        chapterDao: a.chapters,
      ))!;
      expect(mine.charset, 'Big5');
      final upload = await a.localBooks().plan();
      expect((await a.localBooks().run(upload)).failures, isEmpty);

      // 拿掉編碼欄位，模擬舊版寫的小紀錄。
      final fileName = LocalBookSync.fileName;
      final file = store.files[fileName]!;
      final doc = SyncDocument.decode(file.$1);
      final record = doc.records[mine.fileFingerprint!]!;
      store.files[fileName] = (
        SyncDocument({
          ...doc.records,
          mine.fileFingerprint!: SyncRecord(
            time: record.time,
            data: {
              for (final MapEntry(:key, :value) in record.data.entries)
                if (key != 'charset') key: value,
            },
          ),
        }).encode(),
        file.$2 + 1,
      );

      final download = await b.localBooks().plan();
      expect(download.of(LocalBookAction.download), hasLength(1));
      expect((await b.localBooks().run(download)).failures, isEmpty);
      expect((await b.shelf()).single.charset, 'Big5');
    });

    test('兩台都有的書編碼不同時不動這台，維持這台的編碼', () async {
      final mine = await a.import('夜航.txt', _novel);
      await a.localBooks().run(await a.localBooks().plan());
      final theirs = await b.import('夜航.txt', _novel);
      expect(theirs.fileFingerprint, mine.fileFingerprint);
      expect(theirs.charset, 'UTF-8');

      // 另一台把雲端紀錄的編碼改成 GBK（原檔沒變）。
      final fileName = LocalBookSync.fileName;
      final file = store.files[fileName]!;
      final doc = SyncDocument.decode(file.$1);
      final record = doc.records[mine.fileFingerprint!]!;
      store.files[fileName] = (
        SyncDocument({
          ...doc.records,
          mine.fileFingerprint!: SyncRecord(
            time: record.time,
            data: {...record.data, 'charset': 'GBK'},
          ),
        }).encode(),
        file.$2 + 1,
      );

      expect((await b.localBooks().plan()).isEmpty, isTrue);
      expect((await b.shelf()).single.charset, 'UTF-8');
    });

    /// 每一話的圖照 [heights] 給的高度，話名可以和圖無關。
    Future<Book> importNamed(
      _Phone phone,
      String folder,
      Map<String, int> heights,
    ) async {
      phone.use();
      final work = Directory(p.join(phone.root.path, 'picked', folder, '夜行'));
      for (final MapEntry(key: name, value: height) in heights.entries) {
        final dir = Directory(p.join(work.path, name))
          ..createSync(recursive: true);
        File(p.join(dir.path, '1.png'))
            .writeAsBytesSync(stripedPng(4, height, 0x102030, 0x405060));
      }
      return (await LocalComicService(
        bookDao: phone.books,
        chapterDao: phone.chapters,
      ).importPath(work.path))!;
    }

    test('a local comic goes up one chapter file each, joins the other '
        'shelf, and a chapter added later reaches the same book there '
        '(ADR 0052)', () async {
      Future<Book> importComic(_Phone phone, List<String> chapterNames) =>
          importNamed(phone, '', {
            for (final (i, name) in chapterNames.indexed) name: 10 + i,
          });

      final mine = await importComic(a, ['第1話', '第2話']);
      final upload = await a.localBooks().plan();
      expect(upload.of(LocalBookAction.upload), hasLength(1));
      expect((await a.localBooks().run(upload)).failures, isEmpty);
      expect(
        store.blobs.keys.where((k) => k.startsWith('comic_')),
        hasLength(2),
      );
      expect((await a.localBooks().plan()).isEmpty, isTrue);

      final download = await b.localBooks().plan();
      expect(download.of(LocalBookAction.download), hasLength(1));
      expect((await b.localBooks().run(download)).failures, isEmpty);
      final theirs = (await b.shelf()).single;
      expect(theirs.name, '夜行');
      expect(theirs.bookKind, BookSourceKind.comic);
      expect(theirs.fileFingerprint, mine.fileFingerprint);
      expect((await b.chapters.getByBook(theirs.bookUrl)).map((c) => c.title), [
        '第1話',
        '第2話',
      ]);
      expect((await b.localBooks().plan()).isEmpty, isTrue);

      // A 補上第 3 話：只傳第 3 話，B 併進同一本。
      await importComic(a, ['第1話', '第2話', '第3話']);
      final more = await a.localBooks().plan();
      expect(more.of(LocalBookAction.upload), hasLength(1));
      expect((await a.localBooks().run(more)).failures, isEmpty);
      expect(
        store.blobs.keys.where((k) => k.startsWith('comic_')),
        hasLength(3),
      );

      final follow = await b.localBooks().plan();
      expect(follow.of(LocalBookAction.download), hasLength(1));
      expect((await b.localBooks().run(follow)).failures, isEmpty);
      final shelf = await b.shelf();
      expect(shelf, hasLength(1));
      expect(
        (await b.chapters.getByBook(shelf.single.bookUrl)).map((c) => c.title),
        ['第1話', '第2話', '第3話'],
      );
      expect((await b.localBooks().plan()).isEmpty, isTrue);
      expect((await a.localBooks().plan()).isEmpty, isTrue);

      // 還原備份帶回了書與目錄、沒帶回圖檔：再按一次把圖抓回原處。
      final folder = Directory(LocalBookService.filePathOf(shelf.single));
      folder.deleteSync(recursive: true);
      final restore = await b.localBooks().plan();
      expect(restore.of(LocalBookAction.download), hasLength(1));
      expect((await b.localBooks().run(restore)).failures, isEmpty);
      expect(folder.listSync().whereType<File>(), hasLength(3));
      expect(await b.shelf(), hasLength(1));
    });

    group('local comics imported on both phones', () {
      /// 每一話的圖照話名決定，兩台匯入同一話就是同一個檔。
      Future<Book> importComic(_Phone phone, List<String> chapterNames) =>
          importNamed(phone, chapterNames.join(), {
            for (final name in chapterNames) name: 10 + name.codeUnits[1],
          });

      Future<void> sync(_Phone phone) async {
        final plan = await phone.localBooks().plan();
        expect(plan.of(LocalBookAction.removeHere), isEmpty);
        expect((await phone.localBooks().run(plan)).failures, isEmpty);
      }

      Future<void> expectOneBook(_Phone phone, List<String> titles) async {
        final shelf = await phone.shelf();
        expect(shelf, hasLength(1));
        expect(
          (await phone.chapters.getByBook(shelf.single.bookUrl))
              .map((c) => c.title),
          titles,
        );
      }

      test('a chapter file missing here is downloaded back, not counted as '
          'already in sync', () async {
        await importComic(a, ['第1話', '第2話']);
        await sync(a);
        await sync(b);
        final mine = (await b.shelf()).single;
        final second = (await b.chapters.getByBook(mine.bookUrl)).last;
        final file = File(LocalComicService.chapterPathOf(mine, second)!);
        file.deleteSync();

        final plan = await b.localBooks().plan();
        expect(plan.of(LocalBookAction.download), hasLength(1));
        expect((await b.localBooks().run(plan)).failures, isEmpty);
        expect(file.existsSync(), isTrue);
      });

      test('reading progress follows the chapter by its fingerprint when the '
          'two phones name the chapters differently', () async {
        final mine = await importNamed(a, 'a', {'01': 11, '02': 12});
        await importNamed(b, 'b', {'Alpha': 12, 'Beta': 11});
        await sync(a);
        await sync(b);
        await sync(a);
        expect(
          (await a.shelf()).single.fileFingerprint,
          (await b.shelf()).single.fileFingerprint,
        );

        // A 讀到「02」那一話（B 叫它 Alpha，排在第一）第 3 張。
        await a.books.updateProgress(mine.bookUrl, 1, '02', 3);
        await a.sync.syncAll();
        await b.sync.syncAll();

        final theirs = (await b.shelf()).single;
        final chapters = await b.chapters.getByBook(theirs.bookUrl);
        expect(chapters[theirs.chapterIndex].title, 'Alpha');
        expect(theirs.charOffset, 3);
      });

      test('starting from different chapters, they become one book with the '
          'same key on both phones, and nothing is deleted', () async {
        await importComic(a, ['第1話', '第2話']);
        await sync(a);
        await importComic(b, ['第0話', '第1話', '第2話']);
        await sync(b);
        await sync(a);
        await sync(b);

        await expectOneBook(a, ['第0話', '第1話', '第2話']);
        await expectOneBook(b, ['第0話', '第1話', '第2話']);
        expect(
          (await a.shelf()).single.fileFingerprint,
          (await b.shelf()).single.fileFingerprint,
        );
        expect(store.records.values.where((r) => !r.deleted), hasLength(1));
        expect(
          store.blobs.keys.where((k) => k.startsWith('comic_')),
          hasLength(3),
        );
        expect((await a.localBooks().plan()).isEmpty, isTrue);
        expect((await b.localBooks().plan()).isEmpty, isTrue);
      });

      test('filled in both ways in one press, then removed here: the next '
          'press deletes it from the cloud instead of downloading it '
          'again', () async {
        await importComic(a, ['第1話', '第2話']);
        await sync(a);
        await importComic(b, ['第1話', '第3話']);
        final both = await b.localBooks().plan();
        expect(both.of(LocalBookAction.upload), hasLength(1));
        expect(both.of(LocalBookAction.download), hasLength(1));
        expect((await b.localBooks().run(both)).failures, isEmpty);

        b.use();
        await BookStorageService(
          bookDao: b.books,
          chapterDao: b.chapters,
        ).discardBook((await b.shelf()).single);
        final next = await b.localBooks().plan();

        expect(next.of(LocalBookAction.download), isEmpty);
        expect(next.of(LocalBookAction.deleteRemote), hasLength(1));
      });

      test('a new chapter that failed to go up, then the comic removed here: '
          'the next press still deletes it from the cloud', () async {
        await importComic(a, ['第1話', '第2話']);
        await sync(a);
        await sync(b);
        await importComic(b, ['第1話', '第2話', '第3話']);
        final mine = (await b.shelf()).single;
        final third = (await b.chapters.getByBook(mine.bookUrl))
            .firstWhere((c) => c.title == '第3話');
        store.failingBlobs[LocalBookSync.comicChapterName(third.url)] =
            const SyncStoreException.file('同步空間拒絕存取這份檔案（HTTP 403）');
        final up = await b.localBooks().plan();
        expect(up.of(LocalBookAction.upload), hasLength(1));
        expect((await b.localBooks().run(up)).failures, hasLength(1));

        b.use();
        await BookStorageService(
          bookDao: b.books,
          chapterDao: b.chapters,
        ).discardBook(mine);
        final next = await b.localBooks().plan();

        expect(next.of(LocalBookAction.download), isEmpty);
        expect(next.of(LocalBookAction.deleteRemote), hasLength(1));
      });

      group('chapters sent up before an upload failed, then the comic '
          'removed here, are deleted from the cloud on the next press', () {
        Future<void> failOn(_Phone phone, String title) async {
          final book = (await phone.shelf()).single;
          final chapter = (await phone.chapters.getByBook(book.bookUrl))
              .firstWhere((c) => c.title == title);
          store.failingBlobs[LocalBookSync.comicChapterName(chapter.url)] =
              const SyncStoreException.file('同步空間拒絕存取這份檔案（HTTP 403）');
        }

        Future<void> removeAndPressAgain(_Phone phone) async {
          phone.use();
          await BookStorageService(
            bookDao: phone.books,
            chapterDao: phone.chapters,
          ).discardBook((await phone.shelf()).single);
          final next = await phone.localBooks().plan();
          expect(next.of(LocalBookAction.download), isEmpty);
          expect((await phone.localBooks().run(next)).failures, isEmpty);
        }

        test('a comic that never made it to the cloud', () async {
          await importComic(a, ['第1話', '第2話', '第3話']);
          await failOn(a, '第3話');
          final up = await a.localBooks().plan();
          expect((await a.localBooks().run(up)).failures, hasLength(1));
          expect(store.blobs.keys.where((k) => k.startsWith('comic_')), [
            isNotEmpty,
            isNotEmpty,
          ]);

          // 再按一次還是失敗：同一話不重複記。
          final again = await a.localBooks().plan();
          expect((await a.localBooks().run(again)).failures, hasLength(1));

          store.failingBlobs.clear();
          a.use();
          await BookStorageService(
            bookDao: a.books,
            chapterDao: a.chapters,
          ).discardBook((await a.shelf()).single);
          final next = await a.localBooks().plan();
          final clean = next.of(LocalBookAction.deleteRemote).single;
          expect(clean.name, '夜行', reason: '確認框寫得出是哪一本');
          expect(clean.chapters, hasLength(3), reason: '傳之前先記，失敗的那一話也在');
          expect((await a.localBooks().run(next)).failures, isEmpty);

          expect(
            store.blobs.keys.where((k) => k.startsWith('comic_')),
            isEmpty,
          );
          expect((await a.localBooks().plan()).isEmpty, isTrue);
        });

        test('chapters added to a synced comic', () async {
          await importComic(a, ['第1話', '第2話']);
          await sync(a);
          await importComic(a, ['第1話', '第2話', '第3話', '第4話']);
          await failOn(a, '第4話');
          final up = await a.localBooks().plan();
          expect((await a.localBooks().run(up)).failures, hasLength(1));

          store.failingBlobs.clear();
          await removeAndPressAgain(a);

          expect(
            store.blobs.keys.where((k) => k.startsWith('comic_')),
            isEmpty,
          );
        });
      });

      test('both uploaded under their own keys before seeing each other: '
          'they settle on one key and every chapter file stays', () async {
        await importComic(a, ['第1話', '第2話']);
        await importComic(b, ['第0話', '第1話']);
        final upA = await a.localBooks().plan();
        final upB = await b.localBooks().plan();
        expect((await a.localBooks().run(upA)).failures, isEmpty);
        expect((await b.localBooks().run(upB)).failures, isEmpty);
        expect(store.records.values.where((r) => !r.deleted), hasLength(2));

        for (var round = 0; round < 3; round++) {
          await sync(a);
          await sync(b);
        }

        await expectOneBook(a, ['第0話', '第1話', '第2話']);
        await expectOneBook(b, ['第0話', '第1話', '第2話']);
        expect(
          (await a.shelf()).single.fileFingerprint,
          (await b.shelf()).single.fileFingerprint,
        );
        expect(store.records.values.where((r) => !r.deleted), hasLength(1));
        expect(
          store.blobs.keys.where((k) => k.startsWith('comic_')),
          hasLength(3),
        );
        expect((await a.localBooks().plan()).isEmpty, isTrue);
        expect((await b.localBooks().plan()).isEmpty, isTrue);
      });
    });

    test('a book removed on one phone is deleted from the cloud when that '
        'phone syncs, and leaves the other shelf when it does', () async {
      final mine = await a.import('夜航.txt', _novel);
      await a.syncLocalBooks();
      await b.syncLocalBooks();
      final theirs = (await b.shelf()).single;

      a.use();
      await BookStorageService(
        bookDao: a.books,
        chapterDao: a.chapters,
      ).discardBook(mine);
      expect(File(LocalBookService.filePathOf(mine)).existsSync(), isFalse);
      final delete = await a.localBooks().plan();
      expect(delete.of(LocalBookAction.deleteRemote), hasLength(1));
      await a.localBooks().run(delete);
      expect(store.blobs, isEmpty);
      expect(store.records[mine.fileFingerprint]!.deleted, isTrue);

      final remove = await b.localBooks().plan();
      expect(remove.of(LocalBookAction.removeHere), hasLength(1));
      await b.localBooks().run(remove);
      expect(await b.shelf(), isEmpty);
      expect(File(LocalBookService.filePathOf(theirs)).existsSync(), isFalse);
      expect((await a.localBooks().plan()).isEmpty, isTrue);
      expect((await b.localBooks().plan()).isEmpty, isTrue);
    });

    // 同一個檔在書架上有兩筆（還原了另一台的舊備份）：最近讀過的舊那筆排
    // 在前面，整組的判斷不能只看它。
    group('two shelf books with the same file', () {
      late Book fresh;
      late String oldUrl;

      /// [fresh] 剛匯入、還沒讀；另加一筆同一個檔、舊備份帶回來的書，
      /// 最近讀過（排在前面）、加進書架的時間是 [oldAdded]，原檔
      /// [oldHasFile] 時在這台。
      Future<void> twoBooks({
        required int oldAdded,
        bool oldHasFile = false,
      }) async {
        fresh = await a.import('夜航.txt', _novel);
        await a.books.upsert(
          (await a.books.getByUrl(fresh.bookUrl))!
              .copyWith(syncTime: 3000, durChapterTime: 0),
        );
        final oldPath = oldHasFile
            ? p.join(a.root.path, 'docs', 'InkpageBooks', '夜航（舊）.txt')
            : p.join(a.root.path, 'gone', '夜航.txt');
        if (oldHasFile) await File(oldPath).writeAsString(_novel);
        oldUrl = 'local://$oldPath';
        final chapters = await a.chapters.getByBook(fresh.bookUrl);
        await a.books.upsert(
          fresh.copyWith(
            bookUrl: oldUrl,
            syncTime: oldAdded,
            durChapterTime: 9000,
          ),
        );
        await a.chapters.insertChapters([
          for (final chapter in chapters)
            chapter.copyWith(bookUrl: oldUrl, url: '$oldUrl#${chapter.index}'),
        ]);
        expect((await a.shelf()).first.bookUrl, oldUrl, reason: '舊那筆排前面');
      }

      void deletedInCloudAt(int time) {
        store.files[LocalBookSync.fileName] = (
          SyncDocument({
            fresh.fileFingerprint!: SyncRecord(
              time: time,
              data: const {},
              deleted: true,
            ),
          }).encode(),
          1,
        );
      }

      test('a book added again after the cloud removal is uploaded, not '
          'removed', () async {
        await twoBooks(oldAdded: 1000);
        deletedInCloudAt(2000);

        final plan = await a.localBooks().plan();

        expect(plan.of(LocalBookAction.removeHere), isEmpty);
        expect(plan.of(LocalBookAction.upload), hasLength(1));
      });

      test('the same holds when both files are here', () async {
        await twoBooks(oldAdded: 1000, oldHasFile: true);
        deletedInCloudAt(2000);

        final plan = await a.localBooks().plan();

        expect(plan.of(LocalBookAction.removeHere), isEmpty);
        expect(plan.of(LocalBookAction.upload), hasLength(1));
      });

      test('the one whose file is missing still gets it back from the '
          'cloud', () async {
        await twoBooks(oldAdded: 1000);
        store.files[LocalBookSync.fileName] = (
          SyncDocument({
            fresh.fileFingerprint!: SyncRecord(
              time: 2000,
              data: {'name': '夜航', 'author': '', 'ext': 'txt', 'size': 10},
            ),
          }).encode(),
          1,
        );

        final plan = await a.localBooks().plan();

        expect(plan.of(LocalBookAction.download), hasLength(1));
      });

      test('the file that is here is uploaded when the other one is '
          'missing', () async {
        await twoBooks(oldAdded: 1000);

        final upload = (await a.localBooks().plan())
            .of(LocalBookAction.upload)
            .single;

        expect(upload.path, LocalBookService.filePathOf(fresh));
        expect(upload.bookUrls, unorderedEquals([fresh.bookUrl, oldUrl]));
      });
    });

    test('a phone that never pressed the button does not show the book, and '
        'importing the same file there picks up the progress', () async {
      final mine = await a.import('夜航.txt', _novel);
      await a.books.updateProgress(mine.bookUrl, 2, '第三章 燈塔', 1);
      a.use();
      await a.sync.syncAll();
      b.use();
      await b.sync.syncAll();
      expect(await b.shelf(), isEmpty);

      final theirs = await b.import('夜航.txt', _novel);
      b.use();
      await b.sync.syncAll();
      expect((await b.books.getByUrl(theirs.bookUrl))!.chapterIndex, 2);
    });
  });

  group('repairs', () {
    test(
      'a phone that already had the book remembers it even when there is '
      'nothing to send, so removing it later deletes it from the cloud',
      () async {
        final mine = await a.import('夜航.txt', _novel);
        await a.syncLocalBooks();
        await b.import('別的名字.txt', _novel);

        // 兩邊都有：沒有事要做，按了也要記成同步過。
        expect((await b.localBooks().plan()).isEmpty, isTrue);
        b.use();
        await BookStorageService(
          bookDao: b.books,
          chapterDao: b.chapters,
        ).discardBook((await b.shelf()).single);

        final next = await b.localBooks().plan();
        expect(next.tasks.map((task) => task.action), [
          LocalBookAction.deleteRemote,
        ]);
        expect(next.tasks.single.fingerprint, mine.fileFingerprint);
      },
    );

    test(
      'importing the same file again puts a missing original back',
      () async {
        final mine = await a.import('夜航.txt', _novel);
        final path = LocalBookService.filePathOf(mine);
        File(path).deleteSync();

        final again = await a.import('夜航 (找回來的).txt', _novel);

        expect(again.bookUrl, mine.bookUrl);
        expect(File(path).readAsStringSync(), _novel);
        expect(await a.shelf(), hasLength(1));
      },
    );

    test('a missing original is downloaded back into place', () async {
      await a.import('夜航.txt', _novel);
      await a.syncLocalBooks();
      await b.syncLocalBooks();
      final theirs = (await b.shelf()).single;
      final path = LocalBookService.filePathOf(theirs);
      File(path).deleteSync();

      final plan = await b.localBooks().plan();
      expect(plan.tasks.map((task) => task.action), [LocalBookAction.download]);
      expect((await b.localBooks().run(plan)).failures, isEmpty);

      expect(File(path).readAsStringSync(), _novel);
      expect((await b.shelf()).single.bookUrl, theirs.bookUrl);
      final dir = Directory(p.join(b.root.path, 'docs', 'InkpageBooks'));
      expect(dir.listSync(), hasLength(1), reason: '下載的那份用完就刪');
    });

    test('a missing original that cannot be written back is moved into the '
        'library and the book follows it', () async {
      await a.import('夜航.txt', _novel);
      await a.syncLocalBooks();
      await b.syncLocalBooks();
      final book = (await b.shelf()).single;
      await b.books.updateProgress(book.bookUrl, 1, '第二章 霧', 2);
      final progressed = (await b.books.getByUrl(book.bookUrl))!;

      // 還原另一台的備份：書與目錄指著那台的 App 資料夾，這個路徑在這台
      // 寫不進去（上層是一個檔，不是資料夾）。
      final blocked = File(p.join(b.root.path, 'blocked'));
      await blocked.writeAsString('不是資料夾');
      final lostPath = p.join(blocked.path, '夜航.txt');
      final lostUrl = 'local://$lostPath';
      await b.moveBook(progressed, lostUrl);
      File(LocalBookService.filePathOf(book)).deleteSync();

      final plan = await b.localBooks().plan();
      expect(plan.tasks.map((task) => task.action), [LocalBookAction.download]);
      final result = await b.localBooks().run(plan);
      expect(result.failures, isEmpty);

      final repaired = (await b.shelf()).single;
      final repairedPath = LocalBookService.filePathOf(repaired);
      expect(repairedPath, isNot(lostPath));
      expect(File(repairedPath).readAsStringSync(), _novel);
      final repairedChapters = await b.chapters.getByBook(repaired.bookUrl);
      expect(repairedChapters, hasLength(3));
      expect(
        repairedChapters.every(
          (chapter) => chapter.url.startsWith(repaired.bookUrl),
        ),
        isTrue,
      );
      expect(repaired.chapterIndex, 1);
      expect(repaired.charOffset, 2);
      expect((await b.localBooks().plan()).isEmpty, isTrue);
    });

    test('two books with the same fingerprint each keep their own file, '
        'chapters and progress after moving', () async {
      await a.import('夜航.txt', _novel);
      await a.syncLocalBooks();
      await b.syncLocalBooks();
      final first = (await b.shelf()).single;
      await b.books.updateProgress(first.bookUrl, 2, '第三章 燈塔', 4);
      final saved = (await b.books.getByUrl(first.bookUrl))!;

      final blocked = File(p.join(b.root.path, 'blocked'));
      await blocked.writeAsString('不是資料夾');
      final lost1 = 'local://${p.join(blocked.path, '夜航.txt')}';
      final lost2 = 'local://${p.join(blocked.path, '夜航（舊）.txt')}';
      final chapters = await b.chapters.getByBook(saved.bookUrl);
      final second = saved.copyWith(
        bookUrl: lost2,
        name: '夜航（舊）',
        chapterIndex: 0,
        charOffset: 0,
        durChapterTitle: '第一章 夜航',
      );
      await b.books.upsert(second);
      await b.chapters.insertChapters([
        for (final chapter in chapters)
          chapter.copyWith(bookUrl: lost2, url: '$lost2#${chapter.index}'),
      ]);
      await b.moveBook(saved, lost1);
      File(LocalBookService.filePathOf(first)).deleteSync();

      final plan = await b.localBooks().plan();
      expect(plan.tasks.map((task) => task.action), [LocalBookAction.download]);
      expect((await b.localBooks().run(plan)).failures, isEmpty);

      final shelf = await b.shelf();
      expect(shelf, hasLength(2));
      for (final book in shelf) {
        final path = LocalBookService.filePathOf(book);
        expect(File(path).readAsStringSync(), _novel, reason: book.name);
        expect(await b.chapters.getByBook(book.bookUrl), hasLength(3));
      }
      final repaired = shelf.firstWhere((book) => book.name == '夜航');
      expect(repaired.bookUrl, isNot(lost1));
      expect(repaired.chapterIndex, 2);
      expect(repaired.charOffset, 4);
      final old = shelf.firstWhere((book) => book.name == '夜航（舊）');
      expect(old.bookUrl, isNot(lost2));
      expect(old.chapterIndex, 0);
      expect((await b.localBooks().plan()).isEmpty, isTrue);
    });

    test('a non-shelf book already at the download path is not overwritten '
        'or mixed into the repaired chapters', () async {
      await a.import('夜航.txt', _novel);
      await a.syncLocalBooks();
      await b.syncLocalBooks();
      final book = (await b.shelf()).single;
      final occupiedPath = LocalBookService.filePathOf(book);
      final occupiedUrl = book.bookUrl;
      final blocked = File(p.join(b.root.path, 'blocked'));
      await blocked.writeAsString('不是資料夾');
      final lostUrl = 'local://${p.join(blocked.path, '夜航.txt')}';
      final chapters = await b.chapters.getByBook(book.bookUrl);
      await b.moveBook(book, lostUrl);
      // 下載會選到原本的 InkpageBooks/夜航.txt：那裡已經有一本不在書架的
      // 舊書與它的章節，搬入時不能把它蓋掉或混進新目錄。
      final stale = book.copyWith(bookUrl: occupiedUrl, isInBookshelf: false);
      await b.books.upsert(stale);
      await b.chapters.insertChapters([
        chapters.first.copyWith(
          bookUrl: occupiedUrl,
          url: '$occupiedUrl#99',
          index: 99,
        ),
      ]);
      File(occupiedPath).deleteSync();

      final plan = await b.localBooks().plan();
      expect(plan.tasks.map((task) => task.action), [LocalBookAction.download]);
      expect((await b.localBooks().run(plan)).failures, isEmpty);

      final repaired = (await b.shelf()).single;
      expect(repaired.bookUrl, isNot(occupiedUrl));
      expect(
        File(LocalBookService.filePathOf(repaired)).readAsStringSync(),
        _novel,
      );
      expect(await b.chapters.getByBook(repaired.bookUrl), hasLength(3));
      expect(await b.books.getByUrl(occupiedUrl), isNotNull);
      final staleChapters = await b.chapters.getByBook(occupiedUrl);
      expect(staleChapters, hasLength(1));
      expect(staleChapters.single.index, 99);
    });

    test('a failure while moving books leaves every book and file where it '
        'was', () async {
      await a.import('夜航.txt', _novel);
      final book = (await a.shelf()).single;
      await a.books.updateProgress(book.bookUrl, 1, '第二章 霧', 2);
      final saved = (await a.books.getByUrl(book.bookUrl))!;
      final blocked = File(p.join(a.root.path, 'blocked'));
      await blocked.writeAsString('不是資料夾');
      final lostUrl = 'local://${p.join(blocked.path, '夜航.txt')}';
      await a.moveBook(saved, lostUrl);
      final source = File(p.join(a.root.path, 'picked', '夜航 (再匯入).txt'));
      await source.parent.create(recursive: true);
      await source.writeAsString(_novel);

      await expectLater(
        LocalBookService().addToShelf(
          source.path,
          bookDao: a.books,
          chapterDao: _FailingChapterDao(a.db),
        ),
        throwsA(isA<StateError>()),
      );

      final still = (await a.books.getByUrl(lostUrl))!;
      expect(still.chapterIndex, 1);
      expect(still.charOffset, 2);
      expect(await a.chapters.getByBook(lostUrl), hasLength(3));
      final copied = File(
        p.join(a.root.path, 'docs', 'InkpageBooks', '夜航 (再匯入).txt'),
      );
      expect(copied.existsSync(), isFalse);
    });

    // 這台有一本好好的「夜航」，又還原了另一台的備份帶回同一個檔的另一筆
    // （原檔在那台的路徑、寫不回去）。再選一次同名同內容的檔補那一筆時，
    // 本地書資料夾裡那份是好的那本在用的，不是這次複製的，不能刪。
    group('repairing a book whose original sits where another book already '
        'keeps the same file', () {
      late Book kept;
      late String keptPath;
      late String lostUrl;

      setUp(() async {
        kept = await a.import('夜航.txt', _novel);
        keptPath = LocalBookService.filePathOf(kept);
        final blocked = File(p.join(a.root.path, 'blocked'));
        await blocked.writeAsString('不是資料夾');
        lostUrl = 'local://${p.join(blocked.path, '夜航.txt')}';
        final chapters = await a.chapters.getByBook(kept.bookUrl);
        await a.books.upsert(kept.copyWith(bookUrl: lostUrl));
        await a.chapters.insertChapters([
          for (final chapter in chapters)
            chapter.copyWith(
              bookUrl: lostUrl,
              url: '$lostUrl#${chapter.index}',
            ),
        ]);
      });

      test('keeps that file when the repair succeeds', () async {
        await a.import('夜航.txt', _novel);

        expect(File(keptPath).readAsStringSync(), _novel);
        expect(await a.books.getByUrl(kept.bookUrl), isNotNull);
        final shelf = await a.shelf();
        expect(shelf, hasLength(2));
        for (final book in shelf) {
          final path = LocalBookService.filePathOf(book);
          expect(File(path).readAsStringSync(), _novel, reason: path);
        }
      });

      test('keeps that file when the repair fails', () async {
        final picked = File(p.join(a.root.path, 'picked', '夜航.txt'));
        await picked.parent.create(recursive: true);
        await picked.writeAsString(_novel);

        await expectLater(
          LocalBookService().addToShelf(
            picked.path,
            bookDao: a.books,
            chapterDao: _FailingChapterDao(a.db),
          ),
          throwsA(isA<StateError>()),
        );

        expect(File(keptPath).readAsStringSync(), _novel);
        expect(await a.books.getByUrl(lostUrl), isNotNull);
      });
    });

    test('removing one of two books that share an original keeps the '
        'file', () async {
      final mine = await a.import('夜航.txt', _novel);
      // 還原的舊資料：另一筆書指著同一個檔。
      await a.books.upsert(
        mine.copyWith(bookUrl: LocalBookService.filePathOf(mine)),
      );

      a.use();
      await BookStorageService(
        bookDao: a.books,
        chapterDao: a.chapters,
      ).discardBook(mine);

      expect(File(LocalBookService.filePathOf(mine)).existsSync(), isTrue);
    });

    test('a file sent up whose record never made it is deleted from the '
        'cloud once the book is removed here', () async {
      final mine = await a.import('夜航.txt', _novel);
      store.beforeWrite = (name) async =>
          throw const SyncStoreException.file('同步空間拒絕存取這份檔案（HTTP 403）');
      final failed = await a.syncLocalBooks();
      expect(failed.failures, hasLength(1));
      expect(store.blobs, hasLength(1));
      store.beforeWrite = null;

      a.use();
      await BookStorageService(
        bookDao: a.books,
        chapterDao: a.chapters,
      ).discardBook(mine);
      final cleanup = await a.localBooks().plan();
      expect(cleanup.tasks.map((task) => task.action), [
        LocalBookAction.deleteRemote,
      ]);
      await a.localBooks().run(cleanup);
      expect(store.blobs, isEmpty);
    });

    test('a removal another phone wrote at the same moment is not '
        'overwritten', () async {
      await a.import('甲.txt', '甲的內容\n');
      await a.import('乙.txt', '乙的內容\n');
      await a.syncLocalBooks();
      await b.syncLocalBooks();
      // B 移出甲、按下同步本地書；A 同時在改小紀錄，一直被 B 搶先。
      final bookA = (await b.shelf()).firstWhere((book) => book.name == '甲');
      b.use();
      await BookStorageService(
        bookDao: b.books,
        chapterDao: b.chapters,
      ).discardBook(bookA);
      await b.syncLocalBooks();
      expect(store.records[bookA.fileFingerprint]!.deleted, isTrue);

      await a.import('丙.txt', '丙的內容\n');
      store.beforeWrite = (name) async {
        final current = store.files[name]!;
        store.files[name] = (current.$1, current.$2 + 1);
      };
      final result = await a.syncLocalBooks();
      store.beforeWrite = null;

      expect(result.failures.single.reason, '另一台手機同時在同步本地書，稍後再按一次');
      expect(store.records[bookA.fileFingerprint]!.deleted, isTrue);
    });
  });

  group('stopping', () {
    test('cancelling stops between books and keeps the ones done; the rest '
        'go next time', () async {
      await a.import('甲.txt', '甲的內容\n');
      await a.import('乙.txt', '乙的內容\n');
      final session = a.localBooks();
      final plan = await session.plan();
      expect(plan.tasks, hasLength(2));

      final steps = <int>[];
      var cancel = false;
      final result = await session.run(
        plan,
        onProgress: (progress) {
          steps.add(progress.step);
          cancel = true;
        },
        cancelled: () => cancel,
      );

      expect(result.cancelled, isTrue);
      expect(result.done, 1);
      expect(steps, [1]);
      expect(store.blobs, hasLength(1));
      final rest = await a.localBooks().plan();
      expect(rest.tasks.map((task) => task.name), [plan.tasks.last.name]);
    });

    /// 傳 [name] 時停住，等到取消才斷線（同真的同步空間：斷線丟
    /// [SyncCancelled]）；沒有把取消接進來的話等不到，測試逾時。
    void stallOn(String name, {required void Function() started}) {
      store.beforeTransfer = (file, cancel) async {
        if (file != name) return;
        started();
        await cancel;
        throw const SyncCancelled();
      };
    }

    /// 這台放同步本地書暫存檔的資料夾裡還有的檔。
    List<FileSystemEntity> leftovers(_Phone phone) {
      final dir = Directory(p.join(phone.root.path, 'temp', 'local_book_sync'));
      return dir.existsSync() ? dir.listSync() : const [];
    }

    test('cancelling while a book is uploading drops it at once and leaves '
        'no temporary file; it goes next time', () async {
      final stalled = await a.import('甲.txt', '甲的內容\n');
      var cancel = false;
      stallOn(
        LocalBookSync.originalName(stalled.fileFingerprint!, 'txt'),
        started: () => cancel = true,
      );
      final session = a.localBooks();

      final result = await session
          .run(await session.plan(), cancelled: () => cancel)
          .timeout(const Duration(seconds: 10));

      expect(result.cancelled, isTrue);
      expect(result.failures, isEmpty);
      expect(result.done, 0);
      expect(store.blobs, isEmpty);
      expect(leftovers(a), isEmpty);
      store.beforeTransfer = null;
      final rest = await a.localBooks().plan();
      expect(rest.tasks.map((task) => task.name), ['甲']);
    });

    test('cancelling while a book is downloading leaves nothing behind on '
        'this phone', () async {
      final mine = await a.import('夜航.txt', _novel);
      await a.syncLocalBooks();
      var cancel = false;
      stallOn(
        LocalBookSync.originalName(mine.fileFingerprint!, 'txt'),
        started: () => cancel = true,
      );
      final session = b.localBooks();

      final result = await session
          .run(await session.plan(), cancelled: () => cancel)
          .timeout(const Duration(seconds: 10));

      expect(result.cancelled, isTrue);
      expect(result.failures, isEmpty);
      expect(await b.shelf(), isEmpty);
      expect(leftovers(b), isEmpty);
      final dir = Directory(p.join(b.root.path, 'docs', 'InkpageBooks'));
      expect(dir.existsSync() ? dir.listSync() : const [], isEmpty);
    });

    test('上次被殺留下的暫存檔與漫畫暫存資料夾，下次同步開始時清掉', () async {
      void plantLeftovers() {
        final syncTemp = Directory(
          p.join(a.root.path, 'temp', 'local_book_sync'),
        )..createSync(recursive: true);
        File(p.join(syncTemp.path, 'upload_old.txt.gz')).writeAsBytesSync([1]);
        File(p.join(syncTemp.path, 'download_old.txt.gz'))
            .writeAsBytesSync([2]);
        final comicTemp = Directory(
          p.join(a.root.path, 'temp', 'comic_sync', 'old_fp'),
        )..createSync(recursive: true);
        File(p.join(comicTemp.path, '00000.cbz.part')).writeAsBytesSync([3]);
      }

      plantLeftovers();
      await a.localBooks().plan();
      expect(leftovers(a), isEmpty);
      expect(
        Directory(p.join(a.root.path, 'temp', 'comic_sync')).existsSync(),
        isFalse,
      );

      plantLeftovers();
      await a.localBooks().run(const LocalBookSyncPlan(tasks: [], settled: {}));
      expect(leftovers(a), isEmpty);
      expect(
        Directory(p.join(a.root.path, 'temp', 'comic_sync')).existsSync(),
        isFalse,
      );
    });

    test('以前下載到一半留在本地書資料夾的 .part 檔，下次同步時清掉', () async {
      final book = await a.import('甲.txt', '甲的內容\n');
      final library = p.dirname(LocalBookService.filePathOf(book));
      File(p.join(library, '乙.epub.part')).writeAsBytesSync([1]);
      File(p.join(library, '丙 (2).txt.part')).writeAsBytesSync([2]);
      // 漫畫資料夾裡的是匯入中的一話，不歸同步管。
      final chapter = File(p.join(library, '漫畫', '00.cbz.part'))
        ..createSync(recursive: true);

      await a.localBooks().plan();

      expect(
        [
          for (final file in Directory(library).listSync())
            p.basename(file.path),
        ]..sort(),
        ['漫畫', '甲.txt'],
      );
      expect(chapter.existsSync(), isTrue);
    });

    test('a book that fails is reported with the reason, the others go on, '
        'and it is sent again next time', () async {
      final first = await a.import('甲.txt', '甲的內容\n');
      await a.import('乙.txt', '乙的內容\n');
      final name = LocalBookSync.originalName(first.fileFingerprint!, 'txt');
      store.failingBlobs[name] = const SyncStoreException.file(
        '同步空間拒絕存取這份檔案（HTTP 403）',
      );

      final result = await a.syncLocalBooks();
      expect(result.done, 1);
      expect(result.failures.single.task.name, '甲');
      expect(result.failures.single.reason, '同步空間拒絕存取這份檔案（HTTP 403）');

      store.failingBlobs.clear();
      final retry = await a.localBooks().plan();
      expect(retry.tasks.map((task) => task.name), ['甲']);
      expect((await a.localBooks().run(retry)).failures, isEmpty);
      expect(store.blobs, hasLength(2));
    });

    test('a space that is down stops at the first book', () async {
      await a.import('甲.txt', '甲的內容\n');
      await a.import('乙.txt', '乙的內容\n');
      final session = a.localBooks();
      final plan = await session.plan();
      final first = plan.tasks.first;
      store.failingBlobs[LocalBookSync.originalName(first.fingerprint, 'txt')] =
          const SyncStoreException('連不上同步空間，檢查網址與網路');

      final result = await session.run(plan);
      expect(result.done, 0);
      expect(result.failures, hasLength(1));
      expect(store.blobs, isEmpty);
    });

    test('a download whose content does not match its fingerprint is not '
        'added', () async {
      final mine = await a.import('夜航.txt', _novel);
      await a.syncLocalBooks();
      final name = LocalBookSync.originalName(mine.fileFingerprint!, 'txt');
      store.blobs[name] = Uint8List.fromList(gzip.encode('被改過的內容'.codeUnits));

      final result = await b.syncLocalBooks();
      expect(result.failures.single.reason, '下載的原檔不完整，下次再試');
      expect(await b.shelf(), isEmpty);
      b.use();
      final dir = Directory(p.join(b.root.path, 'docs', 'InkpageBooks'));
      expect(dir.existsSync() ? dir.listSync() : const [], isEmpty);
    });
  });

  group('下載的途中讀者自己匯入', () {
    const other = '第一章 晨霧\n這是另一份。\n第二章 港口\n內容完全不同。\n';

    String textOf(Book book) =>
        File(LocalBookService.filePathOf(book)).readAsStringSync();

    /// 這台放本地書原檔與同步暫存檔的資料夾裡還有的檔名。
    List<String> filesOf(_Phone phone, List<String> folder) {
      final dir = Directory(p.joinAll([phone.root.path, ...folder]));
      if (!dir.existsSync()) return const [];
      return [for (final file in dir.listSync()) p.basename(file.path)]..sort();
    }

    List<String> library(_Phone phone) =>
        filesOf(phone, const ['docs', 'InkpageBooks']);
    List<String> temp(_Phone phone) =>
        filesOf(phone, const ['temp', 'local_book_sync']);

    /// b 下載「夜航」的途中匯入 [content] 的「夜航.txt」。
    Future<Book> Function() importWhileDownloading(String content) {
      Book? own;
      store.beforeTransfer = (_, _) async {
        own ??= await b.import('夜航.txt', content);
      };
      return () async => (await b.books.getByUrl(own!.bookUrl))!;
    }

    setUp(() async {
      await a.import('夜航.txt', _novel);
      await a.syncLocalBooks();
    });

    test('同名、內容不同：兩本都在，各自的內容都對', () async {
      final own = importWhileDownloading(other);

      final result = await b.syncLocalBooks();

      expect(result.failures, isEmpty);
      expect(textOf(await own()), other);
      final ownUrl = (await own()).bookUrl;
      final synced = (await b.shelf()).singleWhere(
        (book) => book.bookUrl != ownUrl,
      );
      expect(textOf(synced), _novel);
      expect(synced.name, '夜航');
      expect(library(b), ['夜航 (2).txt', '夜航.txt']);
      expect(temp(b), isEmpty);
    });

    test('同一個檔：只有一本，原檔還在', () async {
      final own = importWhileDownloading(_novel);

      final result = await b.syncLocalBooks();

      expect(result.failures, isEmpty);
      expect((await b.shelf()).single.bookUrl, (await own()).bookUrl);
      expect(textOf(await own()), _novel);
      expect(library(b), ['夜航.txt']);
      expect(temp(b), isEmpty);
    });

    test('下載的檔不完整：只丟掉暫存檔', () async {
      final name = store.blobs.keys.single;
      store.blobs[name] = Uint8List.fromList(gzip.encode('壞掉'.codeUnits));
      final own = importWhileDownloading(other);

      final result = await b.syncLocalBooks();

      expect(result.failures.single.reason, '下載的原檔不完整，下次再試');
      expect(textOf(await own()), other);
      expect(library(b), ['夜航.txt']);
      expect(temp(b), isEmpty);
    });

    test('下載中斷：只丟掉暫存檔', () async {
      final own = importWhileDownloading(other);
      store.failingBlobs[store.blobs.keys.single] =
          const SyncStoreException.file('連線中斷');

      final result = await b.syncLocalBooks();

      expect(result.failures.single.reason, '連線中斷');
      expect(textOf(await own()), other);
      expect(library(b), ['夜航.txt']);
      expect(temp(b), isEmpty);
    });

    test('兩種格式都收進同步的暫存資料夾：App 途中被關掉，下次同步會清', () async {
      final epub = 'e' * 64;
      store.files[LocalBookSync.fileName] = (
        SyncDocument({
          ...store.records,
          epub: SyncRecord(
            time: 1,
            data: const {'name': '霧', 'author': '某人', 'ext': 'epub'},
          ),
        }).encode(),
        2,
      );

      await b.syncLocalBooks();

      expect(store.receivedAt, hasLength(2));
      expect(
        {for (final path in store.receivedAt) p.dirname(path)},
        {p.join(b.root.path, 'temp', 'local_book_sync')},
      );
    });

    test('加進書架失敗：讀者的檔不動，下次再下載', () async {
      final own = importWhileDownloading(other);
      final session = b.localBooks(chapterDao: _FailingChapterDao(b.db));

      final result = await session.run(await session.plan());

      expect(result.failures, hasLength(1));
      expect((await b.shelf()).single.bookUrl, (await own()).bookUrl);
      expect(textOf(await own()), other);
      expect(library(b), ['夜航.txt']);
      expect(temp(b), isEmpty);
      expect((await b.syncLocalBooks()).failures, isEmpty);
      expect(await b.shelf(), hasLength(2));
    });
  });

  group('原檔大小上限', () {
    late int? previous;

    setUp(() {
      previous = TxtParser.debugMaxFileBytes;
    });
    tearDown(() {
      TxtParser.debugMaxFileBytes = previous;
    });

    test('上傳時超過上限的那一本失敗，其他本照常', () async {
      final small = await a.import('小.txt', '第一章 甲\n短內容。\n');
      await a.import('大.txt', _novel);
      TxtParser.debugMaxFileBytes = await File(
        LocalBookService.filePathOf(small),
      ).length();

      final result = await a.syncLocalBooks();

      expect(result.failures.single.task.name, '大');
      expect(result.failures.single.reason, contains('太大'));
      expect(store.blobs.keys, [
        LocalBookSync.originalName(small.fileFingerprint!, 'txt'),
      ]);
      expect(store.records.keys, [small.fileFingerprint]);
      expect(await a.shelf(), hasLength(2));
    });

    test('上傳超限不會先記基準，之後移出書架也不會寫刪除紀錄', () async {
      final book = await a.import('大.txt', _novel);
      TxtParser.debugMaxFileBytes = 10;

      final failed = await a.syncLocalBooks();

      expect(failed.failures.single.task.name, '大');
      expect(await a.bases.read(LocalBookSync.kind), isEmpty);
      expect(store.records, isEmpty);

      // 移出書架後再按一次：沒有基準，不會被當成雲端有沒傳完的檔。
      await a.books.deleteByUrl(book.bookUrl);
      final removed = await a.syncLocalBooks();
      expect(removed.failures, isEmpty);
      expect(store.records, isEmpty);
    });

    test('下載時超過上限的那一本失敗，其他本照常，遠端與本機書架都不變', () async {
      final small = await a.import('小.txt', '第一章 甲\n短內容。\n');
      await a.import('大.txt', _novel);
      expect((await a.syncLocalBooks()).failures, isEmpty);
      expect(store.blobs, hasLength(2));
      TxtParser.debugMaxFileBytes = await File(
        LocalBookService.filePathOf(small),
      ).length();

      final result = await b.syncLocalBooks();

      expect(result.failures.single.task.name, '大');
      expect(result.failures.single.reason, contains('解開後太大'));
      expect((await b.shelf()).single.name, '小');
      expect(store.blobs, hasLength(2));
      b.use();
      final dir = Directory(p.join(b.root.path, 'docs', 'InkpageBooks'));
      expect(
        dir.listSync().where((entry) => entry.path.endsWith('.part')),
        isEmpty,
      );
    });

    test('TXT 解開後超過上限：不寫檔，回報解開後太大', () async {
      Directory(a.root.path).createSync(recursive: true);
      final content = Uint8List(4096)..fillRange(0, 4096, 65);
      final source = File(p.join(a.root.path, 'source.txt'))
        ..writeAsBytesSync(content);
      final print = await fingerprintOfFile(source.path);
      final compressed = File(p.join(a.root.path, 'source.txt.gz'))
        ..writeAsBytesSync(gzip.encode(content));
      final path = p.join(a.root.path, '解開後太大.txt');

      final result = await unpackLocalBookOriginal(
        compressed.path,
        'txt',
        path,
        print,
        maxBytes: 1024,
      );

      expect(result, (ok: false, tooLarge: true));
      expect(await File('$path.part').exists(), isFalse);
      expect(await File(path).exists(), isFalse);
    });

    test('TXT 解開後剛好在上限內照常寫入', () async {
      Directory(a.root.path).createSync(recursive: true);
      final content = Uint8List(1024)..fillRange(0, 1024, 65);
      final source = File(p.join(a.root.path, 'source.txt'))
        ..writeAsBytesSync(content);
      final print = await fingerprintOfFile(source.path);
      final compressed = File(p.join(a.root.path, 'source.txt.gz'))
        ..writeAsBytesSync(gzip.encode(content));
      final path = p.join(a.root.path, '剛好.txt');

      final result = await unpackLocalBookOriginal(
        compressed.path,
        'txt',
        path,
        print,
        maxBytes: content.length,
      );

      expect(result, (ok: true, tooLarge: false));
      expect(File(path).readAsBytesSync(), content);
    });
  });
}

/// 寫章節時一定失敗，用來看搬書的交易有沒有整批回復。
class _FailingChapterDao extends ChapterDao {
  _FailingChapterDao(super.db);

  @override
  Future<void> insertChapters(List<BookChapter> chapterList) async {
    throw StateError('寫入章節失敗');
  }
}

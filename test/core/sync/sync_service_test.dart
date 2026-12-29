import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/sync_store_blobs.dart';

import 'package:night_reader/core/diagnostics/crash_trail.dart';
import 'package:night_reader/core/storage/book_toc_replacer.dart';
import 'package:night_reader/core/storage/book_toc_reverser.dart';
import 'package:night_reader/core/database/dao/highlight_dao.dart';
import 'package:night_reader/core/database/dao/bookmark_dao.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_group_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/database/dao/replace_rule_dao.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_group.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/book/chapter_alignment.dart';
import 'package:night_reader/core/models/reading/bookmark.dart';
import 'package:night_reader/core/models/reading/highlight.dart';
import 'package:night_reader/core/models/replace_rule.dart';
import 'package:night_reader/core/storage/book_storage_service.dart';
import 'package:night_reader/core/sync/bookmark_sync.dart';
import 'package:night_reader/core/sync/bookshelf_sync.dart';
import 'package:night_reader/core/sync/highlight_sync.dart';
import 'package:night_reader/core/sync/progress_sync.dart';
import 'package:night_reader/core/sync/replace_rule_sync.dart';
import 'package:night_reader/core/sync/shelf_group_sync.dart';
import 'package:night_reader/core/sync/source_sync.dart';
import 'package:night_reader/core/sync/sync_base_storage.dart';
import 'package:night_reader/core/sync/sync_kind.dart';
import 'package:night_reader/core/sync/sync_records.dart';
import 'package:night_reader/core/sync/sync_service.dart';
import 'package:night_reader/core/sync/sync_settings.dart';
import 'package:night_reader/core/sync/sync_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 第一次讀選了哪個同步空間時停住，等 [gate]。
class _SlowSettings extends SyncSettings {
  _SlowSettings(super.prefs);

  final Completer<void> gate = Completer<void>();
  bool _waited = false;

  @override
  Future<SyncSpace> space() async {
    if (!_waited) {
      _waited = true;
      await gate.future;
    }
    return super.space();
  }
}

/// 記在記憶體裡的同步空間；版本是寫入次數。
class _MemoryStore with SyncStoreBlobs implements SyncStore {
  final Map<String, (String, int)> files = {};
  int writes = 0;

  /// 下一次寫入前先插進別台的一次寫入（模擬兩台同時同步）。
  Future<void> Function()? beforeNextWrite;

  @override
  Future<void> check() async {}

  /// 每份檔整份讀了幾次。
  final Map<String, int> reads = {};

  /// 讀檔前先等它傳回的（模擬網路慢）；傳回 null 就不等。
  Future<void>? Function(String name)? beforeNextRead;

  @override
  Future<SyncFile?> read(String name) async {
    await beforeNextRead?.call(name);
    reads.update(name, (count) => count + 1, ifAbsent: () => 1);
    final file = files[name];
    return file == null ? null : SyncFile(file.$1, version: '${file.$2}');
  }

  @override
  Future<String?> version(String name) async {
    final file = files[name];
    return file == null ? null : '${file.$2}';
  }

  @override
  Future<void> write(
    String name,
    String content, {
    String? ifVersion,
    bool ifAbsent = false,
  }) async {
    final hook = beforeNextWrite;
    beforeNextWrite = null;
    if (hook != null) await hook();
    final current = files[name];
    if (ifAbsent && current != null) throw const SyncConflict();
    if (ifVersion != null && '${current?.$2}' != ifVersion) {
      throw const SyncConflict();
    }
    writes++;
    files[name] = (content, (current?.$2 ?? 0) + 1);
  }
}

/// 移出書架只刪資料庫裡的書；正文、封面檔這些不在測試裡。
class _Storage implements BookStorageService {
  _Storage(this.books, [List<String>? discarded]) : discarded = discarded ?? [];

  final BookDao books;

  /// 被移出書架、清掉正文與目錄的書（網址）。
  final List<String> discarded;

  @override
  Future<bool> discardBook(
    Book book, {
    bool Function(Book stored)? keepIf,
  }) async {
    discarded.add(book.bookUrl);
    await books.deleteByUrl(book.bookUrl);
    return true;
  }

  @override
  Future<void> removeFromShelf(String Function() currentUrl) =>
      throw UnimplementedError();

  @override
  Future<void> discardUnshelvedBooks() => throw UnimplementedError();

  @override
  Future<void> clearDownloads(Book book) => throw UnimplementedError();
}

/// 指定檔案讀不了的同步空間（模擬雲端對某一份檔回 403、或整個連不上）。
class _FailingStore extends _MemoryStore {
  /// 檔名 → 讀這份檔時丟的錯。
  final Map<String, Exception> failing = {};

  @override
  Future<SyncFile?> read(String name) {
    if (failing[name] case final error?) throw error;
    return super.read(name);
  }
}

/// 只有幾筆固定紀錄的資料種類，用來測整輪同步的流程。
class _FakeKind extends SyncKind {
  _FakeKind(this.name, this.records);

  @override
  final String name;
  final Map<String, SyncRecord> records;
  final Map<String, SyncRecord> received = {};

  @override
  bool get hasOwnTime => true;

  @override
  Future<Map<String, SyncRecord>> local() async => records;

  @override
  Future<Map<String, SyncRecord>> apply(Map<String, SyncRecord> remote) async {
    received.addAll(remote);
    return remote;
  }
}

class _Phone {
  _Phone(
    _MemoryStore store,
    Directory dir,
    this.prefs, {
    DateTime Function()? clock,
  }) : db = AppDatabase.forTesting(NativeDatabase.memory()) {
    books = BookDao(db);
    groups = BookGroupDao(db);
    chapters = ChapterDao(db);
    sources = BookSourceDao(db);
    rules = ReplaceRuleDao(db);
    bookmarks = BookmarkDao(db);
    highlights = HighlightDao(db);
    sync = SyncService(
      settings: SyncSettings(),
      bases: SyncBaseStorage(directory: () async => dir),
      storeFactory: (_, _, _) => store,
      bookDao: books,
      chapterDao: chapters,
      database: db,
      clock: clock,
      // 和 App 一樣的順序：進度最先，書架之後再一次。
      kinds: (service) => [
        progress(service),
        SourceSync(
          dao: sources,
          bookDao: books,
          prefs: prefs,
          move: (source, previousUrl) =>
              sources.saveEdited(source, previousUrl: previousUrl),
        ),
        ReplaceRuleSync(dao: rules),
        BookshelfSync(
          bookDao: books,
          tocReverser: reverser,
          storage: _Storage(books, discarded),
          isOpen: service.isBookOpen,
          download: downloaded.add,
          // 偏好設定兩台共用，改名的紀錄要各記各的。
          renames: BookRenames(prefs, namespace: dir.path),
        ),
        progress(service),
        ShelfGroupSync(
          groups: groups,
          books: books,
          isOpen: service.isBookOpen,
        ),
        BookmarkSync(dao: bookmarks),
        HighlightSync(dao: highlights),
      ],
    );
  }

  BookTocReverser get reverser => BookTocReverser(
    bookDao: books,
    chapterDao: chapters,
    bookmarkDao: bookmarks,
    highlightDao: highlights,
  );

  ProgressSync progress(SyncService service) => ProgressSync(
    bookDao: books,
    chapterDao: chapters,
    isOpen: service.isBookOpen,
  );

  final AppDatabase db;

  /// 偏好設定在測試裡只有一份，兩台共用（書源改網址的紀錄、同步設定）。
  final SharedPreferences prefs;
  late final BookDao books;
  late final BookGroupDao groups;
  late final ChapterDao chapters;
  late final BookSourceDao sources;
  late final ReplaceRuleDao rules;
  late final BookmarkDao bookmarks;
  late final HighlightDao highlights;
  late final SyncService sync;

  /// 照書架自動下載的書（網址）。
  final List<String> downloaded = [];

  /// 被移出書架、清掉的書（網址）。
  final List<String> discarded = [];

  Future<void> addBook(
    String url, {
    required List<String> toc,
    int chapterIndex = 0,
    int charOffset = 0,
    int time = 0,
    int addedTime = 0,
    String name = '夜航',
    String author = '某人',
    int type = 0,
    int group = 0,
    bool reverseToc = false,
  }) async {
    await books.upsert(
      Book(
        bookUrl: url,
        // 網路書；沒給書源的書預設是本地書，書架同步不管。
        origin: 'src',
        name: name,
        author: author,
        type: type,
        group: group,
        isInBookshelf: true,
        chapterIndex: chapterIndex,
        charOffset: charOffset,
        durChapterTitle: toc[chapterIndex],
        durChapterTime: time,
        progressTime: time,
        syncTime: addedTime,
        readConfig: reverseToc ? (ReadConfig()..reverseToc = true) : null,
      ),
    );
    await chapters.insertChapters([
      for (final (i, title) in toc.indexed)
        BookChapter(url: '$url/$i', title: title, bookUrl: url, index: i),
    ]);
  }

  /// 建一個讀者分組；[syncId] 不給時照名稱與位元編一個，兩台各自建的不會
  /// 一樣，第一次同步要照名稱配對。
  Future<BookGroup> addGroup(
    String name, {
    String? syncId,
    int order = 0,
    int? groupId,
  }) async {
    final id = groupId ?? (await groups.nextGroupId())!;
    final group = BookGroup(
      groupId: id,
      groupName: name,
      order: order,
      syncId: syncId ?? 'id-$name-$id',
    );
    await groups.upsert(group);
    return group;
  }

  /// 書的分組歸屬換成這幾組的位元遮罩。
  Future<void> setBookGroup(String url, int mask) =>
      books.setBookGroups([url], mask);

  Future<Map<String, BookGroup>> groupsByName() async => {
    for (final group in await groups.getAll()) group.groupName: group,
  };

  Future<Iterable<BookGroup>> groupsNamed(String name) async =>
      (await groups.getAll()).where((group) => group.groupName == name);

  Future<Book> book(String url) async => (await books.getByUrl(url))!;
}

/// 等日常的同步（含途中補跑的輪次）做完。
Future<void> _settled(SyncService sync) async {
  await pumpEventQueue();
  while (sync.status.value.running) {
    await pumpEventQueue();
  }
}

void main() {
  // 刪書源時會清它在快取裡的登入資料，快取找存放的資料夾要用到。
  TestWidgetsFlutterBinding.ensureInitialized();

  late _MemoryStore store;
  late _Phone a;
  late _Phone b;
  late Directory baseDir;

  // 兩台手機各一個資料庫，是刻意的。
  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    store = _MemoryStore();
    final temp = await Directory.systemTemp.createTemp('nr-sync-test');
    baseDir = temp;
    addTearDown(() => temp.delete(recursive: true));
    a = _Phone(store, Directory('${temp.path}/a'), prefs);
    b = _Phone(store, Directory('${temp.path}/b'), prefs);
    addTearDown(a.db.close);
    addTearDown(b.db.close);
  });

  const toc = ['序', '第一章', '第二章', '第三章'];

  test('progress read on one phone lands on the other, matched by chapter '
      'title', () async {
    await a.addBook(
      'a-src',
      toc: toc,
      chapterIndex: 3,
      charOffset: 120,
      time: 200,
    );
    // B 的書源目錄多一章「楔子」，同一章的序號多 1。
    await b.addBook('b-src', toc: ['楔子', ...toc], time: 100);

    await a.sync.syncAll();
    await b.sync.syncAll();

    final book = await b.book('b-src');
    expect(book.chapterIndex, 4);
    expect(book.durChapterTitle, '第三章');
    expect(book.charOffset, 120);
    expect(b.sync.status.value.error, isNull);
  });

  test('opening a book without moving does not upload it again', () async {
    await a.addBook('a-src', toc: toc, chapterIndex: 2, time: 200);
    await b.addBook('b-src', toc: toc, time: 100);
    await a.sync.syncAll();
    await b.sync.syncAll();
    final writes = store.writes;

    // B 開書沒翻頁：位置一樣，時間更新。
    await b.books.updateProgress('b-src', 2, '第二章', 0);
    await b.sync.syncAll();
    await a.sync.syncAll();

    expect(store.writes, writes);
    expect((await a.book('a-src')).chapterIndex, 2);
  });

  group('only accepts cloud progress that is ahead in the book', () {
    test('a newer position behind this phone is not pulled', () async {
      await a.addBook(
        'a-src',
        toc: toc,
        chapterIndex: 0,
        charOffset: 0,
        time: 200,
      );
      await b.addBook(
        'b-src',
        toc: toc,
        chapterIndex: 2,
        charOffset: 50,
        time: 100,
      );
      await a.sync.syncAll();

      expect(await b.sync.pullProgress('b-src'), isNull);
    });

    test('a newer position behind this phone is not applied in the '
        'background either, and the cloud keeps it', () async {
      await a.addBook(
        'a-src',
        toc: toc,
        chapterIndex: 0,
        charOffset: 0,
        time: 200,
      );
      await b.addBook(
        'b-src',
        toc: toc,
        chapterIndex: 2,
        charOffset: 50,
        time: 100,
      );
      await a.sync.syncAll();
      final cloud = store.files['progress.json']!.$1;

      await b.sync.syncAll();
      expect((await b.book('b-src')).chapterIndex, 2, reason: '不把這台拉回去');
      expect(store.files['progress.json']!.$1, cloud, reason: '雲端不被這台蓋掉');

      // 下次再比也一樣：沒套用就不記成同步過，也不把這台的舊位置送上去。
      await b.sync.syncAll();
      expect(store.files['progress.json']!.$1, cloud);
      expect((await b.book('b-src')).chapterIndex, 2);
    });

    test('a newer position at the same place is not pulled', () async {
      await a.addBook(
        'a-src',
        toc: toc,
        chapterIndex: 1,
        charOffset: 10,
        time: 200,
      );
      await b.addBook(
        'b-src',
        toc: toc,
        chapterIndex: 1,
        charOffset: 10,
        time: 100,
      );
      await a.sync.syncAll();

      expect(await b.sync.pullProgress('b-src'), isNull);
    });

    test('more characters in the same chapter are pulled', () async {
      await a.addBook(
        'a-src',
        toc: toc,
        chapterIndex: 1,
        charOffset: 50,
        time: 200,
      );
      await b.addBook(
        'b-src',
        toc: toc,
        chapterIndex: 1,
        charOffset: 10,
        time: 100,
      );
      await a.sync.syncAll();

      final pulled = await b.sync.pullProgress('b-src');
      expect(pulled, isNotNull);
      expect(pulled!.progress.chapterIndex, 1);
      expect(pulled.progress.charOffset, 50);
    });

    test('a later chapter is pulled', () async {
      await a.addBook(
        'a-src',
        toc: toc,
        chapterIndex: 3,
        charOffset: 0,
        time: 200,
      );
      await b.addBook(
        'b-src',
        toc: toc,
        chapterIndex: 1,
        charOffset: 10,
        time: 100,
      );
      await a.sync.syncAll();

      final pulled = await b.sync.pullProgress('b-src');
      expect(pulled, isNotNull);
      expect(pulled!.progress.chapterIndex, 3);
    });

    test('a reversed table of contents counts the other phone\'s chapter '
        'numbers from the other end', () async {
      await a.addBook(
        'a-src',
        toc: const ['A0', 'A1', 'A2', 'A3'],
        chapterIndex: 1,
        time: 200,
      );
      await b.addBook(
        'b-src',
        toc: const ['B0', 'B1', 'B2', 'B3'],
        reverseToc: true,
        time: 100,
      );
      await a.sync.syncAll();

      final pulled = await b.sync.pullProgress('b-src');
      expect(pulled, isNotNull, reason: '另一台的序號 1 從這台數是 2，在後面');
      expect(
        pulled!.progress.chapterIndexIn(const [
          'B0',
          'B1',
          'B2',
          'B3',
        ], reversed: true),
        2,
      );
    });

    test('a reversed table of contents does not pull a mirrored position '
        'that is at this phone', () async {
      await a.addBook(
        'a-src',
        toc: const ['A0', 'A1', 'A2', 'A3'],
        chapterIndex: 3,
        time: 200,
      );
      await b.addBook(
        'b-src',
        toc: const ['B0', 'B1', 'B2', 'B3'],
        reverseToc: true,
        time: 100,
      );
      await a.sync.syncAll();

      expect(await b.sync.pullProgress('b-src'), isNull);
    });
  });

  group('a book taken off the shelf and added back', () {
    /// 雲端那本書的進度：章節序號、第幾個字、時間。
    Future<(int, int, int)> cloud() async {
      final records = SyncDocument.decode(store.files['progress.json']!.$1)
          .records;
      final record = records['夜航\t某人']!;
      return (
        record.data['chapterIndex'] as int,
        record.data['charOffset'] as int,
        record.time,
      );
    }

    setUp(() async {
      await a.addBook(
        'a-src',
        toc: toc,
        chapterIndex: 3,
        charOffset: 120,
        time: 200,
      );
      await a.sync.syncAll();
    });

    for (final syncedInBetween in [false, true]) {
      test(
        'resumes where the cloud left it '
        '(${syncedInBetween ? 'synced' : 'not synced'} while it was off)',
        () async {
          // 移出書架：這台的書沒了，雲端的進度留著。
          await a.books.deleteByUrl('a-src');
          if (syncedInBetween) await a.sync.syncAll();

          // 再從書源加回來：新的一本，位置在開頭、從沒移動過。
          await a.addBook('a-src', toc: toc);
          await a.sync.syncAll();

          final book = await a.book('a-src');
          expect((book.chapterIndex, book.charOffset), (3, 120));
          expect(await cloud(), (3, 120, 200));
        },
      );
    }

    test('and opened before syncing still gets the cloud progress', () async {
      await a.books.deleteByUrl('a-src');
      await a.addBook('a-src', toc: toc);

      final pulled = await a.sync.pullProgress('a-src');
      expect(pulled?.progress.chapterIndex, 3);
      expect(pulled?.progress.charOffset, 120);
    });

    test('from another source while the one read last is removed', () async {
      // 同一本書的另一個書源也在書架上，讀得比較早、停在別處。
      await a.addBook('a-other', toc: toc, chapterIndex: 1, time: 100);
      await a.sync.syncAll();
      expect(await cloud(), (3, 120, 200));

      await a.books.deleteByUrl('a-src');
      await a.sync.syncAll();

      final book = await a.book('a-other');
      expect((book.chapterIndex, book.charOffset), (3, 120));
      expect(await cloud(), (3, 120, 200));
    });

    test('and read again here still uploads the new position', () async {
      await a.books.deleteByUrl('a-src');
      await a.addBook('a-src', toc: toc);
      await a.books.updateProgress('a-src', 1, '第一章', 30);
      await a.sync.syncAll();

      expect(await cloud(), (1, 30, (await a.book('a-src')).progressTime));
    });
  });

  test('two phones syncing at once keep both books', () async {
    await a.addBook('a-src', toc: toc, chapterIndex: 1, time: 200);
    await b.books.upsert(
      Book(
        bookUrl: 'other',
        name: '別本',
        author: '別人',
        isInBookshelf: true,
        chapterIndex: 5,
        durChapterTitle: 'x',
        durChapterTime: 300,
      ),
    );
    // A 讀完雲端、還沒寫回時，B 先寫了一次。
    store.beforeNextWrite = () => b.sync.syncAll();
    await a.sync.syncAll();
    await b.sync.syncAll();

    expect(store.files['progress.json']!.$1, contains('別本'));
    expect(store.files['progress.json']!.$1, contains('夜航'));
  });

  test(
    'an open book is left to the reader, which commits after jumping',
    () async {
      await a.addBook('a-src', toc: toc, chapterIndex: 3, time: 200);
      await b.addBook('b-src', toc: toc, time: 100);
      await a.sync.syncAll();

      final opened = await b.book('b-src');
      final openHold = b.sync.openBook(opened);
      await b.sync.syncAll();
      expect((await b.book('b-src')).chapterIndex, 0, reason: '開著的書不在背景改');

      final pulled = await b.sync.pullProgress('b-src');
      expect(pulled, isNotNull);
      expect(pulled!.progress.chapterIndex, 3);

      // 閱讀器跳過去、存好位置後記成已同步；之後同步不再把它當新改動上傳。
      await b.books.updateProgress('b-src', 3, '第三章', 7);
      await pulled.commit(ProgressSync.recordOf(await b.book('b-src')));
      openHold.release();
      final writes = store.writes;
      await b.sync.syncAll();
      expect(store.writes, writes);
      expect(await b.sync.pullProgress('b-src'), isNull);
    },
  );

  test('a book open in two readers stays open until the last one '
      'closes', () async {
    await a.addBook('a-src', toc: toc, chapterIndex: 3, time: 200);
    await b.addBook('b-src', toc: toc, time: 100);
    await a.sync.syncAll();

    // 從詳情點章節、換源都是新閱讀器先開、舊的才關。
    final opened = await b.book('b-src');
    final key = ProgressSync.keyOf(opened);
    final older = b.sync.openBook(opened);
    final newer = b.sync.openBook(opened);
    older.release();
    older.release();
    expect(b.sync.isBookOpen(key), isTrue, reason: '舊的關掉不放掉新的那筆');
    await b.sync.syncAll();
    expect((await b.book('b-src')).chapterIndex, 0, reason: '新閱讀器開著，不在背景改');

    newer.release();
    expect(b.sync.isBookOpen(key), isFalse);
    await b.sync.syncAll();
    expect((await b.book('b-src')).chapterIndex, 3);
  });

  test('progress pulled before the book opens is written here and recorded '
      'as synced', () async {
    await a.addBook(
      'a-src',
      toc: toc,
      chapterIndex: 3,
      charOffset: 9,
      time: 200,
    );
    await b.addBook('b-src', toc: toc, time: 100);
    await a.sync.syncAll();

    b.sync.openBook(await b.book('b-src'));
    final pulled = await b.sync.pullProgress('b-src');
    expect(await pulled!.applyBeforeOpen(), isTrue);
    final book = await b.book('b-src');
    expect(book.chapterIndex, 3);
    expect(book.charOffset, 9);

    await _settled(b.sync);
    final writes = store.writes;
    await b.sync.syncAll();
    expect(store.writes, writes, reason: '記成同步過，不當成這台的改動再送');
    expect(await b.sync.pullProgress('b-src'), isNull);
  });

  test('progress pulled when the book was tapped is not written if this '
      'phone moved past it before the book opened', () async {
    await a.addBook(
      'a-src',
      toc: toc,
      chapterIndex: 2,
      charOffset: 9,
      time: 200,
    );
    await b.addBook('b-src', toc: toc, time: 100);
    await a.sync.syncAll();

    final pulled = await b.sync.pullProgress('b-src');
    expect(pulled, isNotNull);
    // 換頁動畫期間這台被推到更後面（例如背景那輪接上了更新的一筆）。
    await b.books.updateProgress('b-src', 3, '第三章', 1);

    expect(await pulled!.applyBeforeOpen(), isFalse);
    final book = await b.book('b-src');
    expect(book.chapterIndex, 3, reason: '不拿點書時抓到的舊位置蓋掉');
    expect(book.charOffset, 1);
  });

  test(
    'a phone whose clock runs behind takes the other phone\'s progress, '
    'reads on, and the other phone follows instead of pulling it back',
    () async {
      // A 的時鐘比 B 快一小時。
      final ahead = DateTime.now().millisecondsSinceEpoch + 3600000;
      await a.addBook('a-src', toc: toc, chapterIndex: 2, time: ahead);
      await b.addBook('b-src', toc: toc, time: 100);
      await a.sync.syncAll();

      // B 開著這本，接到 A 的進度、跳過去存好（存檔記的是 B 的時間）。
      final opened = await b.book('b-src');
      final openHold = b.sync.openBook(opened);
      final pulled = await b.sync.pullProgress('b-src');
      expect(await b.books.updateProgress('b-src', 2, '第二章', 0), isNotNull);
      final time = await b.books.markProgressSynced(
        'b-src',
        syncedTime: pulled!.progress.time,
      );
      expect(time, greaterThanOrEqualTo(ahead));
      await pulled.commit(ProgressSync.recordOf(await b.book('b-src')));

      // B 接著往前讀，再同步。
      final moved = await b.books.updateProgress('b-src', 3, '第三章', 50);
      expect(moved, greaterThan(ahead), reason: '時間只往後走');
      openHold.release();
      await b.sync.syncAll();
      expect((await b.book('b-src')).durChapterTitle, '第三章', reason: '沒被拉回去');

      await a.sync.syncAll();
      final there = await a.book('a-src');
      expect(there.durChapterTitle, '第三章');
      expect(there.charOffset, 50);
    },
  );

  test('going to the background while a reader is open leaves the upload to '
      'it: one round, not two', () async {
    await b.addBook('b-src', toc: toc, time: 100);
    await b.sync.syncAll();
    final reads = store.reads['progress.json'] ?? 0;
    final reader = Object();

    b.sync.uploadsOnHide(reader, true);
    b.sync.syncBeforeBackground();
    await _settled(b.sync);
    expect(store.reads['progress.json'] ?? 0, reads);

    b.sync.uploadsOnHide(reader, false);
    b.sync.syncBeforeBackground();
    await _settled(b.sync);
    expect(store.reads['progress.json'], reads + 1);
  });

  test('nothing configured: nothing happens', () async {
    final idle = SyncService(
      settings: SyncSettings(),
      storeFactory: (space, _, _) => space == SyncSpace.none ? null : store,
    );
    await idle.start();
    await idle.syncAll();
    expect(await idle.pullProgress('x'), isNull);
    expect(store.writes, 0);
  });

  test('a chapter inserted before the reading position does not make the '
      'phones overwrite each other', () async {
    await a.addBook('a-src', toc: toc, chapterIndex: 1, time: 100);
    await b.addBook('b-src', toc: toc, chapterIndex: 1, time: 100);
    await a.sync.syncAll();
    await b.sync.syncAll();

    // B 的書源在前面插了一章：同一章的序號從 1 變 2，讀到的地方沒變
    // （書架檢查更新照章節網址重新對位，時間不動）。
    final moved = (await b.book('b-src')).copyWith(chapterIndex: 2);
    await b.books.upsert(moved);
    final writes = store.writes;
    for (var round = 0; round < 3; round++) {
      await a.sync.syncAll();
      await b.sync.syncAll();
    }

    expect(store.writes, writes);
    expect((await a.book('a-src')).chapterIndex, 1);
    expect((await b.book('b-src')).chapterIndex, 2);
  });

  test('reading on to the chapter of the same name in the next volume, at '
      'the same place in it, lands on the other phone', () async {
    // 兩卷各有一個「第一章」。
    const volumes = ['第一卷', '第一章', '第二卷', '第一章'];
    await a.addBook('a-src', toc: volumes, chapterIndex: 1, time: 100);
    await b.addBook('b-src', toc: volumes, chapterIndex: 1, time: 100);
    await a.sync.syncAll();
    await b.sync.syncAll();

    // A 從第一卷的第一章讀到第二卷的第一章，停在章首：章名與字的位置都沒變。
    expect(await a.books.updateProgress('a-src', 3, '第一章', 0), isNotNull);
    await a.sync.syncAll();
    await b.sync.syncAll();

    expect((await b.book('b-src')).chapterIndex, 3);
    final writes = store.writes;
    await a.sync.syncAll();
    await b.sync.syncAll();
    expect(store.writes, writes);
    expect((await a.book('a-src')).chapterIndex, 3);
  });

  // 同步過之後，甲的目錄前面多了一章同名的「番外」，讀到的那章往後移；甲沒有
  // 再翻頁，進度的時間沒變。
  test('目錄更新後章名才變成不只一章：另一台接到正確的那一章', () async {
    await a.addBook('a-src', toc: ['序', '番外'], chapterIndex: 1, time: 200);
    await a.sync.syncAll();
    final book = await a.book('a-src');
    await BookTocReplacer(chapterDao: a.chapters).replace(book, [
      for (final (i, (url, title)) in [
        ('a-src/0', '序'),
        ('new/1', '番外'),
        ('new/2', '中'),
        ('a-src/1', '番外'),
      ].indexed)
        BookChapter(bookUrl: 'a-src', url: url, index: i, title: title),
    ]);
    expect(book.chapterIndex, 3);
    await a.books.upsert(book);
    expect((await a.book('a-src')).progressTime, 200);

    await a.sync.syncAll();
    await b.addBook('b-src', toc: ['序', '番外', '中', '番外'], time: 100);
    await b.sync.syncAll();

    expect((await b.book('b-src')).chapterIndex, 3);
    expect(a.sync.status.value.error, isNull);
    expect(b.sync.status.value.error, isNull);
  });

  test('opening a book that never synced does not beat newer progress from '
      'the other phone', () async {
    await a.addBook('a-src', toc: toc, chapterIndex: 3, time: 200);
    await b.addBook('b-src', toc: toc, time: 100);
    await a.sync.syncAll();

    // B 還沒同步過就開書，沒翻頁：最近閱讀時間變新，位置移動的時間不變。
    expect(await b.books.updateProgress('b-src', 0, '序', 0), isNull);
    await b.sync.syncAll();

    expect((await b.book('b-src')).chapterIndex, 3);
    expect(store.files['progress.json']!.$1, contains('第三章'));
  });

  test('reading on after the jump, before commit, is still uploaded', () async {
    await a.addBook('a-src', toc: toc, chapterIndex: 2, time: 200);
    await b.addBook('b-src', toc: toc, time: 100);
    await a.sync.syncAll();

    final pulled = await b.sync.pullProgress('b-src');
    await b.books.updateProgress('b-src', 2, '第二章', 0);
    final saved = ProgressSync.recordOf(await b.book('b-src'));
    // 等 commit 的期間又讀到第三章。
    await b.books.updateProgress('b-src', 3, '第三章', 123);
    await pulled!.commit(saved);
    await b.sync.syncAll();

    expect(store.files['progress.json']!.$1, contains('第三章'));
  });

  test('a book opened while the sync is writing is left alone', () async {
    await a.addBook('a-src', toc: toc, chapterIndex: 2, time: 200);
    await b.addBook('b-src', toc: toc, time: 100);
    await a.sync.syncAll();
    // B 另一本書讀過，這次同步要寫雲端；寫的時候使用者打開了夜航、讀到第三章。
    await b.books.upsert(
      Book(
        bookUrl: 'other',
        name: '別本',
        author: '別人',
        isInBookshelf: true,
        durChapterTitle: 'x',
        progressTime: 300,
      ),
    );
    store.beforeNextWrite = () async {
      b.sync.openBook(await b.book('b-src'));
      await b.books.updateProgress('b-src', 3, '第三章', 5);
    };
    await b.sync.syncAll();

    final book = await b.book('b-src');
    expect(book.chapterIndex, 3);
    expect(book.charOffset, 5);
  });

  test('opening the app, coming back, going to the background and leaving the '
      'reader sync only progress; the rest waits for a full sync', () async {
    await a.addBook('a-src', toc: toc, chapterIndex: 2, time: 200);
    await b.addBook('b-src', toc: toc, time: 100);
    await a.books.upsert(
      Book(
        bookUrl: 'new',
        name: '新書',
        author: '別人',
        origin: 'src',
        isInBookshelf: true,
        chapterIndex: 3,
        durChapterTitle: '第三章',
        progressTime: 300,
      ),
    );
    await a.sync.syncAll();
    final read = <String>{};
    store.beforeNextRead = (name) {
      read.add(name);
      return null;
    };

    await b.sync.start();
    expect((await b.book('b-src')).chapterIndex, 2);
    b.sync.syncAfterResume();
    b.sync.syncBeforeBackground();
    b.sync.requestSyncProgressFirst();
    await pumpEventQueue();
    while (b.sync.status.value.running) {
      await pumpEventQueue();
    }

    expect(read, {'progress.json'});
    expect(await b.books.getByUrl('new'), isNull, reason: '書架等全面同步');

    await b.sync.syncAll();
    expect((await b.book('new')).chapterIndex, 3);
  });

  test('a full sync asked for while progress is syncing finishes only after '
      'the full round', () async {
    await a.addBook('a-src', toc: toc, time: 200);
    await a.sources.upsert(
      BookSource(bookSourceUrl: 'https://src.example', bookSourceName: '書源'),
    );
    await a.sync.syncAll();

    // B 的進度同步卡在讀雲端時，使用者按了全面同步。
    final reading = Completer<void>();
    final stuck = Completer<void>();
    store.beforeNextRead = (name) {
      if (name != 'progress.json' || reading.isCompleted) return null;
      reading.complete();
      return stuck.future;
    };
    b.sync.syncProgress();
    await reading.future;
    var done = false;
    final full = b.sync.syncAll().then((_) => done = true);
    stuck.complete();
    await pumpEventQueue();
    await full;

    expect(done, isTrue);
    expect(await b.sources.getByUrl('https://src.example'), isNotNull);
    expect(b.sync.status.value.running, isFalse);
  });

  test('progress asked for after cancelling a full sync still runs', () async {
    await a.addBook('a-src', toc: toc, chapterIndex: 2, time: 200);
    await a.sync.syncAll();
    await b.addBook('b-src', toc: toc, time: 100);
    await b.sync.syncAll();

    // B 全面同步讀書源時使用者取消；這一種還沒做完時 A 又讀了、B 回到 App。
    final reading = Completer<void>();
    final stuck = Completer<void>();
    store.beforeNextRead = (name) {
      if (name != 'sources.json' || reading.isCompleted) return null;
      reading.complete();
      return stuck.future;
    };
    final full = b.sync.syncAll();
    await reading.future;
    b.sync.cancelSync();
    await a.books.updateProgress('a-src', 3, '第三章', 9);
    await a.sync.syncAll();
    b.sync.syncAfterResume();
    stuck.complete();
    await full;
    await _settled(b.sync);

    expect((await b.book('b-src')).durChapterTitle, '第三章');
  });

  test(
    'progress asked for before cancelling a full sync is still sent',
    () async {
      await a.addBook('a-src', toc: toc, time: 100);
      await a.sync.syncAll();
      await b.addBook('b-src', toc: toc, time: 50);
      await b.sync.syncAll();

      // B 全面同步讀書源時讀到第三章、退到背景，接著使用者取消；進度那一種
      // 這一輪已經做過了。
      final reading = Completer<void>();
      final stuck = Completer<void>();
      store.beforeNextRead = (name) {
        if (name != 'sources.json' || reading.isCompleted) return null;
        reading.complete();
        return stuck.future;
      };
      final full = b.sync.syncAll();
      await reading.future;
      await b.books.updateProgress('b-src', 3, '第三章', 4);
      b.sync.syncBeforeBackground();
      b.sync.cancelSync();
      stuck.complete();
      await full;
      while (b.sync.status.value.running) {
        await pumpEventQueue();
      }

      await a.sync.syncAll();
      expect((await a.book('a-src')).durChapterTitle, '第三章');
    },
  );

  test('a full sync is done when its own round is, not after a progress round '
      'asked for during it', () async {
    await a.addBook('a-src', toc: toc, time: 100);
    await a.sync.syncAll();

    // 全面同步讀書源時退到背景，排了一輪進度同步；那一輪讀進度時卡住。
    var sourcesRead = false;
    final extraReading = Completer<void>();
    final extra = Completer<void>();
    store.beforeNextRead = (name) {
      if (name == 'sources.json' && !sourcesRead) {
        sourcesRead = true;
        a.sync.syncBeforeBackground();
      } else if (name == 'progress.json' && sourcesRead) {
        extraReading.complete();
        return extra.future;
      }
      return null;
    };
    var done = false;
    final full = a.sync.syncAll().then((_) => done = true);
    await extraReading.future;
    await pumpEventQueue();

    expect(done, isTrue, reason: '進度框不等補跑的那一輪');
    expect(a.sync.status.value.running, isTrue, reason: '補跑的那一輪還在跑');

    extra.complete();
    await full;
    while (a.sync.status.value.running) {
      await pumpEventQueue();
    }
  });

  test('a space that is down reports the error', () async {
    final down = _FailingStore()
      ..failing['progress.json'] = const SyncStoreException('連不上同步空間');
    final service = SyncService(
      settings: SyncSettings(),
      bases: SyncBaseStorage(
        directory: () async => Directory('${baseDir.path}/down'),
      ),
      storeFactory: (_, _, _) => down,
      kinds: (service) => [a.progress(service)],
    );

    await service.start();

    expect(service.status.value.error, '連不上同步空間');
  });

  test('a cloud file that cannot be read keeps its content out of the '
      'log', () async {
    final broken = _FailingStore()
      ..failing['progress.json'] = const FormatException(
        '合成的格式錯誤',
        '合成雲端內容',
        2,
      );
    final service = SyncService(
      settings: SyncSettings(),
      bases: SyncBaseStorage(
        directory: () async => Directory('${baseDir.path}/broken'),
      ),
      storeFactory: (_, _, _) => broken,
      kinds: (service) => [a.progress(service)],
    );

    await service.start();

    final logs = CrashTrail.render();
    expect(logs, contains('合成的格式錯誤'));
    expect(logs, isNot(contains('合成雲端內容')));
  });

  test('a full sync asked for on hearing "stopping" is not cancelled by the '
      'cancel that caused it', () async {
    await a.addBook('a-src', toc: toc, time: 100);
    await a.sync.syncAll();

    final reading = Completer<void>();
    final stuck = Completer<void>();
    store.beforeNextRead = (name) {
      if (name != 'sources.json' || reading.isCompleted) return null;
      reading.complete();
      return stuck.future;
    };
    final first = a.sync.syncAll();
    await reading.future;
    Future<FullSyncResult>? again;
    void onStatus() {
      if (a.sync.status.value.phase == SyncPhase.stopping) {
        again ??= a.sync.syncAll();
      }
    }

    a.sync.status.addListener(onStatus);
    addTearDown(() => a.sync.status.removeListener(onStatus));
    a.sync.cancelSync();
    stuck.complete();

    expect(await first, isA<FullSyncStopped>());
    expect(await again!, isA<FullSyncDone>());
  });

  test('a full sync asked for when the last round reports done runs, and the '
      'next daily sync is still progress only', () async {
    await a.addBook('a-src', toc: toc, time: 200);
    await a.sync.syncAll();
    Future<void>? again;
    final read = <String>[];
    void onStatus() {
      if (!a.sync.status.value.running && again == null) {
        // 和要求全面同步同一刻開始記：全面同步一開始就讀，晚一點才記
        // 會漏掉前幾個（CI 上漏掉書源）。
        store.beforeNextRead = (name) {
          read.add(name);
          return null;
        };
        again = a.sync.syncAll();
      }
    }

    a.sync.status.addListener(onStatus);
    a.sync.syncProgress();
    await pumpEventQueue();
    while (again == null) {
      await pumpEventQueue();
    }
    a.sync.status.removeListener(onStatus);
    await again;
    expect(read, contains('sources.json'), reason: '要求的全面同步真的跑了');

    read.clear();
    a.sync.syncProgress();
    await pumpEventQueue();
    while (a.sync.status.value.running) {
      await pumpEventQueue();
    }
    expect(read, ['progress.json']);
  });

  test('cancelling a full sync stops before the next kind and keeps what was '
      'written', () async {
    await a.addBook('a-src', toc: toc, chapterIndex: 2, time: 200);
    await a.sources.upsert(
      BookSource(bookSourceUrl: 'https://src.example', bookSourceName: '書源'),
    );
    await a.sync.syncAll();
    await b.addBook('b-src', toc: toc, time: 100);

    // B 全面同步：讀書源那一步時使用者取消。
    final read = <String>[];
    store.beforeNextRead = (name) {
      read.add(name);
      if (name == 'sources.json') b.sync.cancelSync();
      return null;
    };
    await b.sync.syncAll();

    expect((await b.book('b-src')).chapterIndex, 2, reason: '進度已經寫完');
    expect(await b.sources.getByUrl('https://src.example'), isNotNull);
    expect(read, isNot(contains('replace_rules.json')), reason: '下一種不再跑');
    expect(b.sync.status.value.running, isFalse);
    expect(b.sync.status.value.lastSyncAt, isNull, reason: '沒有做完不算全面同步過');
  });

  test('換到另一個同步空間：還沒在那裡全面同步過，不顯示上一個空間的時間', () async {
    await a.sync.useWebDav((
      url: 'https://one.example',
      user: '',
      password: '',
    ));
    await a.sync.syncAll();
    expect(a.sync.status.value.lastSyncAt, isNotNull);

    await a.sync.useWebDav((
      url: 'https://other.example',
      user: '',
      password: '',
    ));
    expect(a.sync.status.value.lastSyncAt, isNull);
    await a.sync.load();
    expect(a.sync.status.value.lastSyncAt, isNull, reason: '重進備份與同步頁也一樣');
  });

  test('按了停用、馬上又選新的空間：留下後面選的', () async {
    final settings = _SlowSettings(a.prefs);
    final sync = SyncService(
      settings: settings,
      bases: SyncBaseStorage(
        directory: () async => Directory('${baseDir.path}/pick'),
      ),
      storeFactory: (_, _, _) => _MemoryStore(),
      kinds: (_) => const [],
    );
    final disabling = sync.disable();
    final picking = sync.useWebDav((
      url: 'https://one.example',
      user: '',
      password: '',
    ));
    // 讓後面選的有機會先存好。
    await Future<void>.delayed(const Duration(milliseconds: 50));
    settings.gate.complete();

    await disabling;
    expect(await picking, isTrue);
    expect(await SyncSettings(a.prefs).space(), SyncSpace.webdav);
    expect(sync.status.value.space, SyncSpace.webdav);
  });

  test('只改密碼重連同一個空間：上次全面同步的時間留著；換了空間就不留', () async {
    await a.sync.useWebDav((
      url: 'https://one.example',
      user: '',
      password: '',
    ));
    await a.sync.syncAll();
    final done = a.sync.status.value.lastSyncAt?.millisecondsSinceEpoch;
    expect(done, isNotNull);
    final account = (await SyncSettings(a.prefs).webDavAccount())!;

    await a.sync.useWebDav((
      url: account.url,
      user: account.user,
      password: 'new-password',
    ));
    expect(a.sync.status.value.lastSyncAt?.millisecondsSinceEpoch, done);

    await a.sync.useWebDav((
      url: 'https://other.example',
      user: '',
      password: '',
    ));
    expect(a.sync.status.value.lastSyncAt, isNull);
    // 換回原本的空間：合併紀錄已經作廢，照沒全面同步過。
    await a.sync.useWebDav(account);
    expect(a.sync.status.value.lastSyncAt, isNull);
  });

  test('升級前存的時間（沒記空間）：換到另一個空間就不算', () async {
    await a.sync.useWebDav((
      url: 'https://one.example',
      user: '',
      password: '',
    ));
    final legacy = DateTime(2026, 11, 1);
    await a.prefs.setInt(
      SyncSettings.lastSyncKey,
      legacy.millisecondsSinceEpoch,
    );
    await a.prefs.remove(SyncSettings.lastSyncSpaceKey);
    await a.sync.load();
    expect(a.sync.status.value.lastSyncAt, legacy, reason: '同一個空間照舊算');

    await a.sync.useWebDav((
      url: 'https://other.example',
      user: '',
      password: '',
    ));
    expect(a.sync.status.value.lastSyncAt, isNull);
    await a.sync.load();
    expect(a.sync.status.value.lastSyncAt, isNull);
  });

  test('升級前存的時間，還原備份把設定換成另一個空間：還沒同步前讀回來也不算', () async {
    await a.sync.useWebDav((
      url: 'https://one.example',
      user: '',
      password: '',
    ));
    await a.prefs.setInt(
      SyncSettings.lastSyncKey,
      DateTime(2026, 11, 1).millisecondsSinceEpoch,
    );
    await a.prefs.remove(SyncSettings.lastSyncSpaceKey);

    await a.prefs.setString('sync.webdav.url', 'https://restored.example');
    await a.sync.load();
    expect(a.sync.status.value.lastSyncAt, isNull);
  });

  test('還原備份把設定換成另一個空間：讀回來不算上一個空間的時間', () async {
    await a.sync.useWebDav((
      url: 'https://one.example',
      user: '',
      password: '',
    ));
    await a.sync.syncAll();
    expect(a.sync.status.value.lastSyncAt, isNotNull);

    // 還原只寫備份裡有的設定：同步空間換了，這台的時間沒動。
    await a.prefs.setString('sync.webdav.url', 'https://restored.example');
    await a.sync.load();
    expect(a.sync.status.value.lastSyncAt, isNull);
  });

  test('the status stays running through a round asked for mid-sync, and '
      'only reads finished when every round is done', () async {
    await a.addBook('a-src', toc: toc, chapterIndex: 2, time: 200);
    await a.sync.syncAll();

    final running = <bool>[];
    void record() => running.add(a.sync.status.value.running);
    a.sync.status.addListener(record);
    addTearDown(() => a.sync.status.removeListener(record));
    final reading = Completer<void>();
    final stuck = Completer<void>();
    store.beforeNextRead = (name) {
      if (name != 'sources.json' || reading.isCompleted) return null;
      reading.complete();
      return stuck.future;
    };
    final first = a.sync.syncAll();
    await reading.future;
    // 同步途中又改了東西、再要一次：跑完這輪接著補一輪。
    final second = a.sync.syncAll();
    stuck.complete();
    await first;
    await second;

    expect(running, isNotEmpty);
    expect(running.last, isFalse);
    expect(
      running.sublist(0, running.length - 1),
      everyElement(isTrue),
      reason: '兩輪之間不閃一下「同步完成」',
    );
    expect(a.sync.status.value.progress, isNull);
  });

  test('the open reader pulls its progress without waiting for the sync '
      'running in the background', () async {
    await a.addBook('a-src', toc: toc, chapterIndex: 2, time: 200);
    await b.addBook('b-src', toc: toc, time: 100);
    await a.sync.syncAll();

    // B 另有一本書要送上去；背景同步卡在寫雲端（例如網路慢）的時候開書。
    await b.books.upsert(
      Book(
        bookUrl: 'other',
        name: '別本',
        author: '別人',
        isInBookshelf: true,
        durChapterTitle: 'x',
        progressTime: 300,
      ),
    );
    final stuck = Completer<void>();
    final writing = Completer<void>();
    store.beforeNextWrite = () {
      writing.complete();
      return stuck.future;
    };
    final background = b.sync.syncAll();
    await writing.future;

    final pulled = await b.sync
        .pullProgress('b-src')
        .timeout(const Duration(seconds: 5));
    expect(pulled?.progress.chapterIndex, 2);

    stuck.complete();
    await background;
  });

  test('progress saved while a sync is running is uploaded right after the '
      'step in progress, not after the whole sync', () async {
    await a.addBook('a-src', toc: toc, chapterIndex: 1, time: 200);
    await b.addBook('b-src', toc: toc, time: 100);
    await a.sync.syncAll();

    // A 的完整同步卡在讀書源（例如網路慢）。
    final order = <String>[];
    final reading = Completer<void>();
    final stuck = Completer<void>();
    store.beforeNextRead = (name) {
      order.add(name);
      if (name != 'sources.json' || reading.isCompleted) return null;
      reading.complete();
      return stuck.future;
    };
    final running = a.sync.syncAll();
    await reading.future;

    // 這時 A 離開閱讀器：進度存好，要求同步。
    await a.books.updateProgress('a-src', 3, '第三章', 77);
    a.sync.requestSyncProgressFirst();
    stuck.complete();
    await running;
    // 全面那一輪做完就完成；要求時排的那一輪進度同步接著跑。
    while (a.sync.status.value.running) {
      await pumpEventQueue();
    }

    // 書源那一步做完，馬上把進度送上去，再做替換規則這些。
    final afterSources = order.sublist(order.indexOf('sources.json'));
    expect(
      afterSources.indexOf('progress.json'),
      lessThan(afterSources.indexOf('replace_rules.json')),
    );
    expect(store.files['progress.json']!.$1, contains('第三章'));

    store.beforeNextRead = null;
    await b.sync.syncAll();
    final read = await b.book('b-src');
    expect(read.durChapterTitle, '第三章');
    expect(read.charOffset, 77);
  });

  test('progress asked for first while nothing is running is the first thing '
      'uploaded', () async {
    await a.addBook('a-src', toc: toc, chapterIndex: 1, time: 200);
    await a.sync.syncAll();
    await a.books.updateProgress('a-src', 2, '第二章', 5);
    final order = <String>[];
    store.beforeNextRead = (name) {
      order.add(name);
      return null;
    };

    a.sync.requestSyncProgressFirst();
    await a.sync.syncAll();

    expect(order.first, 'progress.json');
    expect(store.files['progress.json']!.$1, contains('第二章'));
  });

  test('progress pulled before turning sync off is not recorded', () async {
    await a.addBook('a-src', toc: toc, chapterIndex: 2, time: 200);
    await b.addBook('b-src', toc: toc, time: 100);
    await a.sync.syncAll();

    final pulled = await b.sync.pullProgress('b-src');
    await b.sync.disable();
    await pulled!.commit(ProgressSync.recordOf(await b.book('b-src')));

    final base = await SyncBaseStorage(
      directory: () async => Directory('${baseDir.path}/b'),
    ).read(ProgressSync.kind);
    expect(base, isEmpty);
  });

  group('bookshelf', () {
    test('a book added on one phone joins the other shelf with its progress, '
        'and starts downloading', () async {
      await a.addBook(
        'a-src',
        toc: toc,
        chapterIndex: 2,
        charOffset: 30,
        time: 200,
      );
      await a.sync.syncAll();
      await b.sync.syncAll();

      final book = await b.book('a-src');
      expect(book.isInBookshelf, isTrue);
      expect(book.name, '夜航');
      expect(book.durChapterTitle, '第二章');
      expect(book.charOffset, 30);
      expect(b.downloaded, ['a-src']);
      expect(b.sync.status.value.error, isNull);
    });

    test('a novel and a comic of the same title and author are two books, '
        'each with its own progress', () async {
      await a.addBook('novel', toc: toc, chapterIndex: 1, time: 100);
      await a.addBook('comic', toc: toc, chapterIndex: 3, time: 100, type: 2);
      await a.sync.syncAll();
      await b.sync.syncAll();

      final shelf = await b.books.getInBookshelf();
      expect(
        {for (final book in shelf) book.bookUrl: book.bookKind},
        {'novel': BookSourceKind.novel, 'comic': BookSourceKind.comic},
      );

      // 只在 A 讀漫畫（往回讀到第 0 章），B 的小說不跟著跳；漫畫的新進度
      // 在這台前面，B 也不往回跳（使用者 2026-11-26）。
      final comic = await a.book('comic');
      await a.books.upsert(
        comic
          ..chapterIndex = 0
          ..durChapterTitle = toc[0]
          ..progressTime = 300,
      );
      await a.sync.syncAll();
      await b.sync.syncAll();
      expect((await b.book('comic')).chapterIndex, 3, reason: '較新但在這台前面，不往回跳');
      expect((await b.book('novel')).chapterIndex, 1);
    });

    test('three books on one phone and four on the other become seven on '
        'both', () async {
      for (final i in [1, 2, 3]) {
        await a.addBook('a$i', toc: toc, name: 'A 的書 $i', time: 100);
      }
      for (final i in [1, 2, 3, 4]) {
        await b.addBook('b$i', toc: toc, name: 'B 的書 $i', time: 100);
      }
      await a.sync.syncAll();
      await b.sync.syncAll();
      await a.sync.syncAll();

      expect(await a.books.getInBookshelf(), hasLength(7));
      expect(await b.books.getInBookshelf(), hasLength(7));
    });

    test('a book removed on one phone is removed on a phone syncing for the '
        'first time, and is not added back', () async {
      // A 加過又移出「夜航」，雲端留著刪除紀錄；B 第一次同步，書架上有它。
      // 使用者 2026-11-03 定的：一台移出，另一台也跟著移出（ADR 0039）。
      await a.addBook('a-src', toc: toc, time: 100);
      await a.sync.syncAll();
      await a.books.deleteByUrl('a-src');
      await a.sync.syncAll();
      await b.addBook('b-src', toc: toc, time: 50);

      await b.sync.syncAll();
      await a.sync.syncAll();

      expect(b.discarded, ['b-src']);
      expect(await a.books.getInBookshelf(), isEmpty);
    });

    test('a book added after the other phone removed it stays on a phone '
        'syncing for the first time and goes up', () async {
      // A 把「夜航」移出書架，雲端只剩刪除紀錄；B 之後才自己把同一本加進
      // 書架。B 第一次同步不該照雲端刪掉，雲端這筆改成 B 這本（ADR 0039）。
      await a.addBook('a-src', toc: toc, time: 100);
      await a.sync.syncAll();
      await a.books.deleteByUrl('a-src');
      await a.sync.syncAll();
      final removed = SyncDocument.decode(store.files['bookshelf.json']!.$1)
          .records['夜航\t某人']!;
      expect(removed.deleted, isTrue);

      await b.addBook(
        'b-src',
        toc: toc,
        time: 50,
        addedTime: removed.time + 1000,
      );
      await b.sync.syncAll();

      expect(b.discarded, isEmpty);
      expect((await b.book('b-src')).isInBookshelf, isTrue);
      final cloud = SyncDocument.decode(store.files['bookshelf.json']!.$1)
          .records['夜航\t某人']!;
      expect(cloud.deleted, isFalse);
      expect(cloud.data['bookUrl'], 'b-src');
    });

    test('a book added before the other phone removed it is removed on a '
        'phone syncing for the first time', () async {
      // B 先加了這本書，A 之後才移出書架：雲端那筆刪除比較新，照雲端刪。
      await a.addBook('a-src', toc: toc, time: 100);
      await a.sync.syncAll();
      await a.books.deleteByUrl('a-src');
      await a.sync.syncAll();
      final removed = SyncDocument.decode(store.files['bookshelf.json']!.$1)
          .records['夜航\t某人']!;

      await b.addBook(
        'b-src',
        toc: toc,
        time: 50,
        addedTime: removed.time - 1000,
      );
      await b.sync.syncAll();

      expect(b.discarded, ['b-src']);
      expect(await b.books.getByUrl('b-src'), isNull);
      expect(
        SyncDocument.decode(store.files['bookshelf.json']!.$1)
            .records['夜航\t某人']!
            .deleted,
        isTrue,
      );
    });

    test('local books stay out of the shelf sync; one an older version sent '
        'is not added elsewhere and does not remove the other phone\'s '
        'book', () async {
      // 舊版把 A 的本地書（帶著 A 的路徑）送進了書架同步，A 也記著同步過；
      // B 有同名同作者的網路書。
      final local = Book(
        bookUrl: 'local:///a/夜航.txt',
        origin: 'local',
        name: '夜航',
        author: '某人',
        isInBookshelf: true,
      );
      await a.books.upsert(local);
      const key = '夜航\t某人';
      final record = BookshelfSync.recordOf(local);
      final print = BookshelfSync(bookDao: a.books).fingerprint(record);
      store.files['bookshelf.json'] = (SyncDocument({key: record}).encode(), 1);
      await SyncBaseStorage(
        directory: () async => Directory('${baseDir.path}/a'),
      ).write('bookshelf', {
        key: SyncBaseEntry(local: print, remote: print, time: 0),
      });

      await a.sync.syncAll();
      await b.sync.syncAll();
      expect(await b.books.getByUrl(local.bookUrl), isNull);

      await b.addBook('b-src', toc: toc, time: 100);
      await b.sync.syncAll();
      await a.sync.syncAll();
      await b.sync.syncAll();

      expect(await b.books.getByUrl('b-src'), isNotNull);
      expect(b.discarded, isEmpty);
      // A 沒真的有過 B 那本網路書，照沒同步過那一筆合併：加進來。
      expect(
        (await a.books.getInBookshelf()).map((book) => book.bookUrl).toSet(),
        {local.bookUrl, 'b-src'},
      );
      expect(
        SyncDocument.decode(store.files['bookshelf.json']!.$1)
            .records[key]!
            .deleted,
        isFalse,
      );
    });

    test('a comic an older version sent under the plain title key does not '
        'overwrite the novel with that title here (ADR 0053)', () async {
      final novel = Book(
        bookUrl: 'novel-src',
        origin: 'https://novel.example',
        name: '夜航',
        author: '某人',
        customIntro: '小說自己的簡介',
        isInBookshelf: true,
      );
      await b.books.upsert(novel);
      // B 上次同步時雲端是自己這本小說；之後舊版的另一台用同一個鍵寫進漫畫。
      final mine = BookshelfSync(bookDao: b.books)
          .fingerprint(BookshelfSync.recordOf(novel));
      await SyncBaseStorage(
        directory: () async => Directory('${baseDir.path}/b'),
      ).write('bookshelf', {
        '夜航\t某人': SyncBaseEntry(local: mine, remote: mine, time: 0),
      });
      final comic = Book(
        bookUrl: 'comic-src',
        origin: 'https://comic.example',
        name: '夜航',
        author: '某人',
        type: 2,
        customIntro: '漫畫自己的簡介',
        isInBookshelf: true,
      );
      store.files['bookshelf.json'] = (
        SyncDocument({'夜航\t某人': BookshelfSync.recordOf(comic)}).encode(),
        1,
      );

      await b.sync.syncAll();

      expect((await b.books.getByUrl('novel-src'))!.customIntro, '小說自己的簡介');
    });

    test('a comic an older version sent under the plain title key joins an '
        'empty shelf without later removing a novel of that title '
        'elsewhere (ADR 0053)', () async {
      final comic = Book(
        bookUrl: 'comic-src',
        origin: 'https://comic.example',
        name: '夜航',
        author: '某人',
        type: 2,
        isInBookshelf: true,
      );
      store.files['bookshelf.json'] = (
        SyncDocument({'夜航\t某人': BookshelfSync.recordOf(comic)}).encode(),
        1,
      );
      await b.sync.syncAll();
      await b.sync.syncAll();
      expect((await b.book('comic-src')).isInBookshelf, isTrue);

      await a.addBook('novel-src', toc: toc, time: 100);
      await a.sync.syncAll();

      expect(a.discarded, isEmpty);
      expect((await a.book('novel-src')).isInBookshelf, isTrue);
    });

    test('a network book removed here is still removed elsewhere when a '
        'local book has the same title and author', () async {
      await a.addBook('a-src', toc: toc, time: 100);
      await a.sync.syncAll();
      await b.sync.syncAll();
      expect(await b.books.getByUrl('a-src'), isNotNull);

      await a.books.upsert(
        Book(
          bookUrl: 'local:///a/夜航.txt',
          origin: 'local',
          name: '夜航',
          author: '某人',
          isInBookshelf: true,
        ),
      );
      await a.books.deleteByUrl('a-src');
      await a.sync.syncAll();
      await b.sync.syncAll();

      expect(b.discarded, ['a-src']);
    });

    test('a book taken off and added back after the other phone removed it '
        'stays, and goes up', () async {
      await a.addBook('a-src', toc: toc, time: 200);
      await a.sync.syncAll();
      await b.sync.syncAll();
      expect(await b.books.getByUrl('a-src'), isNotNull);
      await a.books.deleteByUrl('a-src');
      await a.sync.syncAll();
      final removed = SyncDocument.decode(store.files['bookshelf.json']!.$1)
          .records['夜航\t某人']!;
      expect(removed.deleted, isTrue);

      // B 還沒同步，自己把這本移出書架又加回來：內容和上次同步時一樣，
      // 只有加入書架的時間比 A 移出的時間晚。
      await b.books.deleteByUrl('a-src');
      await b.addBook(
        'a-src',
        toc: toc,
        time: 50,
        addedTime: removed.time + 1000,
      );
      await b.sync.syncAll();
      await a.sync.syncAll();

      expect(b.discarded, isEmpty);
      expect((await b.book('a-src')).isInBookshelf, isTrue);
      final cloud = SyncDocument.decode(store.files['bookshelf.json']!.$1)
          .records['夜航\t某人']!;
      expect(cloud.deleted, isFalse);
      expect(cloud.time, removed.time + 1000);
      expect(await a.books.getByUrl('a-src'), isNotNull);
    });

    test('a book removed from one shelf leaves the other shelf too', () async {
      await a.addBook('a-src', toc: toc, time: 200);
      await a.sync.syncAll();
      await b.sync.syncAll();
      expect(await b.books.getByUrl('a-src'), isNotNull);

      await a.books.deleteByUrl('a-src');
      await a.sync.syncAll();
      await b.sync.syncAll();

      expect(await b.books.getByUrl('a-src'), isNull);
    });

    test('a book removed here right before the sync applies does not come '
        'back', () async {
      await a.addBook('a-src', toc: toc, time: 200);
      await a.sync.syncAll();
      await b.sync.syncAll();
      final kind = BookshelfSync(
        bookDao: b.books,
        tocReverser: b.reverser,
        storage: _Storage(b.books),
        download: b.downloaded.add,
        renames: BookRenames(b.prefs, namespace: 'late'),
      );
      b.downloaded.clear();
      // 套用前最後一次讀這台的書架之後，等下載停下來的移出才寫進資料庫。
      final MapEntry(:key, value: record) = (await kind.local()).entries.single;
      await b.books.deleteByUrl('a-src');

      final applied = await kind.apply({key: record});

      expect(await b.books.getByUrl('a-src'), isNull);
      expect(applied, isEmpty, reason: '沒套用的不記成同步過，下次送出移出');
      expect(b.downloaded, isEmpty);
    });

    test('a book open in the reader is removed only after it closes', () async {
      await a.addBook('a-src', toc: toc, time: 200);
      await a.sync.syncAll();
      await b.sync.syncAll();
      await a.books.deleteByUrl('a-src');
      await a.sync.syncAll();

      final open = await b.book('a-src');
      final openHold = b.sync.openBook(open);
      await b.sync.syncAll();
      expect(await b.books.getByUrl('a-src'), isNotNull);

      openHold.release();
      await b.sync.syncAll();
      expect(await b.books.getByUrl('a-src'), isNull);
    });

    test('a book opened while the sync is applying is not removed', () async {
      await a.addBook('a-src', toc: toc, time: 200);
      await a.sync.syncAll();
      await b.sync.syncAll();
      await a.books.deleteByUrl('a-src');
      await a.sync.syncAll();

      // 合併時還沒開，套用前一刻才打開。
      var checks = 0;
      final late = SyncService(
        settings: SyncSettings(),
        bases: SyncBaseStorage(
          directory: () async => Directory('${baseDir.path}/b'),
        ),
        storeFactory: (_, _, _) => store,
        kinds: (_) => [
          BookshelfSync(
            bookDao: b.books,
            storage: _Storage(b.books),
            isOpen: (_) => ++checks > 2,
          ),
        ],
      );
      await late.syncAll();

      expect(await b.books.getByUrl('a-src'), isNotNull);
    });

    test('a cover changed on one phone reaches the other; different sources '
        'for the same book are left alone', () async {
      await a.addBook('a-src', toc: toc, time: 200);
      await b.addBook('b-src', toc: toc, time: 100);
      await a.sync.syncAll();
      await b.sync.syncAll();

      await a.books.upsert(
        (await a.book('a-src'))..customCoverUrl = 'https://img/cover.jpg',
      );
      await a.sync.syncAll();
      await b.sync.syncAll();

      final book = await b.book('b-src');
      expect(book.customCoverUrl, 'https://img/cover.jpg');
      expect(await b.books.getByUrl('a-src'), isNull, reason: 'B 照舊用自己的書源');
    });

    test('the TOC reversed on one phone is reversed on the other too, '
        'progress staying on its chapter', () async {
      // B 讀得比較後面，進度照 B 的。
      await a.addBook('x', toc: toc, time: 100);
      await b.addBook('x', toc: toc, chapterIndex: 1, charOffset: 9, time: 200);
      await a.sync.syncAll();
      await b.sync.syncAll();

      await a.reverser.setReversed(await a.book('x'), true);
      await a.sync.syncAll();
      await b.sync.syncAll();

      final stored = await b.chapters.getByBook('x');
      expect([for (final c in stored) c.title], toc.reversed);
      final book = await b.book('x');
      expect(book.readConfig!.reverseToc, isTrue);
      expect(stored[book.chapterIndex].url, 'x/1');
      expect(book.charOffset, 9);
    });

    group('a TOC with two chapters of the same name (ADR 0085)', () {
      // 兩個同名的「番外」只能靠序號與記下時的目錄方向分。
      const twins = ['番外', '第一章', '第二章', '第三章', '番外'];

      /// 這台的書籤（或標註）落在這台目錄的哪一章（網址）。
      Future<String> landing(
        _Phone phone, {
        required int index,
        required String title,
        required bool? countedReversed,
      }) async {
        final book = await phone.book('x');
        final chapters = await phone.chapters.getByBook('x');
        return chapters[chapterIndexByTitle(
              chapterIndex: index,
              chapterTitle: title,
              countedReversed: countedReversed,
              reversed: book.getReverseToc(),
              chapters: chapters,
            )]
            .url;
      }

      Future<String> bookmarkOn(_Phone phone) async {
        final mark = (await phone.bookmarks.getAll()).single;
        return landing(
          phone,
          index: mark.chapterIndex,
          title: mark.chapterTitle,
          countedReversed: mark.tocReversed,
        );
      }

      Future<String> highlightOn(_Phone phone) async {
        final mark = (await phone.highlights.getAll()).single;
        return landing(
          phone,
          index: mark.chapterIndex,
          title: mark.chapterTitle,
          countedReversed: mark.tocReversed,
        );
      }

      test('a bookmark and a highlight on either 番外 stay on it on both '
          'phones, the switch arriving before or after them, and nothing is '
          'sent again afterwards', () async {
        await a.addBook('x', toc: twins, time: 100);
        await b.addBook('x', toc: twins, time: 100);
        // 舊版留的（沒記方向）：一個在後面的番外、一個在前面的番外。
        await a.bookmarks.upsertAll([
          Bookmark(
            id: 1,
            bookName: '夜航',
            bookAuthor: '某人',
            chapterIndex: 4,
            chapterTitle: '番外',
          ),
        ]);
        await a.highlights.upsertAll([
          Highlight(
            id: 2,
            bookName: '夜航',
            bookAuthor: '某人',
            chapterIndex: 0,
            chapterTitle: '番外',
            quote: '字',
          ),
        ]);
        await a.sync.syncAll();
        await b.sync.syncAll();

        await a.reverser.setReversed(await a.book('x'), true);
        expect(await bookmarkOn(a), 'x/4');
        expect(await highlightOn(a), 'x/0');
        await a.sync.syncAll();

        // B 開著這本書：書架不套用開關，書籤與標註先到。
        final opened = await b.book('x');
        final openHold = b.sync.openBook(opened);
        await b.sync.syncAll();
        expect((await b.book('x')).getReverseToc(), isFalse);
        // A 翻目錄時記下的方向送過來了（序號沒變，只多了方向）。
        expect((await b.bookmarks.getAll()).single.tocReversed, isFalse);
        expect((await b.highlights.getAll()).single.tocReversed, isFalse);
        expect(await bookmarkOn(b), 'x/4');
        expect(await highlightOn(b), 'x/0');

        // 關掉之後開關才到。
        openHold.release();
        await b.sync.syncAll();
        expect((await b.book('x')).getReverseToc(), isTrue);
        expect(await bookmarkOn(b), 'x/4');
        expect(await highlightOn(b), 'x/0');

        await a.sync.syncAll();
        await b.sync.syncAll();
        final writes = store.writes;
        await a.sync.syncAll();
        await b.sync.syncAll();
        expect(store.writes, writes);
        expect(await bookmarkOn(a), 'x/4');
        expect(await highlightOn(a), 'x/0');
      });

      test('a bookmark left on the reversed TOC lands on the same 番外 on a '
          'phone that has not reversed yet', () async {
        await a.addBook('x', toc: twins, time: 100);
        await b.addBook('x', toc: twins, time: 100);
        await a.sync.syncAll();
        await b.sync.syncAll();
        await a.reverser.setReversed(await a.book('x'), true);
        // 反轉後的第 0 章是原本後面的番外（x/4）。
        await a.bookmarks.upsertAll([
          Bookmark(
            id: 1,
            bookName: '夜航',
            bookAuthor: '某人',
            chapterIndex: 0,
            chapterTitle: '番外',
            tocReversed: true,
          ),
        ]);
        await a.sync.syncAll();

        final opened = await b.book('x');
        final openHold = b.sync.openBook(opened);
        await b.sync.syncAll();
        expect(await bookmarkOn(b), 'x/4');
        openHold.release();
        await b.sync.syncAll();
        expect(await bookmarkOn(b), 'x/4');
      });

      test('progress on the later 番外 from the reversed phone lands on it '
          'when the daily progress sync arrives before the switch', () async {
        await a.addBook('x', toc: twins, time: 100);
        await b.addBook('x', toc: twins, time: 100);
        await a.sync.syncAll();
        await b.sync.syncAll();
        await a.reverser.setReversed(await a.book('x'), true);
        // 反轉後的第 0 章是原本後面的番外（x/4）。
        await a.books.updateProgress('x', 0, '番外', 7);
        await a.sync.syncAll();

        b.sync.syncAfterResume();
        await _settled(b.sync);
        var book = await b.book('x');
        var stored = await b.chapters.getByBook('x');
        expect(book.getReverseToc(), isFalse);
        expect(stored[book.chapterIndex].url, 'x/4');
        expect(book.charOffset, 7);

        await b.sync.syncAll();
        book = await b.book('x');
        stored = await b.chapters.getByBook('x');
        expect(book.getReverseToc(), isTrue);
        expect(stored[book.chapterIndex].url, 'x/4');
        expect(book.charOffset, 7);

        await a.sync.syncAll();
        await b.sync.syncAll();
        final writes = store.writes;
        await a.sync.syncAll();
        await b.sync.syncAll();
        expect(store.writes, writes);
        final aBook = await a.book('x');
        final aStored = await a.chapters.getByBook('x');
        expect(aStored[aBook.chapterIndex].url, 'x/4');
      });
    });

    test('a cover picked from the gallery on one phone (a file only there) '
        'shows the source cover on the other, and comes back to the first '
        'phone untouched after edits there', () async {
      // A 從相簿選的封面是 A 的 App 暫存資料夾裡的檔，B 上沒有。
      const gallery = 'file:///data/user/0/a-only/cache/picked.jpg';
      await a.addBook('a-src', toc: toc, time: 200);
      await b.addBook('b-src', toc: toc, time: 100);
      await a.addBook('a-only', toc: toc, time: 300, name: '另一本');
      await a.books.upsert((await a.book('a-only'))..customCoverUrl = gallery);
      await a.sync.syncAll();
      await b.sync.syncAll();
      await a.books.upsert(
        (await a.book('a-src'))
          ..customCoverUrl = gallery
          ..customCoverLocalPath = '/data/a/cover.jpg',
      );
      await a.sync.syncAll();
      await b.sync.syncAll();

      for (final url in ['b-src', 'a-only']) {
        final book = await b.book(url);
        expect(book.getDisplayCover(), book.coverUrl, reason: url);
      }

      // B 之後改了這本書別的東西：送回去的封面網址還是 A 選的那張。
      await b.books.upsert((await b.book('b-src'))..customTag = '想看');
      await b.sync.syncAll();
      await a.sync.syncAll();
      final mine = await a.book('a-src');
      expect(mine.customTag, '想看');
      expect(mine.customCoverUrl, gallery);
      expect(mine.customCoverLocalPath, '/data/a/cover.jpg');
    });

    group('renamed on one phone', () {
      Future<void> syncBoth() async {
        await a.sync.syncAll();
        await b.sync.syncAll();
      }

      Future<void> rename(
        _Phone phone,
        String url, {
        String? name,
        String? author,
      }) async {
        final book = await phone.book(url);
        if (name != null) book.name = name;
        if (author != null) book.author = author;
        await phone.books.upsert(book);
      }

      test('a new title keeps the other phone\'s book, chapters and '
          'download', () async {
        await a.addBook('src', toc: toc, time: 200);
        await b.addBook('src', toc: toc, time: 100);
        await syncBoth();
        b.downloaded.clear();

        await rename(a, 'src', name: '新夜航');
        await syncBoth();

        final book = await b.book('src');
        expect(book.name, '新夜航');
        expect(book.author, '某人');
        expect(book.isInBookshelf, isTrue);
        expect(await b.chapters.titlesByBook('src'), toc);
        expect(b.discarded, isEmpty);
        expect(b.downloaded, isEmpty);
        expect(await b.books.getInBookshelf(), hasLength(1));
        expect(b.sync.status.value.error, isNull);

        // 之後兩台都不再有東西要送。
        final writes = store.writes;
        await syncBoth();
        await syncBoth();
        expect(store.writes, writes);
        expect((await a.book('src')).name, '新夜航');
        expect(b.discarded, isEmpty);
      });

      test('a new author works the same way', () async {
        await a.addBook('src', toc: toc, time: 200);
        await b.addBook('src', toc: toc, time: 100);
        await syncBoth();

        await rename(a, 'src', author: '另一個人');
        await syncBoth();

        final book = await b.book('src');
        expect(book.name, '夜航');
        expect(book.author, '另一個人');
        expect(await b.chapters.titlesByBook('src'), toc);
        expect(b.discarded, isEmpty);
      });

      test('the other phone on another source keeps its own book', () async {
        await a.addBook('a-src', toc: toc, time: 200);
        await b.addBook('b-src', toc: ['楔子', ...toc], time: 100);
        await syncBoth();

        await rename(a, 'a-src', name: '新夜航', author: '新作者');
        await syncBoth();

        final book = await b.book('b-src');
        expect(book.name, '新夜航');
        expect(book.author, '新作者');
        expect(await b.chapters.titlesByBook('b-src'), ['楔子', ...toc]);
        expect(await b.books.getByUrl('a-src'), isNull);
        expect(b.discarded, isEmpty);
        expect(b.downloaded, isEmpty);
      });

      test('a book whose source turned out to be a comic turns into a comic '
          'on the other phone too, keeping its chapters', () async {
        await a.addBook('src', toc: toc, time: 200);
        await b.addBook('src', toc: toc, time: 100);
        await syncBoth();
        b.downloaded.clear();

        // 校驗把書源改成漫畫，書跟著換類別（BookSourceDao 存書源時）。
        await a.books.upsert((await a.book('src'))..type = 2);
        await syncBoth();

        final book = await b.book('src');
        expect(book.bookKind, BookSourceKind.comic);
        expect(book.isInBookshelf, isTrue);
        expect(await b.chapters.titlesByBook('src'), toc);
        expect(b.discarded, isEmpty);
        expect(b.downloaded, isEmpty);
        expect(await b.books.getInBookshelf(), hasLength(1));
      });

      test('renamed twice before syncing still lands as one rename', () async {
        await a.addBook('src', toc: toc, time: 200);
        await b.addBook('src', toc: toc, time: 100);
        await syncBoth();

        await rename(a, 'src', name: '第二個名字');
        await a.sync.syncAll();
        await rename(a, 'src', name: '第三個名字');
        await syncBoth();

        expect((await b.book('src')).name, '第三個名字');
        expect(b.discarded, isEmpty);
        expect(await b.books.getInBookshelf(), hasLength(1));
      });

      test(
        'reading on after the rename still reaches the other phone',
        () async {
          await a.addBook('src', toc: toc, time: 200);
          await b.addBook('src', toc: toc, time: 100);
          await syncBoth();

          await rename(a, 'src', name: '新夜航');
          await a.books.updateProgress('src', 3, '第三章', 40);
          await syncBoth();

          final book = await b.book('src');
          expect(book.name, '新夜航');
          expect(book.chapterIndex, 3);
          expect(book.charOffset, 40);
        },
      );

      test('further progress on the other phone survives the rename', () async {
        await a.addBook('src', toc: toc, chapterIndex: 1, time: 200);
        await b.addBook('src', toc: toc, chapterIndex: 1, time: 200);
        await syncBoth();

        await b.books.updateProgress('src', 3, '第三章', 70);
        await rename(a, 'src', name: '新夜航');
        await syncBoth();
        await a.sync.syncAll();

        expect((await b.book('src')).name, '新夜航');
        expect((await b.book('src')).chapterIndex, 3);
        expect((await a.book('src')).chapterIndex, 3);
        expect((await a.book('src')).charOffset, 70);
      });

      test('a book open in the reader is renamed after it closes', () async {
        await a.addBook('src', toc: toc, time: 200);
        await b.addBook('src', toc: toc, time: 100);
        await syncBoth();

        await rename(a, 'src', name: '新夜航');
        await a.sync.syncAll();
        final open = await b.book('src');
        final openHold = b.sync.openBook(open);
        await b.sync.syncAll();
        expect((await b.book('src')).name, '夜航');
        expect(b.discarded, isEmpty);

        openHold.release();
        await b.sync.syncAll();
        expect((await b.book('src')).name, '新夜航');
        expect(b.discarded, isEmpty);
        expect(await b.books.getInBookshelf(), hasLength(1));
      });

      test(
        'the new title open on another source holds the rename too',
        () async {
          await a.addBook('src', toc: toc, time: 200);
          await b.addBook('src', toc: toc, time: 100);
          await syncBoth();

          // B 另外用別的書源加過這本書的新名字，正開著讀。
          await b.addBook('other', toc: toc, time: 50, name: '新夜航');
          final open = await b.book('other');
          final openHold = b.sync.openBook(open);
          await rename(a, 'src', name: '新夜航');
          await a.sync.syncAll();
          await b.sync.syncAll();
          expect(b.discarded, isEmpty, reason: '舊名字的書要等新名字的書關掉再改名');
          expect((await b.book('src')).name, '夜航');

          openHold.release();
          await b.sync.syncAll();
          expect((await b.book('src')).name, '新夜航');
          expect(await b.chapters.titlesByBook('src'), toc);
          expect(b.discarded, isEmpty);
        },
      );

      test('a book really removed from the shelf is still removed', () async {
        await a.addBook('src', toc: toc, time: 200);
        await b.addBook('src', toc: toc, time: 100);
        await syncBoth();

        await rename(a, 'src', name: '新夜航');
        await a.sync.syncAll();
        await a.books.deleteByUrl('src');
        await syncBoth();

        expect(await b.books.getByUrl('src'), isNull);
      });

      test('titles that already differed before the first sync keep both '
          'books on both phones', () async {
        // 開同步之前，A 就把這本改了名；兩台都還沒同步過，沒有改名紀錄。
        await a.addBook('src', toc: toc, time: 200, name: '新夜航');
        await b.addBook('src', toc: toc, time: 100);

        await a.sync.syncAll();
        await b.sync.syncAll();
        await b.sync.syncAll();
        await a.sync.syncAll();
        await syncBoth();

        expect(a.discarded, isEmpty);
        expect(b.discarded, isEmpty);
        expect((await a.book('src')).isInBookshelf, isTrue);
        expect((await b.book('src')).isInBookshelf, isTrue);
        expect(await a.chapters.titlesByBook('src'), toc);
        expect(await b.chapters.titlesByBook('src'), toc);
      });

      test('a last-sync record an older version wrote for the other phone\'s '
          'title does not remove the book there', () async {
        await a.addBook('src', toc: toc, time: 200, name: '新夜航');
        await b.addBook('src', toc: toc, time: 100);
        await a.sync.syncAll();
        // 舊版的 B 套用 A 那筆時，把「新夜航」記成在 B 同步過。
        final cloud = SyncDocument.decode(store.files['bookshelf.json']!.$1)
            .records['新夜航\t某人']!;
        final print = BookshelfSync(bookDao: b.books).fingerprint(cloud);
        await SyncBaseStorage(
          directory: () async => Directory('${baseDir.path}/b'),
        ).write('bookshelf', {
          '新夜航\t某人': SyncBaseEntry(
            local: print,
            remote: print,
            time: cloud.time,
          ),
        });

        await b.sync.syncAll();
        await a.sync.syncAll();

        expect(a.discarded, isEmpty);
        expect((await a.book('src')).isInBookshelf, isTrue);
      });

      test('a book open in the player but not on the shelf is not renamed or '
          'put on the shelf until it closes', () async {
        await a.addBook('src', toc: toc, time: 200, name: '新夜航');
        await b.addBook('src', toc: toc, time: 100);
        await b.books.updateInBookshelf('src', false);
        final open = await b.book('src');
        final openHold = b.sync.openBook(open);

        await a.sync.syncAll();
        await b.sync.syncAll();
        expect((await b.book('src')).name, '夜航');
        expect((await b.book('src')).isInBookshelf, isFalse);

        openHold.release();
        await b.sync.syncAll();
        expect((await b.book('src')).name, '新夜航');
        expect((await b.book('src')).isInBookshelf, isTrue);
      });

      test('an old title the other phone added again is not renamed', () async {
        await a.addBook('src', toc: toc, time: 200);
        await b.addBook('src', toc: toc, time: 100);
        await syncBoth();
        await rename(a, 'src', name: '新夜航');
        await syncBoth();

        // B 之後另外加了一本和舊書名同名的書（不同網址）。
        await b.addBook('other', toc: toc, time: 300);
        await syncBoth();
        await syncBoth();

        expect((await b.book('src')).name, '新夜航');
        expect((await b.book('other')).name, '夜航');
        expect((await a.book('other')).name, '夜航');
        expect(b.discarded, isEmpty);
      });
    });
  });

  group('sources', () {
    BookSource source(String name, {int respondTime = 180000}) => BookSource(
      bookSourceUrl: 'https://src.example',
      bookSourceName: name,
      respondTime: respondTime,
    );

    test('an edited source reaches the other phone; the response time '
        'measured on each phone stays its own', () async {
      await a.sources.upsert(source('書源'));
      await a.sync.syncAll();
      await b.sync.syncAll();

      // B 量到的回應時間不算改了書源。
      await b.sources.upsert(source('書源', respondTime: 999));
      final writes = store.writes;
      await b.sync.syncAll();
      expect(store.writes, writes);

      await a.sources.upsert(source('改名的書源'));
      await a.sync.syncAll();
      await b.sync.syncAll();
      final synced = (await b.sources.getByUrl('https://src.example'))!;
      expect(synced.bookSourceName, '改名的書源');
      expect(synced.respondTime, 999);
    });

    test('a source deleted on one phone is deleted on the other', () async {
      await a.sources.upsert(source('書源'));
      await a.sync.syncAll();
      await b.sync.syncAll();

      await a.sources.deleteByUrl('https://src.example');
      await a.sync.syncAll();
      await b.sync.syncAll();

      expect(await b.sources.getByUrl('https://src.example'), isNull);
    });

    test('a source on a phone syncing for the first time is still deleted '
        'when the other phone removed it', () async {
      // 書源沒有加入時間：從沒同步過的這台遇到雲端的刪除紀錄照雲端刪
      // （ADR 0039）。
      await a.sources.upsert(source('書源'));
      await a.sync.syncAll();
      await a.sources.deleteByUrl('https://src.example');
      await a.sync.syncAll();

      await b.sources.upsert(source('書源'));
      await b.sync.syncAll();

      expect(await b.sources.getByUrl('https://src.example'), isNull);
    });

    test('sources unchanged on both sides are not read again; an edit is '
        'still sent', () async {
      await a.sources.upsert(source('書源'));
      await a.sync.start();
      // 第一次送上去，第二次讀回來確認兩邊一樣。
      await a.sync.syncAll();
      await a.sync.syncAll();
      final reads = store.reads['sources.json'];

      await a.sync.syncAll();
      expect(store.reads['sources.json'], reads, reason: '兩邊都沒變，只問版本');

      await a.sources.upsert(source('改名的書源'));
      await pumpEventQueue();
      await a.sync.syncAll();
      expect(store.files['sources.json']!.$1, contains('改名的書源'));

      // 別台改了雲端：版本不同，整份讀回來。
      await b.sync.syncAll();
      await b.sources.upsert(source('別台改的'));
      await b.sync.syncAll();
      await a.sync.syncAll();
      expect(
        (await a.sources.getByUrl('https://src.example'))!.bookSourceName,
        '別台改的',
      );
    });

    test('a source whose address changed moves the other phone\'s books to '
        'the new address', () async {
      await a.sources.upsert(source('書源'));
      await b.sources.upsert(source('書源'));
      await b.books.upsert(
        Book(
          bookUrl: 'b-book',
          name: '夜航',
          author: '某人',
          origin: 'https://src.example',
          isInBookshelf: true,
        ),
      );
      await a.sync.syncAll();
      await b.sync.syncAll();

      // A 編輯書源改了網址（同 BookSourceService.saveEditedSource）。
      final moved = BookSource(
        bookSourceUrl: 'https://new.example',
        bookSourceName: '書源',
      );
      await a.sources.saveEdited(moved, previousUrl: 'https://src.example');
      await SourceMoves(a.prefs)
          .record(from: 'https://src.example', to: 'https://new.example');
      await a.sync.syncAll();
      await b.sync.syncAll();

      expect(await b.sources.getByUrl('https://src.example'), isNull);
      expect(await b.sources.getByUrl('https://new.example'), isNotNull);
      expect((await b.book('b-book')).origin, 'https://new.example');
    });

    test('a phone syncing for the first time does not overwrite the cloud '
        'with its own copy', () async {
      await a.sources.upsert(source('新的'));
      await a.sync.syncAll();
      await b.sources.upsert(source('舊的'));
      await b.sync.syncAll();

      expect(
        (await b.sources.getByUrl('https://src.example'))!.bookSourceName,
        '新的',
      );
      expect(store.files['sources.json']!.$1, contains('新的'));
    });

    test('同步來的書源名稱空白時略過；類型不支援的照匯入停用並加同一個分組', () async {
      await a.sources.upsert(
        BookSource(bookSourceUrl: 'https://blank.example', bookSourceName: ' '),
      );
      await a.sources.upsert(
        BookSource(
          bookSourceUrl: 'https://video.example',
          bookSourceName: '影視',
          bookSourceType: 3,
        ),
      );

      await a.sync.syncAll();
      await b.sync.syncAll();

      expect(await b.sources.getByUrl('https://blank.example'), isNull);
      final unsupported = (await b.sources.getByUrl('https://video.example'))!;
      expect(unsupported.enabled, isFalse);
      expect(unsupported.enabledExplore, isFalse);
      expect(unsupported.hasGroupTag(nonNovelSourceGroupTag), isTrue);
    });

    test('同步來的書源照另一台的類型，不照名稱補判', () async {
      await a.sources.upsert(
        BookSource(
          bookSourceUrl: 'https://novel.example',
          bookSourceName: '漫畫站',
          bookSourceType: BookSourceKind.novel.bookType,
        ),
      );

      await a.sync.syncAll();
      await b.sync.syncAll();

      final synced = (await b.sources.getByUrl('https://novel.example'))!;
      expect(synced.bookSourceType, BookSourceKind.novel.bookType);
    });
  });

  group('shelf groups', () {
    test('a group created on one phone shows up on the other, and so does the '
        'book in it', () async {
      await a.addBook('a-src', toc: toc);
      await b.addBook('b-src', toc: toc);
      final group = await a.addGroup('待讀', syncId: 'g-wait');
      await a.setBookGroup('a-src', group.groupId);

      await a.sync.syncAll();
      await b.sync.syncAll();

      final onB = (await b.groupsByName())['待讀'];
      expect(onB, isNotNull);
      expect(onB!.syncId, 'g-wait');
      expect((await b.book('b-src')).group, onB.groupId);
      expect(b.sync.status.value.error, isNull);
    });

    test('renaming and reordering a group follows a full sync without '
        'renumbering the other groups', () async {
      await a.addGroup('一', syncId: 'g-1', order: 0);
      final two = await a.addGroup('二', syncId: 'g-2', order: 1);
      await a.addGroup('三', syncId: 'g-3', order: 2);
      await a.addBook('a-src', toc: toc);
      await b.addBook('b-src', toc: toc);
      await a.sync.syncAll();
      await b.sync.syncAll();

      await a.groups.rename(two.groupId, '二改');
      await a.groups.setOrder(two.groupId, 7);
      await a.sync.syncAll();
      await b.sync.syncAll();

      final onB = await b.groupsByName();
      expect(onB.keys, containsAll(['一', '二改', '三']));
      expect(onB['二改']!.order, 7);
      expect(onB['一']!.order, 0);
      expect(onB['三']!.order, 2);
    });

    test('deleting a group removes it and its bit from books on the other '
        'phone', () async {
      final keep = await a.addGroup('留', syncId: 'g-keep');
      final gone = await a.addGroup('刪', syncId: 'g-gone');
      await a.addBook('a-src', toc: toc, group: keep.groupId | gone.groupId);
      await b.addBook('b-src', toc: toc);
      await a.sync.syncAll();
      await b.sync.syncAll();
      var onB = await b.groupsByName();
      expect(
        (await b.book('b-src')).group,
        onB['留']!.groupId | onB['刪']!.groupId,
      );

      await a.groups.deleteGroup(gone.groupId);
      await a.sync.syncAll();
      await b.sync.syncAll();

      onB = await b.groupsByName();
      expect(onB.keys, ['留']);
      expect((await b.book('b-src')).group, onB['留']!.groupId);
    });

    test('a book added to and then taken out of a group follows a full '
        'sync', () async {
      final group = await a.addGroup('待讀', syncId: 'g-wait');
      await a.addBook('a-src', toc: toc);
      await b.addBook('b-src', toc: toc);
      await a.sync.syncAll();
      await b.sync.syncAll();
      final onB = (await b.groupsByName())['待讀']!;

      await a.setBookGroup('a-src', group.groupId);
      await a.sync.syncAll();
      await b.sync.syncAll();
      expect((await b.book('b-src')).group, onB.groupId);

      await a.setBookGroup('a-src', 0);
      await a.sync.syncAll();
      await b.sync.syncAll();
      expect((await b.book('b-src')).group, 0);
    });

    test(
      'a book moved out of the shelf takes its membership with it',
      () async {
        final group = await a.addGroup('待讀', syncId: 'g-wait');
        await a.addBook('a-src', toc: toc, group: group.groupId);
        await b.addBook('b-src', toc: toc);
        await a.sync.syncAll();
        await b.sync.syncAll();
        expect((await b.book('b-src')).group, isNot(0));

        await a.books.deleteByUrl('a-src');
        await a.sync.syncAll();
        await b.sync.syncAll();

        expect(await b.books.getByUrl('b-src'), isNull);
        expect((await b.groupsByName()).containsKey('待讀'), isTrue);
      },
    );

    test('the same group made on both phones separately is matched by name '
        'on the first sync', () async {
      final onA = await a.addGroup('待讀', syncId: 'g-a');
      final onB = await b.addGroup('待讀', syncId: 'g-b');
      await a.addBook('a-src', toc: toc, group: onA.groupId);
      await b.addBook('b-src', toc: toc, group: onB.groupId);
      await a.sync.syncAll();
      await b.sync.syncAll();

      expect(await b.groupsNamed('待讀'), hasLength(1));
      final groups = await b.groupsByName();
      expect(groups['待讀']!.syncId, 'g-a');
      expect((await b.book('b-src')).group, groups['待讀']!.groupId);
      expect(await a.groupsNamed('待讀'), hasLength(1));
    });

    test('the first sync keeps both phones\' groups on the same book, and '
        'the next full sync sends the union', () async {
      final onA = await a.addGroup('甲', syncId: 'g-a');
      final onB = await b.addGroup('乙', syncId: 'g-b');
      await a.addBook('a-src', toc: toc, group: onA.groupId);
      await b.addBook('b-src', toc: toc, group: onB.groupId);

      await a.sync.syncAll();
      await b.sync.syncAll();

      var groups = await b.groupsByName();
      expect(groups.keys, containsAll(['甲', '乙']));
      expect(
        (await b.book('b-src')).group,
        groups['甲']!.groupId | groups['乙']!.groupId,
      );

      await b.sync.syncAll();
      await a.sync.syncAll();

      groups = await a.groupsByName();
      expect(groups.keys, containsAll(['甲', '乙']));
      expect(
        (await a.book('a-src')).group,
        groups['甲']!.groupId | groups['乙']!.groupId,
      );
    });

    test('a group from the other phone waits in the cloud when all 64 bits '
        'are used', () async {
      for (var bit = 0; bit < 64; bit++) {
        await a.addGroup(
          'A$bit',
          syncId: 'a-$bit',
          order: bit,
          groupId: 1 << bit,
        );
      }
      await a.sync.syncAll();

      for (var bit = 0; bit < 64; bit++) {
        await b.addGroup(
          'B$bit',
          syncId: 'b-$bit',
          order: bit,
          groupId: 1 << bit,
        );
      }
      await b.sync.syncAll();

      var onB = await b.groupsByName();
      expect(onB, hasLength(64));
      expect(onB.containsKey('A0'), isFalse);

      // 刪掉一組，空出來的位元下次同步配給雲端的新分組；其他組照樣在雲端
      // 等位元。
      await b.groups.deleteGroup(onB['B63']!.groupId);
      await b.sync.syncAll();

      onB = await b.groupsByName();
      expect(onB, hasLength(64));
      expect(onB.keys.where((name) => name.startsWith('A')), hasLength(1));
      expect(onB.containsKey('A0'), isTrue);
    });

    test('a book in a group the other phone cannot make yet keeps its groups '
        'until the group is made', () async {
      for (var bit = 0; bit < 2; bit++) {
        await a.addGroup(
          'A$bit',
          syncId: 'a-$bit',
          order: bit,
          groupId: 1 << bit,
        );
      }
      await a.addBook('a-src', toc: toc, group: 1 | 2);
      await a.sync.syncAll();

      for (var bit = 0; bit < 64; bit++) {
        await b.addGroup(
          'B$bit',
          syncId: 'b-$bit',
          order: bit,
          groupId: 1 << bit,
        );
      }
      await b.addBook('b-src', toc: toc, group: 1 << 5);
      await b.sync.syncAll();
      // 64 組滿了，A0、A1 都建不起來：書照原樣，不被改成只剩一部分。
      expect((await b.book('b-src')).group, 1 << 5);

      var onB = await b.groupsByName();
      await b.groups.deleteGroup(onB['B62']!.groupId);
      await b.groups.deleteGroup(onB['B63']!.groupId);
      await b.sync.syncAll();
      await a.sync.syncAll();
      await b.sync.syncAll();

      onB = await b.groupsByName();
      final groups = (await b.book('b-src')).group;
      expect(groups & onB['A0']!.groupId, isNot(0));
      expect(groups & onB['A1']!.groupId, isNot(0));
      // A 那台的歸屬沒被少套的結果蓋掉。
      expect((await a.book('a-src')).group & (1 | 2), 1 | 2);
    });

    test('a book in the 64th group (a negative bit) keeps its group on the '
        'other phone', () async {
      final last = await a.addGroup(
        '第六十四組',
        syncId: 'g-64',
        groupId: BookGroup.idHighestBit,
      );
      await a.addBook('a-src', toc: toc, group: last.groupId);
      await b.addBook('b-src', toc: toc);
      await a.sync.syncAll();
      await b.sync.syncAll();

      final onB = (await b.groupsByName())['第六十四組']!;
      expect(onB.syncId, 'g-64');
      final mask = (await b.book('b-src')).group;
      expect(mask, isNot(0));
      expect(mask & onB.groupId, isNot(0));
    });

    test('books with the same name and author on two sources share one '
        'assignment and each gets the union', () async {
      final first = await a.addGroup('甲', syncId: 'g-a');
      final second = await a.addGroup('乙', syncId: 'g-b');
      await a.addBook('a-1', toc: toc, group: first.groupId);
      await a.addBook('a-2', toc: toc, group: second.groupId);
      await b.addBook('b-1', toc: toc);
      await b.addBook('b-2', toc: toc);

      await a.sync.syncAll();
      await b.sync.syncAll();

      final onB = await b.groupsByName();
      final both = onB['甲']!.groupId | onB['乙']!.groupId;
      expect((await b.book('b-1')).group, both);
      expect((await b.book('b-2')).group, both);
    });

    test('an open book is left alone until it is closed', () async {
      final group = await a.addGroup('待讀', syncId: 'g-wait');
      await a.addBook('a-src', toc: toc, group: group.groupId);
      await b.addBook('b-src', toc: toc);
      final open = await b.book('b-src');
      final openHold = b.sync.openBook(open);

      await a.sync.syncAll();
      await b.sync.syncAll();
      expect((await b.book('b-src')).group, 0);
      expect((await b.groupsByName()).containsKey('待讀'), isTrue);

      openHold.release();
      await b.sync.syncAll();
      expect(
        (await b.book('b-src')).group,
        (await b.groupsByName())['待讀']!.groupId,
      );
    });

    test(
      'the other phone picks the groups up when only one has the file',
      () async {
        final group = await a.addGroup('待讀', syncId: 'g-wait');
        await a.addBook('a-src', toc: toc, group: group.groupId);
        await a.sync.syncAll();
        expect(store.files.containsKey('shelf_groups.json'), isTrue);

        await b.sync.syncAll();
        expect((await b.groupsByName())['待讀']!.syncId, 'g-wait');
      },
    );
  });

  group('replace rules', () {
    test('new rules are numbered by the time they were made', () async {
      final id = await a.rules.insert(ReplaceRule(name: '新', pattern: 'x'));
      expect(id, greaterThan(1000000000000));
    });

    test('old rules sharing a number keep both; the same rule under another '
        'number is not duplicated', () async {
      await a.rules.upsertAll([
        ReplaceRule(id: 1, name: '甲', pattern: 'a'),
        ReplaceRule(id: 2, name: '乙', pattern: 'b'),
      ]);
      await b.rules.upsertAll([
        ReplaceRule(id: 1, name: '丙', pattern: 'c'),
        ReplaceRule(id: 3, name: '乙', pattern: 'b', order: 5),
      ]);

      await a.sync.syncAll();
      await b.sync.syncAll();
      await a.sync.syncAll();

      Future<Map<int, String>> rulesOf(_Phone phone) async => {
        for (final rule in await phone.rules.getAll()) rule.id: rule.name,
      };
      final onA = await rulesOf(a);
      final onB = await rulesOf(b);
      expect(onA.values, unorderedEquals(['甲', '乙', '丙']));
      expect(onB, onA);
    });

    test('rules that swapped numbers on the two phones are not '
        'duplicated', () async {
      await a.rules.upsertAll([
        ReplaceRule(id: 1, name: '甲', pattern: 'a'),
        ReplaceRule(id: 2, name: '乙', pattern: 'b'),
      ]);
      await b.rules.upsertAll([
        ReplaceRule(id: 1, name: '乙', pattern: 'b'),
        ReplaceRule(id: 2, name: '甲', pattern: 'a'),
      ]);
      await a.sync.syncAll();
      await b.sync.syncAll();

      final onB = {
        for (final rule in await b.rules.getAll()) rule.id: rule.name,
      };
      expect(onB, {1: '甲', 2: '乙'});
    });

    test('the order changed by 置頂 or 置底 goes to the other phone', () async {
      await a.rules.upsertAll([
        ReplaceRule(id: 1, name: '甲', pattern: 'a', order: 0),
        ReplaceRule(id: 2, name: '乙', pattern: 'b', order: 1),
        ReplaceRule(id: 3, name: '丙', pattern: 'c', order: 2),
      ]);
      await a.sync.syncAll();
      await b.sync.syncAll();

      await a.rules.moveToBottom(1);
      await a.sync.syncAll();
      await b.sync.syncAll();

      expect(
        [for (final rule in await b.rules.getAll()) rule.name],
        ['乙', '丙', '甲'],
      );
    });

    test('rules added at the same moment both stay', () async {
      // 已有的規則編號比現在的時間還大，兩條新的都會想接在它後面。
      final future = DateTime.now().millisecondsSinceEpoch + 600000;
      await a.rules.upsert(ReplaceRule(id: future, name: '舊', pattern: 'o'));
      await Future.wait([
        a.rules.upsert(ReplaceRule(name: '一', pattern: '1')),
        a.rules.upsert(ReplaceRule(name: '二', pattern: '2')),
      ]);
      expect(await a.rules.getAll(), hasLength(3));
    });

    test('undoing a hidden selection still works after the rule took the '
        'cloud\'s number', () async {
      await b.rules.insert(ReplaceRule(name: '選字隱藏', pattern: '廣告'));
      await b.sync.syncAll();
      // A 也隱藏了同一段，還沒同步；拿著新增時的編號等使用者按復原。
      final id = await a.rules.insert(ReplaceRule(name: '選字隱藏', pattern: '廣告'));
      await a.sync.syncAll();
      expect(await a.rules.getAll(), hasLength(1));

      await a.rules.deleteById(id);
      expect(await a.rules.getAll(), isEmpty);
    });
  });

  test('a sync space changed behind the service\'s back (restoring a backup) '
      'starts over instead of pushing old data', () async {
    final other = _MemoryStore();
    var useOther = false;
    final prefs = a.prefs;
    final phone = SyncService(
      settings: SyncSettings(prefs),
      bases: SyncBaseStorage(
        directory: () async => Directory('${baseDir.path}/restore'),
      ),
      storeFactory: (_, _, _) => useOther ? other : store,
      kinds: (_) => [
        SourceSync(dao: a.sources, bookDao: a.books, prefs: prefs),
      ],
    );
    Future<void> useAccount(String url) async {
      await prefs.setString('sync.space', 'webdav');
      await prefs.setString('sync.webdav.url', url);
    }

    BookSource named(String name) =>
        BookSource(bookSourceUrl: 'https://src.example', bookSourceName: name);

    await useAccount('https://one.example');
    await a.sources.upsert(named('舊'));
    await phone.syncAll();

    // 另一個空間裡已經有較新的；還原備份直接把設定換成那個空間。
    await b.sources.upsert(named('另一個空間較新的'));
    await SyncService(
      settings: SyncSettings(prefs),
      bases: SyncBaseStorage(
        directory: () async => Directory('${baseDir.path}/other'),
      ),
      storeFactory: (_, _, _) => other,
      kinds: (_) => [
        SourceSync(dao: b.sources, bookDao: b.books, prefs: prefs),
      ],
    ).syncAll();
    useOther = true;
    await useAccount('https://two.example');
    await a.sources.upsert(named('備份裡的舊資料'));
    await phone.syncAll();

    expect(other.files['sources.json']!.$1, contains('另一個空間較新的'));
    expect(
      (await a.sources.getByUrl('https://src.example'))!.bookSourceName,
      '另一個空間較新的',
    );
  });

  group('one failing file', () {
    late _FailingStore failing;
    late _FakeKind first;
    late _FakeKind second;
    late SyncService service;
    final syncedAt = DateTime.utc(2026, 11, 2);

    setUp(() {
      failing = _FailingStore();
      first = _FakeKind('first', {
        'a': const SyncRecord(time: 1, data: {'v': 1}),
      });
      second = _FakeKind('second', {
        'b': const SyncRecord(time: 1, data: {'v': 2}),
      });
      service = SyncService(
        settings: SyncSettings(),
        bases: SyncBaseStorage(
          directory: () async => Directory('${baseDir.path}/failing'),
        ),
        storeFactory: (_, _, _) => failing,
        kinds: (_) => [first, second],
        clock: () => syncedAt,
      );
    });

    test('a refused file does not stop the other kinds, but the round still '
        'fails and keeps the first error', () async {
      failing.failing['first.json'] = const SyncStoreException.file('單一檔案拒絕存取');

      await service.syncAll();

      expect(failing.files['second.json'], isNotNull);
      expect(failing.files['first.json'], isNull);
      expect(service.status.value.error, '單一檔案拒絕存取');
      expect(service.status.value.running, isFalse);
      expect(service.status.value.lastSyncAt, isNull);

      // 好了之後，下一輪補上，錯誤清掉、成功時間更新。
      failing.failing.clear();
      await service.syncAll();
      expect(failing.files['first.json'], isNotNull);
      expect(service.status.value.error, isNull);
      expect(service.status.value.lastSyncAt, syncedAt);
    });

    test('a daily sync that succeeds does not clear why the full sync '
        'failed', () async {
      failing.failing['first.json'] = const SyncStoreException.file('單一檔案拒絕存取');
      await service.syncAll();

      service.syncProgress();
      await _settled(service);

      expect(service.status.value.error, '單一檔案拒絕存取');
    });

    test('a kind that failed before the full sync was cancelled is still '
        'reported', () async {
      failing.beforeNextRead = (name) {
        if (name != 'first.json') return null;
        // 讀第一種時使用者按了取消，這一種接著被拒絕。
        service.cancelSync();
        return Future<void>.error(const SyncStoreException.file('單一檔案拒絕存取'));
      };

      final result = await service.syncAll();

      expect(result, isA<FullSyncStopped>());
      expect((result as FullSyncStopped).failure, '單一檔案拒絕存取');
      expect(service.status.value.error, '單一檔案拒絕存取');
      expect(failing.files['second.json'], isNull, reason: '下一種不再跑');
    });

    test('the first error is the one reported', () async {
      failing.failing['first.json'] = const SyncStoreException.file('第一個');
      failing.failing['second.json'] = const SyncStoreException.file('第二個');

      await service.syncAll();

      expect(service.status.value.error, '第一個');
    });

    test(
      'a too-large file keeps the remote file and the last-sync record',
      () async {
        final bases = SyncBaseStorage(
          directory: () async => Directory('${baseDir.path}/too-large'),
        );
        final store = _FailingStore();
        store.files['first.json'] = ('雲端原本的內容', 3);
        await bases.write('first', {
          'a': const SyncBaseEntry(local: '本機', remote: '雲端', time: 1),
        });
        final before = await bases.read('first');
        final limited = SyncService(
          settings: SyncSettings(),
          bases: bases,
          storeFactory: (_, _, _) => store,
          kinds: (_) => [first, second],
          clock: () => syncedAt,
        );
        store.failing['first.json'] = const SyncStoreException.file(
          '同步空間裡的資料太大（超過 64 MiB），這次沒有同步這一類',
        );

        await limited.syncAll();

        expect(store.files['first.json']!.$1, '雲端原本的內容');
        final after = await bases.read('first');
        expect(after['a']!.toJson(), before['a']!.toJson());
        expect(store.files['second.json'], isNotNull);
        expect(limited.status.value.error, contains('太大'));
      },
    );

    test('合併後才超過上限：不寫雲端、不動基準，其他類照常', () async {
      final bases = SyncBaseStorage(
        directory: () async => Directory('${baseDir.path}/merged-too-large'),
      );
      final store = _FailingStore();
      final bigKind = _FakeKind('first', {
        'a': SyncRecord(time: 2, data: {'v': 'x' * 200}),
      });
      final smallKind = _FakeKind('second', {
        'b': const SyncRecord(time: 1, data: {'v': 2}),
      });
      await bases.write('first', {
        'a': const SyncBaseEntry(local: '舊的本機', remote: '舊的雲端', time: 1),
      });
      final before = (await bases.read('first'))['a']!;
      final limited = SyncService(
        settings: SyncSettings(),
        bases: bases,
        storeFactory: (_, _, _) => store,
        kinds: (_) => [bigKind, smallKind],
        clock: () => syncedAt,
        maxDataFileBytes: 100,
      );

      await limited.syncAll();

      expect(store.files['first.json'], isNull);
      final after = (await bases.read('first'))['a']!;
      expect(after.toJson(), before.toJson());
      expect(store.files['second.json'], isNotNull);
      expect(limited.status.value.error, contains('合起來'));
    });

    test('a space that is down stops the whole round', () async {
      failing.failing['first.json'] = const SyncStoreException('連不上同步空間');

      await service.syncAll();

      expect(failing.files['second.json'], isNull);
      expect(service.status.value.error, '連不上同步空間');
      expect(service.status.value.lastSyncAt, isNull);
    });
  });
}

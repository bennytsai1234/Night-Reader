import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:drift/drift.dart'
    show ApplyInterceptor, Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/reading/bookmark.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:night_reader/core/storage/book_storage_service.dart';
import 'package:night_reader/core/sync/bookmark_sync.dart';
import 'package:night_reader/core/sync/bookshelf_sync.dart';
import 'package:night_reader/core/sync/progress_sync.dart';
import 'package:night_reader/core/sync/sync_base_storage.dart';
import 'package:night_reader/core/sync/sync_merge.dart';
import 'package:night_reader/core/sync/sync_service.dart';
import 'package:night_reader/core/sync/sync_settings.dart';
import 'package:night_reader/core/sync/sync_store.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/heavy.dart';
import '../../support/shuffled_database.dart';
import '../../support/sync_store_blobs.dart';

const _names = ['夜航', '海圖', '燈塔'];
const _toc = ['序', '第一章', '第二章', '第三章', '第四章', '第五章'];

/// 記在記憶體裡的同步空間，讀寫前後隨機停一下（網路有快有慢）。版本是寫入
/// 次數，兩台同時寫時後寫的那台要重讀。
class _Cloud with SyncStoreBlobs implements SyncStore {
  _Cloud(this.pause);

  final Future<void> Function() pause;
  final Map<String, (String, int)> files = {};
  int writes = 0;

  @override
  Future<void> check() async {}

  @override
  Future<SyncFile?> read(String name) async {
    await pause();
    final file = files[name];
    await pause();
    return file == null ? null : SyncFile(file.$1, version: '${file.$2}');
  }

  @override
  Future<String?> version(String name) async {
    await pause();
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
    await pause();
    final current = files[name];
    if (ifAbsent && current != null) throw const SyncConflict();
    if (ifVersion != null && '${current?.$2}' != ifVersion) {
      throw const SyncConflict();
    }
    writes++;
    files[name] = (content, (current?.$2 ?? 0) + 1);
    await pause();
  }
}

/// 上次同步的紀錄放在記憶體裡：Windows 的防毒軟體偶爾擋住剛寫好的檔改名。
class _Bases extends SyncBaseStorage {
  final Map<String, String> _files = {};

  @override
  Future<Map<String, Object?>> readJson(String name) async =>
      (jsonDecode(_files[name] ?? '{}') as Map).cast();

  @override
  Future<void> writeJson(String name, Map<String, Object?> json) async =>
      _files[name] = jsonEncode(json);

  @override
  Future<void> clear() async => _files.clear();
}

/// 第 [after] 次讀完書架、還沒交回結果時做一次 [then]。
class _ReadThen extends BookDao {
  _ReadThen(super.db, this.after, this.then);

  int after;
  final Future<void> Function() then;

  @override
  Future<List<Book>> getInBookshelf() async {
    final shelf = await super.getInBookshelf();
    if (--after == 0) await then();
    return shelf;
  }
}

class _Phone {
  _Phone(
    this.name,
    this.shuffle,
    _Cloud cloud,
    SharedPreferences prefs, {
    BookDao Function(AppDatabase db)? books,
  }) : db = AppDatabase.forTesting(
         NativeDatabase.memory().interceptWith(shuffle),
       ) {
    final bookDao = books?.call(db) ?? db.bookDao;
    sync = SyncService(
      settings: SyncSettings(),
      bases: _Bases(),
      storeFactory: (_, _, _) => cloud,
      bookDao: bookDao,
      chapterDao: db.chapterDao,
      database: db,
      runner: runSyncWorkInline,
      // 和 App 一樣的順序：進度最先，書架之後再一次。
      kinds: (service) => [
        _progress(service, bookDao),
        BookshelfSync(
          bookDao: bookDao,
          storage: storage,
          isOpen: service.isBookOpen,
          download: (_) {},
          renames: BookRenames(prefs, namespace: name),
        ),
        _progress(service, bookDao),
        BookmarkSync(dao: db.bookmarkDao),
      ],
    );
  }

  ProgressSync _progress(SyncService service, BookDao bookDao) => ProgressSync(
    bookDao: bookDao,
    chapterDao: db.chapterDao,
    isOpen: service.isBookOpen,
  );

  final String name;
  final ShuffledDatabase shuffle;
  final AppDatabase db;
  late final SyncService sync;
  late final storage = BookStorageService(
    bookDao: db.bookDao,
    chapterDao: db.chapterDao,
  );

  Future<Map<String, Book>> shelf() async => {
    for (final book in await db.bookDao.getInBookshelf()) book.name: book,
  };

  /// 書架上已經有同一本（同步剛加進來的）就不加，同讀者看到的。
  /// 兩台各用各的書源，[site] 是另外指定用哪一台的。
  final _pages = <String, Book>{};

  Future<void> addBook(String title, {String? site}) =>
      db.transaction(() async {
        if ((await shelf()).containsKey(title)) return;
        final url = '${site ?? name}/$title';
        // 同一頁移出又加回來，手上是同一份書（書籍詳情）。
        final page = _pages[url] ??= Book(
          bookUrl: url,
          origin: '${site ?? name} 的書源',
          name: title,
          author: '某人',
          isInBookshelf: true,
          durChapterTitle: _toc.first,
        );
        await db.bookDao.saveJoinedShelf(page);
        await _saveToc(url);
      });

  Future<void> removeBook(String title) async {
    final url = (await shelf())[title]?.bookUrl;
    if (url != null) await storage.removeFromShelf(() => url);
  }

  Future<void> editIntro(String title, String text) async {
    final book = (await shelf())[title];
    if (book == null) return;
    await db.bookDao.writeFields(
      book,
      BooksCompanion(customIntro: Value(text)),
    );
  }

  Future<void> _saveToc(String url) => db.chapterDao.insertChapters([
    for (final (i, title) in _toc.indexed)
      BookChapter(url: '$url/$i', title: title, bookUrl: url, index: i),
  ]);

  /// 從另一台加進來的書，下載時才有目錄。
  Future<void> downloadNewBooks() async {
    for (final book in (await shelf()).values) {
      if ((await db.chapterDao.getByBook(book.bookUrl)).isEmpty) {
        await _saveToc(book.bookUrl);
      }
    }
  }

  Future<List<String>> marks() async =>
      [for (final mark in await db.bookmarkDao.getAll()) mark.excerpt]..sort();
}

typedef _Place = (int, int);

_Place _placeOf(Book book) => (book.chapterIndex, book.charOffset);

bool _ahead(_Place a, _Place b) => a.$1 > b.$1 || a.$1 == b.$1 && a.$2 > b.$2;

/// 兩台手機隨機加書、移出、閱讀、加刪書籤，途中隨時同步，每次讀寫資料庫與
/// 雲端都隨機插隊；做完兩台輪流同步到沒有東西要改，看兩邊對不對。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);

  final rounds = heavyTests ? 400 : 15;

  // 同步一次會讀好幾次書架，讀者每次都剛好在讀完之後動手。
  for (var after = 1; after <= 6; after++) {
    late _Cloud cloud;
    late _Phone other;
    late _Phone phone;
    late _ReadThen books;

    Future<void> open(Future<void> Function() then) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final shuffle = ShuffledDatabase(Random(0));
      cloud = _Cloud(shuffle.pause);
      other = _Phone('甲', shuffle, cloud, prefs);
      addTearDown(other.db.close);
      phone = _Phone(
        '乙',
        shuffle,
        cloud,
        prefs,
        books: (db) => books = _ReadThen(db, 0, then),
      );
      addTearDown(phone.db.close);
      await other.addBook('夜航');
      await other.sync.syncAll();
    }

    test('同步正要加進來的書，讀者第 $after 次讀書架後也加了：只有一本', () async {
      await open(() => phone.addBook('夜航'));
      books.after = after;
      await phone.sync.syncAll();
      await _settle([phone, other], cloud);
      expect(books.after, lessThanOrEqualTo(0), reason: '讀者動過手');

      expect(await phone.db.bookDao.getAll(), hasLength(1));
      expect(await other.db.bookDao.getAll(), hasLength(1));
    });

    test('同步正要換上另一台的簡介，讀者第 $after 次讀書架後自己改了：留讀者的', () async {
      await open(() => phone.editIntro('夜航', '後改的'));
      await phone.sync.syncAll();
      await other.editIntro('夜航', '先改的');
      await other.sync.syncAll();
      books.after = after;
      await phone.sync.syncAll();
      await _settle([phone, other], cloud);
      expect(books.after, lessThanOrEqualTo(0), reason: '讀者動過手');

      for (final each in [phone, other]) {
        expect((await each.shelf())['夜航']!.customIntro, '後改的');
      }
    });

    test('同步正要照另一台移出，讀者第 $after 次讀書架後移出又加回：留著', () async {
      await open(() async {
        await phone.removeBook('夜航');
        // 書是從另一台同步來的，加回的是同一個書源的同一本。
        await phone.addBook('夜航', site: other.name);
        // 比對完才加回的不看時鐘：這台慢很多也留著。之前加回的照加入和刪除
        // 的時間比。
        if (after > 1) {
          await phone.db
              .update(phone.db.books)
              .write(const BooksCompanion(syncTime: Value(1)));
        }
      });
      await phone.sync.syncAll();
      await other.removeBook('夜航');
      await other.sync.syncAll();
      books.after = after;
      await phone.sync.syncAll();
      await _settle([phone, other], cloud);
      expect(books.after, lessThanOrEqualTo(0), reason: '讀者動過手');

      for (final each in [phone, other]) {
        expect((await each.shelf()).keys, ['夜航']);
      }
    });
  }

  test('兩台手機同時加書、移出、閱讀與同步：最後兩邊一樣，做過的事都算數', () async {
    for (var round = 0; round < rounds; round++) {
      final seed = testSeed + round;
      final log = <String>[];
      try {
        await _storm(Random(seed), log);
      } catch (error, stack) {
        Error.throwWithStackTrace(
          TestFailure('種子 $seed：\n${log.join('\n')}\n$error'),
          stack,
        );
      }
    }
  }, timeout: const Timeout(Duration(minutes: 20)));
}

Future<void> _storm(Random random, List<String> log) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final root = await Directory.systemTemp.createTemp('nr_sync_storm');
  AppStoragePaths.useRoots((
    documents: p.join(root.path, 'docs'),
    support: p.join(root.path, 'support'),
    temporary: p.join(root.path, 'tmp'),
  ));
  final shuffles = [ShuffledDatabase(random), ShuffledDatabase(random)];
  final cloud = _Cloud(shuffles.first.pause);
  final phones = [
    _Phone('甲', shuffles[0], cloud, prefs),
    _Phone('乙', shuffles[1], cloud, prefs),
  ];
  try {
    for (final phone in phones) {
      for (final title in _names) {
        if (random.nextBool()) {
          await phone.addBook(title);
          log.add('${phone.name} 本來就有《$title》');
        }
      }
    }
    await _settle(phones, cloud);
    for (var stage = 0; stage < 3; stage++) {
      log.add('第 ${stage + 1} 段');
      await _stage(random, log, phones, cloud);
    }
  } finally {
    for (final phone in phones) {
      phone.shuffle.on = false;
      await phone.db.close();
    }
    try {
      await root.delete(recursive: true);
    } on FileSystemException catch (_) {}
  }
}

/// 兩台輪流全面同步，到雲端不再變。
Future<void> _settle(List<_Phone> phones, _Cloud cloud) async {
  for (var turn = 0; turn < 6; turn++) {
    final before = cloud.writes;
    for (final phone in phones) {
      final result = await phone.sync.syncAll();
      if (result is FullSyncFailed) fail('${phone.name} ${result.message}');
      await phone.downloadNewBooks();
    }
    if (cloud.writes == before) return;
  }
  fail('兩台一直互相改，停不下來');
}

/// 一段：先讓一台（[ahead]）單獨做幾件事、全面同步；另一台（[behind]）還是舊
/// 的，這時才動手，和兩台的同步、閱讀混在一起。書架與簡介之後只有落後的那台
/// 會改，結果才說得準。
Future<void> _stage(
  Random random,
  List<String> log,
  List<_Phone> phones,
  _Cloud cloud,
) async {
  final ahead = phones[random.nextInt(2)];
  final behind = phones.firstWhere((phone) => phone != ahead);
  final expected = {
    for (final MapEntry(key: title, value: book)
        in (await ahead.shelf()).entries)
      title: book.customIntro,
  };
  final marks = (await ahead.marks()).toSet();
  // 只有兩台都一直在書架上的書才檢查讀到哪裡。
  final steady = expected.keys.toSet();
  // 只比兩台一不一樣、不管留下哪個的。
  final either = <String>{};
  final read = <String, Map<_Phone, List<_Place>>>{};
  final start = {
    for (final phone in phones)
      phone: (await phone.shelf()).map(
        (title, book) => MapEntry(title, _placeOf(book)),
      ),
  };

  String words(_Phone phone) => '${phone.name}寫的${random.nextInt(1 << 30)}';
  _Place place() => (random.nextInt(_toc.length), 1 + random.nextInt(50));

  Future<void> readTo(_Phone phone, String title, List<_Place> places) async {
    final book = (await phone.shelf())[title];
    if (book == null) return;
    final hold = phone.sync.openBook(book);
    try {
      for (final place in places) {
        await phone.shuffle.pause();
        if (await phone.db.bookDao.getByUrl(book.bookUrl) == null) return;
        await phone.db.bookDao.updateProgress(
          book.bookUrl,
          place.$1,
          _toc[place.$1],
          place.$2,
        );
        ((read[title] ??= {})[phone] ??= []).add(place);
      }
    } finally {
      hold.release();
    }
  }

  for (var n = random.nextInt(5); n > 0; n--) {
    final title = _names[random.nextInt(_names.length)];
    if (!expected.containsKey(title)) {
      log.add('${ahead.name} 先加入《$title》');
      await ahead.addBook(title);
      expected[title] = null;
      steady.remove(title);
      continue;
    }
    switch (random.nextInt(3)) {
      case 0:
        log.add('${ahead.name} 先移出《$title》');
        await ahead.removeBook(title);
        expected.remove(title);
        steady.remove(title);
      case 1:
        final text = words(ahead);
        log.add('${ahead.name} 先改《$title》的簡介：$text');
        await ahead.editIntro(title, text);
        expected[title] = text;
      case 2:
        final to = place();
        log.add('${ahead.name} 先讀《$title》到 $to');
        await readTo(ahead, title, [to]);
    }
  }
  expect(await ahead.sync.syncAll(), isA<FullSyncDone>());
  await ahead.downloadNewBooks();

  final jobs = <Future<void> Function()>[];
  final mine = await behind.shelf();
  for (final title in _names) {
    final gone = !expected.containsKey(title);
    switch (random.nextInt(5)) {
      case 0 when mine.containsKey(title):
        log.add('${behind.name} 移出《$title》');
        expected.remove(title);
        steady.remove(title);
        jobs.add(() => behind.removeBook(title));
      case 1 when mine.containsKey(title):
        log.add('${behind.name} 移出《$title》又加回');
        expected[title] = null;
        either.add(title);
        steady.remove(title);
        jobs.add(() async {
          await behind.removeBook(title);
          await behind.shuffle.pause();
          await behind.addBook(title);
        });
      case 2 when mine.containsKey(title) && !gone:
        final text = words(behind);
        log.add('${behind.name} 改《$title》的簡介：$text');
        expected[title] = text;
        jobs.add(() => behind.editIntro(title, text));
      case 0 || 1 || 2 when !mine.containsKey(title):
        log.add('${behind.name} 加入《$title》');
        expected[title] = null;
        either.add(title);
        steady.remove(title);
        jobs.add(() => behind.addBook(title));
    }
  }
  for (final phone in phones) {
    for (final title in _names) {
      if (random.nextInt(4) > 0) continue;
      final places = [for (var n = random.nextInt(3); n >= 0; n--) place()];
      log.add('${phone.name} 讀《$title》到 $places');
      jobs.add(() => readTo(phone, title, places));
    }
    if (random.nextInt(3) == 0) {
      final title = _names[random.nextInt(_names.length)];
      final text = words(phone);
      log.add('${phone.name} 在《$title》加書籤 $text');
      marks.add(text);
      jobs.add(
        () => phone.db.bookmarkDao.add(
          Bookmark(id: 0, bookName: title, bookAuthor: '某人', excerpt: text),
        ),
      );
    }
    final old = await phone.db.bookmarkDao.getAll();
    if (old.isNotEmpty && random.nextInt(4) == 0) {
      final mark = old[random.nextInt(old.length)];
      log.add('${phone.name} 刪書籤 ${mark.excerpt}');
      marks.remove(mark.excerpt);
      jobs.add(() => phone.db.bookmarkDao.deleteByIds([mark.id]));
    }
    for (var n = 1 + random.nextInt(2); n > 0; n--) {
      final full = random.nextInt(3) > 0;
      log.add('${phone.name} ${full ? '全面同步' : '同步進度'}');
      jobs.add(() async {
        if (full) {
          await phone.sync.syncAll();
        } else {
          phone.sync.syncProgress();
        }
      });
    }
  }
  final delays = [for (final _ in jobs) random.nextInt(40)];
  log.add('先後 $delays');

  for (final phone in phones) {
    phone.shuffle.on = true;
  }
  final running = {for (var i = 0; i < jobs.length; i++) i};
  await Future.wait([
    for (final (i, job) in jobs.indexed)
      Future<void>.delayed(
        Duration(milliseconds: delays[i]),
        job,
      ).whenComplete(() => running.remove(i)),
  ]).timeout(
    const Duration(seconds: 20),
    onTimeout: () => fail('卡住了，還沒做完的是第 $running 件'),
  );
  for (final phone in phones) {
    phone.shuffle.on = false;
  }
  await _settle(phones, cloud);

  final after = {for (final phone in phones) phone: await phone.shelf()};
  for (final phone in phones) {
    expect(
      after[phone]!.keys.toSet(),
      expected.keys.toSet(),
      reason: '${phone.name} 的書架',
    );
    expect(
      await phone.db.bookDao.getAll(),
      hasLength(expected.length),
      reason: '${phone.name} 同一本書只有一筆',
    );
    expect(await phone.marks(), marks.toList()..sort(), reason: '書籤');
    for (final MapEntry(key: title, value: intro) in expected.entries) {
      expect(
        after[phone]![title]!.customIntro,
        either.contains(title) ? after[ahead]![title]!.customIntro : intro,
        reason: '${phone.name}《$title》的簡介',
      );
    }
  }
  for (final title in steady) {
    for (final phone in phones) {
      final own = read[title]?[phone]?.last ?? start[phone]![title]!;
      final now = _placeOf(after[phone]![title]!);
      expect(
        now == own || _ahead(now, own),
        isTrue,
        reason: '${phone.name} 讀《$title》到 $own，被拉回 $now',
      );
      // 只有另一台在讀：往前跟到它讀過的地方。它中途讀到更前面、後來翻回來
      // 的，這台可能已經先跟上，不再拉回。
      final other = phone == ahead ? behind : ahead;
      if (read[title]?[other] case final theirs?
          when read[title]?[phone] == null) {
        expect(
          {own, ...theirs}.contains(now) && !_ahead(theirs.last, now),
          isTrue,
          reason: '${phone.name} 的《$title》停在 $now，${other.name} 讀到 $theirs',
        );
      }
    }
  }
}

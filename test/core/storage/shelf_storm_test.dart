import 'dart:io';
import 'dart:math';

import 'package:drift/drift.dart' show ApplyInterceptor, Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/engine/app_event_bus.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/local_book/local_book_fingerprint.dart';
import 'package:night_reader/core/local_book/local_book_service.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:night_reader/core/storage/book_cover_storage_service.dart';
import 'package:night_reader/core/storage/book_storage_service.dart';
import 'package:night_reader/core/storage/books_in_use.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import '../../support/heavy.dart';
import '../../support/shuffled_database.dart';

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

const _titles = ['第一章 夜航', '第二章 霧', '第三章 燈塔'];
const _v1 = '\n第一章 夜航\n船在夜裡出港。\n第二章 霧\n霧從海上來。\n第三章 燈塔\n燈還亮著。\n';
const _v2 = '$_v1第四章 歸港\n天亮了。\n';

/// 寫在一開始那本書上的記號：分得出現在書架上的是原本那本，還是移出之後才
/// 重新加入的。
const _original = '一開始就在書架上';

/// 隨機挑幾件事同時做，每次讀寫資料庫之間再隨機插隊，做完看書架對不對。不
/// 預先寫好會撞在一起的順序，用來找還沒想到的情況；找到的另外寫成固定的測試。
///
/// 同一個種子做的事與停頓都一樣，讀寫檔案的快慢仍看當時的電腦，重跑一次沒撞
/// 到就多跑幾次。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final rounds = heavyTests ? 400 : 40;

  test('本地書的匯入、換檔、閱讀與移出同時發生：移出的不回來，留下的完整', () async {
    for (var round = 0; round < rounds; round++) {
      final seed = testSeed + round;
      final log = <String>[];
      try {
        await _storm(Random(seed), log);
      } catch (error, stack) {
        Error.throwWithStackTrace(
          TestFailure('種子 $seed：${log.join('、')}\n$error'),
          stack,
        );
      }
    }
  }, timeout: const Timeout(Duration(minutes: 20)));
}

Future<void> _storm(Random random, List<String> log) async {
  final root = await Directory.systemTemp.createTemp('nr_shelf_storm');
  final shuffle = ShuffledDatabase(random);
  final db = AppDatabase.forTesting(
    NativeDatabase.memory().interceptWith(shuffle),
  );
  final previous = PathProviderPlatform.instance;
  PathProviderPlatform.instance = _Paths(root.path);
  GetIt.instance.registerSingleton<AppDatabase>(db);
  // 書架頁照這個通知記得手上的書換到哪個網址。
  final moves = <String, String>{};
  final listening = AppEventBus().onName(AppEventBus.bookSwitched).listen((e) {
    final switched = e.data as BookSwitchedEvent;
    moves[switched.fromBookUrl] = switched.toBookUrl;
  });
  try {
    await _run(random, log, root, db, shuffle, moves);
  } finally {
    shuffle.on = false;
    await listening.cancel();
    await LocalBookService().closeOpenFile();
    PathProviderPlatform.instance = previous;
    await GetIt.instance.reset();
    await db.close();
    // Windows 上剛關掉的檔可能還刪不掉，留在暫存資料夾裡就好。
    try {
      await root.delete(recursive: true);
    } on FileSystemException catch (_) {}
  }
}

Future<void> _run(
  Random random,
  List<String> log,
  Directory root,
  AppDatabase db,
  ShuffledDatabase shuffle,
  Map<String, String> moves,
) async {
  final books = db.bookDao;
  final chapters = db.chapterDao;
  final storage = BookStorageService(bookDao: books, chapterDao: chapters);

  Future<String> pick(String folder, String content) async {
    final file = File(p.join(root.path, folder, '夜航.txt'));
    await file.parent.create(recursive: true);
    await file.writeAsString(content);
    return file.path;
  }

  final files = {'舊檔': await pick('v1', _v1), '新檔': await pick('v2', _v2)};

  Future<Book?> add(String path) => LocalBookService().addToShelf(
    path,
    bookDao: books,
    chapterDao: chapters,
    askUpdate: (_) async {
      await shuffle.pause();
      return true;
    },
  );

  // 開頭：空書架、書架上有舊檔，或還原備份之後原檔不在這台（位置相同但資料夾
  // 還沒建，或指著這台寫不進去的位置）。
  String? url;
  final start = random.nextInt(5);
  if (start > 0) {
    final book = (await add(files['舊檔']!))!;
    url = book.bookUrl;
    await books.writeFields(
      book,
      const BooksCompanion(customIntro: Value(_original)),
    );
    if (start == 3) {
      final blocked = File(p.join(root.path, 'blocked'));
      await blocked.writeAsString('不是資料夾');
      final lost = 'local://${p.join(blocked.path, '夜航.txt')}';
      final toc = await chapters.getByBook(book.bookUrl);
      final stored = (await books.getByUrl(book.bookUrl))!;
      await db.transaction(() async {
        await books.deleteByUrl(book.bookUrl);
        await books.upsert(stored.copyWith(bookUrl: lost));
        await chapters.deleteByBook(book.bookUrl);
        await chapters.insertChapters([
          for (final chapter in toc)
            chapter.copyWith(bookUrl: lost, url: '$lost#${chapter.index}'),
        ]);
      });
      final from = await AppStoragePaths.bookAssetDir(
        BookCoverStorageService.bookStorageKey(book),
      );
      final to = await AppStoragePaths.bookAssetDir(
        BookCoverStorageService.bookStorageKey(stored.copyWith(bookUrl: lost)),
      );
      // 匯入後背景還在寫這個資料夾，Windows 上寫完才搬得動。
      for (var tries = 0; from.existsSync(); tries++) {
        try {
          await from.rename(to.path);
        } on FileSystemException {
          if (tries == 50) rethrow;
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      }
      await File(LocalBookService.filePathOf(book)).delete();
      url = lost;
    }
  }
  if (start == 4) {
    await (await AppStoragePaths.localBooksDir()).delete(recursive: true);
  }
  log.add(['空書架', '有舊檔', '有舊檔', '位置寫不進去', '原檔不見'][start]);

  var removed = false;
  var added = false;
  (int, int)? read;

  Future<void> remove(String from) async {
    var current = from;
    await storage.removeFromShelf(() {
      while (moves[current] != null) {
        current = moves[current]!;
      }
      return current;
    });
    removed = true;
  }

  // 閱讀器：登記正在讀，翻幾頁就存幾筆，關掉時放掉。
  Future<void> readPages(String from, List<(int, int)> pages) async {
    final open = BooksInUse.hold(from);
    try {
      for (final (index, offset) in pages) {
        await shuffle.pause();
        await books.transaction(() async {
          final current = await open.currentUrl(books);
          if (current == null) return;
          if (await books.getByUrl(current) == null) return;
          await books.updateProgress(current, index, _titles[index], offset);
          read = (index, offset);
        });
      }
    } finally {
      open.release();
    }
  }

  final jobs = <Future<void> Function()>[];
  for (final name in ['舊檔', '新檔']) {
    for (var i = random.nextInt(3); i > 0; i--) {
      log.add('加入$name');
      jobs.add(() async {
        try {
          if (await add(files[name]!) != null) added = true;
        } on LocalBookRemovedException {
          log.add('說已移出');
        } on LocalBookContentException catch (e) {
          if (!'$e'.contains('正開著')) rethrow;
          log.add('說正開著');
        }
      });
    }
  }
  if (random.nextInt(3) == 0) {
    log.add('清理');
    jobs.add(storage.discardUnshelvedBooks);
  }
  if (url case final from?) {
    if (random.nextBool()) {
      log.add('移出');
      jobs.add(() => remove(from));
      // 按了兩次。
      if (random.nextInt(4) == 0) {
        log.add('再移出');
        jobs.add(() => remove(from));
      }
    }
    if (random.nextBool()) {
      final pages = [
        for (var i = random.nextInt(3); i >= 0; i--)
          (random.nextInt(3), 1 + random.nextInt(5)),
      ];
      log.add('讀 $pages');
      jobs.add(() => readPages(from, pages));
    }
  }
  final delays = [for (final _ in jobs) random.nextInt(40)];
  log.add('先後 $delays');

  shuffle.on = true;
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
  shuffle.on = false;
  await Future<void>.delayed(Duration.zero);

  final shelf = await books.getAll();
  final original = shelf.where((book) => book.customIntro == _original);
  if (removed) {
    expect(original, isEmpty, reason: '移出的書不能回來');
  } else if (url != null) {
    expect(original, hasLength(1), reason: '沒移出的書要留著');
    if (read case (final index, final offset)?) {
      expect(
        (original.single.durChapterTitle, original.single.charOffset),
        (_titles[index], offset),
        reason: '讀到的位置要留著',
      );
    }
  }
  final prints = [for (final book in shelf) book.fileFingerprint];
  expect(prints.toSet(), hasLength(prints.length), reason: '同一個檔只留一本');

  for (final book in shelf) {
    expect(book.isInBookshelf, isTrue);
    final file = File(LocalBookService.filePathOf(book));
    // 原檔不在這台、也沒有人加入成功的，本來就還是不在。
    if (start >= 3 && !added) continue;
    expect(file.existsSync(), isTrue, reason: '書架上的書要有原檔');
    expect(
      await localBookFingerprint(file.path),
      book.fileFingerprint,
      reason: '原檔要是記著的那一個',
    );
    final content = await file.readAsString();
    final toc = await chapters.getByBook(book.bookUrl);
    expect([
      for (final chapter in toc) chapter.title,
    ], content == _v2 ? [..._titles, '第四章 歸港'] : _titles);
    expect(book.totalChapterNum, toc.length);
  }

  // 書架以外什麼都不留。
  final library = await AppStoragePaths.localBooksDir();
  expect(
    [
      if (library.existsSync())
        for (final file in library.listSync()) p.basename(file.path),
    ],
    unorderedEquals([
      if (start < 3 || added)
        for (final book in shelf) p.basename(LocalBookService.filePathOf(book)),
    ]),
    reason: '本地書資料夾只有書架上的書',
  );
  final assets = await AppStoragePaths.bookAssetsDir();
  final kept = {
    for (final book in shelf) BookCoverStorageService.bookStorageKey(book),
  };
  expect(
    [
      if (assets.existsSync())
        for (final folder in assets.listSync()) p.basename(folder.path),
    ].where((name) => !kept.contains(name)),
    isEmpty,
    reason: '移出的書不留附件',
  );
  expect(
    (await db.select(db.chapters).get()).map((c) => c.bookUrl).toSet(),
    shelf.map((b) => b.bookUrl).toSet(),
    reason: '目錄只有書架上的書',
  );
}

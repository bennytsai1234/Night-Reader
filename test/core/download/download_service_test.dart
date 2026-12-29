import 'dart:io';

import 'package:drift/drift.dart' show TableUpdateQuery;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/database/dao/download_dao.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/download_task.dart';
import 'package:night_reader/core/storage/book_chapter_files.dart';
import 'package:night_reader/core/download/download_service.dart';
import 'package:night_reader/core/storage/reader_chapter_content_store.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:night_reader/core/storage/book_storage_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/waiting_book_source_dao.dart';

/// 第一次寫進度就丟錯（儲存空間滿、資料庫寫入失敗）。
class _FailsFirstProgressWrite extends DownloadDao {
  _FailsFirstProgressWrite(super.db);

  bool failNext = false;

  @override
  Future<void> updateProgress(
    String bookUrl, {
    int? status,
    int? currentChapterIndex,
    int? successCount,
    int? errorCount,
    int? totalCount,
    DownloadTask? failureOf,
  }) {
    if (failNext) {
      failNext = false;
      throw StateError('disk full');
    }
    return super.updateProgress(
      bookUrl,
      status: status,
      currentChapterIndex: currentChapterIndex,
      successCount: successCount,
      errorCount: errorCount,
      totalCount: totalCount,
      failureOf: failureOf,
    );
  }
}

/// 正文規則空白時不抓網頁（同 Legado `WebBook.getContentAwait`），測試的書源要有
/// 規則才會發出請求。
const _contentRule = {'content': 'tag.body@text'};

Future<void> _addSource(String origin) =>
    GetIt.instance<BookSourceDao>().upsert(
      BookSource.fromJson({
        'bookSourceName': '書源',
        'bookSourceUrl': origin,
        'ruleContent': _contentRule,
      }),
    );

/// 移出書架時撤掉這本書的下載：停下、在交易裡刪紀錄、提交後清記憶體
/// （同 [BookStorageService.discardBook]）。
Future<void> _retire(
  DownloadService service,
  AppDatabase db,
  String bookUrl,
) async {
  final lease = await service.quiesceForSourceSwitch(
    Book(bookUrl: bookUrl, name: '書', origin: 'https://source.example'),
  );
  await db.transaction(() => lease.retireInTransaction(db));
  lease.committed();
  expect(
    (await db.downloadDao.getAll()).where((t) => t.bookUrl == bookUrl),
    isEmpty,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late Directory root;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    // 下載排程會看書本資料夾裡有沒有還原留下的插圖記號（ADR 0050）。
    root = await Directory.systemTemp.createTemp('download_service_test');
    AppStoragePaths.useRoots((
      documents: root.path,
      support: root.path,
      temporary: root.path,
    ));
    final getIt = GetIt.instance;
    await getIt.reset();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    getIt
      ..registerSingleton<BookDao>(BookDao(db))
      ..registerSingleton<BookSourceDao>(BookSourceDao(db))
      ..registerSingleton<ChapterDao>(ChapterDao(db))
      ..registerSingleton<ReaderChapterContentDao>(ReaderChapterContentDao(db))
      ..registerSingleton<DownloadDao>(DownloadDao(db));
  });

  tearDownAll(() async {
    await db.close();
    await root.delete(recursive: true);
    await GetIt.instance.reset();
  });

  test(
    'a failed first progress write does not block removing the book',
    () async {
      final getIt = GetIt.instance;
      final original = getIt<DownloadDao>();
      final dao = _FailsFirstProgressWrite(db);
      getIt
        ..unregister<DownloadDao>()
        ..registerSingleton<DownloadDao>(dao);
      addTearDown(() {
        getIt
          ..unregister<DownloadDao>()
          ..registerSingleton<DownloadDao>(original);
      });
      final service = DownloadService();
      final task = DownloadTask(
        bookUrl: 'https://book.example/disk-full',
        bookName: '書',
        totalCount: 3,
      );
      await dao.upsert(task);
      service.tasks.add(task);
      service.isDownloading = true;
      addTearDown(() => service.isDownloading = false);

      dao.failNext = true;
      await service.processTask(task).timeout(const Duration(seconds: 5));

      // 這一輪收尾了：記成失敗、不再算下載中，名額放掉。
      expect(task.status, DownloadTask.statusFailed);
      await _retire(
        service,
        db,
        task.bookUrl,
      ).timeout(const Duration(seconds: 5));
      expect(service.tasks.where((t) => t.bookUrl == task.bookUrl), isEmpty);
    },
  );

  test('書已移除的任務只能刪除：這一版記的與舊版留下的都不排回去', () async {
    final service = DownloadService();
    // 等它讀完存著的佇列（holdBooks 先等這個），下面加的任務才不會被讀回來
    // 的那份蓋掉。
    (await service.holdBooks(const []))();
    // 重試會叫排程開跑；這裡只看有沒有排回佇列。
    service.isDownloading = true;
    addTearDown(() => service.isDownloading = false);
    final fresh = DownloadTask(
      bookUrl: 'https://book.example/removed-now',
      bookName: '剛移除的書',
      totalCount: 3,
    );
    // 舊版存的就是這幾個字。
    final legacy = DownloadTask(
      bookUrl: 'https://book.example/removed-before',
      bookName: '早就移除的書',
      totalCount: 3,
      status: DownloadTask.statusFailed,
    )..setFailure(reason: '書已移除', message: '這本書已經從夜讀移除，刪除這個任務');
    await db.downloadDao.upsert(fresh);
    await db.downloadDao.upsert(legacy);
    service.tasks.addAll([fresh, legacy]);
    addTearDown(
      () => service.tasks.removeWhere(
        (t) => t.bookUrl == fresh.bookUrl || t.bookUrl == legacy.bookUrl,
      ),
    );

    // 書不在資料庫裡：照真的下載流程記下失敗。
    await service.processTask(fresh).timeout(const Duration(seconds: 5));
    expect(fresh.status, DownloadTask.statusFailed);
    final stored = {
      for (final task in await db.downloadDao.getAll()) task.bookUrl: task,
    };
    service.tasks
      ..remove(fresh)
      ..add(stored[fresh.bookUrl]!);

    for (final task in [stored[fresh.bookUrl]!, legacy]) {
      await service.retryTask(task.bookUrl);
      final now = service.tasks.firstWhere((t) => t.bookUrl == task.bookUrl);
      expect(now.status, DownloadTask.statusFailed, reason: task.bookName);
    }
  });

  test('a task that is still downloading cannot be retried', () async {
    final service = DownloadService();
    final task = DownloadTask(
      bookUrl: 'https://book.example',
      bookName: '書',
      status: DownloadTask.statusDownloading,
      totalCount: 10,
      successCount: 4,
      errorCount: 1,
    );
    service.tasks.add(task);
    addTearDown(() => service.tasks.remove(task));

    // 那一輪還在跑；歸零計數會讓失敗的章節最後被標成完成。
    await service.retryTask(task.bookUrl);

    expect(task.status, DownloadTask.statusDownloading);
    expect(task.successCount, 4);
    expect(task.errorCount, 1);
  });

  test(
    'a paused task whose run is still finishing cannot be retried yet',
    () async {
      final service = DownloadService();
      final task = DownloadTask(
        bookUrl: 'https://paused-midrun.example',
        bookName: '書',
        status: DownloadTask.statusPaused,
        totalCount: 10,
        successCount: 4,
        errorCount: 1,
      );
      service.tasks.add(task);
      // 按了暫停，那一輪還有章節在收尾（還在進行中的任務裡）。
      service.activeTaskUrls.add(task.bookUrl);
      addTearDown(() {
        service.tasks.remove(task);
        service.activeTaskUrls.remove(task.bookUrl);
      });

      expect(service.canRetry(task), isFalse);
      await service.retryTask(task.bookUrl);
      expect(task.status, DownloadTask.statusPaused);
      expect(task.errorCount, 1);

      // 那一輪停住之後就能重試。
      service.activeTaskUrls.remove(task.bookUrl);
      expect(service.canRetry(task), isTrue);
    },
  );

  // 書源改網址時先停下這些書的下載（holdBooks），改完放行。
  group('holding books while their source changes URL', () {
    DownloadTask add(String bookUrl, int status) {
      final service = DownloadService();
      final task = DownloadTask(
        bookUrl: bookUrl,
        bookName: '書',
        status: status,
      );
      service.tasks.add(task);
      addTearDown(() async {
        // 放行後排程照常開跑（沒有這本書，很快失敗收尾），等它停下再換下一個測試。
        for (var i = 0; i < 100 && service.isDownloading; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        service.tasks.remove(task);
      });
      return task;
    }

    test('a task the user pauses while held stays paused', () async {
      final service = DownloadService();
      final task = add(
        'https://held.example/paused',
        DownloadTask.statusWaiting,
      );

      final release = await service.holdBooks([task.bookUrl]);
      await service.pauseTask(task.bookUrl);
      release();

      expect(task.status, DownloadTask.statusPaused);
      expect(service.isTaskRetiring(task.bookUrl), isFalse);
    });

    test('a run the hold interrupted queues again', () async {
      final service = DownloadService();
      // 被停下的那一輪結束時狀態還是「下載中」。
      final task = add(
        'https://held.example/interrupted',
        DownloadTask.statusDownloading,
      );

      final release = await service.holdBooks([task.bookUrl]);
      expect(service.isTaskRetiring(task.bookUrl), isTrue, reason: '停住不開新的一輪');
      release();

      expect(task.isWaiting || task.isDownloading, isTrue);
      expect(service.isTaskRetiring(task.bookUrl), isFalse);
    });

    test('a task added while held is picked up after the release', () async {
      final service = DownloadService();
      const bookUrl = 'https://held.example/added';

      final release = await service.holdBooks([bookUrl]);
      final task = add(bookUrl, DownloadTask.statusWaiting);
      release();

      expect(service.isDownloading, isTrue, reason: '放行時照當下的任務開排程');
      expect(task.isWaiting || task.isDownloading, isTrue);
    });
  });

  group('shelf auto-download decision', () {
    const day = 24 * 60 * 60 * 1000;
    const now = 100 * day;

    DownloadTask task(int status, {int lastUpdateTime = now}) => DownloadTask(
      bookUrl: 'https://book.example',
      bookName: '書',
      status: status,
      lastUpdateTime: lastUpdateTime,
    );

    ShelfDownloadDecision decide(
      DownloadTask? task, {
      bool running = false,
      bool hasNewChapters = false,
    }) => decideShelfDownload(
      task: task,
      running: running,
      hasNewChapters: hasNewChapters,
      now: now,
    );

    test('queues a book with no task or a finished one', () {
      expect(decide(null), ShelfDownloadDecision.queue);
      expect(
        decide(task(DownloadTask.statusCompleted)),
        ShelfDownloadDecision.queue,
      );
    });

    test('new chapters for a running task wait for the run to end', () {
      expect(
        decide(task(DownloadTask.statusWaiting)),
        ShelfDownloadDecision.afterCurrentRun,
      );
      expect(
        decide(task(DownloadTask.statusDownloading)),
        ShelfDownloadDecision.afterCurrentRun,
      );
      expect(
        decide(task(DownloadTask.statusCompleted), running: true),
        ShelfDownloadDecision.afterCurrentRun,
      );
    });

    test('never resumes a task the user paused', () {
      expect(
        decide(task(DownloadTask.statusPaused), hasNewChapters: true),
        ShelfDownloadDecision.leave,
      );
    });

    test('a failed task waits a day, unless the source just worked', () {
      final failedNow = task(DownloadTask.statusFailed);
      expect(decide(failedNow), ShelfDownloadDecision.leave);
      expect(
        decide(failedNow, hasNewChapters: true),
        ShelfDownloadDecision.queue,
      );
      expect(
        decide(task(DownloadTask.statusFailed, lastUpdateTime: now - day)),
        ShelfDownloadDecision.queue,
      );
    });
  });

  test('a run stops after ten chapters in a row fail', () async {
    const origin = 'https://broken.example';
    final book = Book(
      bookUrl: '$origin/book/1',
      origin: origin,
      name: '壞掉的書',
      isInBookshelf: true,
    );
    await _addSource(origin);
    await GetIt.instance<BookDao>().upsert(book);
    // 測試裡沒有初始化網路服務：每章都立刻失敗，不會真的連網。
    await GetIt.instance<ChapterDao>().insertChapters([
      for (var i = 0; i < 40; i++)
        BookChapter(
          url: 'unsupported://chapter/$i',
          title: '第 $i 章',
          index: i,
          bookUrl: book.bookUrl,
        ),
    ]);
    final service = DownloadService();
    final task = DownloadTask(
      bookUrl: book.bookUrl,
      bookName: book.name,
      totalCount: 40,
    );
    await GetIt.instance<DownloadDao>().upsert(task);
    service.tasks.add(task);
    service.isDownloading = true;
    addTearDown(() {
      service.isDownloading = false;
      service.tasks.removeWhere((t) => t.bookUrl == book.bookUrl);
    });

    await service.processTask(task);

    final finished = service.tasks.firstWhere((t) => t.bookUrl == book.bookUrl);
    expect(finished.isFailed, isTrue);
    expect(finished.successCount, 0);
    // 停下時已在抓的章節（最多 5 章）照樣跑完。
    expect(finished.errorCount, inInclusiveRange(10, 15));
    // 重開 App 後「查看失敗原因」讀的是資料庫裡的。
    final stored = (await GetIt.instance<DownloadDao>().getAll()).firstWhere(
      (t) => t.bookUrl == book.bookUrl,
    );
    expect(stored.lastErrorChapterIndex, finished.lastErrorChapterIndex);
    expect(stored.failureSummary(), isNotNull);
    expect(stored.failureSummary(), finished.failureSummary());
    // 認不得的錯誤（這裡是沒初始化的網路服務）也要說清楚是誰出錯、能怎麼
    // 做，不寫「發生未預期的錯誤」。
    expect(finished.lastErrorMessage, isNot(contains('未預期')));
    expect(finished.lastErrorMessage, contains('重試'));
  });

  group('the range of a task', () {
    List<BookChapter> toc(List<String> paths) => [
      for (final (i, path) in paths.indexed)
        BookChapter(url: path, title: path, index: i),
    ];
    DownloadTask range({String? from, String? to}) => DownloadTask(
      bookUrl: 'https://book.example',
      bookName: '書',
      startChapterUrl: from,
      endChapterUrl: to,
    );

    test('still means the chapters picked after the source inserts one '
        'before them, plus any inserted inside', () {
      // 排進來時是 [a, b, c, d]，選了 b–c；開跑前書源在前面與中間各插一章。
      final now = toc(['x', 'a', 'b', 'y', 'c', 'd']);

      final picked = chaptersInDownloadScope(now, range(from: 'b', to: 'c'));

      expect(picked!.map((c) => c.url), ['b', 'y', 'c']);
    });

    test('still means the same chapters after the TOC was reversed', () {
      // 排進來時是 [a, b, c, d]，選了 b–c；開跑前讀者反轉了目錄。
      final now = toc(['d', 'c', 'b', 'a']);

      final picked = chaptersInDownloadScope(now, range(from: 'b', to: 'c'));

      expect(picked!.map((c) => c.url), ['c', 'b']);
    });

    test('without ends is the whole book, skipping volume headings and '
        'paid chapters', () {
      final now = toc(['a', 'b', 'c', 'd', 'https://s.example/intro']);
      now[1].isVolume = true;
      now.last
        ..title = '第二卷'
        ..isVolume = true;
      now[2].isVip = true;

      final picked = chaptersInDownloadScope(now, range());

      expect(picked!.map((c) => c.url), ['a', 'd']);
    });

    test('is gone when the source removed one of its ends', () {
      final now = toc(['a', 'c', 'd']);

      expect(chaptersInDownloadScope(now, range(from: 'b')), isNull);
      expect(chaptersInDownloadScope(now, range(to: 'b')), isNull);
    });

    test('counts every chapter in it once, downloaded ones as done, even '
        'after a chapter was inserted while queued', () async {
      const origin = 'https://count-range.example';
      final book = Book(
        bookUrl: '$origin/book/1',
        origin: origin,
        name: '插章後的整本',
      );
      await _addSource(origin);
      await GetIt.instance<BookDao>().upsert(book);
      final store = ReaderChapterContentStore(
        chapterDao: GetIt.instance<ChapterDao>(),
        contentDao: GetIt.instance<ReaderChapterContentDao>(),
      );
      // 排進來時 a、b、c 都下載好了（「下載全部」，總數 3）；開跑前書源在
      // 前面插了 x，x 抓不到。
      final downloaded = [
        for (final (i, path) in ['a', 'b', 'c'].indexed)
          BookChapter(
            url: '$origin/$path',
            index: i + 1,
            bookUrl: book.bookUrl,
          ),
      ];
      for (final chapter in downloaded) {
        await store.saveRawContent(book: book, chapter: chapter, content: '正文');
      }
      await GetIt.instance<ChapterDao>().insertChapters([
        BookChapter(url: 'unsupported://x', index: 0, bookUrl: book.bookUrl),
        ...downloaded,
      ]);
      final service = DownloadService();
      final task = DownloadTask(
        bookUrl: book.bookUrl,
        bookName: book.name,
        totalCount: 3,
      );
      service.tasks.add(task);
      service.isDownloading = true;
      addTearDown(() {
        service.isDownloading = false;
        service.tasks.removeWhere((t) => t.bookUrl == book.bookUrl);
      });

      await service.processTask(task);

      expect(task.totalCount, 4);
      expect(task.successCount, 3);
      expect(task.errorCount, 1);
    });

    test('whose first chapter was removed fails with a reason', () async {
      const origin = 'https://gone-range.example';
      final book = Book(
        bookUrl: '$origin/book/1',
        origin: origin,
        name: '刪了起點',
      );
      await _addSource(origin);
      await GetIt.instance<BookDao>().upsert(book);
      await GetIt.instance<ChapterDao>().insertChapters([
        BookChapter(url: '$origin/c/2', index: 0, bookUrl: book.bookUrl),
      ]);
      final service = DownloadService();
      final task = DownloadTask(
        bookUrl: book.bookUrl,
        bookName: book.name,
        startChapterUrl: '$origin/c/1',
        endChapterUrl: '$origin/c/2',
        totalCount: 2,
      );
      await GetIt.instance<DownloadDao>().upsert(task);
      service.tasks.add(task);
      service.isDownloading = true;
      addTearDown(() {
        service.isDownloading = false;
        service.tasks.removeWhere((t) => t.bookUrl == book.bookUrl);
      });

      await service.processTask(task);

      expect(task.isFailed, isTrue);
      expect(task.lastErrorMessage, contains('選的章節已不在目錄裡'));
      final stored = (await GetIt.instance<DownloadDao>().getAll()).firstWhere(
        (t) => t.bookUrl == book.bookUrl,
      );
      expect(stored.lastErrorMessage, task.lastErrorMessage);
    });
  });

  test(
    'a task queued before the book had a TOC covers the whole book',
    () async {
      const origin = 'https://late-toc.example';
      final book = Book(
        bookUrl: '$origin/book/1',
        origin: origin,
        name: '晚到的目錄',
        isInBookshelf: true,
      );
      await _addSource(origin);
      await GetIt.instance<BookDao>().upsert(book);
      // 任務排進來時還沒有目錄；開跑前目錄已被別處（例如閱讀器）抓好。
      await GetIt.instance<ChapterDao>().insertChapters([
        for (var i = 0; i < 3; i++)
          BookChapter(
            url: 'unsupported://late/$i',
            title: '第 $i 章',
            index: i,
            bookUrl: book.bookUrl,
          ),
      ]);
      final service = DownloadService();
      final task = DownloadTask(bookUrl: book.bookUrl, bookName: book.name);
      service.tasks.add(task);
      service.isDownloading = true;
      addTearDown(() {
        service.isDownloading = false;
        service.tasks.removeWhere((t) => t.bookUrl == book.bookUrl);
      });

      await service.processTask(task);

      final finished = service.tasks.firstWhere(
        (t) => t.bookUrl == book.bookUrl,
      );
      expect(finished.totalCount, 3);
      expect(finished.errorCount, 3);
    },
  );

  test('a task removed from the queue while its run was planning is not '
      'written back when the run sets its chapter count', () async {
    const origin = 'https://removed-task.example';
    final book = Book(
      bookUrl: '$origin/book/1',
      origin: origin,
      name: '刪掉的任務',
      isInBookshelf: true,
    );
    await _addSource(origin);
    await GetIt.instance<BookDao>().upsert(book);
    await GetIt.instance<ChapterDao>().insertChapters([
      for (var i = 0; i < 3; i++)
        BookChapter(
          url: 'unsupported://removed/$i',
          title: '第 $i 章',
          index: i,
          bookUrl: book.bookUrl,
        ),
    ]);
    final service = DownloadService();
    // 排進來時還沒有目錄（總數 0）；讀者在這一輪抓目錄時從佇列刪掉了它，
    // 資料庫裡已經沒有這一列。
    final task = DownloadTask(bookUrl: book.bookUrl, bookName: book.name);
    service.tasks.add(task);
    service.isDownloading = true;
    addTearDown(() {
      service.isDownloading = false;
      service.tasks.removeWhere((t) => t.bookUrl == book.bookUrl);
    });

    await service.processTask(task);

    expect(
      (await GetIt.instance<DownloadDao>().getAll()).where(
        (t) => t.bookUrl == book.bookUrl,
      ),
      isEmpty,
    );
  });

  group('keepShelfBookDownloaded', () {
    const origin = 'https://shelf.example';

    Future<Book> seed(String path, {required bool inShelf}) async {
      final book = Book(
        bookUrl: '$origin/$path',
        origin: origin,
        name: path,
        isInBookshelf: inShelf,
      );
      await _addSource(origin);
      await GetIt.instance<BookDao>().upsert(book);
      await GetIt.instance<ChapterDao>().insertChapters([
        for (var i = 0; i < 3; i++)
          BookChapter(
            url: '$origin/$path/$i',
            title: '第 $i 章',
            index: i,
            bookUrl: book.bookUrl,
          ),
      ]);
      return book;
    }

    Future<void> settle(DownloadService service) async {
      // 排進去的任務會立刻開跑並失敗（測試沒有網路服務）；等佇列停下。
      for (var i = 0; i < 50 && service.isDownloading; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }

    for (final rejoin in [false, true]) {
      test(rejoin ? '查缺章期間移出又加入，舊要求不替新書排隊' : '查缺章期間移出書架不再排隊', () async {
        final book = await seed('book/remove-$rejoin', inShelf: true);
        final service = DownloadService();
        final sources = WaitingBookSourceDao.install(db);
        service.isDownloading = true;
        addTearDown(() async {
          service.isDownloading = false;
          await service.removeTask(book.bookUrl);
        });
        final pending = service.keepShelfBookDownloaded(book.bookUrl);
        await sources.began.future;
        await BookStorageService().discardBook(book);
        expect(await db.bookDao.getByUrl(book.bookUrl), isNull);
        if (rejoin) await db.bookDao.upsert(book);
        sources.finish.complete();
        await pending;
        expect(service.tasks.where((t) => t.bookUrl == book.bookUrl), isEmpty);
        expect(
          (await db.downloadDao.getAll()).where(
            (t) => t.bookUrl == book.bookUrl,
          ),
          isEmpty,
        );
        if (rejoin) {
          await service.keepShelfBookDownloaded(book.bookUrl);
          expect(
            service.tasks.where((t) => t.bookUrl == book.bookUrl),
            hasLength(1),
          );
        }
      });
    }

    test('查缺章期間從佇列刪掉任務，不會又排回去，復原照舊', () async {
      final book = await seed('book/dequeued', inShelf: true);
      final service = DownloadService();
      service.isDownloading = true;
      final failed = DownloadTask(
        bookUrl: book.bookUrl,
        bookName: book.name,
        totalCount: 3,
        errorCount: 1,
        status: DownloadTask.statusFailed,
      );
      await db.downloadDao.upsert(failed);
      service.tasks.add(failed);
      final sources = WaitingBookSourceDao.install(db);
      addTearDown(() async {
        service.isDownloading = false;
        await service.removeTask(book.bookUrl);
      });

      final pending = service.keepShelfBookDownloaded(
        book.bookUrl,
        hasNewChapters: true,
      );
      await sources.began.future;
      final removal = (await service.removeTask(book.bookUrl))!;
      sources.finish.complete();
      await pending;

      expect(service.tasks.where((t) => t.bookUrl == book.bookUrl), isEmpty);
      expect(
        (await db.downloadDao.getAll()).where((t) => t.bookUrl == book.bookUrl),
        isEmpty,
      );
      await service.restoreTask(removal);
      expect(
        service.tasks.singleWhere((t) => t.bookUrl == book.bookUrl).isFailed,
        isTrue,
      );
    });

    test('queues the missing chapters of a shelf book', () async {
      final book = await seed('book/on-shelf', inShelf: true);
      final service = DownloadService();
      addTearDown(() => settle(service));

      await service.keepShelfBookDownloaded(book.bookUrl);

      final stored = await GetIt.instance<DownloadDao>().getAll();
      final task = stored.firstWhere((t) => t.bookUrl == book.bookUrl);
      expect(task.totalCount, 3);
    });

    test(
      'new chapters found during a failed run retry right after it',
      () async {
        final book = await seed('book/failed-run', inShelf: true);
        final service = DownloadService();
        final running = DownloadTask(
          bookUrl: book.bookUrl,
          bookName: book.name,
          status: DownloadTask.statusDownloading,
          lastUpdateTime: DateTime.now().millisecondsSinceEpoch,
        );
        service.tasks.add(running);
        service.activeTaskUrls.add(book.bookUrl);
        addTearDown(() async {
          await settle(service);
          service.tasks.removeWhere((t) => t.bookUrl == book.bookUrl);
        });

        // 這輪還在跑時，書架檢查抓到新章節。
        await service.keepShelfBookDownloaded(
          book.bookUrl,
          hasNewChapters: true,
        );
        // 這輪剛失敗：照一般規則要等一天，但書源剛剛還抓得到新章節。
        running
          ..status = DownloadTask.statusFailed
          ..lastUpdateTime = DateTime.now().millisecondsSinceEpoch;
        service.activeTaskUrls.remove(book.bookUrl);
        service.onTaskFinished(running);
        for (var i = 0; i < 20; i++) {
          final stored = await GetIt.instance<DownloadDao>().getAll();
          if (stored.any((t) => t.bookUrl == book.bookUrl)) break;
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }

        final stored = await GetIt.instance<DownloadDao>().getAll();
        final task = stored.firstWhere((t) => t.bookUrl == book.bookUrl);
        expect(task.totalCount, 3);
      },
    );

    test('a shelf book without a TOC is queued, and a failed TOC fetch '
        'waits for the retry interval', () async {
      final book = Book(
        bookUrl: '$origin/book/no-toc',
        origin: origin,
        name: '沒有目錄',
        isInBookshelf: true,
      );
      await _addSource(origin);
      await GetIt.instance<BookDao>().upsert(book);
      final service = DownloadService();
      addTearDown(() async {
        await settle(service);
        service.tasks.removeWhere((t) => t.bookUrl == book.bookUrl);
      });

      await service.keepShelfBookDownloaded(book.bookUrl);
      // 測試沒有網路服務：抓目錄立刻失敗。
      await settle(service);

      Future<DownloadTask> stored() async =>
          (await GetIt.instance<DownloadDao>().getAll()).firstWhere(
            (t) => t.bookUrl == book.bookUrl,
          );
      final failed = await stored();
      expect(failed.isFailed, isTrue);

      await service.keepShelfBookDownloaded(book.bookUrl);

      final after = await stored();
      expect(after.isFailed, isTrue);
      expect(after.lastUpdateTime, failed.lastUpdateTime);
    });

    test('a comic counts a chapter as downloaded once its CBZ is there '
        '(ADR 0052)', () async {
      const comicOrigin = 'https://comic.example';
      final book = Book(
        bookUrl: '$comicOrigin/book/1',
        origin: comicOrigin,
        name: '漫畫',
        type: 2,
        isInBookshelf: true,
      );
      final chapters = [
        for (var i = 0; i < 2; i++)
          BookChapter(
            url: '$comicOrigin/book/1/$i',
            title: '第 $i 話',
            index: i,
            bookUrl: book.bookUrl,
          ),
      ];
      await GetIt.instance<BookSourceDao>().upsert(
        BookSource.fromJson({
          'bookSourceName': '漫',
          'bookSourceUrl': comicOrigin,
          'bookSourceType': 2,
        }),
      );
      await GetIt.instance<BookDao>().upsert(book);
      await GetIt.instance<ChapterDao>().insertChapters(chapters);
      for (final chapter in chapters) {
        await BookChapterFiles.save(
          book,
          chapter,
          '.cbz',
          (partial) => partial.writeAsBytes([1]),
        );
      }

      await DownloadService().keepShelfBookDownloaded(book.bookUrl);
      final stored = await GetIt.instance<DownloadDao>().getAll();
      expect(stored.where((t) => t.bookUrl == book.bookUrl), isEmpty);

      // 刪掉一話的 CBZ：排進下載。
      (await BookChapterFiles.fileFor(book, chapters[1]))!.deleteSync();
      final service = DownloadService();
      addTearDown(() => settle(service));
      await service.keepShelfBookDownloaded(book.bookUrl);
      final queued = await GetIt.instance<DownloadDao>().getAll();
      expect(queued.firstWhere((t) => t.bookUrl == book.bookUrl).totalCount, 2);
    });

    test('漫畫還沒有目錄時照樣排，書的資料夾讀不到也一樣', () async {
      const comicOrigin = 'https://comic.example';
      await GetIt.instance<BookSourceDao>().upsert(
        BookSource.fromJson({
          'bookSourceName': '漫',
          'bookSourceUrl': comicOrigin,
          'bookSourceType': 2,
        }),
      );
      final book = Book(
        bookUrl: '$comicOrigin/book/no-toc',
        origin: comicOrigin,
        name: '漫畫',
        type: 2,
        isInBookshelf: true,
      );
      await GetIt.instance<BookDao>().upsert(book);
      final folder = Directory(await BookChapterFiles.dirFor(book))
        ..createSync(recursive: true);
      final service = DownloadService()..isDownloading = true;
      addTearDown(() async {
        Process.runSync('chmod', ['700', folder.path]);
        service.isDownloading = false;
        await service.removeTask(book.bookUrl);
      });
      expect(Process.runSync('chmod', ['000', folder.path]).exitCode, 0);

      await service.keepShelfBookDownloaded(book.bookUrl);

      expect(
        service.tasks.singleWhere((t) => t.bookUrl == book.bookUrl).totalCount,
        0,
      );
    }, skip: Platform.isWindows ? '用檔案權限讓資料夾讀不到' : null);

    test('leaves a book that is not on the shelf alone', () async {
      final book = await seed('book/off-shelf', inShelf: false);

      await DownloadService().keepShelfBookDownloaded(book.bookUrl);

      final stored = await GetIt.instance<DownloadDao>().getAll();
      expect(stored.where((t) => t.bookUrl == book.bookUrl), isEmpty);
    });
  });

  group('刪掉任務的「復原」', () {
    DownloadTask task(String name, int status, {int successCount = 0}) =>
        DownloadTask(
          bookUrl: 'https://undo.example/$name',
          bookName: name,
          totalCount: 10,
          successCount: successCount,
          status: status,
        );

    late DownloadService service;

    setUp(() async {
      service = DownloadService();
      // 載入完成前不動佇列；排程不要真的開跑。
      await service.resumeRestoredDownloads();
      service.isDownloading = true;
      service.tasks.clear();
      // 同一個資料庫前面的測試留下的任務列。
      for (final t in await db.downloadDao.getAll()) {
        await db.downloadDao.deleteByUrl(t.bookUrl);
      }
      for (final t in [
        task('甲', DownloadTask.statusPaused, successCount: 2),
        task('乙', DownloadTask.statusDownloading, successCount: 4),
        task('丙', DownloadTask.statusFailed, successCount: 5)
          ..setFailure(reason: 'timeout', message: '逾時', chapterIndex: 5),
      ]) {
        await db.downloadDao.upsert(t);
        service.tasks.add(t);
      }
    });

    tearDown(() async {
      service.isDownloading = false;
      service.tasks.clear();
      for (final t in await db.downloadDao.getAll()) {
        await db.downloadDao.deleteByUrl(t.bookUrl);
      }
    });

    test('放回原本的位置，進度與失敗原因照刪掉前', () async {
      final removal = (await service.removeTask('https://undo.example/丙'))!;
      expect(service.tasks.map((t) => t.bookName), ['甲', '乙']);

      await service.restoreTask(removal);

      expect(service.tasks.map((t) => t.bookName), ['甲', '乙', '丙']);
      final restored = service.tasks.last;
      expect(restored.isFailed, isTrue);
      expect(restored.successCount, 5);
      expect(restored.lastErrorMessage, '逾時');
      final stored = await db.downloadDao.getAll();
      expect(stored.map((t) => t.bookName), ['甲', '乙', '丙']);
      expect(stored.last.lastErrorMessage, '逾時');
    });

    test('自動下載正要把舊任務排回去時刪掉它，不會又出現；仍可復原', () async {
      const url = 'https://undo.example/丙';
      await db.bookDao.upsert(
        Book(
          bookUrl: url,
          origin: 'https://undo.example',
          name: '丙',
          isInBookshelf: true,
        ),
      );
      addTearDown(() => db.bookDao.deleteByUrl(url));
      final revision = await db.bookDao.revisionOf(url);

      final adding = service.queueShelfDownload(
        removals: service.removalsOf(url),
        revision: revision,
        bookName: '丙',
        totalCount: 10,
      );
      final removal = (await service.removeTask(url))!;

      expect(await adding, isFalse);
      expect(service.tasks.map((t) => t.bookName), ['甲', '乙']);
      expect(
        (await db.downloadDao.getAll()).map((t) => t.bookName),
        isNot(contains('丙')),
      );

      await service.restoreTask(removal);
      expect(service.tasks.map((t) => t.bookName), ['甲', '乙', '丙']);
    });

    test('自動下載已寫進資料庫、還沒放上清單時刪掉，也不會又出現', () async {
      const url = 'https://undo.example/丙';
      await db.bookDao.upsert(
        Book(
          bookUrl: url,
          origin: 'https://undo.example',
          name: '丙',
          isInBookshelf: true,
        ),
      );
      addTearDown(() => db.bookDao.deleteByUrl(url));
      final revision = await db.bookDao.revisionOf(url);
      final stored = db
          .tableUpdates(TableUpdateQuery.onTable(db.downloadTasks))
          .first
          .then((_) => service.removeTask(url));

      final added = await service.queueShelfDownload(
        removals: service.removalsOf(url),
        revision: revision,
        bookName: '丙',
        totalCount: 10,
      );
      await stored;

      expect(added, isFalse);
      expect(service.tasks.map((t) => t.bookName), ['甲', '乙']);
      expect(
        (await db.downloadDao.getAll()).map((t) => t.bookName),
        isNot(contains('丙')),
      );
    });

    test('刪掉時正在下載的，放回來排隊重抓；暫停的照舊暫停', () async {
      final downloading = (await service.removeTask('https://undo.example/乙'))!;
      final paused = (await service.removeTask('https://undo.example/甲'))!;
      // 復原按刪掉前的狀態決定是否重新排隊。
      await service.restoreTask(paused);
      await service.restoreTask(downloading);

      expect(service.tasks.map((t) => t.bookName), ['甲', '乙', '丙']);
      expect(service.tasks[0].isPaused, isTrue);
      expect(service.tasks[1].isWaiting, isTrue);
      expect(service.tasks[1].successCount, 4);
    });

    test('同一本書已經重新排進佇列時不重複放回', () async {
      final removal = (await service.removeTask('https://undo.example/乙'))!;
      service.tasks.add(task('乙', DownloadTask.statusWaiting));

      await service.restoreTask(removal);

      expect(service.tasks.where((t) => t.bookName == '乙'), hasLength(1));
      expect(
        service.tasks.firstWhere((t) => t.bookName == '乙').isWaiting,
        isTrue,
      );
    });

    test('佇列裡沒有的任務刪不出紀錄', () async {
      expect(await service.removeTask('https://undo.example/沒有'), isNull);
    });
  });

  // 有聲書的「下載音訊」選範圍（ADR 0055）：這本書已經有任務時，這次要的
  // 範圍不能被當成已經在下載丟掉，也不能多出第二個任務。
  group('使用者要的範圍碰到這本書已經有任務', () {
    const bookUrl = 'https://range.example/book';
    late DownloadService service;
    late List<BookChapter> chapters;

    setUp(() async {
      service = DownloadService();
      await service.resumeRestoredDownloads();
      service.isDownloading = true;
      service.tasks.clear();
      for (final t in await db.downloadDao.getAll()) {
        await db.downloadDao.deleteByUrl(t.bookUrl);
      }
      await GetIt.instance<BookDao>().upsert(
        Book(
          bookUrl: bookUrl,
          origin: 'https://range.example',
          name: '範圍',
          isInBookshelf: true,
        ),
      );
      chapters = [
        for (var i = 0; i < 10; i++)
          BookChapter(
            url: '$bookUrl/$i',
            title: '第 ${i + 1} 集',
            index: i,
            bookUrl: bookUrl,
          ),
      ];
      await GetIt.instance<ChapterDao>().replaceByBook(bookUrl, chapters);
    });

    tearDown(() async {
      service.isDownloading = false;
      service.activeTaskUrls.remove(bookUrl);
      service.tasks.clear();
      for (final t in await db.downloadDao.getAll()) {
        await db.downloadDao.deleteByUrl(t.bookUrl);
      }
    });

    Future<DownloadRequestOutcome> request(int from, int to) =>
        service.addDownloadTask(
          Book(bookUrl: bookUrl, origin: 'https://range.example', name: '範圍'),
          chapters.sublist(from, to + 1),
          from: chapters[from],
          to: chapters[to],
        );

    DownloadTask only() {
      return service.tasks.singleWhere((t) => t.bookUrl == bookUrl);
    }

    // 不和排隊中的範圍合併：第 3–4 集加第 7–9 集合起來會連沒要的第 5、6 集
    // 一起下載。
    test('排隊中的任務：範圍不動，等它這一輪結束再排這次要的', () async {
      expect(await request(2, 3), DownloadRequestOutcome.queued);

      expect(await request(6, 8), DownloadRequestOutcome.afterCurrentRun);

      final waiting = only();
      expect(waiting.isWaiting, isTrue);
      expect(waiting.startChapterUrl, '$bookUrl/2');
      expect(waiting.endChapterUrl, '$bookUrl/3');

      waiting.status = DownloadTask.statusCompleted;
      service.onTaskFinished(waiting);
      for (var i = 0; i < 50 && !only().isWaiting; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }

      final task = only();
      expect(task.isWaiting, isTrue);
      expect(task.startChapterUrl, '$bookUrl/6');
      expect(task.endChapterUrl, '$bookUrl/8');
    });

    /// 把手上這一輪標成下載完，等下一個範圍排進來（沒有就等到逾時）。
    Future<void> finishRound() async {
      final round = only()..status = DownloadTask.statusCompleted;
      service.onTaskFinished(round);
      for (var i = 0; i < 10 && !only().isWaiting; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    }

    test('已暫停再選另一段，原本的範圍和暫停不會被取代', () async {
      await request(1, 2);
      await service.pauseTask(bookUrl);
      expect(await request(7, 8), DownloadRequestOutcome.afterResume);
      for (final task in [only(), (await db.downloadDao.getAll()).single]) {
        expect(task.isPaused, isTrue);
        expect(task.startChapterUrl, '$bookUrl/1');
        expect(task.pendingRanges.single.fromUrl, '$bookUrl/7');
      }
    });

    test('追加時無法儲存，畫面與重開後都只保留確實排好的範圍', () async {
      await request(1, 2);
      await db.customStatement('PRAGMA query_only = ON');
      try {
        await expectLater(request(7, 8), throwsA(anything));
        expect(only().pendingRanges, isEmpty);
        expect((await db.downloadDao.getAll()).single.pendingRanges, isEmpty);
      } finally {
        await db.customStatement('PRAGMA query_only = OFF');
      }
      expect(await request(7, 8), DownloadRequestOutcome.afterCurrentRun);
      expect(
        (await db.downloadDao.getAll()).single.pendingRanges,
        hasLength(1),
      );
    });

    test('換源時上一段剛好完成，放行就能接續下一段', () async {
      await request(1, 2);
      await request(7, 8);
      final release = await service.holdBooks([bookUrl]);
      final finished = only()..status = DownloadTask.statusCompleted;
      await db.downloadDao.updateProgress(bookUrl, status: finished.status);
      service.onTaskFinished(finished);
      release();
      for (var i = 0; i < 50 && !only().isWaiting; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(only().startChapterUrl, '$bookUrl/7');
      expect(only().pendingRanges, isEmpty);
    });

    test('失敗之後再選其他集數，先保留失敗的範圍和新選取', () async {
      await request(1, 2);
      final failed = only()..status = DownloadTask.statusFailed;
      await db.downloadDao.upsert(failed);
      expect(await request(7, 8), DownloadRequestOutcome.afterRetry);
      expect(only().isFailed, isTrue);
      expect(only().startChapterUrl, '$bookUrl/1');
      expect(only().pendingRanges.single.fromUrl, '$bookUrl/7');
      await service.retryTask(bookUrl);
      await finishRound();
      expect(only().startChapterUrl, '$bookUrl/7');
    });

    test('前段有失敗不跳過，刪除復原後仍可重試，成功才接續後段', () async {
      await request(1, 2);
      await request(7, 8);
      final failed = only()
        ..status = DownloadTask.statusFailed
        ..errorCount = 1
        ..setFailure(reason: '中斷', message: '第 2 集未完成', chapterIndex: 1);
      await db.downloadDao.upsert(failed);
      service.onTaskFinished(failed);
      await service.waitForTaskIdle(bookUrl);
      expect(service.canRetry(only()), isTrue);
      expect(only().startChapterUrl, '$bookUrl/1');
      expect(only().pendingRanges.single.fromUrl, '$bookUrl/7');
      final removed = await service.removeTask(bookUrl);
      await service.restoreTask(removed!);
      for (final task in [only(), (await db.downloadDao.getAll()).single]) {
        expect(task.isFailed, isTrue);
        expect(task.lastErrorReason, '中斷');
        expect(task.errorCount, 1);
        expect(task.startChapterUrl, '$bookUrl/1');
        expect(task.pendingRanges.single.fromUrl, '$bookUrl/7');
      }
      await service.retryTask(bookUrl);
      expect(only().startChapterUrl, '$bookUrl/1');
      await finishRound();
      expect(only().startChapterUrl, '$bookUrl/7');
      expect(only().pendingRanges, isEmpty);
    });

    test('前段完成時寫不進去，仍可重試，原本的選取沒有被消耗', () async {
      await request(1, 2);
      await request(7, 8);
      final done = only()..status = DownloadTask.statusCompleted;
      await db.downloadDao.updateProgress(bookUrl, status: done.status);
      await db.customStatement('PRAGMA query_only = ON');
      try {
        service.onTaskFinished(done);
        for (var i = 0; i < 50 && !only().isFailed; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(service.canRetry(only()), isTrue);
        expect(
          (await db.downloadDao.getAll()).single.pendingRanges.single.fromUrl,
          '$bookUrl/7',
        );
      } finally {
        await db.customStatement('PRAGMA query_only = OFF');
      }
      await service.retryTask(bookUrl);
      await finishRound();
      expect(only().startChapterUrl, '$bookUrl/7');
    });

    test('追加的範圍存好才回報，暫停、移除與復原都保留順序和間隔', () async {
      await request(1, 2);
      await request(6, 7);
      await request(6, 7);
      await request(9, 9);
      await service.pauseTask(bookUrl);
      final saved = (await db.downloadDao.getAll()).single;
      expect(saved.isPaused, isTrue);
      expect((saved.toJson()['pendingRanges'] as List?)?.length, 2);
      final removal = await service.removeTask(bookUrl);
      expect(await db.downloadDao.getAll(), isEmpty);
      await service.restoreTask(removal!);
      expect(only().isPaused, isTrue);
      await service.resumeTask(bookUrl);
      await finishRound();
      expect(only().startChapterUrl, '$bookUrl/6');
      expect(only().endChapterUrl, '$bookUrl/7');
      expect(
        ((await db.downloadDao.getAll()).single.toJson()['pendingRanges']
                as List?)
            ?.length,
        1,
      );
      await finishRound();
      expect(only().startChapterUrl, '$bookUrl/9');
      expect(only().endChapterUrl, '$bookUrl/9');
    });

    test('剛要求加入就刪除，較早的要求不會把任務排回來', () async {
      final adding = request(2, 3);
      await service.removeTask(bookUrl);
      expect(await adding, DownloadRequestOutcome.dropped);
      expect(service.tasks, isEmpty);
      expect(await db.downloadDao.getAll(), isEmpty);
    });

    test('刪除還沒寫完時上一輪才結束，接著選的範圍不會讓整筆任務又出現', () async {
      await request(2, 3);
      await request(6, 8);
      final first = only()..status = DownloadTask.statusCompleted;
      await db.downloadDao.upsert(first);
      final deleting = service.removeTask(bookUrl);
      service.onTaskFinished(first);
      await deleting;
      await pumpEventQueue();
      await service.waitForTaskIdle(bookUrl);
      expect(service.tasks, isEmpty);
      expect(await db.downloadDao.getAll(), isEmpty);
    });

    test('這輪已完成還有下一段，清除完成紀錄不會把選取一起移掉', () async {
      await request(2, 3);
      await request(6, 8);
      final first = only()..status = DownloadTask.statusCompleted;
      await db.downloadDao.upsert(first);
      expect(await service.clearCompleted(), 0);
      expect(only(), same(first));
      await finishRound();
      expect(only().startChapterUrl, '$bookUrl/6');
      expect(only().endChapterUrl, '$bookUrl/8');
    });

    test('同一個範圍重複要求只記一次，下載完不再排第二次', () async {
      await request(2, 3);
      expect(await request(6, 8), DownloadRequestOutcome.afterCurrentRun);
      expect(await request(6, 8), DownloadRequestOutcome.afterCurrentRun);

      await finishRound();
      expect(only().isWaiting, isTrue);
      expect(only().startChapterUrl, '$bookUrl/6');

      await finishRound();
      expect(only().isCompleted, isTrue);
    });

    test('只有起點或終點相同的範圍照要求的順序各排一次', () async {
      await request(2, 3);
      await request(6, 8);
      await request(6, 7);
      await request(5, 8);

      for (final (from, to) in [(6, 8), (6, 7), (5, 8)]) {
        await finishRound();
        expect(only().isWaiting, isTrue);
        expect(only().startChapterUrl, '$bookUrl/$from');
        expect(only().endChapterUrl, '$bookUrl/$to');
      }
      await finishRound();
      expect(only().isCompleted, isTrue);
    });

    test('這一輪被讀者暫停的，照樣停著，不排這次要的', () async {
      final running = DownloadTask(
        bookUrl: bookUrl,
        bookName: '範圍',
        startChapterUrl: '$bookUrl/0',
        endChapterUrl: '$bookUrl/1',
        totalCount: 2,
        status: DownloadTask.statusDownloading,
      );
      await db.downloadDao.upsert(running);
      service.tasks.add(running);
      service.activeTaskUrls.add(bookUrl);
      expect(await request(6, 8), DownloadRequestOutcome.afterCurrentRun);

      running.status = DownloadTask.statusPaused;
      service.activeTaskUrls.remove(bookUrl);
      service.onTaskFinished(running);
      await Future<void>.delayed(const Duration(milliseconds: 100));

      final task = only();
      expect(task.isPaused, isTrue);
      expect(task.startChapterUrl, '$bookUrl/0');
    });

    test('正在跑的任務：這一輪結束後排這次要的範圍', () async {
      final running = DownloadTask(
        bookUrl: bookUrl,
        bookName: '範圍',
        startChapterUrl: '$bookUrl/0',
        endChapterUrl: '$bookUrl/1',
        totalCount: 2,
        status: DownloadTask.statusDownloading,
      );
      await db.downloadDao.upsert(running);
      service.tasks.add(running);
      service.activeTaskUrls.add(bookUrl);

      expect(await request(6, 8), DownloadRequestOutcome.afterCurrentRun);
      expect(only().startChapterUrl, '$bookUrl/0', reason: '這一輪的範圍不變');

      running.status = DownloadTask.statusCompleted;
      service.activeTaskUrls.remove(bookUrl);
      service.onTaskFinished(running);
      for (var i = 0; i < 50 && !only().isWaiting; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }

      final task = only();
      expect(task.isWaiting, isTrue);
      expect(task.startChapterUrl, '$bookUrl/6');
      expect(task.endChapterUrl, '$bookUrl/8');
    });

    test('這一輪結束前從佇列刪掉的，結束後不再排回去', () async {
      final running = DownloadTask(
        bookUrl: bookUrl,
        bookName: '範圍',
        totalCount: 10,
        status: DownloadTask.statusDownloading,
      );
      await db.downloadDao.upsert(running);
      service.tasks.add(running);
      service.activeTaskUrls.add(bookUrl);
      expect(await request(6, 8), DownloadRequestOutcome.afterCurrentRun);

      await service.removeTask(bookUrl);
      service.activeTaskUrls.remove(bookUrl);
      service.onTaskFinished(running);
      await Future<void>.delayed(const Duration(milliseconds: 100));

      expect(service.tasks.where((t) => t.bookUrl == bookUrl), isEmpty);
    });

    test('移出又加回的書不沿用之前排著的下載範圍', () async {
      await request(0, 1);
      await request(6, 8);
      await _retire(service, db, bookUrl);
      await request(2, 3);
      final fresh = only()..status = DownloadTask.statusCompleted;
      service.onTaskFinished(fresh);
      await pumpEventQueue();
      expect(only().startChapterUrl, '$bookUrl/2');
      expect(only().isCompleted, isTrue);
    });

    test('書架自動下載碰到排隊中的任務不另排、不改範圍', () async {
      await request(2, 3);

      final queued = await service.queueShelfDownload(
        removals: service.removalsOf(bookUrl),
        revision: await db.bookDao.revisionOf(bookUrl),
        bookName: '範圍',
        totalCount: 10,
      );

      expect(queued, isFalse);
      expect(only().startChapterUrl, '$bookUrl/2');
      expect(only().endChapterUrl, '$bookUrl/3');
    });
  });
}

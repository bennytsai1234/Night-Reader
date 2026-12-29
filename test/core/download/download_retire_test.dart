import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive.dart';

import 'package:dio/dio.dart';
import 'package:drift/isolate.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/backup/restore_service.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/download_dao.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/engine/source_isolate/source_isolate.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/download_task.dart';
import 'package:night_reader/core/source/book_source_service.dart';
import 'package:night_reader/core/storage/app_cache.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:night_reader/core/storage/book_storage_service.dart';
import 'package:night_reader/core/storage/cache_cleaner.dart';
import 'package:night_reader/core/storage/chapter_content_preparation_pipeline.dart';
import 'package:night_reader/core/download/download_service.dart';
import 'package:night_reader/core/network/network_service.dart';

import 'package:shared_preferences/shared_preferences.dart';

import '../../support/settle_io.dart';
import '../../test_helper.dart';

/// 每次抓正文都抓到空的（不是網路斷線那種會在請求層重試的），讓流程進到
/// 重試前的等待。
class _EmptyContentService extends BookSourceService {
  int calls = 0;

  @override
  Future<String> getContent(
    BookSource source,
    Book book,
    BookChapter chapter, {
    String? nextChapterUrl,
    int? pageConcurrency,
    CancelToken? cancelToken,
  }) async {
    calls++;
    return '';
  }
}

/// [book] 的書源。正文規則空白時不抓網頁（同 Legado），要有規則才會發出請求。
BookSource _sourceOf(Book book, {String content = 'tag.body@text'}) =>
    BookSource.fromJson({
      'bookSourceName': '書源',
      'bookSourceUrl': book.origin,
      'ruleContent': {'content': content},
    });

Future<(bool?, bool?)> _workerWrites(
  SendPort port,
  BookRevision old,
  BookRevision current,
) => Isolate.run(() async {
  final worker = AppDatabase.connected(
    await DriftIsolate.fromConnectPort(port).connect(),
  );
  try {
    return (
      await worker.bookDao.writeIfCurrent(old, () async => true),
      await worker.bookDao.writeIfCurrent(current, () async => true),
    );
  } finally {
    await worker.close();
  }
});

/// 網路差時移出書架或換源：這本書正在下載的請求一直不回，不能讓移出等到
/// 它自己逾時。
void main() {
  NetworkTestBinding.ensureInitialized();
  final quickJsSkip = quickJsUnavailableReason();

  late DriftIsolate databaseIsolate;
  late AppDatabase db;
  late HttpServer server;
  late Directory root;
  late String base;
  final arrived = <String>[];
  final pausedChapters = Completer<void>();
  var cutLastPage = true;

  setUpAll(() async {
    // 移出書架會清封面與下載檔，都落在這個暫存資料夾。
    root = await Directory.systemTemp.createTemp('download_retire_test');
    AppStoragePaths.useRoots((
      documents: root.path,
      support: root.path,
      temporary: root.path,
    ));
    await GetIt.instance.reset();
    databaseIsolate = await DriftIsolate.spawn(NativeDatabase.memory);
    db = AppDatabase.connected(await databaseIsolate.connect());
    registerDatabase(db);
    await NetworkService().init(ephemeral: true);
    // `/outer/` 立刻回一頁，`/pause/` 由測試放行，`/toc/` 模擬缺頁。
    // 其他請求收下就不回（連線與接收逾時各 15 秒、共試 3 次）。
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = 'http://${server.address.address}:${server.port}';
    server.listen((request) async {
      arrived.add(request.uri.path);
      if (request.uri.path.startsWith('/toc/')) {
        final page = request.uri.pathSegments.last;
        if (page == '3' && cutLastPage) {
          final socket = await request.response.detachSocket(
            writeHeaders: false,
          );
          socket.destroy();
          return;
        }
        request.response.headers.contentType = ContentType.html;
        request.response.write(
          '<div class="list"><a href="/outer/toc/$page">第 $page 章</a></div>',
        );
        if (page == '1') {
          request.response.write(
            '<div class="next"><a href="/toc/2">二</a><a href="/toc/3">三</a></div>',
          );
        }
        await request.response.close();
        return;
      }
      if (request.uri.path.startsWith('/pause/')) {
        await pausedChapters.future;
      } else if (!request.uri.path.startsWith('/outer/')) {
        return;
      }
      request.response.headers.contentType = ContentType.html;
      request.response.write('<p>外層頁面</p>');
      await request.response.close();
    });
  });

  tearDownAll(() async {
    await SourceIsolate.stop();
    SourceIsolate.enabled = false;
    await server.close(force: true);
    await db.close();
    await databaseIsolate.shutdownAll();
    await root.delete(recursive: true);
    await GetIt.instance.reset();
  });

  /// 開始下載 [book] 的 [chapters]，等 [held] 那些請求都送到伺服器卡住後
  /// 移出書架，回傳移出花的時間。
  Future<Duration> retireWhileStalled({
    required Book book,
    required BookSource source,
    required List<BookChapter> chapters,
    required List<String> held,
  }) async {
    await getIt<BookSourceDao>().upsert(source);
    await getIt<BookDao>().upsert(book);
    await getIt<ChapterDao>().insertChapters(chapters);
    final service = DownloadService();
    final task = DownloadTask(
      bookUrl: book.bookUrl,
      bookName: book.name,
      totalCount: chapters.length,
    );
    service.tasks.add(task);
    service.isDownloading = true;
    addTearDown(() => service.isDownloading = false);

    final run = service.processTask(task);
    await waitUntil(() => held.every(arrived.contains), '卡住的請求');

    final stopwatch = Stopwatch()..start();
    expect(await BookStorageService().discardBook(book), isTrue);
    await run;
    stopwatch.stop();

    expect(service.tasks.where((t) => t.bookUrl == book.bookUrl), isEmpty);
    expect(
      (await db.downloadDao.getAll()).where((t) => t.bookUrl == book.bookUrl),
      isEmpty,
    );
    // 取消不是下載失敗。
    expect(task.errorCount, 0);
    expect(task.lastErrorMessage, isNull);
    return stopwatch.elapsed;
  }

  test('前景和書源工作共用書庫，刪除再加回後拒絕舊工作', () async {
    final port = databaseIsolate.connectPort;
    const url = 'shared';
    final book = Book(
      bookUrl: url,
      name: '同一本',
      origin: base,
      isInBookshelf: true,
    );
    await db.bookDao.upsert(book);
    final old = await db.bookDao.revisionOf(url);
    await db.bookDao.deleteByUrl(url);
    await db.bookDao.upsert(book);
    final current = await db.bookDao.revisionOf(url);
    final results = await _workerWrites(port, old, current);
    expect(results, (null, true));
  });

  test('換源與還原同時等下載收尾，兩邊放行後才能重新排隊', () async {
    SharedPreferences.setMockInitialValues({});
    final service = DownloadService();
    final release = await service.holdBooks(['held']);
    final restore = await service.holdForRestore(['held']);
    release();
    expect(service.isTaskRetiring('held'), isTrue);
    await restore();
    expect(service.isTaskRetiring('held'), isFalse);
  });

  test('removing a book stops its stalled downloads at once', () async {
    final book = Book(
      bookUrl: '$base/book/http',
      origin: '$base/source/http',
      name: '網路很差的書',
      isInBookshelf: true,
    );

    final elapsed = await retireWhileStalled(
      book: book,
      source: _sourceOf(book),
      chapters: [
        for (var i = 0; i < 3; i++)
          BookChapter(
            url: '$base/stall/$i',
            title: '第 $i 章',
            index: i,
            bookUrl: book.bookUrl,
          ),
      ],
      held: [for (var i = 0; i < 3; i++) '/stall/$i'],
    );

    // 改前要等每個請求各自逾時（至少 15 秒）。
    expect(elapsed, lessThan(const Duration(seconds: 2)));
  });

  // 規則 JS 要等的呼叫只在書源 isolate 裡能用（ADR 0034）。
  test(
    'a request the rule JS made itself stops too',
    skip: quickJsSkip,
    () async {
      SourceIsolate.enabled = true;
      SourceIsolate.start(database: Future.value(databaseIsolate));
      addTearDown(() async {
        await SourceIsolate.stop();
        SourceIsolate.enabled = false;
      });
      final book = Book(
        bookUrl: '$base/book/js',
        origin: '$base/source/js',
        name: '規則自己抓正文的書',
        isInBookshelf: true,
      );

      // 外層頁面立刻回來，規則 JS 再用 java.ajax 抓真正的正文，卡住。
      final elapsed = await retireWhileStalled(
        book: book,
        source: _sourceOf(book, content: "@js:java.ajax('$base/ajax/js')"),
        chapters: [
          BookChapter(
            url: '$base/outer/js',
            title: '正文',
            index: 0,
            bookUrl: book.bookUrl,
          ),
        ],
        held: ['/ajax/js'],
      );

      expect(elapsed, lessThan(const Duration(seconds: 2)));
    },
  );

  // 書源改網址（holdBooks）時最後一批章節還卡在網路上：那一輪被停下，
  // 不能把一章都沒存到的書結算成「下載完成」，放行後要排回去重抓。
  test(
    'a source change during the last chapters does not finish the book',
    () async {
      final book = Book(
        bookUrl: '$base/book/hold',
        origin: '$base/source/hold',
        name: '改網址時還在下載的書',
        isInBookshelf: true,
      );
      await getIt<BookSourceDao>().upsert(_sourceOf(book));
      await getIt<BookDao>().upsert(book);
      await getIt<ChapterDao>().insertChapters([
        BookChapter(
          url: '$base/stall/hold',
          title: '唯一一章',
          index: 0,
          bookUrl: book.bookUrl,
        ),
      ]);
      final service = DownloadService();
      final task = DownloadTask(
        bookUrl: book.bookUrl,
        bookName: book.name,
        totalCount: 1,
      );
      service.tasks.add(task);
      service.isDownloading = true;
      addTearDown(() {
        service.isDownloading = false;
        service.tasks.remove(task);
      });

      final run = service.processTask(task);
      await waitUntil(() => arrived.contains('/stall/hold'), '卡住的請求');
      final release = await service.holdBooks([book.bookUrl]);
      await run;

      expect(task.isCompleted, isFalse, reason: '一章都沒存到');
      expect(task.successCount, 0);
      expect(task.errorCount, 0, reason: '停下不是失敗');
      release();
      expect(task.isWaiting, isTrue, reason: '放行後排回去用新網址重抓');
    },
  );

  // 換源要先等這本的下載收尾，等的這段時間使用者移除了它的下載；換源最後
  // 沒換（放回原狀）時不把下載加回來。
  test('a download removed while a source switch waits stays removed when '
      'the switch is called off', () async {
    final service = DownloadService();
    final book = Book(
      bookUrl: '$base/book/removed',
      origin: '$base/source/removed',
      name: '換源時移除下載的書',
      isInBookshelf: true,
    );
    service.tasks.add(
      DownloadTask(
        bookUrl: book.bookUrl,
        bookName: book.name,
        totalCount: 3,
        status: DownloadTask.statusPaused,
      ),
    );

    final lease = await service.quiesceForSourceSwitch(book);
    await service.removeTask(book.bookUrl);
    lease.rolledBack();

    expect(service.tasks.where((t) => t.bookUrl == book.bookUrl), isEmpty);
    expect(service.isTaskRetiring(book.bookUrl), isFalse);
  });

  group('換源等下載停下來，最後沒換成', () {
    Future<(Book, List<BookChapter>)> shelfBook(String name) async {
      // 等它讀完上次的清單，不然這裡放的任務會被清掉。
      await DownloadService().resumeRestoredDownloads();
      final book = Book(
        bookUrl: '$base/book/$name',
        origin: '$base/source/$name',
        name: name,
        isInBookshelf: true,
      );
      final chapters = [
        BookChapter(
          url: '$base/outer/$name',
          title: '一章',
          index: 0,
          bookUrl: book.bookUrl,
        ),
      ];
      await getIt<BookSourceDao>().upsert(
        _sourceOf(book, content: 'tag.p@text'),
      );
      await getIt<BookDao>().upsert(book);
      await getIt<ChapterDao>().insertChapters(chapters);
      addTearDown(
        () => DownloadService().tasks.removeWhere(
          (t) => t.bookUrl == book.bookUrl,
        ),
      );
      return (book, chapters);
    }

    Future<void> downloaded(Book book) => waitUntil(
      () => DownloadService().tasks.any(
        (t) => t.bookUrl == book.bookUrl && t.isCompleted,
      ),
      '下載完',
    );

    test('等的時候才要排的自動下載，放行後照排', () async {
      final (book, _) = await shelfBook('auto');
      final service = DownloadService();
      final lease = await service.quiesceForSourceSwitch(book);
      await service.keepShelfBookDownloaded(book.bookUrl);
      expect(service.tasks.where((t) => t.bookUrl == book.bookUrl), isEmpty);

      lease.rolledBack();
      await downloaded(book);
    });

    test('等的時候讀者從佇列刪掉的，放行後不自動排回去', () async {
      final (book, _) = await shelfBook('auto-removed');
      final service = DownloadService();
      final lease = await service.quiesceForSourceSwitch(book);
      await service.keepShelfBookDownloaded(book.bookUrl);
      await service.removeTask(book.bookUrl);

      lease.rolledBack();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(service.tasks.where((t) => t.bookUrl == book.bookUrl), isEmpty);
    });

    test('自動下載還在查的時候讀者就刪掉的，放行後也不排', () async {
      final (book, _) = await shelfBook('removed-while-checking');
      final service = DownloadService();
      final lease = await service.quiesceForSourceSwitch(book);
      final keeping = service.keepShelfBookDownloaded(book.bookUrl);
      await service.removeTask(book.bookUrl);
      await keeping;

      lease.rolledBack();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(service.tasks.where((t) => t.bookUrl == book.bookUrl), isEmpty);
    });

    test('下載途中要的另一段範圍，放行後照樣下載', () async {
      final (book, chapters) = await shelfBook('range');
      final second = BookChapter(
        url: '$base/stall/range',
        title: '二章',
        index: 1,
        bookUrl: book.bookUrl,
      );
      final third = BookChapter(
        url: '$base/outer/range-3',
        title: '三章',
        index: 2,
        bookUrl: book.bookUrl,
      );
      await getIt<ChapterDao>().insertChapters([second, third]);
      final service = DownloadService();
      final task = DownloadTask(
        bookUrl: book.bookUrl,
        bookName: book.name,
        startChapterUrl: second.url,
        endChapterUrl: second.url,
        totalCount: 1,
      );
      await db.downloadDao.upsert(task);
      service.tasks.add(task);
      unawaited(service.startDownloads());
      await waitUntil(() => arrived.contains('/stall/range'), '卡住的請求');
      expect(
        await service.addDownloadTask(book, [third], from: third, to: third),
        DownloadRequestOutcome.afterCurrentRun,
      );

      final lease = await service.quiesceForSourceSwitch(book);
      // 重新開的那一輪抓得到第二章。
      await getIt<ReaderChapterContentDao>().saveContent(
        contentKey: ReaderChapterContentDao.contentKey(
          origin: book.origin,
          bookUrl: book.bookUrl,
          chapterUrl: second.url,
        ),
        origin: book.origin,
        bookUrl: book.bookUrl,
        chapterUrl: second.url,
        chapterIndex: 1,
        content: '二章的正文',
        updatedAt: 1,
      );
      lease.rolledBack();

      await waitUntil(() => arrived.contains('/outer/range-3'), '另一段範圍');
    });

    test('停著的書不佔同時下載的名額', () async {
      final (waiting, _) = await shelfBook('waiting');
      final service = DownloadService();
      final held = [
        for (var i = 0; i < service.maxConcurrent; i++) '$base/book/held-$i',
      ];
      for (final url in held) {
        service.tasks.add(
          DownloadTask(
            bookUrl: url,
            bookName: '停著的',
            totalCount: 1,
            status: DownloadTask.statusDownloading,
          ),
        );
      }
      addTearDown(
        () => service.tasks.removeWhere((t) => held.contains(t.bookUrl)),
      );
      final release = await service.holdBooks(held);
      service.tasks.add(
        DownloadTask(
          bookUrl: waiting.bookUrl,
          bookName: waiting.name,
          totalCount: 1,
        ),
      );
      unawaited(service.startDownloads());
      await downloaded(waiting);
      service.tasks.removeWhere((t) => held.contains(t.bookUrl));
      release();
    });

    test('從佇列刪掉、還在收尾的照樣佔名額，收完才開下一本', () async {
      final (waiting, _) = await shelfBook('after-removed');
      final service = DownloadService();
      final ending = {
        for (var i = 0; i < service.maxConcurrent; i++) '$base/book/ending-$i',
      };
      service.activeTaskUrls.addAll(ending);
      addTearDown(() => service.activeTaskUrls.removeAll(ending));
      final task = DownloadTask(
        bookUrl: waiting.bookUrl,
        bookName: waiting.name,
        totalCount: 1,
      );
      service.tasks.add(task);
      unawaited(service.startDownloads());
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(task.isWaiting, isTrue);

      service.activeTaskUrls.removeAll(ending);
      await downloaded(waiting);
    });

    test('開始等的時候正在排進佇列的，放行後會開始下載', () async {
      final (book, chapters) = await shelfBook('admitting');
      final service = DownloadService();
      final adding = service.addDownloadTask(book, chapters);
      final lease = await service.quiesceForSourceSwitch(book);
      expect(await adding, DownloadRequestOutcome.queued);

      lease.rolledBack();
      await downloaded(book);
    });

    test('兩次換源重疊、都沒換成，下載照常繼續', () async {
      final (book, _) = await shelfBook('twice');
      final service = DownloadService();
      service.tasks.add(
        DownloadTask(bookUrl: book.bookUrl, bookName: book.name, totalCount: 1),
      );
      final first = await service.quiesceForSourceSwitch(book);
      final second = await service.quiesceForSourceSwitch(book);
      first.rolledBack();
      second.rolledBack();
      await downloaded(book);
    });

    test('等的時候讀者按的暫停留著', () async {
      final (book, _) = await shelfBook('paused-meanwhile');
      final service = DownloadService();
      final task = DownloadTask(
        bookUrl: book.bookUrl,
        bookName: book.name,
        totalCount: 1,
      );
      service.tasks.add(task);
      final lease = await service.quiesceForSourceSwitch(book);
      await service.pauseTask(book.bookUrl);
      lease.rolledBack();
      expect(task.isPaused, isTrue);
    });
  });

  test('第一次下載的目錄有一頁斷線，整份不寫入，重試成功才下載正文', () async {
    SharedPreferences.setMockInitialValues({});
    final service = DownloadService();
    await service.resumeRestoredDownloads();
    await waitUntil(() => !service.isScheduling);
    final book = Book(
      bookUrl: '$base/book/toc',
      tocUrl: '$base/toc/1',
      origin: '$base/source/toc',
      name: '三頁目錄',
      isInBookshelf: true,
    );
    await db.bookDao.upsert(book);
    await db.bookSourceDao.upsert(
      BookSource.fromJson({
        'bookSourceName': '測試書源',
        'bookSourceUrl': book.origin,
        'ruleToc': {
          'chapterList': 'class.list@a',
          'chapterName': 'a@text',
          'chapterUrl': 'a@href',
          'nextTocUrl': 'class.next@a@href',
        },
        'ruleContent': {'content': 'tag.p@text'},
      }),
    );
    final task = DownloadTask(bookUrl: book.bookUrl, bookName: book.name);
    await db.downloadDao.upsert(task);
    service.tasks.add(task);
    addTearDown(() => service.removeTask(book.bookUrl));

    await service.startDownloads();
    expect(arrived, containsAll(['/toc/2', '/toc/3']));
    expect(await db.chapterDao.getByBook(book.bookUrl), isEmpty);
    expect(task.isFailed, isTrue);
    expect(arrived.where((path) => path.startsWith('/outer/toc/')), isEmpty);

    cutLastPage = false;
    await service.retryTask(book.bookUrl);
    await waitUntil(() => task.isCompleted && !service.isScheduling);
    expect(await db.chapterDao.getByBook(book.bookUrl), hasLength(3));
    expect(task.successCount, 3);
  });

  test('暫停全部等在途章節存好就能清快取，繼續不漏掉後加的範圍', () async {
    SharedPreferences.setMockInitialValues({});
    final service = DownloadService();
    await service.resumeRestoredDownloads();
    await waitUntil(() => !service.isScheduling);
    final book = Book(
      bookUrl: '$base/book/pause',
      origin: '$base/source/pause',
      name: '分段下載',
      isInBookshelf: true,
    );
    final chapters = [
      for (var i = 0; i < 10; i++)
        BookChapter(
          bookUrl: book.bookUrl,
          url: '$base/pause/$i',
          index: i,
          title: '第 $i 章',
        ),
    ];
    await db.bookDao.upsert(book);
    await db.bookSourceDao.upsert(_sourceOf(book, content: 'tag.p@text'));
    await db.chapterDao.insertChapters(chapters);
    final task = DownloadTask(
      bookUrl: book.bookUrl,
      bookName: book.name,
      endChapterUrl: chapters[7].url,
      totalCount: 8,
    );
    await db.downloadDao.upsert(task);
    service.tasks.add(task);
    final cache = await AppCache.get(cacheName: exploreCacheName);
    await cache.put('分類', 'a' * 65536);
    final cleaner = CacheCleaner(
      clearCoverCache: () async {},
      hasOpenBook: () => false,
    );
    Iterable<String> requests() =>
        arrived.where((path) => path.startsWith('/pause/'));
    final run = service.startDownloads();
    try {
      await waitUntil(() => requests().length == 5, '五章都已送出');
      expect(
        await service.addDownloadTask(
          book,
          [chapters.last],
          from: chapters.last,
          to: chapters.last,
        ),
        DownloadRequestOutcome.afterCurrentRun,
      );
      await service.togglePause();
      expect((await cleaner.measure()).categories, isNot(contains('發現頁快取')));
      pausedChapters.complete();
      await waitUntil(() => task.successCount == 5, '五章都已存好');
      await run.timeout(const Duration(seconds: 3));
      expect(service.activeTaskUrls, isEmpty);
      expect(service.isScheduling, isFalse);
      expect(service.isDownloading, isFalse);
      expect(requests(), hasLength(5));
      final stored = (await db.downloadDao.getAll()).singleWhere(
        (t) => t.bookUrl == book.bookUrl,
      );
      expect(stored.isWaiting, isTrue);
      expect(stored.successCount, 5);
      expect(stored.endChapterUrl, chapters[7].url);
      expect((await cleaner.clear()).freedBytes, greaterThanOrEqualTo(65536));
      expect(await cache.getAsString('分類'), isNull);
      await service.togglePause();
      await waitUntil(
        () => service.tasks.any(
          (t) =>
              t.bookUrl == book.bookUrl &&
              t.startChapterUrl == chapters.last.url &&
              t.isCompleted,
        ),
        '接著下載三章，再下載另外選的那一章',
      );
      expect(
        requests(),
        unorderedEquals([
          for (final i in [0, 1, 2, 3, 4, 5, 6, 7, 9]) '/pause/$i',
        ]),
      );
    } finally {
      if (!pausedChapters.isCompleted) pausedChapters.complete();
      await service.removeTask(book.bookUrl);
      if (service.isPaused) await service.togglePause();
      await waitUntil(() => !service.isScheduling);
    }
  });

  // 全部暫停、已送出的請求還沒回來時，從佇列刪掉它，這一輪也要能收尾。
  test('removing a download parked by pause-all ends its run so the book can '
      'be queued again', () async {
    final book = Book(
      bookUrl: '$base/book/paused',
      origin: '$base/source/paused',
      name: '暫停全部時刪掉的書',
      isInBookshelf: true,
    );
    final chapters = [
      for (var i = 0; i < 2; i++)
        BookChapter(
          url: '$base/stall/paused/$i',
          title: '第 $i 章',
          index: i,
          bookUrl: book.bookUrl,
        ),
    ];
    await getIt<BookSourceDao>().upsert(_sourceOf(book));
    await getIt<BookDao>().upsert(book);
    await getIt<ChapterDao>().insertChapters(chapters);
    final service = DownloadService();
    final task = DownloadTask(
      bookUrl: book.bookUrl,
      bookName: book.name,
      totalCount: chapters.length,
    );
    service.tasks.add(task);
    service.isDownloading = true;
    addTearDown(() async {
      service.isDownloading = false;
      service.tasks.removeWhere((t) => t.bookUrl == book.bookUrl);
      if (service.isPaused) await service.togglePause();
    });

    final run = service.processTask(task);
    await waitUntil(() => arrived.contains('/stall/paused/0'), '已經開始下載');
    await service.togglePause();
    await service.removeTask(book.bookUrl);

    await run.timeout(
      const Duration(seconds: 2),
      onTimeout: () => fail('刪掉後那一輪還在等「繼續全部」'),
    );
    expect(service.activeTaskUrls, isNot(contains(book.bookUrl)));
    await service.addDownloadTask(book, chapters);
    expect(
      service.tasks.where((t) => t.bookUrl == book.bookUrl && t.isWaiting),
      hasLength(1),
    );
  });

  // 刪掉後那一輪還在收尾（例如規則 JS 還在跑）時又要求下載同一本：等它
  // 收完再排，不能丟掉這次要求。
  test('queueing a book again while its removed run is still finishing '
      'waits for that run and then queues it', () async {
    final book = Book(
      bookUrl: '$base/book/finishing',
      origin: '$base/source/finishing',
      name: '刪掉後還在收尾的書',
      isInBookshelf: true,
    );
    final chapters = [
      BookChapter(
        url: '$base/stall/finishing',
        title: '一章',
        index: 0,
        bookUrl: book.bookUrl,
      ),
    ];
    final service = DownloadService();
    service.isPaused = true;
    addTearDown(() {
      service.isPaused = false;
      service.tasks.removeWhere((t) => t.bookUrl == book.bookUrl);
    });
    // 那一輪還沒結束：佔著這本書、但已不在佇列裡。
    service.beginTaskActivity(book.bookUrl);
    service.activeTaskUrls.add(book.bookUrl);

    var queued = false;
    final adding = service
        .addDownloadTask(book, chapters)
        .then((_) => queued = true);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(queued, isFalse, reason: '舊的那一輪還沒收完');

    service.activeTaskUrls.remove(book.bookUrl);
    service.completeTaskActivity(book.bookUrl);
    await adding.timeout(const Duration(seconds: 2));
    expect(
      service.tasks.where((t) => t.bookUrl == book.bookUrl && t.isWaiting),
      hasLength(1),
    );
  });

  // 還原備份時這本書正在下載：舊的那一輪不能在還原之後把備份裡的狀態蓋掉
  // （備份裡是暫停的，蓋成完成的話重開後書架自動下載會接著抓）。
  for (final replaceTask in [true, false]) {
    test(
      replaceTask ? '還原下載任務時保留備份的暫停與範圍' : '只還原書籍也要停住舊下載，保留這台的下載範圍',
      () async {
        final id = replaceTask ? 'restored' : 'book-only';
        SharedPreferences.setMockInitialValues({});
        final book = Book(
          bookUrl: '$base/book/$id',
          origin: '$base/source/$id',
          name: '還原時正在下載的書',
          isInBookshelf: true,
        );
        final chapters = [
          for (var i = 0; i < 2; i++)
            BookChapter(
              url: '$base/stall/$id/$i',
              title: '第 $i 章',
              index: i,
              bookUrl: book.bookUrl,
            ),
        ];
        await getIt<BookSourceDao>().upsert(_sourceOf(book));
        await getIt<BookDao>().upsert(book);
        await getIt<ChapterDao>().insertChapters(chapters);
        final service = DownloadService();
        final running = DownloadTask(
          bookUrl: book.bookUrl,
          bookName: book.name,
          totalCount: 1,
          startChapterUrl: chapters.first.url,
          endChapterUrl: chapters.first.url,
        );
        await db.downloadDao.upsert(running);
        service.tasks.add(running);
        service.isDownloading = true;
        addTearDown(() {
          service.isDownloading = false;
          service.tasks.removeWhere((t) => t.bookUrl == book.bookUrl);
        });
        final run = service.processTask(running);
        await waitUntil(() => arrived.contains('/stall/$id/0'), '卡住的請求');

        final archive = Archive();
        void add(String name, Object json) {
          final bytes = utf8.encode(jsonEncode(json));
          archive.addFile(ArchiveFile(name, bytes.length, bytes));
        }

        add('manifest.json', {'schemaVersion': db.schemaVersion});
        if (!replaceTask) {
          add('books.json', [book.toJson()]);
        } else {
          add('downloadTasks.json', [
            DownloadTask(
              bookUrl: book.bookUrl,
              bookName: book.name,
              totalCount: 2,
              status: DownloadTask.statusPaused,
            ).toJson(),
          ]);
        }
        final zip = File(
          '${(await Directory.systemTemp.createTemp('restore_running')).path}'
          '/backup.zip',
        );
        addTearDown(() => zip.parent.delete(recursive: true));
        await zip.writeAsBytes(ZipEncoder().encode(archive));

        await RestoreService().restoreFromZip(zip);
        await run.timeout(
          const Duration(seconds: 2),
          onTimeout: () => fail('還原後舊的那一輪還在跑'),
        );

        final stored = (await getIt<DownloadDao>().getAll()).singleWhere(
          (t) => t.bookUrl == book.bookUrl,
        );
        final status = replaceTask
            ? DownloadTask.statusPaused
            : DownloadTask.statusWaiting;
        expect(stored.status, status);
        expect(stored.totalCount, replaceTask ? 2 : 1);
        expect(stored.startChapterUrl, replaceTask ? null : chapters.first.url);
        final inMemory = service.tasks.singleWhere(
          (t) => t.bookUrl == book.bookUrl,
        );
        expect(inMemory.status, status);
        expect(inMemory.totalCount, replaceTask ? 2 : 1);
        expect(
          service.isTaskRetiring(book.bookUrl),
          isFalse,
          reason: '還原完要放行，不然按繼續也排不進下一輪',
        );
      },
    );
  }

  test('a chapter waiting to retry stops when cancelled', () async {
    final book = Book(
      bookUrl: '$base/book/retry',
      origin: '$base/source/retry',
      name: '書',
    );
    final chapter = BookChapter(
      url: '$base/retry',
      title: '一章',
      index: 0,
      bookUrl: book.bookUrl,
    );
    final contentService = _EmptyContentService();
    final pipeline = ChapterContentPreparationPipeline(
      book: book,
      contentStore: null,
      sourceDao: getIt<BookSourceDao>(),
      service: contentService,
      getSource: () => BookSource.fromJson({
        'bookSourceName': '空',
        'bookSourceUrl': book.origin,
      }),
      retryDelay: (_) => const Duration(minutes: 1),
    );
    final cancelToken = CancelToken();

    final prepared = pipeline.prepare(
      chapterIndex: 0,
      chapter: chapter,
      forceRefresh: true,
      maxAttempts: 3,
      cancelToken: cancelToken,
    );
    await waitUntil(() => contentService.calls == 1, '第一次抓正文');
    cancelToken.cancel();

    await expectLater(
      prepared.timeout(const Duration(seconds: 2)),
      throwsA(
        isA<DioException>().having(
          (e) => e.type,
          'type',
          DioExceptionType.cancel,
        ),
      ),
    );
    expect(contentService.calls, 1);
  });
}

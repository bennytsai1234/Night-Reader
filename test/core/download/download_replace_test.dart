// 書架要補整本、讀者同時重試、暫停或刪掉同一本：照按下的先後一件件做，每一件
// 都看當下的任務。舊的一輪不會把換上來的新任務記成完成，要補的整本也不漏掉。
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/download_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/download/download_service.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/download_task.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/device_network.dart';
import '../../support/settle_io.dart';

/// 每本書的第一章要等 [gate] 放行才回。
class _SlowFirstChapter extends FakeWebsite {
  _SlowFirstChapter() : super(html: '<p>正文</p>');

  final gate = Completer<void>();
  final List<String> fetched = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    fetched.add(options.uri.path);
    if (options.uri.path.endsWith('/0')) {
      await Future.any([gate.future, ?cancelFuture]);
    }
    return super.fetch(options, requestStream, cancelFuture);
  }
}

/// 存佇列順序時可以先卡住，別的讀寫照常。
class _HeldOrders extends DownloadDao {
  _HeldOrders(super.db);

  Completer<void>? hold;

  @override
  Future<void> saveOrder(List<String> bookUrls) async {
    await hold?.future;
    return super.saveOrder(bookUrls);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const origin = 'https://download.example';
  late Directory root;
  late AppDatabase db;
  late DownloadService service;
  late _HeldOrders orders;
  late _SlowFirstChapter site;
  late String url;
  var books = 0;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('download-replace-');
    AppStoragePaths.useRoots((
      documents: root.path,
      support: root.path,
      temporary: root.path,
    ));
    db = AppDatabase.forTesting(NativeDatabase.memory());
    registerDatabase(db);
    orders = _HeldOrders(db);
    getIt
      ..unregister<DownloadDao>()
      ..registerSingleton<DownloadDao>(orders);
    await db.bookSourceDao.upsert(
      BookSource.fromJson({
        'bookSourceName': '測試書源',
        'bookSourceUrl': origin,
        'ruleContent': {'content': 'tag.p@text'},
      }),
    );
    service = DownloadService();
    await service.resumeRestoredDownloads();
  });

  tearDownAll(() async {
    await db.close();
    await getIt.reset();
    await root.delete(recursive: true);
  });

  DownloadTask task(
    String url, {
    String? only,
    required int status,
    int order = 0,
  }) => DownloadTask(
    bookUrl: url,
    bookName: '書',
    startChapterUrl: only,
    endChapterUrl: only,
    status: status,
    totalCount: 1,
    errorCount: status == DownloadTask.statusFailed ? 1 : 0,
    sortOrder: order,
  );

  Future<void> queue(DownloadTask task) async {
    await db.downloadDao.upsert(task);
    service.tasks.add(task);
  }

  // 書架上有一本兩章的書，只選第一章的下載失敗了；佇列裡另有一本暫停的。
  setUp(() async {
    FakeDeviceNetwork();
    site = _SlowFirstChapter();
    await site.install();
    url = '$origin/${books++}';
    await db.bookDao.upsert(
      Book(bookUrl: url, name: '書', origin: origin, isInBookshelf: true),
    );
    await db.chapterDao.insertChapters([
      for (var i = 0; i < 2; i++)
        BookChapter(bookUrl: url, url: '$url/$i', title: '第$i章', index: i),
    ]);
    await queue(task(url, only: '$url/0', status: DownloadTask.statusFailed));
    await queue(
      task('$url/other', status: DownloadTask.statusPaused, order: 1),
    );
  });

  tearDown(() async {
    if (!site.gate.isCompleted) site.gate.complete();
    if (service.isPaused) await service.togglePause();
    for (final task in [...service.tasks]) {
      await service.removeTask(task.bookUrl);
    }
    await waitUntil(() => !service.isScheduling);
  });

  DownloadTask current() =>
      service.tasks.singleWhere((task) => task.bookUrl == url);

  Future<DownloadTask?> stored() async => (await db.downloadDao.getAll())
      .where((task) => task.bookUrl == url)
      .firstOrNull;

  (int, int, int, String?) progress(DownloadTask task) =>
      (task.status, task.successCount, task.totalCount, task.startChapterUrl);

  Future<Set<String>> chaptersStored() => db.readerChapterContentDao
      .getStoredChapterUrls(origin: origin, bookUrl: url);

  /// 磁碟和畫面一致；兩章同時抓，記成完成時一定都已存好。
  Future<void> expectHonest() async {
    expect(progress((await stored())!), progress(current()));
    if (current().isCompleted) {
      expect(await chaptersStored(), {'$url/0', '$url/1'});
    }
  }

  /// 佔住資料庫的寫入，並讓另一本書的換位置先排著；傳回放行的函式。
  Future<Future<void> Function()> holdOrder() async {
    final held = Completer<void>();
    final release = Completer<void>();
    final holding = db.transaction(() async {
      held.complete();
      await release.future;
    });
    await held.future;
    final moving = service.moveTask('$url/other', -1);
    return () async {
      release.complete();
      await holding;
      await moving;
    };
  }

  Future<bool> queueWholeBook(BookRevision revision) =>
      service.queueShelfDownload(
        revision: revision,
        removals: service.removalsOf(url),
        bookName: '書',
        totalCount: 2,
      );

  test('整本先排、重試後到：只留整本那一筆，兩章都抓到才算完成', () async {
    final revision = await db.bookDao.revisionOf(url);
    final release = await holdOrder();
    final whole = queueWholeBook(revision);
    final retry = service.retryTask(url);
    await release();
    await retry;
    expect(await whole, isTrue);

    await waitUntil(() => site.fetched.isNotEmpty, '第一章送出');
    await service.togglePause();
    site.gate.complete();
    await waitUntil(() => !service.isScheduling);
    await expectHonest();

    await service.togglePause();
    await waitUntil(() => current().isCompleted && !service.isScheduling);
    expect(progress((await stored())!), (
      DownloadTask.statusCompleted,
      2,
      2,
      null,
    ));
    expect(await chaptersStored(), {'$url/0', '$url/1'});
  });

  test('重試先到、整本後排：不換掉正要跑的那一筆', () async {
    final revision = await db.bookDao.revisionOf(url);
    final release = await holdOrder();
    final before = current();
    final retry = service.retryTask(url);
    final whole = queueWholeBook(revision);
    await release();
    await retry;
    expect(await whole, isFalse);
    expect(current(), same(before));
    site.gate.complete();
    await waitUntil(() => current().isCompleted && !service.isScheduling);
    expect(progress((await stored())!), (
      DownloadTask.statusCompleted,
      1,
      1,
      '$url/0',
    ));
  });

  test('書架抓到新章節要補整本時讀者按了重試，那一輪抓完接著補完整本', () async {
    final before = current();
    // 書架看過任務、還沒排進去的那一刻，讀者按了重試。
    final keeping = service.keepShelfBookDownloaded(url, hasNewChapters: true);
    await service.retryTask(url);
    await waitUntil(() => site.fetched.isNotEmpty, '第一章送出');
    await keeping;
    expect(current(), same(before));
    site.gate.complete();
    await waitUntil(
      () => current().startChapterUrl == null && current().isCompleted,
      '整本補完',
    );
    await waitUntil(() => !service.isScheduling);
    expect(progress((await stored())!), (
      DownloadTask.statusCompleted,
      2,
      2,
      null,
    ));
    expect(await chaptersStored(), {'$url/0', '$url/1'});
  });

  test('書架補整本時佇列正在存順序，這時按重試：不記成完成，整本照樣補完', () async {
    final saving = orders.hold = Completer<void>();
    final moving = service.moveTask('$url/other', -1);
    final keeping = service.keepShelfBookDownloaded(url, hasNewChapters: true);
    // 書架查完缺章、排在存順序後面。
    await Future<void>.delayed(const Duration(milliseconds: 200));
    final retry = service.retryTask(url);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    saving.complete();
    await Future.wait([moving, keeping, retry]);

    await waitUntil(() => site.fetched.isNotEmpty, '第一章送出');
    await service.togglePause();
    site.gate.complete();
    await waitUntil(() => !service.isScheduling);
    await expectHonest();

    await service.togglePause();
    await waitUntil(
      () =>
          current().startChapterUrl == null &&
          current().isCompleted &&
          !service.isScheduling,
      '整本補完',
    );
    expect(await chaptersStored(), {'$url/0', '$url/1'});
  });

  test('排整本的途中刪掉，清單與資料庫都沒有，復原後照舊', () async {
    final revision = await db.bookDao.revisionOf(url);
    final release = await holdOrder();
    final whole = queueWholeBook(revision);
    final removing = service.removeTask(url);
    await release();
    expect(await whole, isFalse);
    final removal = await removing;
    expect(service.tasks.where((task) => task.bookUrl == url), isEmpty);
    expect(await stored(), isNull);
    await service.restoreTask(removal!);
    expect(progress(current()), (DownloadTask.statusFailed, 0, 1, '$url/0'));
  });

  test('讀者連著要同一本的兩段：兩段都留著，不丟掉後面那段', () async {
    await service.removeTask(url);
    await service.togglePause();
    final book = (await db.bookDao.getByUrl(url))!;
    final chapters = await db.chapterDao.getByBook(url);
    Future<DownloadRequestOutcome> request(BookChapter chapter) =>
        service.addDownloadTask(book, [chapter], from: chapter, to: chapter);
    expect(await Future.wait([request(chapters[0]), request(chapters[1])]), [
      DownloadRequestOutcome.queued,
      DownloadRequestOutcome.afterCurrentRun,
    ]);
    expect(
      [for (final range in (await stored())!.pendingRanges) range.fromUrl],
      ['$url/1'],
    );
  });

  test('這一輪還沒跑完、任務已換成另一筆：晚到的結果不記到新的那筆', () async {
    final old = current();
    await service.retryTask(url);
    await waitUntil(() => site.fetched.isNotEmpty, '第一章送出');
    final fresh = task(url, status: DownloadTask.statusPaused)..totalCount = 2;
    await db.downloadDao.upsert(fresh);
    service.tasks[service.tasks.indexOf(old)] = fresh;
    site.gate.complete();
    await waitUntil(() => !service.isScheduling);
    expect(progress((await stored())!), (
      DownloadTask.statusPaused,
      0,
      2,
      null,
    ));
  });
}

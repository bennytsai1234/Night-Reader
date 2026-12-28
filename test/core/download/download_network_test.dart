import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/download/download_service.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/download_task.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/device_network.dart';
import '../../support/settle_io.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late DownloadService service;
  late FakeWebsite site;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    db = AppDatabase.forTesting(NativeDatabase.memory());
    registerDatabase(db);
    service = DownloadService();
    await service.resumeRestoredDownloads();
  });

  setUp(() async {
    site = FakeWebsite(html: '<p>正文內容</p>');
    await site.install();
  });

  tearDown(() async {
    for (final task in service.tasks.toList()) {
      await service.removeTask(task.bookUrl);
    }
    if (service.isPaused) await service.togglePause();
    await waitUntil(
      () => !service.isScheduling && service.activeTaskUrls.isEmpty,
    );
  });

  tearDownAll(() async {
    await db.close();
    await getIt.reset();
  });

  Future<DownloadTask> seed(
    String name, {
    int status = DownloadTask.statusWaiting,
  }) async {
    const origin = 'https://download.example';
    final book = Book(
      bookUrl: '$origin/$name',
      name: name,
      origin: origin,
      isInBookshelf: true,
    );
    await db.bookSourceDao.upsert(
      BookSource.fromJson({
        'bookSourceName': '測試書源',
        'bookSourceUrl': origin,
        'ruleContent': {'content': 'tag.p@text'},
      }),
    );
    await db.bookDao.upsert(book);
    await db.chapterDao.insertChapters([
      BookChapter(
        bookUrl: book.bookUrl,
        url: '${book.bookUrl}/1',
        title: '第一章',
        index: 0,
      ),
    ]);
    final task = DownloadTask(
      bookUrl: book.bookUrl,
      bookName: book.name,
      totalCount: 1,
      status: status,
      lastUpdateTime: DateTime.now().millisecondsSinceEpoch,
    );
    await db.downloadDao.upsert(task);
    service.tasks.add(task);
    return task;
  }

  test('平台沒有連線通知時，照原本方式下載', () async {
    final task = await seed('no-platform');
    await service.startDownloads();
    expect(task.isCompleted, isTrue);
    expect(site.requests, 1);
  });

  test('等待連線時手動暫停全部，手機連上也不會自行繼續', () async {
    final phone = FakeDeviceNetwork(online: false);
    final task = await seed('pause-all');
    await service.startDownloads();
    await phone.change(true);
    await service.togglePause();
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    expect(site.requests, 0);
    expect(service.isPaused, isTrue);
    expect(service.isScheduling, isFalse);
    expect(task.isWaiting, isTrue);
    await service.togglePause();
    await waitUntil(() => task.isCompleted && !service.isScheduling);
    expect(site.requests, 1);
  });

  test('手機沒有網路不發請求，連穩才續傳，跳過手動暫停和原來就失敗的任務', () async {
    final phone = FakeDeviceNetwork(online: false);
    final waiting = await seed('waiting');
    final paused = await seed('paused', status: DownloadTask.statusPaused);
    final failed = await seed('failed', status: DownloadTask.statusFailed);
    await service.startDownloads();
    expect(site.requests, 0);
    expect(waiting.isWaiting, isTrue);
    expect(service.isDownloading, isFalse);
    expect(service.activeTaskUrls, isEmpty);
    await phone.change(true);
    await phone.change(false);
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    expect(site.requests, 0);

    await phone.change(true);
    await waitUntil(() => waiting.isCompleted && !service.isScheduling);
    expect(site.requests, 1);
    expect(paused.isPaused, isTrue);
    expect(failed.isFailed, isTrue);
    await service.keepShelfBookDownloaded(failed.bookUrl);
    expect(failed.isFailed, isTrue);
    expect(site.requests, 1);
    expect(phone.calls, ['watch', 'unwatch']);
  });

  test('重試途中斷網會停止，等連上才接回，沒有耗完章節重試次數', () async {
    final phone = FakeDeviceNetwork();
    site.reachable = false;
    final task = await seed('interrupted');
    final run = service.startDownloads();
    await waitUntil(() => site.requests == 1);
    await phone.change(false);
    await run.timeout(const Duration(seconds: 4));
    expect(site.requests, 1);
    expect(task.isWaiting, isTrue);
    expect(task.errorCount, 0);
    expect(task.lastErrorReason, isNull);
    expect((await db.downloadDao.getAll()).single.isWaiting, isTrue);

    site.reachable = true;
    await phone.change(true);
    await waitUntil(() => task.isCompleted && !service.isScheduling);
    expect(site.requests, 2);
  });

  test('斷線時暫停沒能存下來，原本的任務仍能等到恢復', () async {
    final phone = FakeDeviceNetwork(online: false);
    final task = await seed('pause-failed');
    await service.startDownloads();
    await db.customStatement('PRAGMA query_only = ON');
    try {
      await expectLater(
        service.pauseTask(task.bookUrl),
        throwsA(isA<Exception>()),
      );
    } finally {
      await db.customStatement('PRAGMA query_only = OFF');
    }
    expect(task.isWaiting, isTrue);
    expect(phone.calls, ['watch']);
    await phone.change(true);
    await waitUntil(() => task.isCompleted && !service.isScheduling);
    expect(site.requests, 1);
  });

  test('等連線時刪掉或暫停的任務，網路回來不再開跑', () async {
    final phone = FakeDeviceNetwork(online: false);
    final deleted = await seed('remove');
    final paused = await seed('pause');
    await service.startDownloads();
    await service.removeTask(deleted.bookUrl);
    await service.pauseTask(paused.bookUrl);
    await service.waitForTaskIdle(paused.bookUrl);
    await phone.change(true);
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    expect(site.requests, 0);
    expect(service.tasks.single.isPaused, isTrue);
    expect(phone.calls, ['watch', 'unwatch']);
  });
}

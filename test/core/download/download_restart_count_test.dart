// 離線重開：佇列上已完成的章數照關掉前的顯示，連上網路、比對過已存的章節
// 才換成實際的數字（一章都沒有也照實寫）。
//
// 下載服務是單例，建立時才讀資料庫，所以獨立一個測試檔。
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
  const origin = 'https://download.example';

  test('離線重開仍是 1／2，連上後只補缺的那一章', () async {
    SharedPreferences.setMockInitialValues({});
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    registerDatabase(db);
    addTearDown(() async {
      await db.close();
      await getIt.reset();
    });
    await db.bookSourceDao.upsert(
      BookSource.fromJson({
        'bookSourceName': '測試書源',
        'bookSourceUrl': origin,
        'ruleContent': {'content': 'tag.p@text'},
      }),
    );
    // kept 有一章已存；gone 的正文在別處清掉了，記的數字是舊的。
    for (final name in ['kept', 'gone']) {
      final url = '$origin/$name';
      await db.bookDao.upsert(
        Book(bookUrl: url, name: name, origin: origin, isInBookshelf: true),
      );
      await db.chapterDao.insertChapters([
        for (var i = 0; i < 2; i++)
          BookChapter(bookUrl: url, url: '$url/$i', title: '第$i章', index: i),
      ]);
      await db.downloadDao.upsert(
        DownloadTask(
          bookUrl: url,
          bookName: name,
          totalCount: 2,
          successCount: 1,
          sortOrder: name == 'kept' ? 0 : 1,
          status: DownloadTask.statusDownloading,
        ),
      );
    }
    await db.readerChapterContentDao.saveContent(
      contentKey: '$origin/kept/0',
      origin: origin,
      bookUrl: '$origin/kept',
      chapterUrl: '$origin/kept/0',
      chapterIndex: 0,
      content: '已下載的正文',
      updatedAt: 1,
    );

    final phone = FakeDeviceNetwork(online: false);
    final site = FakeWebsite(html: '<p>正文內容</p>');
    await site.install();
    final service = DownloadService();
    await service.resumeRestoredDownloads();
    await waitUntil(() => !service.isScheduling);

    Future<List<(int, int, int)>> counts() async => [
      for (final task in await db.downloadDao.getAll())
        (task.status, task.successCount, task.totalCount),
    ];
    expect(site.requests, 0);
    expect(
      [for (final task in service.tasks) task.successCount],
      [1, 1],
      reason: '離線時還沒比對過，照關掉前的',
    );
    expect(await counts(), [
      (DownloadTask.statusWaiting, 1, 2),
      (DownloadTask.statusWaiting, 1, 2),
    ]);

    site.reachable = false;
    final seen = <int>{};
    service.addListener(() {
      final gone = service.tasks.last;
      if (gone.isDownloading) seen.add(gone.successCount);
    });
    await phone.change(true);
    await waitUntil(() => site.requests > 0);
    expect(service.tasks.first.successCount, 1);
    await waitUntil(() => seen.contains(0), 'gone 照實寫成零章');
    site.reachable = true;
    await waitUntil(
      () =>
          service.tasks.every((task) => task.isCompleted) &&
          !service.isScheduling,
    );
    expect(await counts(), [
      (DownloadTask.statusCompleted, 2, 2),
      (DownloadTask.statusCompleted, 2, 2),
    ]);
  });
}

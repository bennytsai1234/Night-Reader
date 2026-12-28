import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/download/download_service.dart';
import 'package:night_reader/core/models/download_task.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late File file;
  late AppDatabase db;
  late DownloadService service;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('download-writes-');
    file = File('${root.path}/queue.db');
    db = AppDatabase.forTesting(NativeDatabase(file));
    registerDatabase(db);
    service = DownloadService();
    await service.resumeRestoredDownloads();
    // 只核對佇列的寫回，不啟動下載。
    service.isDownloading = true;
  });

  tearDownAll(() async {
    service.isDownloading = false;
    await db.close();
    await getIt.reset();
    final reopened = AppDatabase.forTesting(NativeDatabase(file));
    try {
      // 關掉測試庫再開，已確認的暫停、刪除與重試結果都應該還在。
      expect(
        {
          for (final task in await reopened.downloadDao.getAll())
            task.bookUrl: (
              task.status,
              task.startChapterUrl,
              task.endChapterUrl,
            ),
        },
        {
          for (final task in service.tasks)
            task.bookUrl: (
              task.status,
              task.startChapterUrl,
              task.endChapterUrl,
            ),
        },
      );
    } finally {
      await reopened.close();
      await root.delete(recursive: true);
    }
  });

  Future<DownloadTask> seed(String name, int status) async {
    final task = DownloadTask(
      bookUrl: 'https://books.example/$name',
      bookName: name,
      startChapterUrl: 'https://books.example/$name/2',
      endChapterUrl: 'https://books.example/$name/4',
      status: status,
      totalCount: 3,
      successCount: status == DownloadTask.statusCompleted ? 3 : 1,
    );
    await db.downloadDao.upsert(task);
    service.tasks.add(task);
    return task;
  }

  test('清除只計入真的移掉的完成紀錄，正文和同書新排的範圍都還在', () async {
    final done = await seed('done', DownloadTask.statusCompleted);
    final old = await seed('replaced', DownloadTask.statusCompleted);
    final chapter = done.startChapterUrl!;
    const origin = 'https://books.example';
    await db.readerChapterContentDao.saveContent(
      contentKey: chapter,
      origin: origin,
      bookUrl: done.bookUrl,
      chapterUrl: chapter,
      chapterIndex: 2,
      content: '已下載的正文',
      updatedAt: 1,
    );
    // 下一段先寫入，清單還沒收到更新。
    final next = DownloadTask(
      bookUrl: old.bookUrl,
      bookName: old.bookName,
      startChapterUrl: '${old.bookUrl}/8',
      endChapterUrl: '${old.bookUrl}/9',
    );
    await db.downloadDao.upsert(next);
    expect(await service.clearCompleted(), 1);
    expect(service.tasks, isNot(contains(done)));
    final saved = await db.downloadDao.getAll();
    expect(saved.where((t) => t.bookUrl == done.bookUrl), isEmpty);
    expect(
      saved.singleWhere((t) => t.bookUrl == old.bookUrl).toJson(),
      next.toJson(),
    );
    expect(
      await db.readerChapterContentDao.getStoredChapterUrls(
        origin: origin,
        bookUrl: done.bookUrl,
      ),
      contains(chapter),
    );
    service.tasks[service.tasks.indexOf(old)] = next;
  });

  test('換源沒成功又暫時寫不進去，交還原本的下載任務時不會拋出未處理錯誤', () async {
    final task = await seed('release', DownloadTask.statusDownloading);
    final release = await service.holdBooks([task.bookUrl]);
    await db.customStatement('PRAGMA query_only = ON');
    try {
      release();
      final saved = await db.downloadDao.getAll();
      expect(
        saved.singleWhere((t) => t.bookUrl == task.bookUrl).isDownloading,
        isTrue,
      );
      expect(task.isWaiting, isTrue);
    } finally {
      await db.customStatement('PRAGMA query_only = OFF');
    }
    await service.pauseTask(task.bookUrl);
    expect(task.isPaused, isTrue);
  });

  test('暫停寫入時再繼續和刪除，依次存好才給復原，放回最後的狀態', () async {
    final task = await seed('delayed', DownloadTask.statusWaiting);
    final locked = Completer<void>();
    final release = Completer<void>();
    final blocking = db.transaction(() async {
      await db.downloadDao.getAll();
      locked.complete();
      await release.future;
    });
    await locked.future;
    final pausing = service.pauseTask(task.bookUrl);
    final resuming = service.resumeTask(task.bookUrl);
    final deleting = service.removeTask(task.bookUrl);
    try {
      await pumpEventQueue();
      expect(service.tasks, contains(task));
      expect(task.isPaused, isTrue);
    } finally {
      release.complete();
    }
    await Future.wait([blocking, pausing, resuming]);
    final removal = (await deleting)!;
    expect(service.tasks, isNot(contains(task)));
    expect(removal.task.isWaiting, isTrue);
    await service.restoreTask(removal);
    expect(
      service.tasks.singleWhere((t) => t.bookUrl == task.bookUrl).isWaiting,
      isTrue,
    );
  });

  test('復原寫入失敗不會留下只在畫面上的下載，恢復後能再次復原', () async {
    final task = await seed('undo', DownloadTask.statusPaused);
    final removal = (await service.removeTask(task.bookUrl))!;
    await db.customStatement('PRAGMA query_only = ON');
    try {
      await expectLater(
        service.restoreTask(removal),
        throwsA(isA<Exception>()),
      );
    } finally {
      await db.customStatement('PRAGMA query_only = OFF');
    }
    expect(service.tasks.where((t) => t.bookUrl == task.bookUrl), isEmpty);
    await service.restoreTask(removal);
    expect(
      (await db.downloadDao.getAll())
          .singleWhere((t) => t.bookUrl == task.bookUrl)
          .isPaused,
      isTrue,
    );
  });

  for (final action in ['暫停', '刪除', '繼續', '重試']) {
    test('$action沒存成時保留原本的任務，能再試一次', () async {
      final task = await seed(action, switch (action) {
        '繼續' => DownloadTask.statusPaused,
        '重試' => DownloadTask.statusFailed,
        _ => DownloadTask.statusWaiting,
      });
      final url = task.bookUrl;
      if (task.isFailed) {
        task.errorCount = 2;
        task.setFailure(reason: '無法連線', message: '稍後再試');
        await db.downloadDao.upsert(task);
      }
      final original = task.toJson();
      Future<void> change() => switch (action) {
        '暫停' => service.pauseTask(url),
        '刪除' => service.removeTask(url),
        '繼續' => service.resumeTask(url),
        _ => service.retryTask(url),
      };

      await db.customStatement('PRAGMA query_only = ON');
      try {
        await expectLater(change(), throwsA(isA<Exception>()));
      } finally {
        await db.customStatement('PRAGMA query_only = OFF');
      }
      expect(
        service.tasks.singleWhere((t) => t.bookUrl == url).toJson(),
        original,
      );
      expect(
        (await db.downloadDao.getAll())
            .singleWhere((t) => t.bookUrl == url)
            .toJson(),
        original,
      );
      await change();
      final stored = (await db.downloadDao.getAll()).where(
        (t) => t.bookUrl == url,
      );
      if (action == '刪除') {
        expect(stored, isEmpty);
        expect(service.tasks, isNot(contains(task)));
      } else {
        expect(
          stored.single.status,
          action == '暫停'
              ? DownloadTask.statusPaused
              : DownloadTask.statusWaiting,
        );
        expect(stored.single.status, task.status);
        expect(stored.single.startChapterUrl, original['startChapterUrl']);
        expect(stored.single.endChapterUrl, original['endChapterUrl']);
        expect(stored.single.successCount, action == '重試' ? 0 : 1);
        expect(stored.single.lastErrorMessage, isNull);
      }
    });
  }
}

// 開 App 才讀一次下載清單，這裡需要全新的下載服務。
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/download/download_service.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/download_task.dart';
import 'package:night_reader/core/storage/book_storage_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('開啟時寫不進去，恢復後共用同一次重讀，也能再移出另一本書', () async {
    SharedPreferences.setMockInitialValues({
      PreferKey.downloadsPausedAll: true,
    });
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    registerDatabase(db);
    addTearDown(() async {
      await db.close();
      await getIt.reset();
    });
    const url = 'https://books.example/downloading';
    const other = 'https://books.example/other';
    for (final address in [url, other]) {
      await db.bookDao.upsert(
        Book(
          bookUrl: address,
          name: '測試書',
          origin: 'https://books.example',
          isInBookshelf: true,
        ),
      );
    }
    await db.downloadDao.upsert(
      DownloadTask(
        bookUrl: url,
        bookName: '上次下載到一半',
        status: DownloadTask.statusDownloading,
        startChapterUrl: '$url/2',
        endChapterUrl: '$url/4',
      ),
    );

    await db.customStatement('PRAGMA query_only = ON');
    final service = DownloadService();
    await expectLater(
      service.resumeRestoredDownloads(),
      throwsA(isA<Exception>()),
    );
    expect((await db.downloadDao.getAll()).single.isDownloading, isTrue);

    await db.customStatement('PRAGMA query_only = OFF');
    await db.downloadDao.updateProgress(url, successCount: 1);
    final loads = <DownloadTask>{};
    service.addListener(() {
      loads.addAll(service.tasks);
    });
    await Future.wait([
      service.resumeRestoredDownloads(),
      service.resumeRestoredDownloads(),
      BookStorageService().removeFromShelf(() => other),
    ]);
    expect(loads, hasLength(1));
    expect(await db.bookDao.getByUrl(other), isNull);
    expect(service.isPaused, isTrue);
    final task = service.tasks.single;
    expect(task.isWaiting, isTrue);
    expect(task.startChapterUrl, '$url/2');
    expect(task.endChapterUrl, '$url/4');
    expect(task.successCount, 1);
    expect((await db.downloadDao.getAll()).single.isWaiting, isTrue);
  });
}

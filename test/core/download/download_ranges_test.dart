import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/backup/backup_service.dart';
import 'package:night_reader/core/backup/restore_service.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/constant/source_type.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/download/download_service.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/download_task.dart';
import 'package:night_reader/core/network/network_service.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const url = 'https://books.example/audio';
  const later = [
    (fromUrl: '$url/6', toUrl: '$url/7', totalCount: 2),
    (fromUrl: '$url/9', toUrl: '$url/9', totalCount: 1),
    (fromUrl: '$url/12', toUrl: '$url/13', totalCount: 2),
  ];

  DownloadTask finished() => DownloadTask(
    bookUrl: url,
    bookName: '分段下載',
    startChapterUrl: '$url/2',
    endChapterUrl: '$url/3',
    totalCount: 2,
    status: DownloadTask.statusCompleted,
    sortOrder: 7,
    pendingRanges: later,
  );

  test('上一段已完成、下一段尚未開始就關掉，重開或還原兩次都按原選取接著排', () async {
    SharedPreferences.setMockInitialValues({
      PreferKey.downloadsPausedAll: true,
    });
    PackageInfo.setMockInitialValues(
      appName: '夜讀',
      packageName: 'com.inkpage.reader',
      version: '0.4.6',
      buildNumber: '1',
      buildSignature: '',
    );
    await NetworkService().init(ephemeral: true);
    final root = await Directory.systemTemp.createTemp('download-ranges-');
    final file = File('${root.path}/queue.db');
    var db = AppDatabase.forTesting(NativeDatabase(file));
    addTearDown(() async {
      await getIt.reset();
      await db.close();
      await root.delete(recursive: true);
    });
    await db.bookDao.upsert(
      Book(
        bookUrl: url,
        name: '分段下載',
        origin: 'https://books.example',
        type: SourceType.audio,
        isInBookshelf: true,
      ),
    );
    await db.downloadDao.upsert(finished());
    expect(await db.downloadDao.deleteCompleted([url]), isEmpty);
    await db.close();

    db = AppDatabase.forTesting(NativeDatabase(file));
    registerDatabase(db);
    final service = DownloadService();
    await service.resumeRestoredDownloads();
    final resumed = service.tasks.single;
    expect(resumed.isWaiting, isTrue);
    expect(resumed.sortOrder, 7);
    expect(resumed.startChapterUrl, '$url/6');
    expect(resumed.endChapterUrl, '$url/7');
    expect(resumed.pendingRanges, later.skip(1));
    await service.pauseTask(url);
    final zip = (await BackupService().createBackupZip())!;
    addTearDown(() async {
      if (await zip.exists()) await zip.delete();
    });
    await service.removeTask(url);
    expect(await db.downloadDao.getAll(), isEmpty);
    for (var i = 0; i < 2; i++) {
      final result = await RestoreService().restoreFromZip(zip);
      expect(result.failedFiles, isEmpty);
      expect(result.invalidArchive, isFalse);
      for (final task in [
        service.tasks.single,
        (await db.downloadDao.getAll()).single,
      ]) {
        expect(task.isPaused, isTrue);
        expect(task.startChapterUrl, '$url/6');
        expect(task.endChapterUrl, '$url/7');
        expect(task.pendingRanges, later.skip(1));
      }
    }
    final failed = finished()
      ..status = DownloadTask.statusFailed
      ..setFailure(reason: '離線', message: '網路中斷')
      ..errorCount = 1;
    await db.downloadDao.upsert(failed);
    final interrupted = (await BackupService().createBackupZip())!;
    addTearDown(() async {
      if (await interrupted.exists()) await interrupted.delete();
    });
    await service.removeTask(url);
    final restored = await RestoreService().restoreFromZip(interrupted);
    expect(restored.failedFiles, isEmpty);
    expect(service.tasks.single.toJson(), failed.toJson());
    expect((await db.downloadDao.getAll()).single.toJson(), failed.toJson());
    await service.removeTask(url);
    final leftovers = await db
        .customSelect('SELECT * FROM download_ranges')
        .get();
    expect(leftovers, isEmpty);
  });

  test('還原寫到一半失敗，整筆退回原來的佇列，不會只剩下一段', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await db.downloadDao.upsert(finished());
    await db.customStatement('''
      CREATE TRIGGER fail_second BEFORE INSERT ON download_ranges
      WHEN NEW.position = 1 BEGIN SELECT RAISE(ABORT, 'no space'); END
    ''');
    await expectLater(
      db.downloadDao.upsert(finished().nextRange()),
      throwsA(anything),
    );
    expect(
      (await db.downloadDao.getAll()).single.toJson(),
      finished().toJson(),
    );
  });

  test('交接後追加仍放最後，舊任務不能消耗新任務的選取或重建已移除任務', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final dao = db.downloadDao;
    final first = finished();
    await dao.upsert(first);
    final second = await dao.advance(first);
    expect(await dao.appendRange(second, later.first), isTrue);
    final current = (await dao.getAll()).single;
    expect(current.pendingRanges, [...later.skip(1), later.first]);
    final other = DownloadTask(
      bookUrl: url,
      bookName: '已替換',
      pendingRanges: later,
    );
    await dao.upsert(other);
    await expectLater(dao.advance(first), throwsStateError);
    expect((await dao.getAll()).single.toJson(), other.toJson());
    await dao.deleteByUrl(url);
    await expectLater(dao.advance(other), throwsStateError);
    expect(await dao.appendRange(other, later.first), isFalse);
    expect(await dao.getAll(), isEmpty);
  });

  test('舊版備份不會多出其他範圍，缺欄的選取不會變成下載整本', () {
    final json = finished().toJson()..remove('pendingRanges');
    expect(DownloadTask.fromJson(json).pendingRanges, isEmpty);
    json['pendingRanges'] = [
      {'totalCount': 1},
    ];
    expect(() => DownloadTask.fromJson(json), throwsFormatException);
  });
}

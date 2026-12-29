// 下載進度存進資料庫的時機：正常下載途中兩秒存一次，暫停、斷線、失敗與完成
// 當場把最新的章數和狀態一起存，刪掉的任務不會被晚到的寫入改到。
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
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

/// 最後一章要等 [gate] 放行才回。
class _SlowLastChapter extends FakeWebsite {
  _SlowLastChapter() : super(html: '<p>正文</p>');

  final gate = Completer<void>();

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (options.uri.path.endsWith('/slow')) {
      await Future.any([gate.future, ?cancelFuture]);
    }
    return super.fetch(options, requestStream, cancelFuture);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const origin = 'https://download.example';
  late Directory root;
  late AppDatabase db;
  late DownloadService service;
  late FakeDeviceNetwork phone;
  late _SlowLastChapter site;
  late DownloadTask task;
  late Future<void> run;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('download-progress-');
    db = AppDatabase.forTesting(NativeDatabase.memory());
    registerDatabase(db);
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

  /// 開始下載一本 [quick] 章很快、最後一章等 [site] 放行的書，等快的都抓完。
  Future<void> start(String name, {int quick = 1}) async {
    phone = FakeDeviceNetwork();
    site = _SlowLastChapter();
    await site.install();
    final url = '$origin/$name';
    await db.bookDao.upsert(
      Book(bookUrl: url, name: name, origin: origin, isInBookshelf: true),
    );
    await db.chapterDao.insertChapters([
      for (var i = 0; i <= quick; i++)
        BookChapter(
          bookUrl: url,
          url: i < quick ? '$url/$i' : '$url/slow',
          title: '第$i章',
          index: i,
        ),
    ]);
    task = DownloadTask(bookUrl: url, bookName: name, totalCount: quick + 1);
    await db.downloadDao.upsert(task);
    service.tasks.add(task);
    run = service.startDownloads();
    addTearDown(() async {
      if (!site.gate.isCompleted) site.gate.complete();
      if (service.isPaused) await service.togglePause();
      await service.removeTask(url);
      await waitUntil(() => !service.isScheduling);
    });
    await waitUntil(() => task.successCount == quick, '快的都抓完');
  }

  Future<(int, int, int)?> stored() async {
    final row = (await db.downloadDao.getAll())
        .where((row) => row.bookUrl == task.bookUrl)
        .firstOrNull;
    return row == null ? null : (row.status, row.successCount, row.totalCount);
  }

  /// App 這一刻被關掉，重開讀到的那一列。
  Future<(int, int, int, bool)> afterRestart() async {
    final file = File('${root.path}/${task.bookName}.db');
    await db.customStatement("VACUUM INTO '${file.path}'");
    final reopened = AppDatabase.forTesting(NativeDatabase(file));
    try {
      final row = (await reopened.downloadDao.getAll()).singleWhere(
        (row) => row.bookUrl == task.bookUrl,
      );
      return (
        row.status,
        row.successCount,
        row.totalCount,
        service.canRetry(row),
      );
    } finally {
      await reopened.close();
    }
  }

  test('抓完一章就按暫停、馬上關掉，重開是 1／2；收尾的那章也存好', () async {
    await start('pause');
    await service.pauseTask(task.bookUrl);
    expect(await afterRestart(), (DownloadTask.statusPaused, 1, 2, false));
    site.gate.complete();
    await run;
    expect(await stored(), (DownloadTask.statusPaused, 2, 2));
  });

  test('暫停全部、馬上關掉，重開也是 1／2', () async {
    await start('pause-all');
    await service.togglePause();
    expect(await afterRestart(), (DownloadTask.statusDownloading, 1, 2, false));
    site.gate.complete();
    await run;
    expect(task.successCount, 2);
    expect(await stored(), (task.status, 2, 2));
  });

  test('暫停全部：資料庫正忙時等進度存好才完成，慢的那章不等', () async {
    await start('busy');
    final held = Completer<void>();
    final release = Completer<void>();
    final holding = db.transaction(() async {
      held.complete();
      await release.future;
    });
    await held.future;
    var saved = false;
    final pausing = service.togglePause().then((_) => saved = true);
    expect(service.isPaused, isTrue, reason: '馬上停住');
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(saved, isFalse, reason: '進度還沒存進去');
    release.complete();
    await holding;
    await pausing;
    expect(service.activeTaskUrls, isNotEmpty, reason: '慢的那章還沒回來');
    expect(await afterRestart(), (DownloadTask.statusDownloading, 1, 2, false));
  });

  test('暫停全部：進度寫不進去時回報失敗、照樣停著，重試只補存', () async {
    await start('reject');
    await db.customStatement('''
      CREATE TRIGGER reject_pause BEFORE UPDATE OF successCount
      ON download_tasks BEGIN SELECT RAISE(ABORT, 'blocked'); END
    ''');
    await expectLater(service.togglePause(), throwsA(isA<Exception>()));
    expect(service.isPaused, isTrue);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(PreferKey.downloadsPausedAll), isTrue);
    expect((await stored())!.$2, 0);

    // 慢的那章這時回來，這一輪收尾也寫不進去；補存時連同失敗狀態一起寫回。
    site.gate.complete();
    await run;
    expect((await stored())!.$2, 0);
    await db.customStatement('DROP TRIGGER reject_pause');
    await service.savePausedAll();
    expect(service.isPaused, isTrue, reason: '重試不切換開關');
    expect(prefs.getBool(PreferKey.downloadsPausedAll), isTrue);
    expect(service.canRetry(task), isTrue);
    expect(await afterRestart(), (DownloadTask.statusFailed, 2, 2, true));
  });

  test('暫停全部沒存好、任務已刪掉重排，重試不寫到新任務', () async {
    await start('replaced');
    await db.customStatement('''
      CREATE TRIGGER reject_pause BEFORE UPDATE OF successCount
      ON download_tasks BEGIN SELECT RAISE(ABORT, 'blocked'); END
    ''');
    await expectLater(service.togglePause(), throwsA(isA<Exception>()));
    await db.customStatement('DROP TRIGGER reject_pause');
    await service.removeTask(task.bookUrl);
    final fresh = DownloadTask(
      bookUrl: task.bookUrl,
      bookName: task.bookName,
      status: DownloadTask.statusPaused,
      totalCount: 5,
    );
    await db.downloadDao.upsert(fresh);
    service.tasks.add(fresh);
    await service.savePausedAll();
    expect(await stored(), (DownloadTask.statusPaused, 0, 5));
  });

  test('暫停全部後馬上繼續：設定停在繼續，兩章都抓完', () async {
    await start('quick');
    await Future.wait([service.togglePause(), service.togglePause()]);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(PreferKey.downloadsPausedAll), isFalse);
    site.gate.complete();
    await waitUntil(() => task.isCompleted && !service.isScheduling);
    expect(await stored(), (DownloadTask.statusCompleted, 2, 2));
  });

  test('斷線停下時，章數和排隊一起存', () async {
    await start('offline');
    await phone.change(false);
    await waitUntil(() => service.activeTaskUrls.isEmpty);
    expect(await stored(), (DownloadTask.statusWaiting, 1, 2));
  });

  test('有一章失敗，章數、失敗數與原因和狀態一起存', () async {
    await start('failed');
    site
      ..reachable = false
      ..gate.complete();
    // 連不上的那一章照規則重試完才算失敗，要好幾秒。
    final waited = Stopwatch()..start();
    while (!task.isFailed || service.isScheduling) {
      if (waited.elapsed > const Duration(seconds: 25)) fail('還沒記成失敗');
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    final row = (await db.downloadDao.getAll()).single;
    expect(
      (row.status, row.successCount, row.errorCount),
      (DownloadTask.statusFailed, 1, 1),
    );
    expect(row.lastErrorReason, isNotEmpty);
    expect(row.lastErrorChapterIndex, 1);
  });

  test('正常下載時兩秒內的章節併成一筆', () async {
    await db.customStatement('CREATE TABLE writes (success INTEGER)');
    await db.customStatement('''
      CREATE TRIGGER count_writes AFTER UPDATE OF successCount
      ON download_tasks BEGIN INSERT INTO writes VALUES (NEW.successCount); END
    ''');
    await start('steady', quick: 30);
    while ((await stored())?.$2 != 30) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    site.gate.complete();
    await run;
    await db.customStatement('DROP TRIGGER count_writes');
    expect(await stored(), (DownloadTask.statusCompleted, 31, 31));
    final writes = await db.customSelect('SELECT success FROM writes').get();
    // 比對完已存的、途中一到兩筆（機器慢時）、完成。
    expect(writes.length, inInclusiveRange(3, 5));
  });

  test('刪掉後馬上重排同一本，舊的那一輪不會寫到新任務', () async {
    await start('again');
    await service.removeTask(task.bookUrl);
    final fresh = DownloadTask(
      bookUrl: task.bookUrl,
      bookName: task.bookName,
      status: DownloadTask.statusPaused,
      totalCount: 2,
    );
    await db.downloadDao.upsert(fresh);
    service.tasks.add(fresh);
    site.gate.complete();
    await run;
    await Future<void>.delayed(const Duration(milliseconds: 2200));
    expect(await stored(), (DownloadTask.statusPaused, 0, 2));
    await service.removeTask(task.bookUrl);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(await stored(), isNull);
  });

  test('進度寫不進去時記為失敗，名額放得掉，之後還能重試', () async {
    await start('disk-full');
    await db.customStatement('''
      CREATE TRIGGER reject_progress BEFORE UPDATE OF successCount
      ON download_tasks WHEN NEW.successCount = 2
      BEGIN SELECT RAISE(ABORT, 'blocked'); END
    ''');
    site.gate.complete();
    await waitUntil(() => task.isFailed && !service.isScheduling);
    expect(service.activeTaskUrls, isEmpty);
    await db.customStatement('DROP TRIGGER reject_progress');
    await service.retryTask(task.bookUrl);
    await waitUntil(() => task.isCompleted && !service.isScheduling);
    expect(await stored(), (DownloadTask.statusCompleted, 2, 2));
  });
}

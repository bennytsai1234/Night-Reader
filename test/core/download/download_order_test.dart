// 下載佇列換順序：先存好才換，存不進去時清單與資料庫都照舊；存的途中新增、
// 刪除或復原的任務照當下的樣子。
import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/download/download_service.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/download_task.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late DownloadService service;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    db = AppDatabase.forTesting(NativeDatabase.memory());
    registerDatabase(db);
    service = DownloadService();
    await service.resumeRestoredDownloads();
    // 只核對順序，不啟動下載。
    service.isDownloading = true;
  });

  tearDownAll(() async {
    service.isDownloading = false;
    await db.close();
    await getIt.reset();
  });

  String url(String name) => 'https://queue.example/$name';

  setUp(() async {
    for (final (i, name) in ['A', 'B', 'C'].indexed) {
      final task = DownloadTask(
        bookName: name,
        bookUrl: url(name),
        status: DownloadTask.statusPaused,
        sortOrder: i,
      );
      await db.downloadDao.upsert(task);
      service.tasks.add(task);
    }
  });

  tearDown(() async {
    for (final task in service.tasks.toList()) {
      await service.removeTask(task.bookUrl);
    }
  });

  String shown() => service.tasks.map((task) => task.bookName).join();
  Future<String> stored() async =>
      (await db.downloadDao.getAll()).map((task) => task.bookName).join();

  test('存不進去時清單與資料庫都照舊，錯誤交給呼叫的人，之後還能再排', () async {
    await db.customStatement('PRAGMA query_only = ON');
    try {
      await expectLater(
        service.moveTask(url('C'), -2),
        throwsA(isA<Exception>()),
      );
    } finally {
      await db.customStatement('PRAGMA query_only = OFF');
    }
    expect(shown(), 'ABC');
    expect(await stored(), 'ABC');
    await service.moveTask(url('C'), -2);
    expect(shown(), 'CAB');
    expect(await stored(), 'CAB');
  });

  /// 佔著資料庫的寫入，讓後面的排序停在「還沒存好」。
  Future<void Function()> holdDatabase() async {
    final locked = Completer<void>();
    final release = Completer<void>();
    unawaited(
      db.transaction(() async {
        locked.complete();
        await release.future;
      }),
    );
    await locked.future;
    return release.complete;
  }

  test('連按兩次上移，第二次接著第一次的結果排', () async {
    final release = await holdDatabase();
    final moves = [
      service.moveTask(url('C'), -1),
      service.moveTask(url('C'), -1),
    ];
    release();
    await Future.wait(moves);
    expect(shown(), 'CAB');
    expect(await stored(), 'CAB');
  });

  for (final writable in [true, false]) {
    test('存的途中刪掉 A、加入 D，${writable ? '存好' : '存失敗'}後都照當下的', () async {
      final book = Book(bookUrl: url('D'), name: 'D', origin: 'local');
      if (!writable) {
        await db.customStatement('''
          CREATE TRIGGER reject_order BEFORE UPDATE OF sortOrder
          ON download_tasks BEGIN SELECT RAISE(ABORT, 'blocked'); END
        ''');
      }
      final release = await holdDatabase();
      final moving = service.moveTask(url('C'), -2);
      final failed = moving.then((_) => false, onError: (Object _) => true);
      final removing = service.removeTask(url('A'));
      final adding = service.addDownloadTask(book, [
        BookChapter(bookUrl: book.bookUrl, url: '${book.bookUrl}/1'),
      ]);
      release();
      expect(await failed, !writable);
      final removal = await removing;
      await adding;
      if (!writable) await db.customStatement('DROP TRIGGER reject_order');
      expect(shown(), writable ? 'CBD' : 'BCD');
      expect(await stored(), shown());
      expect(removal, isNotNull);
    });
  }

  test('存的途中復原刪掉的任務，兩件事都算數', () async {
    final removal = (await service.removeTask(url('A')))!;
    final release = await holdDatabase();
    final moving = service.moveTask(url('C'), -1);
    final restoring = service.restoreTask(removal);
    release();
    await Future.wait([moving, restoring]);
    expect(shown(), 'ACB');
    expect(await stored(), 'ACB');
    expect([for (final task in service.tasks) task.sortOrder], [0, 1, 2]);
  });

  test('換順序只寫位置變了的任務', () async {
    await db.customStatement('CREATE TABLE written (url TEXT)');
    await db.customStatement('''
      CREATE TRIGGER log_order AFTER UPDATE OF sortOrder ON download_tasks
      BEGIN INSERT INTO written VALUES (NEW.bookUrl); END
    ''');
    await service.moveTask(url('C'), -1);
    final written = await db.customSelect('SELECT url FROM written').get();
    await db.customStatement('DROP TRIGGER log_order');
    expect(shown(), 'ACB');
    expect(
      {for (final row in written) row.read<String>('url')},
      {url('B'), url('C')},
    );
  });
}

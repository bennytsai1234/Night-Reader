import 'dart:io';

import 'package:drift/drift.dart'
    show
        OpeningDetails,
        QueryExecutor,
        QueryExecutorUser,
        Variable,
        driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_group_dao.dart';
import 'package:night_reader/core/models/book/book_group.dart';

/// 升到 schema 24：讀者自己的分組各補一個同步用的識別碼（ADR 0039），
/// Legado 的固定分組不補；其他欄位與書的分組位元遮罩不變。舊版程式把版號
/// 標回 23、欄位還在時再跑一次不出錯，已經有的識別碼不覆寫。
void main() {
  // 同一個檔案先後開好幾次（建好、標回舊版重開），是刻意的。
  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);

  test('upgrading to schema 24 gives reader groups distinct sync ids and '
      'keeps everything else', () async {
    final dir = await Directory.systemTemp.createTemp('nr-book-group-sync-id');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/app.db');
    const bookUrl = 'https://a.example/甲';
    const mask = 1 | 2 | BookGroup.idHighestBit;

    final db = AppDatabase.forTesting(
      NativeDatabase(
        file,
        setup: (raw) {
          // schema 23 的 book_groups：還沒有 syncId。
          raw.execute('''
            CREATE TABLE "book_groups" (
              "groupId" INTEGER NOT NULL,
              "groupName" TEXT NOT NULL,
              "order" INTEGER NOT NULL DEFAULT 0,
              "show" INTEGER NOT NULL DEFAULT 1 CHECK ("show" IN (0, 1)),
              "coverPath" TEXT NULL,
              "enableRefresh" INTEGER NOT NULL DEFAULT 1
                CHECK ("enableRefresh" IN (0, 1)),
              "bookSort" INTEGER NOT NULL DEFAULT 0,
              PRIMARY KEY ("groupId")
            )''');
          raw.execute(
            'INSERT INTO book_groups '
            '(groupId, groupName, "order", show, coverPath, enableRefresh, '
            'bookSort) VALUES '
            "(1, '武俠', 2, 1, '/covers/1.jpg', 0, 7), "
            "(2, '科幻', 0, 1, NULL, 1, -1), "
            "(${BookGroup.idHighestBit}, '第六十四組', 1, 0, '/covers/64.jpg', 1, 3), "
            "(-1, '全部', 0, 1, NULL, 1, 0), "
            "(-2, '本地', 0, 1, NULL, 1, 0)",
          );
          raw.execute(
            'CREATE TABLE "books" ('
            '"bookUrl" TEXT NOT NULL PRIMARY KEY, '
            '"group" INTEGER NOT NULL DEFAULT 0)',
          );
          raw.execute(
            'INSERT INTO books (bookUrl, "group") '
            "VALUES ('$bookUrl', $mask)",
          );
          raw.execute('PRAGMA user_version = 23');
        },
      ),
    );
    final dao = BookGroupDao(db);
    final groups = await dao.getAll();
    BookGroup byId(int id) => groups.firstWhere((group) => group.groupId == id);

    final userIds = [1, 2, BookGroup.idHighestBit];
    final syncIds = {for (final id in userIds) byId(id).syncId};
    expect(syncIds, hasLength(3), reason: '讀者分組各有不同的識別碼');
    expect(syncIds, everyElement(isNotNull));
    expect(syncIds, everyElement(isNotEmpty));
    expect(byId(BookGroup.idAll).syncId, isNull, reason: 'Legado 固定分組不補');
    expect(byId(BookGroup.idLocal).syncId, isNull, reason: 'Legado 固定分組不補');

    final wuxia = byId(1);
    expect(wuxia.groupName, '武俠');
    expect(wuxia.order, 2);
    expect(wuxia.show, isTrue);
    expect(wuxia.coverPath, '/covers/1.jpg');
    expect(wuxia.enableRefresh, isFalse);
    expect(wuxia.bookSort, 7);
    final last = byId(BookGroup.idHighestBit);
    expect(last.groupName, '第六十四組');
    expect(last.show, isFalse);
    expect(last.bookSort, 3);

    final book = await db
        .customSelect(
          'SELECT "group" AS mask FROM books WHERE bookUrl = ?',
          variables: [const Variable<String>(bookUrl)],
        )
        .getSingle();
    expect(book.read<int>('mask'), mask);

    final version = await db.customSelect('PRAGMA user_version').getSingle();
    expect(version.data.values.single, db.schemaVersion);

    // 舊版程式開過這個資料庫，把版號標回 23：欄位與識別碼都還在，再升一次
    // 不出錯、也不換發識別碼。
    final before = {for (final group in groups) group.groupId: group.syncId};
    await db.close();
    final raw = NativeDatabase(file);
    await raw.ensureOpen(const _Schema23User());
    await raw.close();

    final reopened = AppDatabase.forTesting(NativeDatabase(file));
    addTearDown(reopened.close);
    final after = await BookGroupDao(reopened).getAll();
    expect({for (final group in after) group.groupId: group.syncId}, before);
  });

  test(
    'a schema 23 database without a book_groups table still upgrades',
    () async {
      final db = AppDatabase.forTesting(
        NativeDatabase.memory(
          setup: (raw) => raw.execute('PRAGMA user_version = 23'),
        ),
      );
      addTearDown(db.close);

      final version = await db.customSelect('PRAGMA user_version').getSingle();
      expect(version.data.values.single, db.schemaVersion);
    },
  );
}

/// 直接開連線、把版號標回 23，模擬舊版程式開過新版資料庫。
class _Schema23User implements QueryExecutorUser {
  const _Schema23User();

  @override
  int get schemaVersion => 23;

  @override
  Future<void> beforeOpen(
    QueryExecutor executor,
    OpeningDetails details,
  ) async {}
}
